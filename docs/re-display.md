# RealityEngine display: the DG2 as modelled

What the emulator models of the DG2 display generator: the VC bus writes it keeps, the SRAM
display lists, the XMAPs' display-ID tables and colormap, the IMP's display-ID entries, the
hardware cursor, gamma, and the scan-out shader that turns the frame buffer into the window's
image. Only what scan-out needs is modelled, plus a read-back of the DG2's memories for SGI's
diagnostics; the DG2's video timing, Xilinx parts and the DACs beyond the cursor colours and the
gamma table are not.
The code is the VC bus side of [gfx/raster.asm](../gfx/raster.asm) (`gfx_vc`, `vl_run`,
`gfx_mpg_vc`, `gfx_vc_read`) and [gfx/shaders/present.comp](../gfx/shaders/present.comp).

## Status

As of 2026-12-30:

- **Modelled:** the SRAM and its display lists (HLIST, VLIST), the XMAPs' display-ID table,
  overlay, popup and underlay display IDs and colormap, the IMP's 64 registers (scan-out uses each
  display ID's `BUFFER` and `CIMODE` bits, each overlay display ID's `BUFFER` and `ENABLE` and
  `CONFIG_LO`'s underlay bit: [Overlay and underlay](#overlay-and-underlay)), the cursor chips,
  the DAC's cursor colours, and the gamma table the guest loads into the DAC's primary RAM, shown
  as loaded ([Gamma](#gamma)).
- **Read back for the diagnostics:** the SRAM, each XMAP, the cursor chips, the four DACs, the VDRC
  SRAM and the encoder ([Read-back](#read-back-2026-11-07)).
- **Not modelled:** the DAC's alternate RAM, the IMP's other bits at scan-out (gamma, dither,
  stereo, 8-bit, an overlay's `OPAQUE`), video timing, pan, stereo and crosshair cursors, the
  interlaced, stereo, pixel-replicated and sequential-RGB video formats ([Video formats
  (VOF)](#video-formats-vof)), and the VS2 and the VX2
  ([The VX2 and hyperpipe](#the-vx2-and-hyperpipe)).
- **Checked:** xclock / X / buttonfly screens: live == replay, gfxview == raster.c (0 pixels, Ty's
  notes); ide's `dg_mem`, `dg_cursor` and `dg_regs` pass (2026-11-07). The guest's gamma table:
  gfxview == raster.c on every regress screen, the tables equal and 0 pixels apart, the frame
  buffers' planes as before (2026-12-14, offline), and live on the Crimson (IRIX 6.2, 2026-12-14,
  the validation layer's log empty).

## Role

The DG2 is the RealityEngine's display generator board. Software reaches its registers over the "VC
bus": the CPU through the MPG's VC write/read registers, and the GE through its MPG-side registers
0x41 / 0x42, `MPG_VCBUS` / `MPG_VCBUS_FIFO` (SGI's names in IRIX 6.0's `ge_mpg.h`, CONFIRMED; the
diagnostics' `VCBus` / `VCBusFifo`, [tools/re/regs.py](../tools/re/regs.py)). `venice.h` names the
parts on it:

- a 32K-word SRAM of display lists;
- the VC bus controller with its HLIST and VLIST;
- XMAP chips with display-ID tables and a 32K-entry colormap;
- the VDRC with the IMP;
- two cursor chips;
- an RGB DAC;
- an encoder, clocks, and the Xilinx parts, whose names SGI spells out in dg2init(1), a page of its
  diagnostics (CONFIRMED 2026-12-26): VDRC Video Data Request Controller, VOF Video Output
  Formatter, VIF Video Input Formatter (for genlock), VFC Video Frame Controller (for the encoder)
  and DI_CNTRL De-Interleave Controller (for the video pipeline). The VC bus controller is the
  diagnostics' Function Manager.

Decision (Ty, 2026-10-28): emulate just enough of the DG2 to keep the system happy. The
vertical retrace is the MPG's ([re-mpg.md](re-mpg.md), [system.md](system.md) 3.7).

The emulator keeps a VC write only if scan-out needs it. That is the colormap and display IDs,
the popup display ID, the IMP's entries, the cursor glyph, position and colours, and the SRAM lists
that carry them. `present.comp` then composes the window's image from the frame buffer and those
tables. VC reads, the DG2 EEPROM and the Xilinx DONE bits are [sys/mpg.asm](../sys/mpg.asm)'s
business ([re-mpg.md](re-mpg.md)), except the DG2's memories, which `gfx_vc_read` answers.

## Interfaces

### Emulator-internal

| Symbol | Contract |
|---|---|
| `gfx_vc(u32 VC address ecx, u32 value edx)` | One VC bus write. Callers: [sys/mpg.asm:3427](../sys/mpg.asm#L3427) (CPU VCWRITE data register, after storing it in the MPG's own 64K-word VC store, under the pipe lock), `gfx_mpg_vc`, HLIST data and `vl_run` (recursively), `gfxview` (`.rast` records with address 0x0F000000 \| VC address). [raster.asm:10114](../gfx/raster.asm#L10114) |
| `gfx_mpg_vc(u32 value ecx, u32 high edx)` | One 32-bit half of a GE MPG-side 0x41 / 0x42 64-bit store. high = 0: the low word (the value) is latched. high != 0: ecx is the high word, whose low 16 bits are the VC address, and the latched value goes to `gfx_vc`. Called by [sys/mpg.asm:927](../sys/mpg.asm#L927) and `gfxview`. [raster.asm:10557](../gfx/raster.asm#L10557) |
| `gfx_vc_read(u32 VC address ecx)` → eax, edx | One VC bus read of the DG2's memories (edx = 1), or edx = 0 for anything else (`vc_read` then answers from the MPG's store). Leaf; keeps ecx. See "Read-back" below. [raster.asm:10611](../gfx/raster.asm#L10611) |
| `g_dg_cur_x`, `g_dg_cur_y` | The cursor chips' 12-bit x / y, for `sys/mouse.asm`'s `-U` log and `sys/irixcur.asm`. |
| `gfx_cur_show` | Where `sys/irixcur.asm` puts IRIX's cursor at a present ([The cursor](#the-cursor)). |
| `vk_lut` (from `vk.asm`) | Host pointer to the display tables the emulator writes (`disp_master`, ordinary memory; the gamma table first). When 0 (no window, `getest`), XMAP, cursor RAM and DAC writes are dropped; SRAM and cursor registers are still kept. |
| `g_vk_dirty` | Set on every table change so the next present check (`gfx_frame`) presents again. |
| `g_swaps` | Counts the IMP writes that flip a display ID's `BUFFER` bit: the guest's swaps. |

`gfx_vc` runs on the thread that delivers the write: the CPUs' thread for VCWRITE (taking the pipe
lock when the pipe has a thread of its own: [re-threads.md](re-threads.md#the-pipe-thread)), the
thread that runs the pipe for the GE's 0x41 / 0x42 stores and the display lists they call. Each
present copies `disp_master` into its frame slot's part of the lut buffer (`vk.asm` `disp_update`),
so a present still in flight shows the tables as they were when it was recorded; with Vulkan on its
own thread (`-2`), the present posts a copy of the tables as they were when it was asked for
([gfx/vkthread.asm](../gfx/vkthread.asm)).

### Read-back (2026-11-07)

Only the RE diagnostics read the DG2's memories back (ide's `dg_mem`, `dg_list`, `dg_cursor`,
through the MPG's VCREAD registers). `gfx_vc` fills a separate read-back state on every write,
and `gfx_vc_read` answers from it. Scan-out's tables are unchanged, so a read never moves what the
display shows. The state sits after the capture's two ranges, so captures don't carry it (about
1.3 MB, nearly all colormaps).

| Part | VC address | Read-back | Source |
|---|---|---|---|
| SRAM | 0x0000-0x7FFF | `dg_sram`, so GE and display-list writes read back too | |
| XMAP i registers, display-ID table among them | 0xA000 + 0x100·i, register 0x00-0xFF except 0x30 | one copy per XMAP (10); a broadcast write (0xAA00) goes to all; a broadcast read reads XMAP 0 | INFERRED from ide `dg_xmap_mem_test_xmap_cluts` (0x461F88); the broadcast read is a GUESS |
| XMAP i colormap | address 0x38, data 0x3A | each XMAP its own address, stepped by each 0x3A read or write; 30 bits | same |
| Cursor chips | RAM 0xAC02, registers 0xAC03 | both chips' bytes (high chip high); a read steps `cur_ptr` as a write does | ide's register walk (0x469B44) and glyph test (0x465DC0) |
| RGB DAC, alpha DAC | 0xB800, 0xBB00: +2 register space, +3 primary RAM | four Bt462KPF160 RAMDACs (Ty): three single-channel chips side by side for RGB, one for alpha; 24-bit words; one address per DAC stepped by each read or write of either port; index = address & 0x3FF | Ty (the parts); ide's DAC test (0x4665C0) |
| VDRC SRAM | 0xB302 (`V_DG_VDRC_DATA`) | 128K bytes behind a counter that restarts when `V_DG_VDRC_CNTRL` bit 0 goes 0 → 1 and steps with each byte; writes land only while bit 0 is set | venice.h; the edge INFERRED from ide's XmapCntrlSram test (0x464230: control 0 then 1 before each pass) |
| Encoder | colormap 0xAE00 / 0xAE01, control 0xAE02 / 0xAE03 | colormap: 256 entries of 3 bytes, the address picks an entry and each byte steps on; control: 256 byte registers, stepping | venice.h `V_DG_ENC_*`, `DG_ENC_CLUT_SIZE`; ide's encoder test (0x4685A8) |

Checked live 2026-11-07: `dg_mem` passes all seven subtests (Function Manager SRAM, cursor glyph,
DAC RAMs, XMAP DID tables, XMAP colormaps, XMAP Control SRAM, encoder table); `dg_cursor` and
`dg_regs` pass.

Repipe replays only VC writes, so a read's step of `cur_ptr` or `dac_addr` isn't replayed. The
software sets the address before every burst it writes, so this doesn't change scan-out (GUESS that
it always does). A 0xB803 write steps the RGB DAC's address in both `gfx_vc` and repipe's `vc`.

### Display tables (u32 each; [layout.py:79](../gfx/layout.py#L79))

`disp_master` in `vk.asm`, and the copy in each frame slot's part of the lut buffer that
`present.comp` reads:

| Offset | Size | Contents |
|---|---|---|
| 0 | 4096 | Gamma table: for each 12-bit value, its DAC entry (the top 10 bits'), 0x00BBGGRR ([Gamma](#gamma)) |
| `DID_BASE` 4096 | 32 | XMAP display-ID table (registers 0x00-0x1F) |
| `CUR_CTL` | 4 | Cursor on, x, y (unused 4th) |
| `CUR_COL` | 4 | Unused 0, then cursor colours 1-3 (0x00BBGGRR) |
| `CUR_RAM` | 256 | The two chips' 512-byte RAMs as bytes: bit 1's chip first, then bit 0's |
| `XMAP_PDID` | 1 | The XMAPs' popup display ID (register 0x28) |
| `IMP_DID` | 64 | The IMP's registers 0-63 (VDRC IE writes): DIDs 0-31 first, the overlay display IDs' modes at 0x20-0x27, `CONFIG_LO` at 0x28 |
| `XMAP_ODID` | 8 | The XMAPs' overlay display IDs (registers 0x20-0x27) |
| `XMAP_UDID` | 1 | The XMAPs' underlay display ID (register 0x29) |
| `CMAP_BASE` | 32768 | Colormap, 30 bits each (R 29:20, G 19:10, B 9:0). Last, so that each table starts less than 64 KB from `vk_lut` ([re.md](re.md#a-pipes-state)) |

`DISPLAY_WORDS` = 37,234 words (149 KB a copy).

## The VC bus map (what is handled)

Names and addresses are **known** from `venice.h` (`V_DG_*`); handling is the model's.

| VC address | venice.h | Model |
|---|---|---|
| 0x0000-0x7FFF | `V_DG_SRAM_BASE`, `STAGE_MEM_SIZE` 32768 | Stored in `dg_sram` (32K words) |
| 0x8000-0x9FFF | `DG_EEPROM_BASE_ADDR` (8 KiB) | Not here (sys/mpg.asm builds a DG2 EEPROM image) |
| 0xA000 + 0x100 n | `V_DG_XMAP_BASE(n)`, n = 0-9; n = 10 (0xAA00) = `V_DG_XMAP_ALL`, broadcast | Registers 0x00-0x29, 0x38, 0x3A of any XMAP update the one copy scan-out uses; the read-back keeps one per XMAP |
| 0xAC00-0xAC03 | `V_DG_CURSOR_ADDRPTR_LO/HI`, `RAMDATA`, `REGDATA` | Cursor chips |
| 0xAE00-0xAE03 | encoder (`V_DG_ENC_*`) | Kept for the read-back only |
| 0xB080 | `V_DG_HLIST` | HLIST, executed word by word |
| 0xB0A0 | `V_DG_VLIST` | VLIST calls, run at once |
| 0xB300-0xB303 | `V_DG_VDRC_CNTRL`, `MODE`, `DATA`, `IE_WRITE` | 0xB303 IE writes decoded into the IMP's registers under 0xB300's control ([The IMP](#the-imp-vdrc-the-buffer-bit-modelled)); 0xB302 the VDRC SRAM, for the read-back |
| 0xB800-0xB803 | `V_DG_RGBDAC_ADDRPTR_LO/HI`, `REGDATA`, `PRIMDATA` | Cursor colours for scan-out; every word kept for the read-back |
| 0xBB00-0xBB03 | the alpha DAC | Kept for the read-back only |
| 0xB100-0xB105 | the VOF FPGA: `V_DG_VOF_CNTRL`, the vertical states and the line types' lengths ([Video formats (VOF)](#video-formats-vof)) | Watched for a format that is loaded, which the display goes with if it is the EEPROM's ([re-mpg.md](re-mpg.md#a-format-that-irix-loads)) |
| everything else | clock 0xAF00, the rest of the VOF Xilinx, VIF/VFC Xilinx up to 0xB400, `V_DG_VDRC_MODE` 0xB301, `V_DG_INITREG` ... | Ignored |

The board as a whole, with what the model ignores (its parts, the control bits spread over the XMAPs,
the routines in the SRAM, how the board is initialized and calibrated), is described in the manual:
[Chapter 11](manual/11-dg2.md), and the video formats in [Chapter 12](manual/12-video.md).

## SRAM display lists

`venice.h` defines the SRAM as staging areas: an HLIST FIFO area (`STAGE_HLIST_START`, 0x000, 256
words), the permanent VLIST entry (`STAGE_VLIST_PERM_ENTRY`, 0x100), a VLIST area
(`STAGE_VLIST_START`, 0x101, 255 words), then routines from `STAGE_ROUTINES_START` (0x200).
`STAGE_TAG_*` names the word tags:

| Tag (venice.h) | Word | Model |
|---|---|---|
| `STAGE_TAG_DATA(d)` | bits 31:30 = 0 | Written to the current address (no auto-increment) |
| `STAGE_TAG_ADDR(a)` | 0x40000000 \| a | Sets the current address (low 16 bits) |
| `STAGE_TAG_CALL(a)` | 0x80000000 \| a | Call |
| `STAGE_TAG_RETURN` | 0xC0000000 | Return |
| `STAGE_TAG_WAIT` | 0xE0000000 | Wait (for the next retrace, per venice.h's stereo comment) |

**HLIST (0xB080)** ([raster.asm:10278](../gfx/raster.asm#L10278)) executes each word as it arrives:
an address tag sets `hl_addr`; data goes to `gfx_vc(hl_addr, value)`, except data addressed to
0xB080 itself. Calls, returns and waits are ignored ("none seen"). The GE's MPG-side 0x42 stores
with VC address 0xB080 are HLIST words: the colormap and display-ID loads, with 0x4000xxxx
selecting the register. 0x42 stores with other addresses (0x4C33 ...) patch routines in SRAM;
0x41 stores write the cursor glyphs into SRAM (README). GUESS that 0x41 and 0x42 differ only in a
FIFO; both are taken at once. SGI's names fit that: `MPG_VCBUS` and `MPG_VCBUS_FIFO`, as the
CPU's VC writes are `MPG_VCWRITE_DATA` and `MPG_VCWRITE_FIFO` ("vcbus write fifo data",
`venice_mpg.h`).

On the hardware a horizontal blanking interval has time for a few HLIST words only. The kernel loads
that number from the format's `hwalk_length`, 3 for 1280x1024_60, into 0xB060 (0) and 0xB040 (the
number << 28: the VC bus controller takes its narrow registers from bits 31:28). It is 2 in all our
boots, because gfxinit allows no more unless bits 31:28 of `V_DG_SERIAL_CLK_EN_L` (0xA63C) read 0xA,
the VC bus PROM's revision M (CONFIRMED 2027-01-01: 5.3's gfxinit `venice_loadsection_dg2_body`
0x410F1C-0x410FAC, 5.3's `venice_init_dg`; the model reads 0 there). All the format files allow 0.7
to 0.9 microseconds a word.

**VLIST (0xB0A0)** ([raster.asm:10292](../gfx/raster.asm#L10292)): on the hardware a call queued for
the retrace (venice.h comments). Here a call word (bits 31:30 = 2) runs `vl_run` at once from its
SRAM address to its return (GUESS that the timing doesn't matter: the kernel patches a routine,
then calls it). Other VLIST words, and VLIST writes made by a running list, are ignored.

**`vl_run`** ([raster.asm:10475](../gfx/raster.asm#L10475)) decodes by bits 31:29: 0-1 data, 2-3
address, 4-5 call (8-deep stack), 6 return (with an empty stack: done), 7 wait (done; GUESS). It
runs at most 65536 words. Data words go to `gfx_vc(vl_addr, w)`. The permanent entry
(`STAGE_VLIST_PERM_ENTRY`, SRAM 0x100: frame swaps, gamma) is never run.

Kernel use (README, from its local symbols): it loads a cursor glyph by calling its eight 70-word
`STAGE_CURSOR_CHUNK` routines, each 64 cursor RAM writes that the GE wrote into SRAM; it moves the
cursor by patching `STAGE_CURSOR_POS` (0x224; words 0x227-0x22A) and calling it. These addresses
agree with `venice.h`'s layout (routines from 0x200: DIAGS 16 words, XMAP_RESET 5, CURSOR_OFF / ON /
XHAIR 5 each, CURSOR_POS 8 at 0x224 with patch offset 3). Ty's rule (Ty's notes): "check venice.h
for staging layouts before inferring registers" (0x227-0x22A aren't cursor registers).

The kernel moves the cursor only at the vertical retrace (`venice_video_intr`), from the x and y
its mouse path stored, so the chips move 60 times a second. The emulator draws
the cursor between those loads where the kernel has it at each present (IRIX 5.3; 6.2 on the
Crimson; `sys/irixcur.asm`,
`gfx_cur_show` writes `CUR_CTL` x, y; the chips and `g_dg_cur_x` / `g_dg_cur_y` keep the
hardware's); `-m` turns that off. [irix-cursor.md](irix-cursor.md) has the kernel's code.

## XMAPs: display IDs and the colormap

`venice.h` (known): XMAP n at 0xA000 + 0x100 n, n = 10 the broadcast copy. Per XMAP:

| Reg | venice.h | Model |
|---|---|---|
| 0x00-0x1F | `V_DG_XMAP_DID(i, DID)`: `V_DG_XMAP_DIDOFF(x)` = (x & 0x7FFF) << 4, `V_DG_XMAP_DIDLEN(x)` = x & 0xF | Stored (`DID_BASE`); each colour-index pixel's own DID gives the offset and, as log2 of its entries, how many bits of the index count (X 8, GL 12: `mandel`, [re-raster.md](re-raster.md)) |
| 0x20-0x27 | `V_DG_XMAP_ODID(i, ODID)` (overlay) | Stored (`XMAP_ODID`): the colormap offset and length of the overlay display ID n, which a pixel's overlay is shown through |
| 0x28 | `V_DG_XMAP_PDID(i)` (popup) | Stored (`XMAP_PDID`) |
| 0x29 | `V_DG_XMAP_UDID(i)` (underlay) | Stored (`XMAP_UDID`): the underlay's |
| 0x30-0x37 | BDID, SGMUX, ISG, CHIPID, SGEN, 810, ALPHA, DFALPHA | Ignored |
| 0x38 | `V_DG_XMAP_CMAPADDR(i)` (15 bits) | Colormap address |
| 0x3A | `V_DG_XMAP_CMAPDATA(i)` (30 bits: `CMAPR` 29:20, `CMAPG` 19:10, `CMAPB` 9:0) | Colormap data, address auto-increments mod 32768 |
| 0x3B-0x3E | Q mux bits (board controls spread across XMAPs) | Ignored |

`DG_XMAP_DID_SIZE` is 42 and `DG_XMAP_DID_DATA_SIZE` 19 in venice.h: 32 DIDs + 8 ODIDs + PDID +
UDID, each a 15-bit colormap offset and a 4-bit length.

Every XMAP gets the same values (the software writes them all, or the broadcast copy), so one copy
stands for all at scan-out (GUESS, as raster.c). In practice the X server's DID 1 is 0x500
(colormap offset 0x50; Ty's notes). snapshot's PDID became 0x102 (colormap 17-19: red, black,
white, IRIS GL's default popup map); 4Dwm's popup map is light grey / black / white (README).

## The IMP (VDRC): the buffer bit modelled

Known from `venice.h`: the IMP holds per-display-ID pixel interpretation. It is loaded through
the VDRC's `V_DG_VDRC_IE_WRITE` (0xB303) with a 2-byte protocol:

1. Clear `V_DG_VDRC_CNTRL` (0xB300) bits 0 (`DG_VDRC_MEM_ACCESS`) and 1
   (`DG_VDRC_DID_NEXTBYTE_EN`), then write the first byte to 0xB303: bit 0 = 1, bits 6:1 =
   address A5..A0, bit 7 = data D0.
2. Set CNTRL bit 1, write the next byte: bits 4:0 = data D5..D1. The second byte flushes the
   16-bit latch into IMP register A.

IMP registers (`V_DG_IE_*`):

- **0x00-0x1F, DID entries:** `CIMODE` 0x01 (colour index), `GAMMA` 0x02, `DITHER` 0x04,
  `BUFFER` 0x08, `STEREO` 0x10, `8BIT` 0x20. (`12BITMONO` 0x400, `GANG` 0x800 and the hyper-pipe
  bits 0x7000 are also defined, though they exceed the 6 data bits: the hyper-pipe bits are the
  driver's own, a swap's team of pipes, [The VX2 and hyperpipe](#the-vx2-and-hyperpipe).)
- **0x20+, ODID entries:** `BUFFER` 1, `OPAQUE` 2, `ENABLE` 4.
- **0x28, `CONFIG_LO`:** alpha, global stereo, send 8 bits, global underlay.
- **0x29, `CONFIG_HI`:** pixel size, swizzle.

With CNTRL bit 0 set, `V_DG_VDRC_DATA` (0xB302) loads the VDRC SRAM of IMP addresses instead.

Observed (README): the display-list writes to 0xB303 set DIDs 0-8 to colour-index mode and ODID
0 / 1 enabled, 1 opaque; the XMAPs' ODID n = colormap offset n, length 0. In full (snoop's run 12,
`RERAST_IMPLOG`): DIDs 0-8 = 0x01 (CIMODE), 9 = 0, 10 = 0x02 (GAMMA), 11 = 0x20 (8BIT), ODID 0 =
5, ODID 1 = 7, CONFIG_LO = 1 (alpha), CONFIG_HI = 0 (small pixels); window DIDs from 12 on. The
X server keeps the same values in its own table (re.so 0x5F9F1024, 8 bytes per DID and ODID) and
decodes its ReadDisplay reads by it ([re-raster.md](re-raster.md#what-a-host-read-gets)).

**Modelled (2026-10-31):** the IE writes are decoded into the IMP's 64 registers
(`gfx_vc`, raster.c `vc`; the display tables' `IMP_DID`), and `present.comp` shows each pixel's
colour buffer 1 when the `BUFFER` bit of the entry for its window ID is set
([re-raster.md](re-raster.md#the-frame-buffer-model)). buttonfly's swaps are exactly this: its
window's ID 12 alternates between 0x4 (dither) and 0xC (dither, buffer) between frames, with no
DID-table (XMAP) change at all. A write that flips a `BUFFER` bit counts as a guest swap
(`g_swaps`). The first byte's bits above 7 (0x200, 0x400 in buttonfly's writes) are dropped.

**`CIMODE` at scan-out (2026-11-06, from `mandel`).** A pixel is an index if its display ID's IMP
entry has `CIMODE`, or if it was drawn as one (the frame buffer's a bit 0). `mandel`'s `writepixels`
rows are the first case that needs the bit: the raster's rule
([re-raster.md](re-raster.md#colour-index-mode-guess)) calls them RGB, while its window IDs 12 and
13 read IMP 0x05 (`CIMODE`, `DITHER`), base 0x2000, length 0xC, in the running emulator. The
per-pixel bit stays because its removal hasn't been tried: the PROM's textport and anything else
drawn before the IMP is loaded rely on it (GUESS). Pixels never drawn in a `CIMODE` ID show the
map's entry 0, as the DG2's rule says.

## The cursor

([raster.asm:10301](../gfx/raster.asm#L10301)) `venice.h` defines two cursor chips at 0xAC00-0xAC03
(address pointer low / high, RAM data, register data) and their register numbers
(`V_DG_CURSOR_CMD` 0 with `CMD_OFF` 0x08 / `CMD_ON` 0x48 / `CMD_XHAIR` 0x28; `XLOW` 1, `XHIGH` 2
(4 bits), `YLOW` 3, `YHIGH` 4 (4 bits)); `DG_CURSOR_SIZE` 512 bytes. The model, after
`gfx_vc`'s header:

- Two 64 x 64 cursor generators, Brooktree Bt431-like (an inference), side by side in the VC
  word's two low bytes. 0xAC00 / 0xAC01 set the pointer's low / high byte. Both data ports step
  the pointer.
- **RAM data (0xAC02):** 512 bytes per chip, a 64-pixel row in 8 bytes, MSB first. The high-byte
  chip's bit is the pixel's bit 1, the low-byte chip's bit 0. X's cursors put the outline in
  bit 0 and the shape in bit 1.
- **Register data (0xAC03):** the low byte goes to register (pointer & 15), one copy for both
  chips. The cursor is on when command bit 6 is set; x and y are 12-bit.

**DAC colours** ([raster.asm:10363](../gfx/raster.asm#L10363)): the RGB DAC's address (0xB800 /
0xB801: the low byte, then bits 9:8; the address is 10 bits) and data (0xB802, the register space:
`V_DG_RGBDAC_REGDATA` / `ALTDATA` / `OVLDATA` in venice.h all name 0xB802; 0xB803, the primary RAM:
[Gamma](#gamma)). Data at addresses 0x101-0x103 sets cursor colours 1-3 as 0x00BBGGRR (red in the
low byte). 0x101-0x103 are the DAC's overlay colours 1-3: CONFIRMED by the Bt461/462 datasheet's
Table 1 (the DACs are Bt462s, Ty). That they are the cursor's is INFERRED from what X loads there
(white for the outline, red or black inside); red in the low byte is a GUESS from the same. The
address steps after each data word, 0xB802 or 0xB803, the primary RAM's from 0x3FF to 0, but not
after a control register's (0x200-0x20C): CONFIRMED by the datasheet (4-242 and 4-243). IRIX sets
the address again after each control register it writes, so the last rule moves none of its data
writes (the prom, wm1 and shad62 traces' 1550, 3128 and 4167, 2026-12-14).

**Drawing** ([present.comp:71](../gfx/shaders/present.comp#L71), `cursor`): the 2-bit pixel (0 =
transparent) picks colour 1-3, shown as is with no gamma: the DAC's overlay colours bypass both
its palette RAMs (CONFIRMED by the datasheet's Tables 2 and 3; that the cursor drives the DAC's
overlay inputs is INFERRED from its colours being overlay colours 1-3). The glyph's top-left corner is
at display (x - fx, y - fy), from the chips' 12-bit x, y, with y counted from the top. 0xE00 to
0xFFF are -512 to -1 (GUESS: the pointer comes to no more than 64 + 45 pixels left of the screen or
above it, the hot spot and the formats' least offset, and 2560 + 410 right of its left edge). fx and
fy are the format's `cursor_fudge_x` and `cursor_fudge_y` ([Video formats
(VOF)](#video-formats-vof)): 330 and 0 for 1280x1024_60, 190 and 0 for 1025x768_60.
- **Measured** for 1280x1024_60 with X's root cursor (`X_cursor`, hot spot 7, 7) at seven pointer
  positions: x + 323, y - 7 each time, exact.
- **The rule INFERRED** (2026-12-07) from the kernel. It puts the chips at the pointer's position,
  less the hot spot, plus `cfudgex` and `cfudgey` ([irix-cursor.md](irix-cursor.md)). IRIX 6.2's
  `sub_8018368C` copies those two from the format's file info. No other format has been measured.

Over buttonfly it shows SGI's red arrow with a white outline, tip on the click point. Crosshair
mode (0x28) is not drawn.

## Gamma

The gamma table is the RGB DAC's primary RAM as the guest loads it, shown as loaded. The RGB DAC is
three Bt462s, one a channel (Ty), each with a primary RAM of 1024 8-bit entries.

- **What the guest loads** (CONFIRMED from traces, 2026-12-13): the PROM, IRIX 5.3 and IRIX 6.2
  all load one table, the same in R, G and B (gamma 1.7):

      entry i = floor(255 * (i / 1023) ^ (1 / 1.7) + 0.5)

  The PROM and the 5.3 kernel write it to 0xB803 directly. 6.2's kernel does too, and then a program
  loads it again through the `VENICE_LOAD_GAMMA` ioctl: u.lo EB and p.hi FC have the GEs store it
  into the `STAGE_GAMMA` routines from SRAM 0x4C39 (16 chunks of 70 words, the data at +5:
  venice.h), and the kernel calls the chunks, 0x4C34 to 0x504E, on the VLIST. venice HLE puts the
  words in the same places ([re-hle.md](re-hle.md#what-the-ges-tell-the-host)).
- **How it is shown:** each 0xB803 write ([raster.asm:10391](../gfx/raster.asm#L10391)) copies its
  word, 0x00BBGGRR, into the display table's words 4 i .. 4 i + 3, one for each 12-bit value whose
  top 10 bits are i (GUESS that the DG2 gives the DAC a colour's top 10 bits; the IMP's `DITHER`
  bit isn't modelled). present.comp ([present.comp:118](../gfx/shaders/present.comp#L118)) takes
  red from bits 7:0 of the red value's entry, green from bits 15:8 of the green's and blue from
  bits 23:16 of the blue's. Red in the low byte is the cursor colours' GUESS
  ([The cursor](#the-cursor)); IRIX's table is the same in all three, so the order shows only with
  a program's own table of three.
- **Before the guest loads one,** `fill_lut` ([vk.asm:3235](../gfx/vk.asm#L3235)) puts IRIX's
  table there, so a stream that loads none (SGI's `.gef` test streams, getest's injections) looks
  as it would under IRIX. The power is done on the x87; it gives the same bytes as raster.c's
  `pow` and Python's.
- **The reference model** follows the same table: raster.c's `vc` keeps the primary RAM from the
  stream's VC writes, and `c8` ([raster.c:529](../tools/re/repipe/raster.c#L529)) looks each
  channel up in it. `gfxview -L` and `rerast --lut` write the table as it is at a stream's end
  (u32[4096], each 12-bit value's entry), and regress's "gfxview == model" check compares the two
  (`imgcmp.py --lut`).

Decision (Ty, 2026-12-14): the DAC's bytes are shown as loaded, not relative to IRIX's own table,
chosen after a session with it ("It looks great and correct").

**The looks.** On modern LCDs a real machine's boot screen and desktop look as bright as a table of
the gamma 2.41 makes them, the display gamma on these systems (Ty): lut[v] = floor(255 * (v / 4095)
^ (1 / 2.41) + 0.5). The PROM's boot-screen colours through it give Ty's recreation of the boot
screen ([re-raster.md](re-raster.md#the-plane-table-as-imp-microcode), "Fill colour packing").
IRIX's 1.7 table shown as loaded is darker: 25, 50 and 75% grey (12-bit 1024, 2048 and 3072) come
out 113, 170 and 215 instead of 143, 191 and 226, before the host display's own gamma. The relative
look, considered and not chosen, would show each DAC byte d as 255 (d / 255)^(1.7 / 2.41): IRIX's
own table as the 2.41 table, and a program's own gamma relative to it.

**The datasheet** (Brooktree's Bt461/462, in the 1991 Brooktree Product Databook, 4-241 to 4-277):
- The ports (Table 1, 4-242), the DG2's 0xB800-0xB803: C1:C0 = 0 the address's low byte, 1 its
  bits 9:8, 2 the register space (the alternate RAM 0x000-0x0FF, overlay colours 0x100-0x11F, the
  ID 0x200, command registers 0-2 at 0x201-0x203, the pixel read and blink masks 0x204-0x207, the
  overlay read and blink masks 0x208-0x209, the test register 0x20C), 3 the primary RAM
  (0x000-0x3FF).
- A pixel (Tables 2 and 3): a non-zero overlay input shows that overlay colour, bypassing both
  palette RAMs; else, with command register 0's bit 4 (ALT enable) set and the pixel's ALT input
  high, its P0-P7 (the low 8 bits) address the 256-entry alternate RAM; else its 10 bits address
  the primary RAM. The alternate RAM is for bypassing the primary RAM, loaded with a ramp or a
  gamma correction (4-245).
- IRIX writes command register 0 = 0xD0 (5:1 multiplexing; overlay value 0 shows the palette
  RAMs, not overlay colour 0; the alternate RAM enabled; blinking 16 frames on, 48 off), command
  register 1 = 0 (no panning) and command register 2 = 0x88 (sync enabled, no 7.5 IRE pedestal,
  the normal load mode, the PLL timed from BLANK*, overlay plane 4 an overlay, not an underlay,
  the test off: 4-250 to 4-252). The pixel read masks are 0xFF, so all ten bits address the
  primary RAM.

**Not modelled:** the alternate RAM and the IMP's `GAMMA` bit (venice.h: "DID bit for gamma
selection", 0x02), which INFERRED drives the DAC's ALT input. They are X's 24-bit DirectColor: the X
server sets `GAMMA` in the display ID of those visuals alone (ID 10; visual codes with 0x40000), and
loads a DirectColor map into the alternate RAM through the driver (`venInstall24DCColormap`,
VENICE_LOAD_ALTGAMMA, ioctl 0x2719). CONFIRMED 2027-01-01 from the modules of 5.3, 6.2 and 6.5.22.
In the traces looked at (prom, wm1, shad62) the alternate RAM is loaded more than once, first with
entry a = a - 1 (0 at 0) and last with an inverted ramp, 255 - a, in each channel. In shad62's trace
display ID 10 alone has `GAMMA`, and no regress screen's frame buffer has display ID 10 (those found
on 15 screens: 0, 1, 2, 9 and 12). Nor is the VLIST's timing: the kernel's chunk calls run at once
here ([SRAM display lists](#sram-display-lists)), and the hardware runs them at the retrace
(INFERRED from venice.h's `gammacnt`, "used to limit vlist processing"); in shad62's trace the calls
find the table already stored. The alpha DAC's tables are kept for the read-back only.

## What `present.comp` does

([gfx/shaders/present.comp](../gfx/shaders/present.comp)) One invocation per display pixel
(16 x 16 groups over the video format's active area w x h, 1280 x 1024 unless `--vof`), display
row 0 at the top, so frame buffer row h - 1 - y ([Video formats (VOF)](#video-formats-vof)); the
display tables are the frame slot's copy (push constants: the slot, w and h, and the cursor's
offsets):

1. **Popup planes first:** if the pixel's popup bits (the plane words' word 0 bits 15:14 as the
   models hold it, its bytes exchanged, the sixth band's b) are non-zero, its colour is colormap
   entry ((PDID >> 4) & 0x7FFF) + popup value: the popup layer over everything, colour or index.
   Then the overlay, and under the colour the underlay ([Overlay and
   underlay](#overlay-and-underlay): the plane words, the frame buffer's sixth band).
2. **Else colour index:** if a bit 0 or the IMP entry's `CIMODE` is set, the colour is colormap
   entry ((DID[id] >> 4) & 0x7FFF) + (r & (2^len - 1)), len = DID[id] & 0xF (0, unprogrammed: 8
   bits, GUESS), id being the pixel's window-ID planes (word 0's bits 7:3, the sixth band's b), as
   raster.c.
3. **Else RGB:** the 12-bit colour as is. No colormap. The colour buffer is 1 when the IMP entry
   of the pixel's window ID has `BUFFER`, else 0.
4. A colormap colour's 10-bit components are multiplied by 4 to 12 bits. Then every channel is
   clamped to 4095 and mapped through the gamma table: the value's DAC entry, the channel's own
   byte of it ([Gamma](#gamma)).
5. **The cursor** replaces the result where its glyph is non-transparent.
6. The result goes to `disp` (rgba8). [re-renderer.md](re-renderer.md) covers the blit to the
   window.

Colour-index pixels are resolved at every present with the colormap as it is then, as on a real
colormap display. raster.c resolves them once, when it writes the PNG, which is the same for a
single final image.

The real DG2 picks each pixel's interpretation by its display ID: the XMAP DID entry gives the
colormap offset and length; the IMP DID entry gives CI mode, gamma, dither and buffer. The model takes
the colormap offset and length and the IMP's BUFFER and CIMODE bits from the DID in the pixel's
window-ID planes, and also treats a pixel with the frame buffer's CI bit as an index, so a DID set to
RGB while the raster still sees colour-index mode would be wrong. Not seen so far.

**A colour-index GL window has its own map** (2026-11-06, from Ty's picture of a real gr_osview).
X's DID 1 is base 0x500; IRIS GL's colour-index windows get DIDs from 12 on at base 0x2000, DID 7's
map. gr_osview's background, index 46, is 0x26499264 at base 0x2000, grey 0.6, and 0 at 0x500:
through DID 1 the window was black and its black labels and outlines invisible. Ty's picture reads
153 there, which is 0.6 of 255 before gamma: 206 on the emulator's display through the 2.41 table,
188 through IRIX's table as loaded, the gamma table every colormap colour goes through (OPEN:
whether a capture from the real machine is simply before gamma, as assumed here). snapshot's small
window went from black to a light grey ramp, index 49 and up in the same map. INFERRED from the
mechanism; no picture of a real one has been compared.

DIDs 0-8's lengths are 8 (0, 1) and 0xC (6-8, and the GL windows') in the low nibble. Scan-out takes the
length as the bits of the index that count, so a GL window uses 12 bits of index (`mandel`, 2026-11-06:
[re-raster.md](re-raster.md#colour-index-mode-guess)).

## Overlay and underlay

INFERRED 2026-12-06 from X's ReadDisplay compositor (re.so `sub_5F83EF18`), which composes the
displayed colour in software, as the display does, from a pixel's words and its own copy of the
IMP's entries (re.so's table at 0x5F9F1024); not compared with a real screen. The planes are the
raster's plane words ([re-raster.md](re-raster.md#overlay-underlay-and-popup-planes)). Each pixel,
the first that applies (`present.comp`, raster.c `png`):

1. **The popup planes** (word 0's bits 7:6) when they aren't 0, through the popup display ID (XMAP
   0x28).
2. **The overlay**, when the IMP's entry for the pixel's overlay display ID n (0x20 + n, n word 0's
   bits 10:8) has `ENABLE` (4) and the bank it shows isn't 0: bank 0 (word 3's low byte) when the
   entry's `BUFFER` (1) is set, bank 1 (its high byte) when it's clear; through the XMAPs' overlay
   display ID n (0x20 + n: a colormap offset and length, as a display ID's).
3. **The underlay**, where the colour buffer shown is 0 (an index 0 under its display ID's length,
   or RGB 0 in each channel's top 8 bits), when `CONFIG_LO` (IMP 0x28) has the global underlay bit
   (8), the pixel's underlay enable (word 2's bit 8) is set and its opaque-normal bit for the buffer
   shown (word 0's bit 5 for buffer 0, 4 for buffer 1) clear; through the underlay display ID (XMAP
   0x29).
4. **The colour buffer** ([What `present.comp` does](#what-presentcomp-does)).

- **Which bank:** the X server loads its overlay display IDs 0 and 1 as 5 and 7 (`ENABLE`,
  `BUFFER`; 1 `OPAQUE` too), with its own mode 0x3C00, whose bit 2 clear has its compositor show
  bank 0 (re.so's mode table), and its overlay visuals draw bank 0 (pmask1:
  [re/hle-x.md](re/hle-x.md#ulo-c0-27-words-load-a-gc-slot)). IRIS GL's `OVERDRAW` draws the bank
  u.hi A2's word 3 names; snapshot's band and frame (ov2) are in bank 0 of its 2-plane overlay,
  under overlay display ID 2 = 5.
- **`OPAQUE`** (2), which X's compositor doesn't read, isn't modelled (GUESS: an opaque overlay
  would show its 0 as a colour).
- **What X offers:** 2- and 4-plane overlay visuals (`SERVER_OVERLAY_VISUALS` layer 1, transparent
  pixel 0) and 2-plane underlays (README); re.so's visual codes have 8-plane ones too. 4Dwm's and
  toolchest's menus use the popup planes, snapshot's rubber band the overlay (ov2); `/usr/sbin/ov`
  is the licensed Desk Overview. Candidate clients are gclear, xwsh and showcase (Ty's notes).
- **Not seen:** no trace in the corpus sets `CONFIG_LO`'s underlay bit or draws an underlay, so the
  underlay rule is checked only by injection (probe xp1's E6 rows:
  [re/hle-x.md](re/hle-x.md#window-planes-ulo-e6-6-words)).

## Video formats (VOF)

A video format (VOF) sets what the DG2 sends to the monitor: the active area, the blanking and sync
around it, the fields of a frame and their rate. The emulator's format is the DG2 EEPROM's
([re-mpg.md](re-mpg.md#the-dg2-eeprom)): 1280 x 1024 at 60 Hz as IRIX's installer writes it (made
from the GE8 image's backup VOF), or, one of SGI's format files given with
`--vof FILE`, or, one of any size ([below](#a-format-of-any-size)); each of two pipes
has its own ([re-pipes.md](re-pipes.md)). `-b` puts the Windows desktop's refresh rate in the place of
the format's ([re-mpg.md](re-mpg.md#vertical-retrace)). At power-on `mpg_init` hands the EEPROM's file
info (below) to the display (`vof_fits`, `vof_set` in [gfx/vof.asm](../gfx/vof.asm)): it sets the
picture's size, the active area scanned out, the frame buffer image's size where the format is larger
than 1280 x 1024 ([re-raster.md](re-raster.md#formats-past-1280-x-1024)), the cursor's offsets
([The cursor](#the-cursor)) and the retrace's rate ([re-mpg.md](re-mpg.md#vertical-retrace)). When IRIX
loads another format from the EEPROM later, the display goes with it
([re-mpg.md](re-mpg.md#a-format-that-irix-loads)).

**Which formats** (2026-12-07; the RM count's, and past 1280 x 1024). The
display takes a progressive format that the configuration's RMs show (one unless `--rms`).
`vof_fits` asks for:
- a width of at most 2560 and a height of at most 2048 (`FB_XW` and `FB_XH`,
  [gfx/layout.py](../gfx/layout.py): what the raster board's scissor reaches);
- at most 2048 tiles of 8 lines by 80 pixels an RM (`vof_tiles`, the configuration's tile), in
  small, medium or large pixels by the kernel's rule
  ([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count));
- none of the flags `VOF_F_INTERLACED` (2), `VOF_F_OLD_STEREO` (4), `VOF_F_STEREO` (8),
  `VOF_F_PIXREP_X_2` (0x10), sequential RGB (0x200) or split screen (0x800);
- one field a frame, at 1 to 250 Hz.

On one RM, of IRIX 6.2's files those are, in small pixels, `1025x768_60`, `1200x900_72`,
`1280x960_76`, `850x850_60` and the `1280x1024` formats `_50`, `_50f`, `_60`, `_60f`, `_72` and
`_failsafe`; in medium pixels `640x640_60`, `720x544_60`, `800x600_60`, `960x620_60`,
`960x680_50` and `960x680_60`; in large pixels `640x480_60`, `640x496_60`, `640x512_60` and
`745x224_60` (and `dg21130x5_60`, 1130 x 5 at 60 Hz, by its name a DG2 test's: GUESS). On two RMs
the same files take the next larger pixels (the small ones medium, the others large), and on four
every one is in large pixels; and both take `1600x1200_50`, `1600x1200_60` and `1920x1080_60`, in
small pixels on two and in medium on four (IRIX's desktop in such sizes, and SGI's `ideas` there:
[window.md](window.md#checked); other programs' drawing offline only).

SGI's formats for the VS2, which isn't emulated, put up to six channels' screens one above another
(`vs2/vof/1rm/4@640x480_60/dg2_vof.u`: 640 x 1920). The progressive ones fit up to 640 x 1944, 750
x 1344 and 960 x 1360 on one RM and 1280 x 2048 on two, each as one tall screen. The `vx2/` folder
beside them is hyperpipe's ([The VX2 and hyperpipe](#the-vx2-and-hyperpipe)).

Medium and large pixels were refused until later on 2026-12-07, when the raster models learned
their fill programs ([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)); the models
hold a pixel's first 16 words, and multisampling's samples in a store of their own
([re-raster.md](re-raster.md#multisampling)). With another file, or one not in the 5.1.1 form,
the host logs a note and keeps the backup VOF.

**Scan-out of a smaller format.** Display row r is the frame buffer image's row h - 1 - r (h the
format's height), display column c its column c (INFERRED 2026-12-07 from X's flip: X takes its
screen's size from the kernel, sends it in u.hi C0, and puts its row Y at raster row H - 1 - Y,
[re/hle-x.md](re/hle-x.md#conventions)). So a smaller format shows the image's lowest h rows and
leftmost w columns, and the rest of the image is never shown.

**The files.** SGI ships a format as `usr/gfx/ucode/RE/dg2/vof/<name>.u`: about 50 names from IRIX
4.0.5E to 6.5, from `640x480_60` to `1920x1080_60`, with `i` for interlaced, `s` for stereo and
others ([re-venice-files.md](re-venice-files.md)). A `README` beside them lists each format's pixel
clock, line and field timing and flags. A file is about 3.6 KB (INFERRED 2026-12-06 from 210
versions of 11 formats, all consistent):

| Offset | Contents |
|---|---|
| 0x00 | 0x45810003 |
| 0x04, 0x08 | 44, and the length of the text there: `vofc 1.1`, a date and a user |
| 0x0c, 0x10 | the body's offset (44 + the text's length) and its length, to the end of the file |
| the body | the format's tables; from IRIX 5.1.1 on, two sections (below), its last 0x80 bytes the file info (below) and the words 0xda8 and 0 |

From IRIX 5.1.1 on, the body is two sections, each after a pair of words. The DG2 EEPROM holds the
same two sections, and the kernel loads them from there ([re-mpg.md](re-mpg.md#the-dg2-eeprom)).
The pairs and sections were found by comparing the files with the GE8 image's backup VOF
(CONFIRMED 2026-12-07: the sections are the same bytes):

| Body offset | Contents |
|---|---|
| 0x00 | 0, 0x44 |
| 0x08 | the top section, 0x44 bytes: the pixel clock's and the VIF's registers (0xAF00, 0xB200-0xB207; [below](#the-rest-of-the-two-sections)) |
| 0x4c | 0, 0xda8 |
| 0x54 | the body section, 0xda8 bytes: the VOF FPGA's tables ([below](#the-rest-of-the-two-sections)), then the file info at its +0xd30 (so at the body's +0xd84) |
| 0xdfc | 0xda8, 0 (GUESS: an end mark, a third section of length 0) |

The body is 0xe04 bytes. The backup VOF's sections are `1280x1024_60.u`'s, byte for byte, in all 16
versions of that file from IRIX 5.2 to 6.5, except `pix_density`'s last row: 0 0 0 in the backup
VOF, 1 1 1 in the files. IRIX 5.1.1's file also differs in 5 bytes of its top section.

**The file info** is SGI's `venice_vof_file_info_t`, "copied verbatim out of the vof.u microcode
file" (KNOWN: venice.h). Its place is INFERRED: in all 171 files from 5.1.1 to 6.5 its width is the
one the name gives; 4.0.5's and 5.0's files hold a shorter, older form elsewhere in the body. The
kernel keeps it for each video channel in `venice_info.vof_head_info[]` (whose `vof_height`
irixcur reads: [irix-cursor.md](irix-cursor.md)). Big-endian; five of IRIX 6.2's formats:

| Offset | Field (venice.h) | 640x480_60 | 1025x768_60 | 1280x1024_60 | 1280x492_120s | 1920x1035_30i |
|---|---|---|---|---|---|---|
| 0x00, 0x04 | `vof_width`, `vof_height` ("the size of DG2 memory used") | 640, 480 | 1025, 768 | 1280, 1024 | 1280, 1024 | 1920, 1035 |
| 0x08, 0x0c | `cursor_fudge_x`, `cursor_fudge_y` | 115, 0 | 190, 0 | 330, 0 | 330, -532 | 125, 1 |
| 0x10 | `flags`: `VOF_F_INTERLACED` 2, `VOF_F_OLD_STEREO` 4, `VOF_F_STEREO` 8, `VOF_F_PIXREP_X_2` 0x10, genlock, sync ... | 0 | 0 | 0 | 6 | 2 |
| 0x16, 0x17 | `fields_per_frame`, `field_with_uppermost_line` (bytes) | 1, 0 | 1, 0 | 1, 0 | 2, 0 | 2, 1 |
| 0x18 | `hwalk_length` ("number of operations available in hblank") | 6 | 4 | 3 | 3 | 3 |
| 0x1c | `vof_framerate` (Hz) | 60 | 60 | 60 | 60 | 30 |
| 0x20 | `monitor_type` (getmonitor(3G)) | 4 | 5 | 1 | 15 | 3 |
| 0x24, 0x28 | `vof_total_width`, `vof_total_height` (with blanking) | 800, 525 | 1320, 813 | 1680, 1065 | 1680, 1066 | 2200, 1125 |
| 0x2c, 0x30 | `encoder_x_offset`, `encoder_y_offset` | -1, -1 | 3, 1 | 16, 2 | 17, 2 | -1, -1 |
| 0x34 | `pix_density[3][3]` ("boolean table of vof vs hw config capabilities (RM count)") | all 1 | all 1 | all 1 | all 1 | all 1 |
| 0x58 | `lines_in_field[8]` | 480 | 768 | 1024 | 492, 492 | 517, 518 |

IRIX 6.2's `venice_calcframebuffer` (0x80177284) reads `pix_density` (CONFIRMED 2026-12-07 from its
code):
- The row is the RM count's: rows 0, 1 and 2 for one, two and four RMs.
- The row's columns are tried from 2 down to 0. The first 1 sets `venice_info.pixel_density`:
  column 2 sets 1, column 1 sets 0, and column 0 (or a row of zeros) sets 4.
- `venice_get_grafix` turns 1, 0 and 4 into `V_DG_VDRC_MODE`'s pixel sizes 3 (42 bits, "RGBA 10"),
  1 (32 bits, "RGB 10") and 0 (26 bits, "RGB 8").

So a 1 means the format can be scanned out at that density with that many RMs: columns 0, 1 and 2
are 8-bit RGB, 10-bit RGB and 10-bit RGBA (the names venice.h's). The PROM and both kernels write 3
there on one RM (traces prom, bt2 and shadow62): 10-bit RGBA, `1280x1024_60`'s first row being 1
1 1. On two RMs IRIX 6.2 writes 7 (the RM count in bits 3:2; CONFIRMED 2026-12-09 from live run
rm2), 10-bit RGBA too. Every one of IRIX 6.2's 50 format files has 1 1 1 for two and for four RMs
(their rows for one RM vary with the format's size); only the GE8 images' backup VOFs, Rev 12's and
IRIX 6.2's, have 0 0 0 for four (CONFIRMED 2026-12-14). A real board's EEPROM holds a file's rows,
as IRIX's installer or `setmon -x` wrote them ([re-mpg.md](re-mpg.md#the-dg2-eeprom)), and the
emulator's does: four RMs take 10-bit RGBA, writing 0xF (INFERRED from `venice_calcframebuffer`; not
yet read back live). With the backup VOF's row four RMs run in 8-bit RGB: 0xC, the PROM's
"calcframebuffer: no pixel density will work, defaulting to 8bit RGB" and gfxinfo's "8-bit RGB
pixels" (live run rm4, 2026-12-09). The model draws them all alike: `V_DG_VDRC_MODE` is ignored
([The VC bus map](#the-vc-bus-map-what-is-handled)). `1280x1024_72`'s first row is 1 1 0, so on one
RM it is 10-bit RGB. The kernel checks the size first
([re-raster.md](re-raster.md#tiles-pixel-sizes-and-the-rm-count)), so a format too large for one RM,
such as `1600x1200_60` (first row 1 0 0) or `1920x1080_60` (0 0 0), never has its first row read.

`vofc` computes the rows (CONFIRMED 2027-01-01 from 6.1's `vofc`, whose three tests give every
format's nine entries): one RM delivers 142.85, 117.64 or 90.9 million pixels/s at 26, 32 or 42 bits
(4,000 Mbit/s at two bits more each), two or four RMs twice that. A line's pixels must go out in
1/1.15 of the line's time at the oscillator's nominal frequency (`1280x1024_60`: 14.08 of 14.67 us
at 42 bits), the XMAPs' FIFO must not run empty, and the width rounded up to 80, 160 or 320 x the
total lines x the rate must stay under 153.85, 125 or 90.9 million/s (twice that from two RMs).

#### The rest of the two sections

Read on 2026-12-26 for the manual, which has them in full
([Format Files](manual/12-video.md#format-files), [Loading the
VOF](manual/12-video.md#loading-the-vof)). CONFIRMED by `1280x1024_60.u` against survey9's boot,
whose writes to the VOF are the file's tables, but for the words marked.

| Section | Offset | Contents |
|---|---|---|
| top | 0x00 | the pixel clock's range, for 0xAF00 |
| | 0x04 | a line's period in picoseconds (15,649,452 for 1280x1024_60) |
| | 0x08 | `V_DG_VOF_CNTRL`'s value |
| | 0x0c | eight VIF registers for an external sync |
| | 0x2c | `vif_genlock_level` (the level for `V_DG_GENLOCK_LEVEL`, 0xA23B, or -1), then `encoder_x_offset` and `encoder_y_offset` again; no program of IRIX's loads them (CONFIRMED from the names in `vofc` and from the loaders of 5.3, 6.2 and 6.5.22) |
| | 0x38 | three VIF registers for the internal reference |
| body | 0x000, 0x040 | 64 vertical states: the number of lines, and the line type, a byte each |
| | 0x080 | 16 line types' lengths in units of 5 pixels less 2, a halfword each |
| | 0x0a0 | 16 line types x 25 edges x 4 positions, a halfword each, 0x8000 where there is none |
| | 0xd20 | the display screen table, 8 halfwords (bit 10: no cursor on that screen) |
| | 0xd30 | the file info |

The 25 edges belong to nine signals: composite sync (7), composite blank (3), stereo (1, unused in
every file), horizontal and vertical cursor (4 and 2), the VDRC's address request, active video, VWALK
and HWALK (2 each). The edge memory has one bit for each edge at each of 16 x 512 places, line type
<< 9 | position; the loader writes every place of every edge.

**On the board.** The DG2's FPGAs are loaded from bitstreams that are files of their own, one per
part and the same for every format: `dg2/xilinx/vof.mcs`, `vif.mcs`, `vdrc.mcs`, `vfc.mcs` and
`di_cntl.mcs` (and the GE8 EEPROM's: [re.md](re.md)). A format is data in the VOF FPGA's memories,
written while `V_DG_VOF_CNTRL` (0xB100) has `DG_VOF_STOP` ("assert while loading vof's"; KNOWN:
venice.h's names and comments):

| VC address | venice.h | Holds |
|---|---|---|
| 0xB101 | `V_DG_VERT_SEQ_COUNTER` | while loading, the address of the line type LUT and the line durations; while running, the vertical sequence counter |
| 0xB102 | `V_DG_LINE_TYPE_LUT` | each vertical state's line type, through which the line length memory is addressed |
| 0xB103, 0xB104 | `V_DG_LINE_LENGTH_LOW`, `_HIGH` | each line type's 9-bit length in units of 5 pixels, written as the length - 2 (venice.h); the boot writes 333 for 336 units, one less than the file's 334 (CONFIRMED: survey9) |
| 0xB105 | `V_DG_LINE_DURATION` | each vertical state's number of lines (up to 256) |
| 0xB106, 0xB107 | `V_DG_EDGE_MEMORY_ADDR`, `_DATA` | the sync and blank edges (address bits 6:3 the signal, 2:0 the edge) |

They are written as the machine starts, by the PROM and IRIX (their loads not told apart here):
snap1's MPG trace (IRIX 5.3 on the 4D/480, from power-on) has VC writes to 0xB102 240 times, 0xB103
and 0xB104 72 times each, 0xB105 192 and 0xB106 / 0xB107 614,556 pairs, and gt3's (IRIX 6.2 on the
Crimson) two thirds as many of each. 0xB0C0 (`V_DG_SERIAL_CLOCK`) gets 1.1 million writes before
them: the bitstreams going in a bit a write (CONFIRMED 2026-12-26 from gfxinit's code). A load of all
five is 295,336 bits, so there are more than three of them (INFERRED: the PROM's, the kernel's and
gfxinit's). While 0xB100's bit 7 is set, 0xB103 and 0xB104 take the display screen table's eight words
instead (CONFIRMED 2026-12-27 from the loads' order). Of them all the model looks at 0xB100 to 0xB105,
to tell when a format has been loaded and which one ([re-mpg.md](re-mpg.md#a-format-that-irix-loads)).

The DG2 counts a line in units of 5 pixels (KNOWN: venice.h), the width its XMAPs' output is
multiplexed down to (their data "10 pixels wide, and multiplexed to get 5 pixels out",
`DG_VOF_XMAP_MUX_TOGGLE`), so a format's width is a multiple of 5 (INFERRED from the names, every
one a multiple of 5): SGI's 1024-wide format is `1025x768_60`. The VDRC's mode (`V_DG_VDRC_MODE`,
0xB301) gives the pixel size it scans out (bits 1:0: 26 bits for 8-bit RGB, 32 for 10-bit RGB, 34
for 8-bit RGBA "(can't use)", 42 for 10-bit RGBA), the RM count (bits 3:2: one, two or four) and a
VS2 mode bit (4).

### A format of any size

`vof_make` ([gfx/vof.asm](../gfx/vof.asm), 2026-12-27) makes a format of w x h pixels at a given rate,
for `--size` and for a size chosen in the window's menu ([window.md](window.md)). It starts from
`1280x1024_60`, as the EEPROM holds it, and changes in it:

- **The file info:** `vof_width`, `vof_height`, `lines_in_field[0]` and `vof_framerate`; the totals,
  with the blanking of `1280x1024_60`, 400 pixels and 41 lines. The cursor's offsets (330, 0), the
  flags and `pix_density` (1 for every density and RM count) stay.
- **The vertical states:** the 1,024 lines of picture are 255 four times and 3 of line type 5, and one
  of type 6; it writes h - 1 of type 5 in as many states as they take (at most 9), and keeps the 10
  states around them.
- **The lengths** of the nine line types it has: the total width's, rounded up to 5 pixels.

The edges in a line stay as they are, so the format is for the emulator's EEPROM alone: a real board
would show 1,280 pixels a line. Nor could it be made right for every size there: an edge's place has 9
bits, in units of 5 pixels, so a line can't be longer than 2,560 with its blanking. (SGI's formats go
up to 1,920 pixels, 2,370 with the blanking.) The model's display doesn't read the edges, and takes
the size from the file info, as IRIX does; the other two tables are made to fit so that a load can be
recognized ([re-mpg.md](re-mpg.md#a-format-that-irix-loads)).

IRIX takes such a format as it takes its own: `venice_calcframebuffer` works the frame buffer out from
the width, the height and the RM count, and the X server asks the kernel for the size. CONFIRMED
2026-12-27 on 5.3, 6.2 and 6.5.22 for eight sizes, widths that aren't a multiple of 5 among them
(1733 x 977, 2011 x 1203: [window.md](window.md#checked)); `gfxinfo` prints "1733x977 @ 60Hz" as it does
one of SGI's.

## The VX2 and hyperpipe

IRIX installs a folder of video formats named `vx2/` beside the VS2's `vs2/` (`usr/gfx/ucode/RE/`),
and no manual found says what a VX2 is. By the driver it is the RealityEngine's video multiplexer
for *hyperpipe* (INFERRED from the points below): two or three pipes draw successive frames, and one
screen shows them in turn. The VS2, the board of the Multi-Channel Option, does the reverse: it
splits one pipe's picture over several screens. Neither is emulated. (IRIX's driver looks for the
VS2 at 16 fixed places of the VMEbus, 0x800000, 0x810000, 0x900000, 0x910000 and so on to 0xF10000,
and knows it by the letters V and S at offsets 4 and 6: CONFIRMED 2027-01-01, `venice_MCOedtinit` of
6.2 and 6.5.22.) What is known (read 2026-12-25):

- **The control** is one bit on each DG2, `V_DG_SWAP_BUFFER` (0xA53C), written at every retrace.
  The driver points the permanent VLIST entry at one of four lists (`venice_resolve_perm_vlist`),
  and each has a word in SRAM for this "vx2 select control", as venice.h calls it: 0x51DA
  (`STAGE_PERM_STUB`), 0x51F6 (`STAGE_STEREO`), 0x5219 (`STAGE_SWIZZLE`) or 0x5257
  (`STAGE_PERM_FRAMESWAP`). CONFIRMED in venice.h and the driver.
- **The driver.** At the retrace that swaps in a pipe's new frame, `venice_hyperpipe` writes that
  pipe's number there: bit 0 on pipe 1's DG2 and, in a team of three, bit 1 on pipe 2's. Pipe 0's
  gets the number of the team's master, its lowest pipe, whose cursor colours also go to the first
  VS2 the driver found. CONFIRMED in `venice.o` of IRIX 5.3, 6.2 and 6.5.22.
- **A program** asks for a team with IRIS GL's `mswapbuffers` and `HYPER0`, `HYPER1` and `HYPER2`
  (`gl/glconsts.h`), which reach the driver as 0x1000, 0x2000 and 0x4000
  (`V_DG_IE_DID_HYPER_MASK`). The manual page has only the SkyWriter's flag, `DUALDRAW`, and
  `getgdesc(GD_MUXPIPES)` always answers 0 on the RE. CONFIRMED in IRIX 5.3's `libgl.so`.
- **The formats** are `1280x1024_60`, `640x480_60`, `640x480_180q` and, until IRIX 6.0.1,
  `1280x960_180qi`; IRIX 5.1.1 to 6.5 have them. Each is three files: `dg2_vof.u`, byte for byte
  the DG2's own format of that name, and `vs2_vof0.u` and `vs2_vof1.u`, equal to each other, the
  same single screen for a VS2's two formatters (CONFIRMED on 5.3's). No program on IRIX 5.3's
  disks or its diagnostics CD names the folder; setmon knows only `vs2/`.
- **The hardware.** pfConfig(3pf) of IRIS Performer 2.1 and 2.2 has hyperpipe on Onyx
  RealityEngine2 "research systems", so the VX2 was probably never sold (INFERRED). The SkyWriter's
  counterpart was a product: Cyclops, two pipes merged by a video multiplexer (cyclops(1G)).

On the emulator's two or three pipes ([re-pipes.md](re-pipes.md)) such a team would form all the
same, each window showing its own pipe's frames (INFERRED: the driver has no probe for a VX2, and
the model ignores 0xA53C and never runs the permanent entry; not tried).

## Evidence summary

| Item | Status |
|---|---|
| VC addresses, register names, SRAM staging layout, tag encodings, IMP 2-byte protocol, DID table size | **Known**: venice.h |
| GE MPG-side 0x41 / 0x42 = (value, VC address) 64-bit stores; 0xB080 pairs = HLIST | **Inferred** from traces (README); the names `MPG_VCBUS` / `MPG_VCBUS_FIFO` are SGI's (`ge_mpg.h`) |
| One XMAP copy for all at scan-out | **GUESS** |
| VLIST run at once; WAIT ends a list; permanent entry not run | **GUESS** |
| Cursor chip layout (byte lanes, RAM bit order, register numbers) | Register names known (venice.h); Bt431-likeness and lane-to-bit assignment inferred from X's cursors |
| DAC addresses 0x101-0x103 = cursor colours, 0x00BBGGRR | Overlay colours 1-3: **Confirmed** (the Bt461/462 datasheet's Table 1); the cursor's: **Inferred** from what X loads there; red in the low byte: **GUESS** |
| The DAC's address: 10 bits, stepping after each data word, 0x3FF to 0, but not after a control register's | **Confirmed**: the Bt461/462 datasheet (4-242, 4-243) |
| Overlay colours (the cursor's) shown without gamma | **Confirmed** for the DAC (the datasheet's Tables 2 and 3); the cursor on its overlay inputs **Inferred** |
| Cursor offset (x - 330, y) | **Measured** on 7 positions; 330 the 1280x1024_60 format's `cursor_fudge_x` (**Inferred** 2026-12-06; a GUESS before) |
| Cursor offset of other formats (x - `cursor_fudge_x`, y - `cursor_fudge_y`) | **Inferred** from the kernel's cursor position and 6.2's `sub_8018368C` (2026-12-07); checked live at 1025x768_60 (vl1, 2026-12-07): the arrow's tip on X's pointer at (512, 384), (700, 600) and (257, 140) |
| A format file's layout and the file info's place in it | **Known** struct (venice.h); its place **Inferred** from 210 files (2026-12-06); the body's two sections **Confirmed** against the backup VOF, which the kernel loads (2026-12-07) |
| `pix_density`: row = RM count, columns 8-bit RGB, 10-bit RGB, 10-bit RGBA | **Confirmed** from 6.2's `venice_calcframebuffer` and `venice_get_grafix` (2026-12-07) |
| The DG2 EEPROM's format on a real board: a file's two sections byte for byte, `pix_density` with them, written by the installer's dg2prom (1280x1024_60) or by `setmon -x` | **Confirmed** from IRIX 6.2's dg2prom and setmon (IDA) and the installer's exit ops from 4.0.5H and 5.0 to 6.5.30 (2026-12-14); four RMs in 10-bit RGBA from it **Inferred**, not yet seen live |
| Formats from the EEPROM (`--vof`): window, scan-out, cursor, retrace | The scan-out's rows **Inferred** from X's flip; checked offline (regress "vof screens", "vof large" and "vof large replays") and live at 1025x768_60 and at 640x480_60 in large pixels (vl1 to vl7, 2026-12-07 and 2026-12-08: [re-hle.md](re-hle.md#results-live)), and on two and four RMs at 1280x1024_60 (rm2, rm4) |
| The VOF FPGA's tables, the 5-pixel line units, `V_DG_VDRC_MODE` | **Known** names and comments (venice.h); where a format file has them **Confirmed** against survey9's boot (2026-12-26); not modelled, but for the watch on a load |
| The order in which the PROM and the kernels load a format, and when they do | **Confirmed** from recordings (the PROM, 6.2, 6.5.22), 6.2's kernel and runs of all three releases (2026-12-27) |
| Formats of any size, made of `1280x1024_60` | IRIX's side **Confirmed** by running 5.3, 6.2 and 6.5.22 in them (2026-12-27); not formats for a real board |
| The gamma table: the DAC's primary RAM as the guest loads it, shown as loaded | The loads **Confirmed** from traces (PROM, 5.3, 6.2: IRIX's 1.7 table, 2026-12-13); a colour's top 10 bits pick the entry **GUESS**; shown as loaded: Ty's decision (2026-12-14) |
| The VX2: its select bits, the GL's flags for a team of pipes, its formats | **Confirmed** (venice.h, `venice.o`, `libgl.so` and the files, 2026-12-25); that it is hyperpipe's video multiplexer **Inferred** from them; not modelled |
| IMP `BUFFER` and `CIMODE` at scan-out | **Known** bits (venice.h); buttonfly's swaps and mandel's rows |
| CI pixels through their own DID's colormap | **Inferred**, gr_osview's grey checked against Ty's picture |
| Read-back of the DG2's memories | **Inferred** from ide's tests; ide's `dg_mem`, `dg_cursor`, `dg_regs` pass |
| The overlay and underlay at scan-out (ODID / UDID, the IMP's ODID entries and `CONFIG_LO`'s underlay bit) | **Inferred** from X's ReadDisplay compositor (2026-12-06); not compared with a real screen |
| The IMP's other bits (an ODID's `OPAQUE`), video timing, pan, stereo, swap-buffer | **Not modelled** |
| Live check | xclock / X / buttonfly screens: live == replay, gfxview == raster.c (0 pixels, Ty's notes) |

## Open questions and disagreements

- **Colormap scaling:** 10-bit components x 4 reach 4092, not 4095, so a full-intensity colormap
  white is one LUT step below a 12-bit RGB white.
- **The IMP's `GAMMA` bit:** whether it drives the DAC's ALT input; no trace has shown a window with
  it, a 24-bit DirectColor one ([Gamma](#gamma)).

- **12 bits to the DAC's 10:** whether the DG2 drops the low two bits, rounds, or dithers (the
  IMP's `DITHER` bit).
- **HLIST tags:** calls / returns / waits on HLIST are dropped; it isn't known whether the
  hardware executes them there.
- **The real cursor RAM layout** for crosshair mode is unknown. The DAC's read and blink masks
  ([Gamma](#gamma), the datasheet) are ignored at scan-out; IRIX lets every bit through.
- **Whether a real gr_osview capture is before gamma** ([above](#what-presentcomp-does)).
- **The VX2** ([The VX2 and hyperpipe](#the-vx2-and-hyperpipe)): whether it was a board of its own
  or an addition to a VS2 (the VS2 formats in its sets and the cursor's colours on a VS2 point to a
  VS2's output stage behind it: INFERRED), what its letters stand for (GUESS: the X for the
  multiplexer), and which program loaded its formats.
- **How `1600x1200_60` marks one RM** in `pix_density` when venice.h's table doesn't allow it. Its
  row says only that the video bus could carry it, in 8 bits: [Video formats
  (VOF)](#video-formats-vof) (INFERRED).

## Sources

- [gfx/raster.asm](../gfx/raster.asm): `gfx_vc`, `vl_run`, `gfx_mpg_vc`, `gfx_vc_read` (from
  [line 9744](../gfx/raster.asm#L10065)).
- [gfx/shaders/present.comp](../gfx/shaders/present.comp): the scan-out pass.
- [gfx/layout.py](../gfx/layout.py): the display tables' layout, for gfx.inc and the shaders.
- [tools/re/repipe/raster.c](../tools/re/repipe/raster.c): `vc`, `vl_run`, the cursor in `png`, `png`
  (the reference).
- [gfx/vk.asm](../gfx/vk.asm): `fill_lut` (the gamma table until the guest loads one),
  `disp_update` (the slots' copies).
- Brooktree's Bt461/462 datasheet, in the 1991 Brooktree Product Databook, pages 4-241 to 4-277: the
  DAC's ports and address (Table 1, 4-242 and 4-243), how a pixel picks its colour (Tables 2 and 3),
  the alternate RAM (4-245) and the command registers.
- IRIX 5.3's `sys/venice.h`: register names, staging layout;
  `venice_mpg.h` beside it: the MPG's VC write registers. For the video formats: the frame
  buffer's tiles (lines 73-98), `venice_vof_file_info_t` (126-164), `venice_info` (from 197), the
  VDRC's mode (905-916) and the VOF registers (1042-1128); IRIX 6.2's is the same there.
- SGI's format files and their `README`: `usr/gfx/ucode/RE/dg2/vof/` (extracted into
  `build/re/venice/files/`, not in git: [re-venice-files.md](re-venice-files.md)); the DG2's
  bitstreams in `usr/gfx/ucode/RE/dg2/xilinx/`. Their `pix_density` rows: IRIX 6.2's 50 files and
  the backup VOFs of `build/re/GE8prom.u` (0x7860) and `GE8prom62.u` (0x7640), read 2026-12-14.
- IRIX 6.2's `/usr/gfx/ucode/dg2prom` and `/usr/gfx/setmon` (from `imgs/irix62_ip17.img`),
  disassembled with IDA 8.3 (2026-12-14), and setmon(1G) (`/usr/share/catman/u_man/cat1/setmon.z`):
  what they write to the DG2 EEPROM ([re-mpg.md](re-mpg.md#the-dg2-eeprom)). The installer's exit
  ops from the software catalogue, `build/irixsw.db` (`tools/irixsw`).
- For the VX2: IRIX 5.3's `venice.h` (lines 965-966, 1474-1535, 1585-1595 and 2480) and
  `gl/glconsts.h` (60-70); `venice.o` of IRIX 5.3, 6.2 and 6.5.22 and IRIX 5.3's RealityEngine
  `libgl.so` (`gl_mswapbuffers`), disassembled with IDA 8.3; mswapbuffers(3G) and cyclops(1G) of
  IRIX 5.3, and pfConfig(3pf) of `performer_dev` 2.1 and 2.2 (`tools/irixsw`); the releases of its
  files from `tools/re/venicefiles.py show vx2`.
- SGI's GE-side names: IRIX 6.0 `gl_dev`'s `usr/include/VENICE/ge_mpg.h` (`MPG_VCBUS`,
  `MPG_VCBUS_FIFO`; a copy in `build/re/ucode_versions/include_VENICE_1101386936/`, not in git).

Related: [re.md](re.md), [re-raster.md](re-raster.md) (the frame buffer it reads),
[re-renderer.md](re-renderer.md) (the Vulkan side), [re-mpg.md](re-mpg.md) (the MPG's VC bus
registers and the video interrupt), [re-gef.md](re-gef.md) (GE MPG-side stores).
