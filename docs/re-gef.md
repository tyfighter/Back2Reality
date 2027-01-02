# The GEF (the GE's FIFO and output converter)

The GEF sits beside each GE's i860: it hands the GE its packets and turns the GE's output stores
into 48-bit Triangle Bus words for the raster (or words for the MPG). The emulator models its output
conversion exactly as fitted to SGI's own test vectors, and the MPG-side stores as far as the
software has needed them. The conversion is [gfx/gef.asm](../gfx/gef.asm), following the reference
model's [tools/re/repipe/gefconv.c](../tools/re/repipe/gefconv.c); the MPG-side registers are
[sys/mpg.asm](../sys/mpg.asm)'s `mpg_gef_store`. This page is about venice JIT ([re.md](re.md)): in
venice HLE (the default for the pairs it knows, [re-hle.md](re-hle.md)) no GE code runs and nothing
goes through the GEF; `gfx/hle.asm` makes the MPG-side stores the GEs would have made.

## Status

As of 2026-12-30:

- **The conversion** matches SGI's own vectors, 626 of 626 words in the model, and the emulator's
  `gef.asm` matches the model on the 610 that aren't byte-masked (`repipe --gefvec` +
  `getest -g`; [Evidence summary](#evidence-summary)). The emulator converts the
  packer's data too ([The output register and SEND](#the-output-register-and-send)).
- **Not modelled:** conversion codes 0x04-0x0c (`CS27p4R`-`CS27p4A` and four unnamed; never seen
  in the vectors or in any traced GE code) and byte-masked output stores (SGI's vectors have them;
  the emulator's GE store path can't carry them).
- **The MPG-side registers** that `ge.u` and the diagnostics use are modelled: `G_FEED_CP` /
  `G_FEED_CP_END`, `G_VER_RET_SEQ` (the retrace sequence id), the ODMA registers and their saves,
  `MPG_GEF_INTR` (the GEF interrupt), `MPG_VCBUS` / `MPG_VCBUS_FIFO` (the VC bus) and the packer,
  and `GEF_ENDPKT` (0x74) handing the output bus to the next GE ([OUTCTL and the output
  bus](#outctl-and-the-output-bus)). `GEF_OUTCTL`'s diversion (Output Control) isn't modelled.
- **The input side** (the packet buffer `GEF_PBDAT` and the command register `GEF_PBCMD`) is
  modelled as the GE code uses it, not as SGI's GEF does it: the DRAM FIFO isn't
  ([re-ge.md](re-ge.md)).
- **Names:** SGI's, from IRIX 6.0's `ge_gef.h`, `ge_mpg.h`, `ge_g.h` and `gemem.h`
  ([Names](#names)), some with the diagnostics' in brackets.

## Role

A GE is an i860XP at 50 MHz with 2 MiB of DRAM and a GEF, "GE FIFO ASIC" (Ty's notes). In Ty's
picture of the hardware, the GEF puts each packet from the CP into a ring buffer in GE DRAM, then
starts the i860, which runs threaded code; the i860 reads GEF MMIO and RAM, and writes GEF MMIO
to issue Triangle Bus raster commands (Ty's notes 2026-10-28). This page was written with no
documentation of the GEF: the conversion from the diagnostics' data files, the register numbers
from the RE diagnostics' tables (`ide.diags.IP5.RE`: GEFRegs, PGGEFRegs, MPGGEFRegs), and
everything else from how the GE code uses it.

What the emulator models: on the input side, the GEF RAM window with the command register
`GEF_PBCMD` and the packet buffer `GEF_PBDAT` (the GE side of that is [re-ge.md](re-ge.md)'s); the
GEF control registers as plain read-back storage; on the output side, the 48-bit output register and
its conversions (raster side) and the MPG-side registers the software uses, the packer among them,
and the output bus the GEs take turns on, which `GEF_ENDPKT` hands on. Not modelled: the DRAM FIFO,
`GEF_OUTCTL`'s diversion and `HOLD_BUS`, conversion codes 0x04-0x0c, byte-masked output stores.

### Names

The names are SGI's, from IRIX 6.0 `gl_dev`'s `usr/include/VENICE/`: `ge_gef.h` ("a description of
the GEF from the 860 perspective", derived from the chip's documentation), `ge_g.h` (the MPG-side
registers the MPG and RE2's FCG share, `G_*`), `ge_mpg.h` (the MPG's own, `MPG_*`), `gemem.h` (the
GE's memory map) and `ge_pgs.h` (raster-side stores). They name the very registers and fields this
page describes: CONFIRMED. The comparison contradicts nothing the emulator models (one unmodelled
guess about `GEF_OUTCTL` doesn't fit: [OUTCTL and the output bus](#outctl-and-the-output-bus)), and
several fitted rules agree with SGI's names ([Evidence summary](#evidence-summary)).

## The GE's MMIO interface

The GE sees the GEF at these addresses ([ge.c](../tools/re/repipe/ge.c),
[i860jit.asm:50](../gfx/i860jit.asm#L50)); SGI's names are `ge_gef.h`'s and `gemem.h`'s:

| Address | What | Evidence |
|---|---|---|
| 0x0000-0x7fff | GEF RAM, 32 KiB. 0x00-0xff are the same bytes as 0x2000-0x20ff (the "canonical" address); the rest is itself. `gemem.h` names the parts `ge.u` uses: `GE_XSGI_AREA` 0x1000 ("fast area reserved for Xsgi"), `GE_INPUT_PACKET` 0x2000, `GE_FAST_2_20K` 0x3000-0x7fff; under `ge.u`'s paging the first and last are DRAM pages ([re-ge.md](re-ge.md#geus-page-tables)) | GUESS: `ge.u` keeps ~1900 r0-relative variables here (dispatch table pointer at 0x3824, X foreground mode at 0x1314 apart from 0x3314); its polygon code works at 0x4000-0x42ff, hence more than 16 KiB |
| 0x2000 | `GEF_PBCMD`: a read takes the next packet's command, writing the slots the CP set into 0x2080 + 4n; with none queued the GE blocks | INFERRED (textport, `ge.u`); "Command 0x2000" is in the diagnostics' GEF table |
| 0x2004 | `GEF_PBNOP` (Nop): reads 0xa0000000, an i860 nop | diagnostics' GEFRegs table |
| 0x2008 | `GEF_PBCMD_NOSWAP`: the command of the packet last popped | CONFIRMED (`ge_pbregs.u` expects 0x6800001f there, the command of the packet it runs in); SGI's name is the command without a swap |
| 0x2010 | `GEF_PBPIXCNT` (5 bits): how many stream entries (pixels, 64 bits each) the packet last popped has. The CP counts them as it writes them, and sends the count with the packet ([re-cp.md](re-cp.md#destinations-wri-and-wrd)) | CONFIRMED 2026-12-23: 6.5.22's `fcg_ge.u` sends it to the kernel in the context save, and `fcg_cp.u`'s restore puts it back into the packet's count |
| 0x2080 + 4n | `GEF_PBDAT(n)` (packet slot n, `GEF_PBDAT_BASE` + 4n, 32 words): the packet buffer, a RAM (unwritten slots keep their contents); also executed from (packet-buffer programs) | INFERRED (GE8prom bootstrap, diagnostics' packet programs) |
| 0xFFFFFF80 + 4n | Packet slot n again, for loads and stores, while `GEF_MODE` bit 3, `GEF_MODE_PB_CODE_MODE`, is set (`GEF_MODE_DEFAULT`, the value at reset, is 8) | that the buffer shows in low and in high memory: CONFIRMED (SGI's pb_pio(1): the Packet Buffer Regs test compares the two); the address and the bit: INFERRED from PB_PIO Random Packet, the DRAM tests and the bit's name |
| 0x01000000-0x01001fff | `GE_CONTROL_REGS`, the GEF control registers: read back what was written; reset values `GEF_MODE` (0x08) = 8, `GEF_DRAMCTL` (0x18) = 0x180, `GEF_DFLEN` (0x24) = 1, `GEF_DFWP` (0x1024) = 0x3000000, and 0 for the others that the diagnostics check (not checked: 0x10, 0x28, 0x30, 0x38, 0x3c, 0x1010, 0x1018, 0x1028, 0x1030, 0x1048) | names `ge_gef.h`; reset values from the diagnostics' GEFRegs table; behaviour beyond read-back not modelled |
| 0x0100000c | `GEF_OUTCTL_READ_ADDR`: reads back MPG-side `GEF_OUTCTL` (0x72) & 0x77f0f, exactly the bits of its five fields ([below](#outctl-and-the-output-bus)) | diagnostics' GEF_PIO Walk OUTCTL (passes); the fields `ge_gef.h` |
| 0x02000000-0x02ffffff | `GE_OUTPUT_FIFO`: output stores (below) | INFERRED (textport) |
| anything else | read 0, write ignored | |

The DRAM FIFO's registers (`GEF_DFSIZE`, `GEF_DFLEN`, `GEF_DFRP`, `GEF_DFWP`, `GEF_DFMAX`, beside
`GEF_DRAMCTL`) and `gemem.h`'s "DRAM FIFO extension" at `GE_DRAM_FIFO_ADDR` 0xFFE00000
(`GE_DRAM_FIFO_SIZE` 0x20000) fit Ty's picture of a packet ring in DRAM, but nothing models one:
packets go straight to the slots. As `ge_gef.h`'s fields read (INFERRED 2026-12-26), the chip has an
input FIFO of 256 entries (`GEF_IFPTR`'s 8-bit pointers), an entry a word with its slot, and
continues it in the DRAM when it fills: `GEF_DFSIZE` counts 64 bytes, `GEF_DFLEN` 4 KiB less 1, and
the pointers 8-byte entries, so that 0x20000 holds 16,384. `ge.u` lets it hold half of them:
KCOMM_SETUP (0x038) sets `GEF_DFLEN` 0x1f and `GEF_DFSIZE` 0x400, 64 KiB (5.3 0xFFEACC38). Every
control register with its fields is in the manual's [Table 7-2](manual/07-gef.md#tab-gef-regs).
`ge_gef.h` names the other control registers too, none of them modelled beyond read-back:
`GEF_PBSWAP`, `GEF_OUTFIFO`, the diagnostics' `GEF_DGCMD` / `GEF_DGADR` / `GEF_DGDATA`, and the
read-only `GEF_IFPTR`, `GEF_IFMAX`, `GEF_OFPTR`, `GEF_OFMAX`, `GEF_INFIFO`, `GEF_WRBUF`,
`GEF_PMFULL`, `GEF_PMDEAD`, `GEF_WBPTR`. The one that is modelled is `GEF_PBDEFCMD` (0x01001000),
the CP's default command as it was when the packet left (CONFIRMED as `GEF_PBPIXCNT` is): with it
and the count the context save hands an unfinished packet to the kernel
([re-cp.md](re-cp.md#what-a-caught-handler-takes-along)).

## Output stores

### The address

From the textport GE code (Ty's notes 2026-10-28) and the conversion vectors
([gefconv.c](../tools/re/repipe/gefconv.c), [gef.asm:8](../gfx/gef.asm#L8)); SGI's names for the
fields are `ge_gef.h`'s `GEF_OUTREGS_*` (2026-11-29), which agree with this layout bit for bit:

| Bits | Field | SGI's name (`ge_gef.h`) |
|---|---|---|
| 25:24 | 0x02: the output window | `GE_OUTPUT_FIFO` (`gemem.h`) |
| 16 | 1 = MPG side, 0 = raster (Triangle Bus) side | `GEF_OUTREGS_DST_PG`: 0 = `GEF_OUTREGS_PGS`, 1 = `GEF_OUTREGS_MPG` |
| 15 | SEND: send the output register after this store | `GEF_OUTREGS_SEND` (a store with it is `GEF_SEND_*` in SGI's macros, one without `GEF_HOLD_*`) |
| 14:10 | the conversion code (selects the field the store replaces) | `GEF_OUTREGS_CONV` |
| 9:3 | register (7 bits): a PGGEFRegs number on the raster side, MPGGEFRegs on the MPG side | `GEF_OUTREGS_DST_ADDR` |
| 2 | the high word of a doubleword | |

So the textport ping's store of its word to 0x2018318 is MPG side, SEND, code 0, register 0x63
(`G_ODMA_COUNT`), which the PROM's liveness check
reads back as `MPG_ODMA_COUNT` (host 0x200). Bits 23:17 are not decoded.

The format halves the textport uses (store address bits 15:10, Ty's notes) decode as: 0x8000 =
code 0x00 + SEND (plain `st.l`; `fst.d` for the passthrough register 0x7F), 0x8400 = 0x01 + SEND
(Load Data), 0x4000 = 0x10, 0x4800 = 0x12, 0x5400 = 0x15, 0x5800 = 0x16, 0xC400 = 0x11 + SEND,
0xC800 = 0x12 + SEND, 0xCC00 = 0x13 + SEND, 0xD000 = 0x14 + SEND, 0xDC00 = 0x17 + SEND, 0xE000 =
0x18 + SEND (the codes' names: [below](#the-conversion-codes)). One register is written in several
formats, which is what made the format a per-store conversion rather than a property of the
register.

### The output register and SEND

The GEF keeps a 48-bit output register. Each store converts its value by its conversion code
(`GEF_OUTREGS_CONV`) and replaces
that code's field, leaving the other bits alone; a store with SEND then sends the whole register
as one word to the register named in the address. So two or three stores build one 48-bit word:
XY_Point (`PG_XY_POINT` in SGI's `ge_pgs.h`) is y with 0x10, x1 with 0x17, then x0 with 0x16 +
SEND, giving y 47:34 | x1 25:13 | x0 12:0 ([gefconv.c](../tools/re/repipe/gefconv.c)). `ge_pgs.h`'s
store macros call x0 INITX and x1 ENDX (`PGS_PY_W`, `PGS_PINITX_W`, `PGS_PENDX`: INFERRED field
names) and put the SEND on ENDX; the textport's order, SEND on x0 last, gives the same word, since
SEND sends the whole register.

**Store width** ([gef.asm:15](../gfx/gef.asm#L15), `gef_feed` in
[gefconv.c](../tools/re/repipe/gefconv.c)). The GE's stores arrive as 32-bit words. A low
word followed at once by the high word of the same address is one 64-bit store (the textport's
`fst.d {value, register}` passthroughs); its value is the double. A low word on its own goes
through as a 32-bit store when anything else follows, or at `gef_flush` (the end of the GE's
run); its value is the single in the word. A lone high word is a 32-bit store with byte mask
0xf0 whose value is the single in that word. This pairing is the model's inference from the GE
code's `fst.d` use.

**Per GE.** Each GE has its own output register. `gef_select` swaps the register and the pending low
word in when the running GE changes ([gef.asm:129](../gfx/gef.asm#L129)); the CP calls it before
running each GE and `gef_flush` after ([cp.asm send_run](../gfx/cp.asm#L2704)). The reference model
(`pipe.c`) keeps a `GEFOut` per GE. MPG RESET clears every GE's (`pipe_reset`). With the GEs on
threads of their own (the default with the pipe thread,
[re-threads.md](re-threads.md#the-ges-on-workers)), the conversion runs on each GE's worker:
`gef.asm` is assembled a second time as `gefw.obj` (`-dGEF_W`), whose `gefw_store`, `gefw_store64`,
`gefw_flush` and `gefw_reset` keep the worker's own output register at `[rbp]` (no `gef_select`),
and each word it sends is recorded for the merge ([gef.asm](../gfx/gef.asm) header).

**Both sides share the register** (CONFIRMED 2026-12-22 from 6.5.22's `ge.u`). Its colour reads
convert a pixel's first channels with stores to raster-side addresses that don't send, 0x2007100,
0x2007500 and 0x2007900 (codes 0x1C, 0x1D and 0x1E: R, G and B into their fields), and the last
channel with a store to the packer's data, which sends the 48 bits: 0x201F100 for a read of one
channel, 0x201FD00 for two or four, 0x201F900 for three (0xFFEB3AD8 to 0xFFEB3BA4, and the same
addresses from 0xFFEB6E5C and from 0xFFEB8234 on). The model has converted MPG-side stores into the
register from the start (`store` in [gefconv.c](../tools/re/repipe/gefconv.c)). The emulator does so
for the packer's data in a numeric or colour code (0x0D-0x1F: `PK_CONV` in
[gfx.inc](../gfx/gfx.inc), `gef_conv`, on a worker `gefw_conv`) and hands the 48 bits on as two
stores with code 0. So glReadPixels' integers that the GEs make from floats come out right in venice
JIT: a depth's, and those of the float path but for a colour's (their floats are made of references,
[re-raster.md](re-raster.md#depth-and-stencil-reads)).

**The other MPG-side stores: the emulator and the model differ.** In the emulator they don't touch
the register: `pipe_out` ([gfx/pipe.asm](../gfx/pipe.asm)) sends them to `g_pipe_mpg` without going
through `gef_store`. So what a later raster word leaves over can differ, always as bits the emulator
kept and the model cleared. Nothing read differs: over the 1,012,381,443 words of `td_pat1`, 311,392
differ and all of them in bits the raster stage doesn't read, or masks
([tools.md](tools.md#from-a-trace-to-a-picture-fast); `rastcmp` measures it). GL's reads leave y's
bits 31:25 over this way, which is why `raster.c` `fill` masks them. `gfxview` on `repipe`'s stream
goes the model's way, since its `store` puts the MPG-side stores from the stream into the register.

### The conversion codes

Fitted to SGI's own vectors: the RE diagnostics' data files `conv.in` / `conv.out` (Diagnostics
CD, `/usr/diags/RE/data`, which [re-raster-inventory.md](re-raster-inventory.md#reproducing)'s
recipe extracts from `imgs/812-0121-007_DIAGNOSTICS_5.3.efs`; the copies once in `build/re/` are
no longer kept), 626 sent words over all codes; `repipe --gefcheck conv.in conv.out` checks every
one ([gefconv.c](../tools/re/repipe/gefconv.c)).
`conv.in` lines are `kind code send value`, kind `f` (a float), `l` (a word's bits), `d` (a
double) or `B<mask> hi lo` (64 raw bits with byte enables); `conv.out` gives each sent 48-bit
word.

SGI's names for the codes are `ge_gef.h`'s (2026-11-29; `ge_pgs.h` adds `FMAT_*` aliases for the
ones its raster stores use). Read as a scheme (INFERRED), they spell out the field:
`F`\<integer bits>`p`\<fraction bits>, `S`\<the field's low bit> when it isn't 0, `FX` the raster x
encoding, `C` a 12.4 colour, `CS` a clamped signed one, then the components. Read so, every name
agrees with the field and fraction fitted below, which were fitted without them.

**Numeric** (value x 2^frac, rounded half away from zero, as a wrapping two's-complement field;
the converter keeps only the top 49 significant bits of a double's mantissa, truncated, so a value
whose integer part already needs 49 bits is not rounded at all):

| Code | SGI's name | Field | frac | Seen as |
|---|---|---|---|---|
| 0x0d | `F23p0S25` | 47:25 | 0 | |
| 0x0e | `F25p0` | 24:0 | 0 | |
| 0x0f | `F34p0` | 33:0 | 0 | |
| 0x10 | `F14p0S34` (`FMAT_FY`) | 47:34 | 0 | y of XY_Point |
| 0x11 | `F15p19` | 33:0 | 19 | |
| 0x12 | `F6p19` | 24:0 | 19 | |
| 0x13 | `F4p19S25` | 47:25 | 19 | |
| 0x14 | `F13p10S25` (`FMAT_FC`) | 47:25 | 10 | colour start values (regs 0x17/0x1A/0x1D, the field >> 10; `ge_pgs.h`'s `PGS_R` / `PGS_G` / `PGS_B` store them so); 4096 and up wrap (`conv.out`: 4096 gives 0x800000000000, 8192 and 16384 give 0), which 6.2's ge.u reaches with a depth image's colour in RGB mode ([re/hle-opengl.md](re/hle-opengl.md#depth-images-colour)) |
| 0x15 | `F13p12` (`FMAT_FCD`) | 24:0 | 12 | |
| 0x18 | `F36p12` (`FMAT_FP`) | 47:0 | 12 | |
| 0x19 | `F48p0` | 47:0 | 0 | |
| 0x1a | `F16p32` | 47:0 | 32 | |

**Raster x** (0x16 `FX9p1p3` x0 into 12:0, 0x17 `FX9p1p3S13` x1 into 25:13): n = round(value x
10) half away, encoded `((n / 10, floored) mod 512) << 4 | n mod 10`. This is the fragment
generators' interleave (5 FGs x 2 columns per 10-pixel group); the GE stores x / 10.

**Colours** (0x1b-0x1f: `F0p12MONO`, `F0p12R`, `F0p12G`, `F0p12B`, `F0p12A`): the value clamped to
[0, 4095/4096], times 4096, truncated, as 12-bit fields: 0x1b (MONO) fields 0-2 (35:0, R, G and B),
0x1c-0x1f field 0, 1, 2 or 3 alone (11:0, 23:12, 35:24, 47:36). INFERRED 2026-12-04: SGI's vectors
write one value to R, G, B and then A, so they can't tell this from "replicated 1-4 times from bit
0", which passes every vector too. But SGI's `ge_pgs.h` sends a pixel as `PGS_PIXEL_RDATA`, `GDATA`,
`BDATA` (held) and `ADATA` (sent) to Load Data, as ge.u's float path does (u.hi 8A, glDrawPixels:
its last stage stores R, G, B and A to raster register 9 with codes 0x1C-0x1F), and replicated, each
store would overwrite the ones before and every float-path pixel come out (A, A, A). One field each,
venice JIT draws them as GL defines them (gt3's drawfloat, pixelmap). 6.5.22's reads store a pixel
in the same way, R, G and B held and A sent ([above](#the-output-register-and-send)), which makes a
pixel only with one field each.

**Raw** (the store's bits, not its value):

| Code | SGI's name | Result |
|---|---|---|
| 0x00 | `PASS` | The store's bytes into bytes 0-5 of the register, only the bytes it enables. A 64-bit passthrough `{value, register address}` gives register address 47:32, value 31:0 |
| 0x01 | `C12p4RGBA` | Each 16-bit half i the store covers: `(half >> 4) & 0xfff` into bits 12i+11:12i (Load Data: image pixels, readback references) |
| 0x02 | `C12p4MONO` | Bits 15:4 of the store, replicated 3 times (35:0) |
| 0x03 | `CS27p4MONO` | The low word as a signed integer >> 4, clamped to 0..0xfff, replicated 3 times |
| 0x04-0x0c | `CS27p4R`, `CS27p4G`, `CS27p4B`, `CS27p4A` (0x04-0x07); 0x08-0x0c unnamed | Not in the vectors: not modelled; the register does not change (the model catches its own `ValueError`; the emulator skips) |

The emulator follows the model step for step ([gef.asm:335](../gfx/gef.asm#L335)): a field table
(`fields`: pos, width, frac per code), `conv_num` on the double's bits (infinities, NaNs and
denormals give 0; the mantissa cut to 49 bits for the numeric codes but not for x), `insert` to
replace a field.

## Where the words go

`pipe_out` ([pipe.asm:403](../gfx/pipe.asm#L403)) is the GE's `g_ge_out`: the GE's stores to
0x02000000-0x02ffffff as 32-bit words, low word first for a doubleword
([i860jit.asm:6432](../gfx/i860jit.asm#L6432)). One kind skips it: with nothing logging the GE's
accesses (`g_ge_log` 0, as live), an `fst` of a word or a doubleword to the raster side goes from
`h_fstx` straight to the conversion, a doubleword whole (`g_ge_out64` = `gef_store64`) and a word
as `gef_store` (`g_ge_ras`); `pipe_init` sets both ([gfx/pipe.asm](../gfx/pipe.asm)).

**Raster side** (bit 16 clear): `gef_store`, and on SEND `g_gef_word(reg, word48)`, normally
`raster_word` in [gfx/raster.asm](../gfx/raster.asm) ([re-raster.md](re-raster.md) decodes the
words). `getest -g` points `g_gef_word` at a collector instead. Register names on this side are
the diagnostics' PGGEFRegs ([regs.py](../tools/re/regs.py)): XY_Poly 0x00, XY_Line 0x01,
XY_Point 0x02, XY_Image 0x03, the edge registers 0x0C-0x14, colour, Z, W, S/T/U parameters
0x15-0x34, E4 0x40, Scissor 0x45/0x4D, LoadData 0x49, Passthrough 0x7F, and others; the textport
shows some of the names wrong for some formats (`regs.py` notes them). SGI's `ge_pgs.h` spells
the same names `PG_XY_POLY`, `PG_SCISSOR1`, `PG_LOADDATA`, `PG_PASSTHROUGH` and so on, without
their numbers (its `pgsregs.h` isn't in the collection).

**MPG side** (bit 16 set): the emulator runs only the packer's data in a numeric or colour code
through the conversion ([The output register and SEND](#the-output-register-and-send)). For the rest
`pipe_out` takes the store's raw word, register (bits 9:3), high-word flag (bit 2) and conversion
code (bits 14:10, which only the packer's `G_PACKER_DATA` uses): registers 0x11/0x12 go to the CP,
the others to `g_pipe_mpg(reg, value, high, code)` = `mpg_gef_store`
([mpg.asm:821](../sys/mpg.asm#L821)), and a register nothing takes is logged once ("pipe: GE wrote
MPG-side register"). But for the packer's data, `ge.u` makes its MPG-side stores in format 0x8000
(code 0, `PASS`, + SEND: SGI's `GEF_SEND_MPG(..., PASS, ...)`; Ty's notes), for which the converted
low word equals the raw one, so skipping the conversion should not matter (inferred). The reference
model instead feeds MPG-side stores through its `GEFOut` and acts only on SEND.

## MPG-side registers

Names are SGI's (2026-11-29): `ge_g.h`'s `G_*` (the registers the MPG shares with RE2's FCG),
`ge_mpg.h`'s `MPG_*` and `ge_gef.h`'s `GEF_*`, CONFIRMED; beside them the diagnostics' MPGGEFRegs
names ([regs.py](../tools/re/regs.py)). What they do is inferred from `ge.u` and the kernel. The
ODMA and interrupt details are in [re-mpg.md](re-mpg.md) and the header of
[sys/mpg.asm](../sys/mpg.asm#L185).

| Reg | SGI's name | The diagnostics' name | Emulator | Evidence |
|---|---|---|---|---|
| 0x10 | `G_VER_RET_SEQ` | Retrace Seq Id | the whole value -> host register 0x800, `MPG_VER_RET_SEQ_BUF` (the kernel compares it as 32 bits: [re-mpg.md](re-mpg.md)) | inferred |
| 0x11 / 0x12 | `G_FEED_CP` / `G_FEED_CP_END` | FeedCP / FeedCPEnd | CP FIFO entries (below) | GUESS |
| 0x20-0x31 | the packer: `G_PACKER_DATA` 0x20, `G_PACKER_START` 0x21, `G_PACKER_FLUSH` 0x22, `MPG_PACKER_COMP0`-`COMP3` 0x24-0x27, `MPG_PACKER_TRUNCPAD` 0x28, `MPG_PACKER_MASK` 0x29, `MPG_PACKER_COMPSIZE` 0x2a, `MPG_PACKER_STARTOFF` 0x2b, `MPG_PACKER_DIRECTION` 0x2c, `MPG_PACKER_ENDIAN` 0x30, `MPG_PACKER_DATASTREAM` 0x31 | PackerData, PackerStart, Flush, Comp 0-3, TruncPad, Mask, ComponentSize, StartOffset, Direction, Endian, Datastream | pixels to host words, out as `G_ODMA_DATA` ([The packer](#the-packer-0x20-0x31)) | fitted to the diagnostics' MPG1_func: all 256 expected words |
| 0x23 | `MPG_PACKER_NOP` | No Op | taken, nothing | `ge.u` writes it six times around each transfer |
| 0x2d / 0x2e / 0x2f | `MPG_PACKER_CTRL` / `MPG_PACKER_REG0` / `MPG_PACKER_REG1` | | not modelled (no store seen) | names only |
| 0x3d / 0x3e / 0x3f | `MPG_PACKER_CTRL_SAVE` / `MPG_PACKER_REG0_SAVE` / `MPG_PACKER_REG1_SAVE` | 0x3d PackerCtrl | not modelled | names only; the diagnostics' name for 0x3d is SGI's for 0x2d (Open questions) |
| 0x41 / 0x42 | `MPG_VCBUS` / `MPG_VCBUS_FIFO` | VCBus / VCBusFifo | 64-bit (value, VC address) stores to the DG2's VC bus (`gfx_mpg_vc`): 0x42 to HLIST 0xB080 (colormaps, display IDs) and display-list patches, 0x41 the cursor glyphs into SRAM | inferred (X, the kernel's cursor routines); see [re-display.md](re-display.md) |
| 0x4a | `MPG_VCBUS_PUSH` | VCBusPush | not modelled | names only |
| 0x50 | `MPG_GEF_INTR` | Host Interrupt | `vector 7:0 \| CPU 11:8 \| enable 12`; with enable, sends the GEF interrupt through the SBCC (0x10d0 = vector 0xD0, pipe 0) | inferred; layout like the CPU-side configs in `venice_mpg.h` |
| 0x60-0x63 | `G_ODMA_DATA` / `G_ODMA_OFFSET` / `MPG_ODMA_TABLE` / `G_ODMA_COUNT` | ODMA Data / Offset / Page Table Pointer / Word Count | the ODMA transfer into host pages; 0x63 = count, bit 23 overrun interrupt enable (`G_ODMA_INTR_ENABLE`); the host reads it at MPG 0x200 (the ping's answer) | inferred (`ge.u`, kernel, diagnostics); bit 23's name `ge_g.h` |
| 0x64 | `G_ODMA_FLUSH` | ODMA Flush | taken, nothing | |
| 0x65 | `G_ODMA_LITTLE` | ODMA Little Endian | word pairs swap (CONFIRMED: odma(1), [re-mpg.md](re-mpg.md)) | |
| 0x66 | `G_ODMA_SWAP` | ODMA Swap | exchanges the two ODMA register sets | diagnostics ODMA_swap / ODMA Swap (pass) |
| 0x67-0x6a | `G_ODMA_OFFSET_SAVE` / `G_ODMA_COUNT_SAVE` / `MPG_ODMA_TABLE_SAVE` / `MPG_ODMA_LITTLE_SAVE` | Offset / WC / PTP / LE Save | the other ODMA set's position / count / list (LE: the Little Endian bit) out as one ODMA data word; the count is how a GL pick's PICKFEED message reports its hits ([re-pick.md](re-pick.md)) | inferred (`ge.u`, kernel; chess live, 2026-11-13); `MPG_ODMA_LITTLE_SAVE` a GUESS |
| 0x70 | `GEF_TBUS_START` | | not taken, logged (no store seen) | name only (`ge_gef.h` stores a double 0.0 there) |
| 0x72 | `GEF_OUTCTL` | Output Control | GEF register 0xc (`GEF_OUTCTL_READ_ADDR`) = value & 0x77f0f (read back); otherwise not modelled, and logged as unknown by the pipe | diagnostics GEF_PIO Walk OUTCTL (passes) |
| 0x74 | `GEF_ENDPKT` | Give Bus (Ty's notes) / "End Packet?" (`regs.py`, diagnostics GEFRegs: End Packet at 0x20183A0) | the output bus to the next GE (`gfx/pipe.asm` `bus_give`, `repipe`'s `pipe.c` the same) | [OUTCTL and the output bus](#outctl-and-the-output-bus) |

The kernel's GEF interrupt codes are `VENICE_GEF_INTR_*` in IRIX 5.3's `sys/venice.h`
(ALIVE 0, PRINTF 1, DEACT 2, HEAVY 3, DMA 4, PICKFEED 5, VCSTAGE 6, CURSOR_SELECT 7, PAGE 8,
STATS 9, IDMA 10); the GE sends the code as the first ODMA data word.

### FeedCP (0x11 / 0x12)

CONFIRMED 2027-01-01 (SGI's mpg1_func(1): the GEF sends the CP data that consist of a command;
`ge.u` 5.3 0xFFEAA2F0 writes its list to 0x11 and the last word to 0x12): `ge.u`'s copies feed the
CP u.hi 83 this way ([pipe.asm:37](../gfx/pipe.asm#L37), [pipe.c](../tools/re/repipe/pipe.c)). The
low words of `G_FEED_CP` stores collect (up to 64; the diagnostics' MPG1_func "GEF to CP" feeds 20,
and with 16 kept its words 14 on came back wrong; high words ignored); a `G_FEED_CP_END` store adds
its own word and the collection goes into the CP FIFO: the first word & 0x3ff is a command tag, the
second its own data word, the rest data words. For a copy the words are 0x183, the width in 10-pixel
leaps - 1, 0, 0, 0, then (rows - 1) >> 8. The CP then streams the raster's readback back to the GEs
([re-cp.md](re-cp.md)). SGI's names fit the round trip (INFERRED: the microcode report's Appendices
A and B): the CP's u.hi FF is `cp_feed_cp_from_gef`, which sends the GEs `GE_FEED_CP_FROM_GEF`
(0x058), and u.hi 83 is `cp_do_read`.

### The packer (0x20-0x31)

The MPG's packer turns pixels into host words for reads (`lrectread`, `readpixels`); its output
goes out as `G_ODMA_DATA`, in order with the other ODMA stores ([sys/mpg.asm](../sys/mpg.asm),
`pk_store`).

**Evidence.** The RE diagnostics' MPG1_func supertest (`ide`, run under IRIX: `printmask=15;
MPG1_func`) has three packer subtests, Packer, Converter and Pack Convert. Each runs a GE program
that writes the packer's registers, sends the result by ODMA, and prints every word that differs
from what it expects ("data[i] is X, should be Y"). With the packer unmodelled all 256 words
differed, so the log gives every expected word; the trace (`-g`, kind 6, with the high-word flag)
gives the stores. The model below produces all 256.

**The rules** (fitted):
- **Input.** `G_PACKER_DATA` (PackerData) fills the GEF's 48-bit register, which holds four 12-bit
  fields. ge.u's reads store a 64-bit word with conversion code 1 (`C12p4RGBA`, address
  0x02018500), so each 16-bit half >> 4 becomes a field. Where they compute the components
  themselves and the answer has integers (the float path's, a depth's), they store each with a
  colour code, 0x1C-0x1F, the last of them here ([The output register and
  SEND](#the-output-register-and-send)). The diagnostics store with code 0, the bits as they are. A
  low word waits for its high word; a low word with none is an input by itself.
- **Components.** `MPG_PACKER_COMP0`-`COMP3` (Comp 0-3, 0x24-0x27) pick up to four components of
  each input, in turn: 1-4 = field n - 1, 5 = the low 32 bits. **0 ends the list** (2026-11-06).
  The diagnostics can't tell: their lists are 5, 0, 0, 0 and the like. ge.u's `sub_FFEBDAF0`
  writes each format's list only as far as its 0, so X's 8-bit reads run Comp 1, 0 over the 2, 1 a
  32-bit read left, and on all 22 reads of a System Manager session this rule makes exactly the
  words X takes (`(w * bytes + 3) >> 2` a row). Skipping the 0 made three times as many: the rows
  slid, and the image X wrote back came out sheared.
- **Conversion.** `MPG_PACKER_TRUNCPAD` (TruncPad, 0x28): 0 = as it is, 1 = the field's top 4
  bits, 2 = its top 8 bits, 3 = widened to 16 bits (f << 4 | f >> 8). With Comp 5 and TruncPad
  1-3, bits 11:0 are the field. Then `MPG_PACKER_MASK` (Mask, 0x29) ANDs it.
- **Packing.** `MPG_PACKER_COMPSIZE` (ComponentSize, 0x2a) 0-6 = 1, 4, 8, 12, 16, 24, 32 bits.
  `G_PACKER_START` (PackerStart, 0x21) puts the next component at `MPG_PACKER_STARTOFF`
  (StartOffset, 0x2b), counted from bit 0 upwards with `MPG_PACKER_DIRECTION` (Direction, 0x2c) 1
  and from bit 31 downwards with 0. Components follow one another; one that doesn't fit the word is
  split, its first bits in this word.
- **Two word buffers.** The bits a word doesn't get keep what its buffer held. `G_PACKER_START`
  selects buffer 0 with Direction 0 and buffer 1 with Direction 1; a full word goes out and the
  other buffer takes over. `G_PACKER_FLUSH` (Flush, 0x22) sends a part-filled word. (The
  diagnostics' expected words carry the old bits, which is how both buffers show.)
- **Byte order.** `MPG_PACKER_DATASTREAM` (Datastream, 0x31) gives the unit (0 bytes, 1 halves, 2
  words). `MPG_PACKER_ENDIAN` (Endian, 0x30): 0 reverses the units in the word, 1 swaps the bytes
  inside each unit, 2 reverses the bytes, 3 leaves the word as it is.

SGI's names for the values (`ge_mpg.h`) agree with every rule above, fitted without them:
components `MPG_PACKER_NONE` 0, `_RED` 1, `_GREEN` 2, `_BLUE` 3, `_ALPHA` 4, `_ALL` 5; TruncPad
`MPG_PACKER_PASS` 0, `_TRUNC4` 1, `_TRUNC8` 2, `_PADMSB` 3; sizes `MPG_PACKER_1`, `_4`, `_8`, `_12`,
`_16`, `_24`, `_32` (0-6); Direction `MPG_PACKER_LTOR` 0, `_RTOL` 1; Datastream `MPG_PACKER_BYTE`
0, `_SHORT` 1, `_WORD` 2. Endian's are `MPG_PACKER_BB` 0, `_BL` 1, `_LB` 2, `_LL` 3.

**ge.u's reads.** For `lrectread` the GE sets `MPG_PACKER_COMP0`-`COMP3` to 4, 3, 2, 1,
`MPG_PACKER_COMPSIZE` 2 (8 bits), `MPG_PACKER_TRUNCPAD` 2, `MPG_PACKER_MASK` 0xffffffff,
`MPG_PACKER_STARTOFF` 0, `MPG_PACKER_DIRECTION` 0 (X sets `MPG_PACKER_ENDIAN` 0,
`MPG_PACKER_DATASTREAM` 2 at start up): field 3 << 24 | field 2 << 16 | field 1 << 8 | field 0,
IRIS GL's ABGR word if the fields
are R, G, B, A (`ge_mpg.h` names selectors 1-4 red, green, blue and alpha, which with the fitted
field n - 1 says they are: INFERRED). Before the
packer, the read's GE stage list (GE command 0x2a4, SGI's `GE_PIXELS`: an INFERRED name, the
microcode report's Appendix B; list `ffe60400`, `ffe60b98`, `ffe606b4`) rearranges each readback
entry (w0, w1):

    w0' = (w0 >> 16) | (w1 << 20)
    w1' = (w1 & 0xffff00ff) | ((w1 >> 4) & 0x0f00) | ((w1 >> 8) & 0xf000)

A copy's list (`ffe60400`, `ffe60508`) passes the entries to LoadData as they are. So the
hardware's readback word is not the model's reference: the first line drops w0's low 20 bits.

**Host reads (2026-11-02).** The CP's reference keeps x in field 2 (`0xfff << 4 | y << 20 : x << 4 |
0xffe << 20`, [cp.c](../tools/re/repipe/cp.c)), which the stage keeps: the packer gets fields y,
x[7:0] << 4, 0xE00 | x[11:8] << 4 | x[3:0], 0xFFE (replaying snoop's trace, x = 0x262 arrives as
`620021b0 / ffe0e220`). Some reads skip the stage (snoop's readout; IRIX 6.2's OpenGL RGBA reads)
and reach the packer in the CP's own form, 0xFFF, y, x, 0xFFE. OpenGL's colour-index read has a
stage of its own (IRIX 6.2's ge.u `sub_FFEBAC58`, set up by `sub_FFEBAAB0`: CONFIRMED from its
code). It keeps `((h & M) << S) & 0xffff` of each entry's low 16 bits h, which hold field 0 << 4. M
is the index clamp << 4: `GE_COLORCLAMP` (0x1cc, from u.hi 50; gt5 sends 255.0, 4095.0 and 3.0,
which ge.u's `sub_FFEA49E8` makes an integer at ctx + 0x7418). A stencil read's M is glStencilMask's
mask << 4 (ctx + 0x72E0; the context starts it at 2^bits - 1). M is ANDed with 0x7F0 for GL_BYTE,
and for GL_SHORT and GL_INT with 0x7FF0 (an index) or 0x7F0 (a stencil). S is 4 for the byte types,
whose packer then takes the field's top 8 bits (TruncPad 2), else 0. The float types take another
stage (`sub_FFEBAD18`), which makes the cut index a float. Field 0 of the CP's reference is all
ones, so the cut shows there: F = (M << S) >> 4, 0x0FF for gt5's unsigned shorts under the 255 clamp
(`getest -r` with `GETEST_MPGF`: all 24,576 references of gt5's six colour-index reads). The
emulator's packer (`pk_ref`) turns each form into the pixel it names, from the GPU, and cuts a
colour-index pixel's field 0 f to (f << s) & F, s F's lowest set bit: S while the clamp is odd, true
of every clamp gt5 sends (INFERRED). The float stage's index is past what a reference can carry
(OPEN). The stage of a stencil read (ogl's 8 x 1 GL_STENCIL_INDEX bytes) takes the entry's bits
47:40, field 2's top 8 bits, where a reference has x (CONFIRMED 2026-12-08 by injection), and gives
the packer the stencil in field 0's: venice JIT's CP sends such a read the stencil there, S << 40,
and `pk_ref` leaves its words alone ([re-raster.md](re-raster.md#depth-and-stencil-reads)). Offline
(gt3's trace on `GETEST_FAKEFB`'s pixels) the packer gets the made-up stencil, and live (vl9,
2026-12-08) ogl's drawstencil printed 0 1 2 3 0 1 2 3. Given references instead, that stage's words
are (x0, y, x, 0xFFE), x0 the read's first x in every word; which GE code makes them so is OPEN.

The pixels come from the GPU: `raster_snap_pixel` fetches the read's rectangle once (`vk_read_fb`,
which waits for the GPU, or the last read-back while nothing has been drawn) and returns R, G, B and
A as stored (A the alpha planes: [re-raster.md](re-raster.md#destination-alpha)), or, for the X
server's raw reads of pixel words (0x8005 bits 11:0 clear), made-up words in the layouts its
ReadDisplay decodes ([re-raster.md](re-raster.md#what-a-host-read-gets)). So a host read stalls the
emulated CPU until the GPU has drawn up to the read; copies stay on the GPU. The model (`repipe`)
doesn't run the packer, so this is the emulator's alone; `gfxview -S` against `rerast --snaps`
checks the pixels it would get, read by read (all 400,501 of snoop's run-6 trace agree).
[tools/re/mpgpack.py](../tools/re/mpgpack.py) is the same packer in Python, the Onyx's too
([ip19.md](ip19.md)), on getest's made-up pixels: what the injected probes compare venice HLE's
answers with ([re-tests.md](re-tests.md#injected-probes)).

**Not seen:** components 6 / 7, `MPG_PACKER_COMPSIZE` 7, `MPG_PACKER_CTRL`, `MPG_PACKER_REG0` and
`MPG_PACKER_REG1` (0x2d-0x2f) and their saves (0x3d-0x3f; the diagnostics' PackerCtrl is 0x3d),
conversion codes for `G_PACKER_DATA` but 0, 1 and 0x1C-0x1F; the power-up values (the model starts
the components 5, 0, 0, 0, `MPG_PACKER_COMPSIZE` 6, `MPG_PACKER_MASK` 0xffffffff,
`MPG_PACKER_ENDIAN` 3, `MPG_PACKER_DATASTREAM` 2: a 32-bit word passes as it is).

### OUTCTL and the output bus

**SGI's names** (`ge_gef.h`, 2026-11-29). MPG-side 0x74 is `GEF_ENDPKT` (`GEF_ENDPKT_ADDR` =
0x20183a0; SGI's code stores a double 0.0 there); the diagnostics' test calls it Give Bus, and their
GEFRegs End Packet. 0x72 is `GEF_OUTCTL` (OUTCTL), written at 0x2018390 and read back at
`GEF_OUTCTL_READ_ADDR` 0x0100000c; its fields are `GEF_NUM` 3:0, `MPG_DEST_ADR` 14:8, `MPG_DIVERT`
16, `PG_DIVERT` 17 and `HOLD_BUS` 18, together exactly the 0x77f0f the models read back. A diverted
word carries the GEF's number (31:28), MPG or PG (23), the register (22:16) and the data's high bits
(15:0) (`GEF_DIVERTED_DATA_*`); it comes second, after bits 31:0 of the data (CONFIRMED 2027-01-01:
ide's GEF_conv_ODMA and GEF_ODMA's Divert tests compare them so). 0x70 is `GEF_TBUS_START`: 5.3's
`ge.u` stores it in INIT_CONTEXT, only in its simulation mode (0xFFE8C4D0).

**What an ENDPKT is.** SGI's `gecmds.h` notes for every GE command whether the GE ends it with an
ENDPKT: all of a broadcast's GEs, only the active one, all and an extra one from the active GE, or
none. X's drawing commands are SINGLE with an ENDPKT, which fits the 6398 stores below. So an
ENDPKT ends a GE's output packet, and the diagnostics' Give Bus test reads the same store as the GE
giving up the output bus: to the next GE in turn (INFERRED). Nothing here contradicts what this
page described as giving the bus; only the name changes.

**SGI's own account** (CONFIRMED 2026-12-26: gef_pio(1), its page on the test,
[diagnostics.md](diagnostics.md#the-realityengines-ide)). The GEFs share the *GEOUT bus*. An ENDPKT
gives the bus away as it comes out of the output FIFO; what the GE stored after it waits in the FIFO
until the GE's turn comes again. `HOLD_BUS` suppresses the arbitration: an ENDPKT is ignored then,
and the GE keeps the bus.

The diagnostics' Give Bus test (`GEF_OUTCTL` 0 after reset) expects MPG-side stores after the give
to be dropped ("Output Bus was NOT released"). The X server sets `GEF_OUTCTL` 0x6007 and stores
`GEF_ENDPKT` 6398 times (64-bit stores to 0x20183a0) and must keep its output. The guess that bits
0x6000 make the bus come back (Ty's notes 2026-10-29; never modelled) doesn't fit SGI's fields:
0x6007 is `GEF_NUM` 7 with `MPG_DEST_ADR` 0x60, the number of `G_ODMA_DATA`, and no `HOLD_BUS`.
What keeps X's output is open. `GEF_conv_ODMA`, which would check the conversion live, diverts GE
output to the MPG through `GEF_OUTCTL` and so
fails; with a divert bit set, the diverted words go to the MPG register `MPG_DEST_ADR` names
(INFERRED from the names).

### The output bus in the models

Both models (`gfx/pipe.asm` and `tools/re/repipe/pipe.c`) have the GEs take
turns on one output bus (INFERRED from the ENDPKT categories and `ge.u`'s code; how the GEF does it
isn't known):

- **The hand-off.** A GE's `GEF_ENDPKT` (the 64-bit store's high word) hands the bus to the next
  GE in GE order, GE n-1's to GE 0 (GUESS: the CP deals its packets round the GEs in the same
  order, so nothing recorded tells the two apart). From a RESET to the first ENDPKT no GE has
  it and output goes out as it comes (the PROM's textport); the first ENDPKT gives it to the GE
  after the one that stored it.
- **The wait.** A GE's output while another GE has the bus waits in that GE's queue, in order:
  its raster words and its MPG-side stores, `G_FEED_CP` and a read's trigger (0x4194) among them,
  so what comes back into the pipe comes when the bus reaches its GE. When the bus reaches a GE
  its queue goes out up to its next ENDPKT, which moves the bus on to the next GE's queue. The
  emulator queues the words its GEF has converted, the reference model the stores, converted as
  they go out; each GE's GEF takes only its own output, in order, so the two come to the same.
- **The GEF's waiting low word.** A raster-side low word waits in the GEF for its high word; an
  MPG-side store sends it first, as the GE stored it first (`GE_TEXELDATA`'s last texel word, before
  the ENDPKT that follows it).
- **Where output waits.** The CP deals packets to one GE after another and each GE ends a packet
  with one ENDPKT, so mostly the bus is at the GE whose output comes, and nothing waits: in hx1's
  replay (below), at every broadcast the CP made with every GE finished, the bus was at the GE
  the CP dealt to next (`getest`'s `GETEST_BUSLOG`). Output waits in two places:
  - `ge.u`'s row and chunk loops (a read's rows; a texture load's chunks, `GE_TEXELDATA` 0x218)
    read the next command before they write the chunk, then store the ENDPKT and carry out what
    they read, so the closing broadcast's output from that GE waits for the other GEs' chunks.
    The CP's hold did this before the bus ([re-cp.md](re-cp.md) "The hold"), and still does with
    the bus off. The hold misled the texture load: its loop (`sub_FFE7C800`) takes any command
    but 0x218 as the load's end and runs `GE_ENDTEXELDATA`'s handler (0x21c, `sub_FFEE2770`)
    itself, so with the hold's 0x30 first that handler ran twice, one ENDPKT too many (read from
    `ge.u`'s code; hx1's replay without the bus has the extra ENDPKT).
  - The EXTRA ENDPKT commands, where every GE sends an ENDPKT and the active GE another
    (`gecmds.h`: `GE_ACT_CONTEXT` 0x020, `GE_START_RDATA` 0x048, `GE_FINISH_RDATA` 0x04c,
    `GE_START_PICKFEED` 0x050, `GE_FINISH_PICKFEED` 0x054), and in IRIX 6.2's `ge.u`
    `GE_GETHISTOGRAM` (0x2d4) and `GE_GETMINMAX` (0x2dc), which the 6.0 header marks BROADCAST
    ENDPKT but whose code gives the bus twice on the active GE. There the active GE opens the
    rdata page (`GE_START_RDATA`) and gives the bus, each other GE writes its tables and gives it
    on, and the active GE writes its own, then the flag (`GE_FINISH_RDATA`), and gives it again:
    u.hi 91's answer is the flag and each GE's tables from word 1, GE active + 1's first (in hx1
    R, G, B and A, 32 bins each, 128 words a GE), and u.hi 93's the flag and each GE's (least,
    greatest) pairs for R, G, B and A, floats; libGLcore sums the tables and takes the least and
    greatest of the pairs ([hle-opengl.md](re/hle-opengl.md#ext_histogram-and-ext_minmax)).
- **The switch.** `getest`'s `GETEST_NOBUS` and `repipe --nobus` turn the bus off (output goes out
  as it comes) and the CP's hold back on.

**Checked** (offline, 2026-12-08): hx1, `ogl`'s histogram test asked again (u.hi 91 and u.hi 93)
just before its first u.hi 91 in gt6's trace: with the bus venice JIT's answers are 1025 and 65
words, and summed as libGLcore sums them they are the test's expected values (32 pixels of R and
of G in each bin, B 512 in bins 5 and 31, A 1024 in bin 25; the minmax 0, 0, 10280 and 51400,
then 65535, 65535, 65535 and 51400); without it the histogram's flag is 0 and seven tables come,
and the minmax has one GE's pair. Live gt6 (venice JIT without the bus, 2026-12-05) printed 993 or
-7007 for each bin's R + 1000 G, where 32032 is right, and minmax 0, 0, 0, 0, 65535, 63222,
65535, 51400. getest -t equals `repipe` record for record on hx1 (35,609,611 records). Live in
vl11 (2026-12-08, venice JIT, [re-hle.md](re-hle.md#results-live)): the test read its own values,
32032 for each bin and the minmax 0, 0, 10280, 51400, 65535, 65535, 65535 and 51400; ogl's other
lines and igl's were vl9's, the run's trace gave every live shot but the login's cursors, and the
first 8 waits for the bus, logged, came at `GE_ACT_CONTEXT` and `GE_PIXEND` (0x2a8), none past a
queue's end; 243 s (vl9: 254).
Not known: the hardware's order and its queues (how much a GE can send before it waits).

## Evidence summary

**Confirmed against SGI's own vectors** (README's wording): the conversion codes 0x00-0x03 and
0x0d-0x1f and the SEND / field-replacement behaviour, 626 of 626 words of `conv.in` / `conv.out`.

**Known from SGI's headers** (`ge_gef.h`, `ge_g.h`, `ge_mpg.h`, `gemem.h`, `ge_pgs.h`; compared
2026-11-29): the names of the GEF's registers, the MPG-side registers and the conversion codes;
the output address's fields (`GEF_OUTREGS_*`, the layout the textport code showed); `GEF_OUTCTL`'s
fields (the model's 0x77f0f); `GEF_MODE`'s value at reset (8, as the diagnostics' table has it).
The conversion codes' names and the packer's value names agree with the fitted rules, which were
fitted without them.

**Known from the diagnostics' tables:** the raster-side register numbers (PGGEFRegs) and the GEF
control registers' reset values.

**Checked** by software running on the model: the emulator's `gef.asm` equals `gefconv.c` on 610
words (all but the byte-masked raw lines: `repipe --gefvec` + `getest -g`); the PROM textport and
logo, X, 4Dwm, xterm, toolchest and buttonfly draw through it (gfxview == `raster.c`, live ==
replay); the diagnostics GEF_PIO Walk OUTCTL, ODMA, ODMA_swap and GE_intr's GEF Interrupt pass (Ty's
notes).

**Confirmed from `ge.u`'s code** (6.5.22's, 2026-12-22): the raster side's and the MPG side's stores
share the output register ([The output register and SEND](#the-output-register-and-send)).

**Inferred:** the low/high word pairing, one output register per GE, the MPG-side meanings; that
an ENDPKT hands the output bus on, to the next GE in GE order, and that a GE's output waits for it
([The output bus in the models](#the-output-bus-in-the-models)). (The output address layout was
inferred from the code until SGI's `GEF_OUTREGS_*` fields confirmed it, 2026-11-29.)

**GUESS:** the GEF RAM's size and the 0x00-0xff alias, 0x2008 (`GEF_PBCMD_NOSWAP`), the `G_FEED_CP`
entry format.

**Not modelled:** codes 0x04-0x0c; byte-masked GE output stores in the emulator (a byte or
halfword store reaches `pipe_out` as a word store); `GEF_OUTCTL`'s diversion and `HOLD_BUS`;
MPG-side 0x2d-0x2f, 0x3d-0x3f, 0x4a and 0x70; the DRAM FIFO; the GEF control
registers' effects other than `GEF_MODE` bit 3; GE_intr's FIFO mark interrupts.

## Open questions

- **SGI's headers, compared 2026-11-29** (IRIX 6.0 `gl_dev`'s `usr/include/VENICE/`; copies in
  `build/re/ucode_versions/include_VENICE_1101386936/`, not in git, found 2026-11-27:
  [re-hle.md](re-hle.md) "Microcode versions"). Their names are this page's now
  ([Names](#names)); what they settled is in the body: the output address fields, the conversion
  codes, `GEF_OUTCTL`'s fields (the model's 0x77f0f), 0x74 as `GEF_ENDPKT`. Still open from them:
  - 0x3d: the diagnostics' table calls it PackerCtrl, `ge_mpg.h` `MPG_PACKER_CTRL_SAVE`, with
    `MPG_PACKER_CTRL` at 0x2d. Neither is stored by any traced code.
  - What `GEF_TBUS_START` (0x70), `GEF_OUTCTL`'s divert bits and the read-only GEF registers
    (`GEF_IFPTR` ...) do beyond their names. (`GEF_PBPIXCNT`, `GEF_PBDEFCMD` and `HOLD_BUS` are
    settled: above.)
- Conversion codes 0x04-0x0c never occur in the vectors or in any traced GE code so far.
- **After an ENDPKT.** 0x74's name is settled (`GEF_ENDPKT`; Give Bus in Ty's notes, "EndPacket?"
  in `regs.py`), and the models hand the output bus to the next GE in GE order at
  each one ([The output bus in the models](#the-output-bus-in-the-models): INFERRED). The GEF's pins
  fit: each has a grant input and a grant output, `GRANTIN_L` and `GRANTOUT_L` (CONFIRMED names, the
  diagnostics' scan chain files; that one GEF's output is the next one's input: INFERRED). Open: the
  order on the hardware (GE number is the model's; nothing recorded tells it from the order the
  CP deals in, which is the same for every packet but the EXTRA ENDPKT ones), and what keeps the X
  server's output with `GEF_OUTCTL` 0x6007 ([OUTCTL and the output
  bus](#outctl-and-the-output-bus)).
- The emulator ignores SEND (`GEF_OUTREGS_SEND`) on the MPG side, and the conversion code except
  for the packer's `G_PACKER_DATA`, where the reference model applies both; they agree only while
  the GE sends with every store to the packer and uses format 0x8000 (`PASS` with SEND) for its
  other MPG-side stores, as `ge.u` does.
- A colour code (0x1b-0x1f) given an infinity: the model gives 4095 (0 for minus infinity), as
  the emulator does (the Python model raised OverflowError there). Not seen in practice.
- When the GEF moves packets to its DRAM FIFO and back ([The GE's MMIO
  interface](#the-ges-mmio-interface) has what its registers count).
- The readback word's real format (the model's is a reference, see [re-cp.md](re-cp.md)).
- Byte-masked output stores, which `conv.in` has (B01 ... Bc0) and the emulator's GE store path
  cannot carry.

## Sources

- Code: [gfx/gef.asm](../gfx/gef.asm) (the emulator's output conversion, and as `gefw.obj` the GE
  workers'), [gfx/pipe.asm](../gfx/pipe.asm) (`pipe_out`: where GE output stores go),
  [sys/mpg.asm](../sys/mpg.asm) (`mpg_gef_store`: the MPG-side registers),
  [gfx/i860jit.asm](../gfx/i860jit.asm) (the GE's view of the GEF; `h_fstx`'s direct path).
- The reference model: [tools/re/repipe/gefconv.c](../tools/re/repipe/gefconv.c) (the
  specification, fitted to SGI's vectors), [tools/re/repipe/ge.c](../tools/re/repipe/ge.c) (the
  GE's view), [tools/re/repipe/pipe.c](../tools/re/repipe/pipe.c) (the model's pipe;
  `repipe --gefvec` writes the vectors as a GE store stream for `getest -g`, `--gefcheck` checks
  the model against them).
- [tools/re/regs.py](../tools/re/regs.py): the register names from the RE diagnostics' tables
  (`ide.diags.IP5.RE`: GEFRegs, PGGEFRegs, MPGGEFRegs) and the raster side's numbers.
- SGI's test vectors: the RE diagnostics' `conv.in` / `conv.out` (Diagnostics CD,
  `/usr/diags/RE/data`, on `imgs/812-0121-007_DIAGNOSTICS_5.3.efs`).
- SGI's names: IRIX 6.0 `gl_dev`'s `usr/include/VENICE/` `ge_gef.h`, `ge_g.h`, `ge_mpg.h`,
  `gemem.h`, `ge_pgs.h` and `gecmds.h` (copies in
  `build/re/ucode_versions/include_VENICE_1101386936/`, not in git); the GE and CP command names
  reached from them in the microcode report,
  `build/re/ucode_versions/REPORT.md` (Appendix A: CP commands, Appendix B: GE commands, both
  INFERRED).
- Related documents: [re.md](re.md) (the RealityEngine overview), [re-ge.md](re-ge.md) (the i860 GE
  and its memory map), [re-cp.md](re-cp.md) (the packets in, `G_FEED_CP` back),
  [re-raster.md](re-raster.md) (what the Triangle Bus words mean), [re-mpg.md](re-mpg.md) (ODMA, the
  GEF interrupt, the VC bus), [re-display.md](re-display.md) (the DG2 the VC stores reach),
  [re-threads.md](re-threads.md#the-ges-on-workers) (the GEs on threads of their own),
  [re-pick.md](re-pick.md) (the ODMA save registers).
