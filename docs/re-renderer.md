# RealityEngine host renderer (Vulkan, the window, gfxview)

The host side of the RealityEngine: a Win32 window on its own thread and a Vulkan 1.3 back end that
draws the raster stage's draw list into a frame buffer with compute shaders and presents it through
the display tables; the venice HLE's GL records go through a graphics pipeline of their own. Also
`gfxview.exe`, which draws a recorded GE output stream with the same code, how the system emulator
drives all of it, and captures of a running machine. The code is [gfx/vk.asm](../gfx/vk.asm)
(Vulkan; its header is the overview), [gfx/screen.asm](../gfx/screen.asm) (the windows), the shaders
in [gfx/shaders/](../gfx/shaders), [gfx/gfxview.asm](../gfx/gfxview.asm),
[gfx/capture.asm](../gfx/capture.asm) and the window side of [host/b2r.asm](../host/b2r.asm). What
is here is one pipe's; several pipes' displays, their layout and their presents are in
[re-pipes.md](re-pipes.md).

## Status

- **Works:** everything that is drawn on the RealityEngine, from the PROM's boot screen to IRIX's
  desktop and GL demos; host reads served from the GPU, screenshots and exit dumps; presents at the
  Windows desktop's refresh rate that never wait for a swapchain image; a window of any size, and
  IRIX's desktop in any size ([window.md](window.md)); the window, the pipe and Vulkan on a thread
  each ([re-threads.md](re-threads.md)).
- **Checked:** gfxview equals the reference model (`rerast`) pixel for pixel on every trace of the
  corpus, and live screens equal their replays. Another maker's card draws the same ([Other graphics
  cards](#other-graphics-cards)).
- **Never run live:** captures of a running machine ("Captures").
- **Not done:** generated shaders (Ty's constraint below).

## Role

There is no RealityEngine raster or display hardware in the emulator (Ty's decision: the cut is
at the Triangle Bus). [gfx/raster.asm](../gfx/raster.asm) turns Triangle Bus words into an ordered
list of simple draw entries. This module draws that list on the host GPU and shows the result, the
RE's screen, in a window. The picture has the video format's size (1280 x 1024 unless `--size` or
`--vof` say otherwise, or IRIX loads another: [re-display.md](re-display.md#video-formats-vof)), and
the window any ([window.md](window.md)). The CPU makes one record per primitive and does no per-row or
per-pixel raster work ("How a list is drawn").

Decisions (Ty, 2026-10-28):
- pure NASM for the Vulkan layer too, Windows only;
- GLSL → SPIR-V is acceptable during bring-up, but the final version must generate its shaders;
- the graphics on threads of their own ([re-threads.md](re-threads.md#the-pipe-thread)).

Decision (Ty, 2026-12-10): with two pipes, a layout of their displays that can be configured; by
default one window still ([re-pipes.md](re-pipes.md#the-layout)).

Decision (Ty, 2026-12-27): the window can be resized, with the picture scaled to it, and IRIX's
desktop can be given its size ([window.md](window.md)).

Rule (Ty, 2026-11-02, after a Vulkan command hung the host): new Vulkan work runs under the
validation layer with BREAK, offline in `gfxview` first, and its first live run is Ty's to approve
([Validation](#validation)).

## Interfaces

### Module API (Win64 ABI; [gfx.inc:956](../gfx/gfx.inc#L956))

| Function | Contract |
|---|---|
| `u32 screen_init()` | Everything below that comes before drawing, for every pipe, once the pipes' video formats and RM counts are settled: where each display goes (`scr_place`), the windows (on a new UI thread), `vk_init`, and `vk_pipe` for each pipe. With `g_vk_nowin` there is no window or UI thread. 0 = ok; otherwise 1, and the log says why. [screen.asm:1371](../gfx/screen.asm#L1371) |
| `u32 vk_init()` | What the pipes share: the Vulkan instance, the device and its queue, and a swapchain for each window (none with `g_vk_nowin`). Nothing, in a process that has a device already ([Drawing in another process](#drawing-in-another-process)). 0 = ok; on failure logs "vk: failed at step N, result R" and returns 1. [vk.asm:2080](../gfx/vk.asm#L2080) |
| `u32 vk_pipe()` | What a pipe draws with: its images, buffers, pipelines, descriptors and frame slots, only the missing ones in a process that has kept them from the last run; fills the gamma table with IRIX's own; clears the frame buffer. Returns as `vk_init` does. [vk.asm:2849](../gfx/vk.asm#L2849) |
| `void vk_draw()` | Records the draw list's pending entries, `g_draw_cur[0 .. g_draw_n)`, into the open frame slot (no submit), then sets `g_draw_n = 0` and `g_vk_dirty = 1`. Also called by `raster.asm` when the list is full or before a texture is decoded over one that the list draws. |
| `void vk_send()` | `vk_draw`, if the Vulkan thread has nothing to do ([re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own)); otherwise, and without that thread, nothing. `raster.asm` `raster_put` calls it with a long list. |
| `void vk_present(u32 flags)` | `vk_draw`, then `present.comp` (frame buffer → `disp`) and `win_show`: the displays in the pipe's window blitted to its next swapchain image, the slot submitted and presented. `flags`: `SHOW_NEW`, and `SHOW_SWAP` when the guest has swapped ([screen.inc](../gfx/screen.inc)); a window that shows two displays may be presented later instead ([re-pipes.md](re-pipes.md#when-a-window-is-presented)). Clears `g_vk_dirty`. With `g_vk_nowin` the slot is only submitted. |
| `void vk_show()` | `win_show` alone: such a window's present, put off until now. |
| `u32 scr_pump()` | Returns 1 once a window has been closed (`g_vk_closed`). Pumps nothing: the UI thread owns the messages. [screen.asm:1428](../gfx/screen.asm#L1428) |
| `void disp_format(u8 *info)` | While the machine runs: the pipe's display has another format from here on, that of the file info (IRIX has loaded one: `vof_loaded`, [re-mpg.md](re-mpg.md#a-format-that-irix-loads)). The caller holds the pipe, with all of its words drawn. What is as large as the frame buffer or the multisample store is made anew, with the pipelines compiled for it, and cleared; the texture memory stays; the window is told (`scr_sized`). If the device has no room for it, the display goes back to the size it had. |
| `u32 scr_want(HWND w, u32 *want, u32 full)` | The size, w \| h << 16 a pipe, at which IRIX's desktop would fill its part of the window, or of the screen it is on (`full`), for the menu "Desktop size" ([window.md](window.md)). |
| `u32 scr_refresh()` | The refresh rate, whole Hz, of the monitor the first window is on (`EnumDisplaySettingsW`); 0 or 1 when Windows doesn't say. [screen.asm:1615](../gfx/screen.asm#L1615) |
| `u32 vk_dump_fb(char *path)` | `vk_draw`, copy `fb` itself to the readback buffer, wait for the slot, write `"B2R-FBUF"`, u32 width (the six bands': 7680 at 1280 x 1024), u32 height and the pixels in raster order, four u16 each (R, G, B, A: the planes as stored). 0 = ok. `-F`, `gfxview -F`; `tools/re/fbcmp.py` compares it with `raster.c`'s `fbdump`. |
| `u32 vk_dump_bmp(char *path)` | `vk_draw`, `present.comp`, copy `disp` to the readback buffer, wait for the slot, write a 24-bit BMP of the displayed image (after gamma, cursor included). 0 = ok. [vk.asm:5058](../gfx/vk.asm#L5058) |
| `u32 vk_dump_win(char *path)` | The first window's picture as a BMP, drawn as a present draws it, with each display in its place (`gfxview -O`). [vk.asm:5114](../gfx/vk.asm#L5114) |
| `void vk_tex(u32 n, u32 *words, u32 count)` | Records the decode of a texture's level (`count` words) into its place at TEXR (`texdec.comp`), in order with the draws. `words` is the level's index in texture memory, its words as the CPU has them, then a bit a word: set, the word is the GPU's (a texture copy's, at TMEM). `raster.asm` `tex_decode` / `tex_stage`. |
| `void vk_tcopy(u32 *buf, u32 runs)` | Records a texture copy (`tcopy.comp`): its words, made from the frame buffer's depth band or a colour buffer's band into texture memory's GPU copy (TMEM), in order with the draws. `buf` is a `TC_HDR`-word header (16 words: the copy's place, its kind and its source) and the runs (first word, count). `raster.asm` `tc_flush` ([re-raster.md](re-raster.md) "Frame buffer to texture memory"). |
| `u32 *vk_read_tm()` | Texture memory as the GPU has it (TMEM, both banks) on the host: the draws pending recorded, the words copied into `rb`, the slot waited for. Only `gfxview -X` uses it (`raster_tex_dump`). |
| `u8 *vk_read_fb(x0, y0, x1, y1, src)` | A rectangle of colour buffer src (0 / 1), of the copy buffer (2), of the depth band (3: venice HLE's `readsource(SRC_ZBUFFER)`) or of the plane words' band (4: venice HLE's overlay and underlay reads), or with `RD_SRC_RAW` (16) four rectangles one after another, colour buffers 0 and 1, the depth and the plane words (X's ReadDisplay: `raw_word`), up to date, on the host: the pending draws recorded, copied, submitted, and this slot's fence waited for. `raster_snap_pixel` serves host reads from it, reusing it while nothing is drawn ("How a list is drawn" phase 5). 0 for a rectangle not wholly inside. |
| `u8 *vk_fb_out(u32 which)`, `void vk_fb_in(u32 which, u8 *src)` | A whole image (the frame buffer, every plane, or the copy buffer) to the host, or back from it, for a capture ("Captures"). `vk_fb_in` is the one Vulkan copy into an image (`vkCmdCopyBufferToImage`). |
| `VkPhysicalDevice vk_choose(VkInstance, VkPhysicalDeviceProperties *)` | The graphics card to draw on, and its properties ([Vulkan objects](#vulkan-objects)); 0 if there is none. `vk_init` and the interface ask it. |
| `void vk_finish()` | `vkDeviceWaitIdle` before exit (not without a device, nor after a lost one), then logs the host reads' counts: "vk: host reads R, served from an earlier read-back H, GPU round trips T, waiting for them M ms", and the presents' pacing statistics. |

A pipe's globals: `vk_lut` (host pointer to `disp_master`, the display tables `raster.asm`'s
`gfx_vc` writes), `g_vk_dirty` (the frame buffer or the display tables changed since the last
present), `g_vk_shot` (1 + n: screenshot n requested), `g_vk_cap` (1 + code: a capture request), and
where its display is (`scr_win`, `scr_x`, `scr_y`). The program's: `g_windows`, `g_vk_closed`,
`g_vk_quiet` (a batch run's window: `-N`), `g_vk_nowin` (no window: `gfxview -q`; both set before
`screen_init`); the input globals (`g_ms_ring`, `g_kb_ring`, `g_ms_rdx/rdy`, `g_vk_input`, ...) are
[input.md](input.md)'s.

### Threads

- **The UI thread** (`ui_thread`, [screen.asm:1777](../gfx/screen.asm#L1777)) is created by
  `screen_init`. It registers the window class, creates the window or windows (an ordinary one with
  a border to drag, as large as its displays or as its monitor has room for: `win_auto`,
  [window.md](window.md#the-windows-own-size)), shows them, registers the raw mouse, signals
  `ui_ready`, then runs `GetMessage` / `DispatchMessage` for the rest of the process. `screen_init`
  waits for `ui_ready` before it goes on to Vulkan. This thread never waits for the one that has
  Vulkan, which may be making a swapchain, and for that Windows may ask the window something.
- **The thread that runs the pipe** calls the `vk_*` functions: `raster.asm` draws and decodes
  textures from the pipe, and `gfx_frame` presents and takes screenshots. That is the pipe thread by
  default (`-H`), which runs `gfx_frame` between batches holding the pipe lock, or the CPUs' thread
  with `-u`, `-a` or `-g` ([re-threads.md](re-threads.md#the-pipe-thread)). The GE workers' words
  reach the raster stage through the merge on the pipe thread
  ([re-threads.md](re-threads.md#the-ges-on-workers)).
- **The Vulkan thread**, with `-2` (`gfxview`: `GFXVIEW_VT=1`): every Vulkan call is its own; the
  entry points post an item from any other thread and return, and a host read, a dump or a capture's
  image waits for its item ([gfx/vkthread.asm](../gfx/vkthread.asm),
  [re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own)).
- At exit the main thread takes Vulkan back for the dumps (`vt_stop`).

Each of two pipes has the threads above but the first. They share the queue, which each uses under
`queue_lock`, and the swapchain of a window with both displays, under `show_lock`
([re-pipes.md](re-pipes.md#in-the-emulator)).

The window's thread meets the others only at the input rings, the accumulated mouse motion, the
windows' sizes (`win_t`) and a few flags (`g_vk_closed`, `g_vk_shot`, `g_vk_cap`, `g_vk_input`). So a
title-bar drag (DefWindowProc's modal loop) doesn't stop the guest, and a long emulated stretch
doesn't leave the window "not responding" or stall the keyboard hook (screen.asm header). The process
is made per-monitor DPI aware (V2) so Windows doesn't scale the window.

### Window messages handled here (the rest: [input.md](input.md))

| Message | Effect |
|---|---|
| `WM_CLOSE` | `g_vk_closed = 1`, unless the host side wants to ask first (`g_scr_close`: while IRIX is up, [system.md](system.md) 3.9), and then sets it itself after a Yes. Returns 0: the window isn't destroyed; the host ends the run ([screen.asm:3739](../gfx/screen.asm#L3739)) |
| `WM_SIZE` | The window's client area has another size: kept in its `win_t`, its swapchain marked to be looked at (`win_t.stale`), and the screen marked changed, so that it is presented (`win_sized`); a window restored, likewise. Docked windows: the others stay at its edges, and are minimised or restored with it |
| `WM_SIZING` | A border is dragged: near a size that is sharp or leaves no black, it goes there (`win_sizing`) |
| `WM_MOVING`, `WM_ENTERSIZEMOVE`, `WM_EXITSIZEMOVE` | Docked windows move together, or dock ([re-pipes.md](re-pipes.md#the-layout)) |
| `WM_DPICHANGED` | On a monitor of another scale: another frame, the client area as large as before (`win_dpi`) |
| `WM_GETMINMAXINFO` | A window can be larger than the screen, and with its frame no smaller than 320 x 240 |
| `WM_SYSCOMMAND`, `WM_INITMENUPOPUP` | The title bar's menu: "Full screen" (`win_full`), "Actual size (1:1)" (`win_actual`), and the host side's items ([input.md](input.md#the-ui-thread)) |
| `WM_SCR_SIZE` | A display in the window has another size: the window goes with it, or stays (`win_newsize`) |
| `WM_SCR_AGAIN` | SGI's keys that make IRIX's X server start again are typed in the guest ([window.md](window.md#when-irix-takes-a-size)) |
| `WM_APP + n` (n < 1000) | `g_vk_shot = n + 1`, each pipe's: screenshot n ([screen.asm:3756](../gfx/screen.asm#L3756)). `tools/drive.py`'s `shot N` posts it |
| `WM_APP + 1000 + code` (code < 3000) | `g_vk_cap = code + 1`, each pipe's: a capture request (`drive.py`'s `capture N`, `capture stop`, `state N`; "Captures") |

## Vulkan objects

All structures are written field by field into a scratch area with offsets from `vulkan_core.h`
(x64 layout). `vulkan-1.dll` exports the core and WSI functions, so vk.asm calls them by name. In
`b2r.exe` each name is a jump through a table that [gfx/vkload.asm](../gfx/vkload.asm) fills once it
has loaded `vulkan-1.dll`: a function that vk.asm or the interface begins to use is named in its
list `VKS`, or the linker says that it is missing. gfxview links them through `vulkan-1.lib`.

**Setup:**
- **Instance:** API 1.3, extensions `VK_KHR_surface` and `VK_KHR_win32_surface`.
- **Graphics card** (`vk_choose`, up to 16 looked at): one with Vulkan 1.3 comes before the others,
  then a card with memory of its own before one that is part of the processor, then the rest; the
  first of equals. So a PC whose separate card is too old draws on the other one. If the best has no
  Vulkan 1.3, the program ends with a message that says so. The interface takes the same card
  ([interface.md](interface.md#drawing)), and there is no option for it.
- **Queue:** one queue from the first family with graphics + compute that can present to the
  windows' surfaces.
- **Device extensions:** `VK_KHR_swapchain`; `VK_EXT_fragment_shader_interlock` when the device has
  it with `fragmentShaderSampleInterlock` and `fragmentStoresAndAtomics` (`gl_caps`: the GL
  pipeline's needs; without them `b2r` goes over to venice JIT, which needs compute shaders alone,
  with a log line: [host/b2r.asm](../host/b2r.asm)); and `VK_EXT_sample_locations` when it has 4, 8
  and 16 samples a pixel at any 1/16 of it, set between a pass's draws (`gl_msok`, the multisampled
  passes: [Per-frame behaviour](#per-frame-behaviour); without it their records are drawn a fragment
  a pixel). The device enables `shaderInt64`, for the edge functions and the depth, and
  `shaderInt16`, for raster.comp's lists of entries.
- **Swapchain,** one a window, and another whenever the window gets another size: `B8G8R8A8_UNORM`,
  SRGB_NONLINEAR colour space (the table already did the gamma), the window's client area's size,
  `TRANSFER_DST` usage, mailbox when available else FIFO, opaque, clipped. Images: `minImageCount +
  1`, at most `maxImageCount`, and room for 16 (`SWAP_MAX`), as a driver may make more than it was
  asked for. The log has the count; here it is "vk: swapchain images 3 (the surface's minimum 2),
  mailbox". A spare image was tried and taken out ("Above 60 Hz").

**Images**, a pipe's (w x h pixels, the frame buffer's size: 1280 x 1024, or a larger one for a larger
video format ([re-raster.md](re-raster.md#formats-past-1280-x-1024)); `fb` six times as wide;
device-local, optimal tiling, kept in `GENERAL` layout). They, the buffer `rb` and the multisample
store are made anew when IRIX loads a format of another size (`disp_format`), and the pipelines too if
w, h or the store's samples a pixel are others then:

| Image | Format | Use |
|---|---|---|
| `fb` | `R16G16B16A16_UINT` | The frame buffer, `FB_BANDS` (6) bands: colour buffer 0 at x, buffer 1 at x + w, the depth at x + 2 w (bits 15:0 in r, 31:16 in g, the stencil in b, the clip ID in a), the accumulation buffer at x + 3 w (R, G, B in r, g, b, signed 16-bit, or a 24-bit buffer's low 12 bits), a 24-bit buffer's high 12 bits at x + 4 w, the plane words at x + 5 w (r word 3, g word 2, b word 0: the popup planes, X's opaque-normal bits, the window ID, the overlay display ID: [re-raster.md](re-raster.md#overlay-underlay-and-popup-planes)); 12-bit colour as integers, a = the CI bit (0) and the alpha planes (15:4, [re-raster.md](re-raster.md#destination-alpha)), row 0 = bottom ([re-raster.md](re-raster.md#the-frame-buffer-model)). Cleared to 0 at init |
| `disp` | `R8G8B8A8_UNORM` | What the display shows: gamma applied, row 0 = top |
| `cb` | `R16G16B16A16_UINT` | The copy buffer: what a raster read (`DRAW_SNAP`) saw, for the references in `DRAW_IMAGE` records |
| `lay_img` | as `fb` | The pictures of [pixel buffers](#pixel-buffers), none until a program draws into one |

**Buffers**, a pipe's (host-visible, host-coherent, persistently mapped; `rb` host-cached as well
where the device has such memory, as what the host reads: on the RTX PRO 6000 the first host-visible
type is write-combined, which the host reads uncached, and `vk_dump_fb`'s 40 MB took 0.27 s,
2026-12-02; `draw` in the GPU's own memory where the device has such a type the host can map, as
what the GPU reads again and again: every pixel of a tile reads each of its records, and gt5's and
qt3's passes took 1.2 to 2 times as long with `draw` in the host's memory, 2026-12-11):

| Buffer | Size | Contents |
|---|---|---|
| `draw` | `NSLOT` x `SLOT_BYTES` (3 x 32 MiB) | Each frame slot's region: every `vk_draw`'s entries, and every texture download's words (`vk_tex`) |
| `lut` | `NSLOT` x `DISPLAY_WORDS` x 4 (3 x 149 KB) | Each frame slot's copy of the display tables: gamma table (4096), DID table (32), cursor control / colours / RAM, PDID, the IMP's registers, the overlay's and the underlay's display IDs, colormap (32768) ([re-display.md](re-display.md)), taken from `disp_master` as the slot's present is recorded (`disp_update`) |
| `rb` | 6 w x h x 8 (63 MB at 1280 x 1024) | `disp` copied back for BMP dumps, `fb` for frame-buffer dumps and captures (`vk_dump_fb`, `vk_fb_out`, `vk_fb_in`), a rectangle of `fb` or `cb` for a host read, texture memory for `vk_read_tm` |

Also `bins` (device-local, `BINS_WORDS` x 4, 90.2 MiB), laid out in `bins.glsl`:
- `bin.comp`'s tile masks, flags and list (after a multisampled GL pass, the tiles `gl.frag` drew
  in, for `resolve.comp`);
- `raster.comp`'s indirect dispatch;
- the decoded textures at TEXR, level after level, which `texdec.comp` writes;
- texture memory at TMEM (2^22 words: an RM5's two banks of 2^21; an RM4's two of 2^19 are the
  first 2^20, [re-raster.md](re-raster.md#texture-memory-and-the-rm-type)): the words texture
  copies made there (`tcopy.comp`), which `texdec.comp` reads for the words `raster.asm`
  `tex_own` marks. The CPU's copy of them keeps the GEs' stand-ins, and nothing brings the GPU's
  back but `gfxview -X`.

It is cleared at init, with the dispatch's y and z set to 1.

**Descriptors:** one set layout shared by every pipeline, a set for `fb` and one for each pixel
buffer's picture in its place: binding 0 `fb`, 1 `draw`, 2 `disp`, 3 `lut`, 4 `cb`, 5 `bins`, 6 the
multisample store (0, 2 and 4 storage images, the rest storage buffers), and a 12-byte push constant
(n, base, tex: the batch's entry count, its first word in `draw`, the texture's word;
`present.comp`'s first word is the frame slot). Twelve compute pipelines, `run` (edgerun.comp),
`bin`, `tex` (texdec.comp), `tcopy` (a texture copy), `present`, `resolve` (after a multisampled GL
pass) and six of raster.comp ([Specialized pipelines](#specialized-pipelines)), from SPIR-V embedded
with `incbin`, made from one table (`pipes`: the SPIR-V, its size, the handle, the specialization
constants).

**The GL pipelines** (`gl_setup`, `gl_pipes`, for the venice HLE's `DRAW_GL` records): the same
descriptor set and one push-constant word (the record's first word in `draw`), a render pass of one
subpass with no attachments over a framebuffer of w x h (`gl.frag` writes `fb` itself, the fragment
shader interlock, sample-ordered, keeping the records' pixels in order), and thirteen pipelines from
`gl.vert` / `gl.frag`: three for triangles, which is what gl.vert makes of every primitive, lines,
square points and polygon modes' outlines too ([Specialized pipelines](#specialized-pipelines)), and
one for plain points, which the device draws, all of one sample a pixel; then three each of 4, 8 and
16 samples a pixel, made for as many as the multisample store has (`GM_ROWS`: a multisampled
record's triangles, lines' rectangles and points' squares, [Per-frame
behaviour](#per-frame-behaviour)). The viewport, scissor, culling (the device culls triangles,
gl.frag the rest) and a multisampled pipeline's samples' places are dynamic; no vertex input.

**Synchronisation:** `NSLOT` (3) frame slots, each with its own command buffer, fence,
acquire semaphore, region of `draw` and copy of the display tables; one render-done semaphore per
swapchain image.
- `vk_draw` only records. A slot is submitted by a present, when its region is full, or by a
  read the CPU waits for (a host read, a dump). That read waits on the slot's own fence
  (`wait_last`), not on the device.
- Opening a slot (`begin_cmd`) waits only for that slot's previous submission, so the emulator
  runs up to two submissions ahead of the GPU.
- The fence wait logs "vk: still waiting for the GPU (2 s)" every 2 s instead of hanging silently.
  After 15 of them it takes the device for lost ([When the driver stops](#when-the-driver-stops)).
- Every command buffer starts with a full memory barrier, and every pass is followed by one, so
  everything runs in the order recorded.
- Opening a slot also binds the descriptor set at the compute bind point, once: every compute
  pipeline has the one layout, so the set stays bound through each dispatch recorded in the buffer
  (`gl_run`'s render pass binds it for graphics itself). A dispatch is `dispatch` (the pipeline
  bound, the dispatch, the barrier after it); the push constants `push_pc`.

## How a list is drawn

[gfx/raster.asm](../gfx/raster.asm) decodes the Triangle Bus words into one draw-list record per
primitive, and compute shaders find and draw every pixel, each pixel owned by one GPU invocation.
The CPU does no per-row or per-pixel raster work and stalls only where the guest itself needs pixels
back. [re-raster.md](re-raster.md) has what each record means.

### The CPU: a recorder, one record per primitive

`raster.asm` decodes the Triangle Bus words and appends one record per primitive to the draw list
(`g_draw_cur`; gfx.inc has each layout):

| Record | Contents |
|---|---|
| `DRAW_TRI` | The box (the scissor's rows and columns, clipped to the screen, narrowed to the triangle's by `tri_rows`: its rows, and where its corners are sure, its columns too), the edge functions from `tri_setup`, the depth, colour, alpha and texture planes, the pattern rows, and the drawing modes (depth / stencil, blending, colour mask, alpha test) |
| `DRAW_EDGE` | An `XY_Point` / `XY_Line` edge primitive or glyph: the start word, E1-E4 and their slopes, the colour, the line stipple's state, a glyph's 32 rows |
| `DRAW_FILL` | A rectangle, its plane table decoded (per fill, not per pixel), the colour, depth, stencil and accumulation flags |
| `DRAW_IMAGE` | A run of an `XY_Image` span: its start, length, kind and zoom rows, then the Load Data words as they came, 13 to an entry; read-back references are resolved on the GPU |
| `DRAW_SNAP` | A read's rectangle, into the copy buffer |
| `DRAW_TO` | A pixel buffer's number, 0 the frame buffer: what the records after it draw into and read ([Pixel buffers](#pixel-buffers)) |

A texture download is decoded by `vk_tex` (`texdec.comp`, a level at a time) and a texture copy made
by `vk_tcopy` (`tcopy.comp`), both in order with the draws. The table decodes the CPU does per fill
or per state change (`tab_dec`, `tab_blend`, `pmode`) stay on the CPU: they are per primitive.
Nothing on the CPU loops over rows or pixels. The GE delivers image pixels one Load Data word at a
time, so the CPU still touches each of those words, but only to copy it into the record.

Each record carries its own modes and data, and the list is copied into the frame slot's region of
the draw buffer as it is.

### The GPU: batches, each pixel owned by one invocation

`vk_draw` cuts the list into batches of at most `BATCH` (4096) entries, with a cut before a Copy (an
Image record of references) that follows a Snap, before a Snap that follows a Copy, and at a
`DRAW_TO`. Each batch is recorded as up to three compute passes, a full barrier after each:

1. **`edgerun.comp`**, when the batch has Edge records: a workgroup per entry, its 256 invocations
   testing 8 rows each, finds each Edge record's first run of rows with pixels exactly as
   `raster.c` `span` bounds them, and writes it into the record's box. (Walking the rows in
   `bin.comp`, one invocation per record, made a batch wait for its tallest primitive: ideas3 took
   5.2 s against 4.2.)
2. **`bin.comp`**, a workgroup per entry: the entry's box, clipped to the screen; for every 16 x 16
   tile the box covers (a Tri's or an Edge's, only those its edges reach: a slanting one's box is
   mostly tiles it has no pixel in), the entry's bit in the tile's mask, the tile into the list the
   first time. Bit order is entry order, so the atomics can't reorder anything. (One invocation per
   entry would walk a full-screen fill's 5,120 tiles in turn, 0.85 ms.)
3. **`raster.comp`**, dispatched indirectly, one 16 x 16 workgroup per marked tile and one
   invocation per pixel: it loads its pixel's whole record into registers (both colour buffers, the
   depth and the stencil), walks the tile's entries in order, evaluates each entry at its own pixel
   (the inside test from the edge functions, the pattern, stencil, depth, shading, texel, blend and
   masks), and stores the pixel once. A read that waits for the one before it costs about a quarter
   of a microsecond, so a tile does few: its mask becomes a list in shared memory, each pixel reads
   eight entries' boxes at once and queues those that hold it, tests the edges of four of those at
   once, and reads an entry's words at once; a multisampled pixel's samples are held from the first
   entry that has to do with them to the tile's end. `vk_draw` binds the least of its six pipelines
   that has what the batch's records do ("Specialized pipelines"). No other invocation touches that
   pixel in the dispatch, so ordering is by construction, with no barriers and no image traffic per
   entry. A Copy's read of the copy buffer is the one read of another pixel, and the copy buffer
   only changes between batches.

**Why each invocation owns its pixel.** Without `coherent` (or the Vulkan memory model's
availability and visibility operations), one invocation's image stores need not be visible to
another invocation's loads, barrier or not: NVIDIA can serve those loads from a stale L1 copy.
Shared pixels with `memoryBarrierImage(); barrier();` between entries drew later entries under
earlier ones now and then: a shader bug, not the driver's. So every pass that reads what another
pass wrote is a separate dispatch, with a pipeline barrier in between.

### Exactness

The shaders do the model's integer arithmetic exactly. The edge functions and plane equations are
64-bit (`GL_EXT_shader_explicit_arithmetic_types_int64`; the device enables `shaderInt64`). A
per-pixel inside test is the defining inequality, so it equals the span `raster.c` computes from it
(`raster.comp` `tri_in` against `tri_span`; `edge_in` against `span`). Where `raster.c` uses
doubles (`span()` for edge primitives: ceil and floor of -a/b), they round exactly for the
registers' ranges, so integer floor and ceiling division gives the same results. A model change
goes into repipe first; `rerast` stays the oracle, and the regression compares gfxview's planes with
the model's on every corpus trace.

Each rule is written once on the GPU: the fragment stage's (the tests, blending, the logic op, the
colour mask, the plane draws, multisampling's samples) in `frag.glsl`, which `raster.comp` and
venice HLE's `gl.frag` both include, each passing the HLE's own rules where they differ (blending's
rounding, the 8-bit alpha test); texturing's in `tex.glsl`; the edges' 64-bit arithmetic in
`edge.glsl` (`edgerun.comp`'s, `bin.comp`'s and `raster.comp`'s: a record's edges, `tri_edges` and
`edge_edges`); the records' word names in layout.glsl,
from [gfx/layout.py](../gfx/layout.py)'s table. raster.c stays its own transcription, the check on
all of them.

### Submission: frames in flight

`NSLOT` (3) frame slots, each with its own command buffer, fence, acquire semaphore, region of the
draw buffer and copy of the display tables. `vk_draw` only records; a slot is submitted by a
present, when its region is full, or by a read the CPU waits for. Opening a slot waits only for that
slot's previous submission, so the emulator runs up to two submissions ahead of the GPU. A present
records `present.comp` and the swapchain blit into the same command buffer as the frame's draws.

### Pixel buffers

What the RealityEngine keeps in words of the screen's own pixels that no window shows
([re-raster.md](re-raster.md#pixel-buffers)) is a picture of its own here: another image like `fb`,
with all six bands, and a descriptor set that has it in `fb`'s place. A `DRAW_TO` record (`vk_draw`,
`lay_to`) ends a batch and binds the other set, so the shaders and the pipelines are the same, and a
program without pixel buffers pays nothing. A snap, a host read and a texture copy take what is
drawn into at their place in the list; the display shows `fb`.

There is room for 29 (`LAYERS`): a number's half less 2 names the image, which is enough, as a
buffer has two words or more, so that of two numbers 2 k and 2 k + 1 one at most is in use. An image
is made, cleared, at the first draw into it, and stays until the display gets another size; each
takes 63 MB of the card's memory at 1280 x 1024. If there is no room for it, the log says so once,
and what is drawn into that pixel buffer is lost.

### Host reads

- **Waits:** each read waits on its own slot's fence, not on the device.
- **Reuse:** raster.asm's `raster_snap_pixel` serves a read from the last read-back when
  nothing has been drawn since (`g_draw_seq`; a read's own Snap doesn't count), rb still holds
  it (`g_rb_gen`), the colour buffer is the same, and the read's rectangle lies inside it.
- **Read-backs:** a new one (`vk_read_fb`) copies the frame buffer's band directly, the read's
  columns and 64 rows above and below it. That's what the Snap saw, since nothing was drawn
  between them; when something was, the read takes the Snap's own pixels from the copy buffer.
- **Counts:** at exit the log has "vk: host reads R, served from an earlier read-back H, GPU
  round trips T, waiting for them M ms".
- The read-back words are made by the CPU per pixel (`.raw`), from a read-back the GPU has made.
  Each word the guest reads is a store the emulated packer makes anyway.
- gfxview and getest make no host reads unless asked (`gfxview -S`), so a live comparison is what
  catches a read-back error. In a snoop session 98.6% of 844,365 reads were served from an earlier
  read-back (2026-11-03).

### When the driver stops

Windows resets a graphics driver when a job takes more than two seconds, whichever program's it is,
and a driver can be replaced while B2R runs. From then on Vulkan's calls answer with errors, or a
fence never comes (INFERRED for AMD's driver, after whose reset on 2026-12-31 a replay waited for
good). B2R notices it as it hands over a job (`submit`) or waits for one (`wait_fence`: an error, or
no answer in 30 s).

- **The machine goes on without a display.** `vk_lost` logs "vk: the graphics driver was reset or
  replaced: the machine goes on without a display". `vk_gone` then ends the displays: each pipe
  drops what comes, as with `--no-display` (`vt_none`), and the windows keep their last picture. The
  same happens when there is no memory for a display of another size (`disp_format`). From then on
  nothing is submitted, presented or reset: what the device still holds may be in use for good.
  Where the queue has to come to rest (another window size, another display size, the end), the last
  job's fence is waited for first, with the same 30 s (`queue_still`): `vkQueueWaitIdle` alone has
  no limit.
- **The person is told** in a message box, once, on a thread of its own (`dlg_gone` in
  [host/dialog.asm](../host/dialog.asm)), but not with `-N`.
- **gfxview** ends with exit code 1, "gfxview: the graphics driver stopped": what it would write is
  no picture.
- **The device isn't made anew** ([ideas.md](ideas.md#drawing)). The interface does that for itself
  ([interface.md](interface.md#drawing)).

Checked without a graphics card ([Validation](#validation)), with a driver that loses its device at
a chosen submission or leaves a fence without an answer: machines in a window and without one run
on, the box comes once, and a viewer ends (2026-12-31).

## Specialized pipelines

The executable has each shader once, and what differs from one use of a shader to another is its
specialization constants (Decision, Ty, 2026-12-10: to make the program smaller, and to let the
driver's compiler drop what a use doesn't need). They come from [gfx/layout.py](../gfx/layout.py)'s
`SPEC`, layout.inc's `spec_t`, and `vk.asm` `spec_set` gives each pipeline its own:

| id | constant | what it is |
|---|---|---|
| 0, 1 | `FB_W`, `FB_H` | The frame buffer's size, `g_recfg`'s w and h |
| 2 | `SP_MSS` | The multisample store's samples a pixel (`g_mss_n`), 0 when there is none |
| 3 | `SP_KINDS` | The kinds of record, bit k for kind k: `raster.comp`'s are their types, `gl.vert`'s and `gl.frag`'s a GL record's `GL_KIND` |
| 4 | `SP_FLAGS` | A Tri's flags (an Edge's fragment block's too), or a GL record's |
| 5 | `SP_EDGE` | An Edge's flags; a GL pipeline's samples a pixel (`SP_RS`: 0 for one) |
| 6, 7 | `SP_WID`, `SP_BLEND` | A GL record's `DR_WID` (the clip-ID test, the logic op) and `DR_BLEND` |

A shader reads a record's word through its constant (`d[o + TRI_FLAGS] & SP_FLAGS`; layout.glsl
`is_kind`), so the driver, compiling a pipeline, leaves out the code that only the bits clear in the
constant would run. With every bit set a pipeline draws anything; with fewer it draws less, sooner.
Two kinds of pipeline have several, from the least to the one for anything:

- **raster.comp's** (`pipe_raster`, the rows `rv_spec`):
  1. Fills, Snaps, Images and multisample fills alone, with no edges to test:
     venice HLE's clears and images among them;
  2. Fills, Snaps, Images and the Edges with no fragment block: X's drawing, and venice HLE's
     text;
  3. as well, Tris and Edges' fragments, shaded or patterned;
  4. as well, textured ones, but by a shadow map;
  5. in place of the textured ones, multisampled ones;
  6. anything.
- **The GL records'** but plain points' (the first of `pipe_gl`, the rows `gv_spec`):
  1. RGB triangles and wide lines, lit or not, patterned or not, with the clip-ID test;
  2. those textured, blended, stencilled or with a logic op as well;
  3. anything.
- **The multisampled passes'** (`GM_ROWS`, for 4, 8 and 16 samples a pixel): the same three, for a
  multisampled record's triangles, lines' rectangles and points' squares.

`vk_draw`, looking for a batch's end, ORs its records' types and flags together, and `spec_pick`
takes the first row that has them all; `gl_run` picks for each GL record. Every pipeline is made in
`vk_pipe`, so the driver's compiler holds up no frame; only a new display size has them made again
while the machine runs (`disp_format`), with the machine standing still for it. What it is worth is
in [perf-ledger.md](perf-ledger.md) section 18.

## Per-frame behaviour

**`vk_draw`** (no-op when the list is empty):
1. Open the slot if it isn't open (`begin_cmd`: that slot's fence only).
2. If the region is full, submit the slot and use the next.
3. Copy the entries into the region (`slot_put`, which does steps 1 and 2 as well; `vk_tex` and
   `vk_tcopy` put their words into the region with it too).
4. Cut them into **batches**: at most `BATCH` (4096) entries, and a cut before a Copy that
   follows a Snap and before a Snap that follows a Copy. A Copy reads `cb` at other pixels than
   its own, so the Snap that wrote it must be finished everywhere first.
5. Per batch: clear the tile count; when the batch has Edge records, `edgerun.comp` (a workgroup
   per entry, its 256 invocations testing 8 rows each, 16 on the highest screen: each Edge record's
   first run of rows, into its box);
   `bin.comp` (a workgroup per entry); then `raster.comp`, the pipeline that has what the batch's
   records do ([Specialized pipelines](#specialized-pipelines)), dispatched indirectly over the
   tiles marked. A full barrier follows each pass.
6. A run of the venice HLE's GL records is drawn by `gl_run` after the compute entries before it:
   render passes, a draw a record, with a full barrier on each side. A multisampled RGB record of
   triangles, lines' rectangles or points' squares whose scissor lies in the multisample store is
   drawn in a pass of its N samples a pixel where the device has `VK_EXT_sample_locations`
   (`gl_pass`; `gfxview -M` draws it a fragment a pixel): the device rasterizes the RE's samples at
   their places, which `gl_run` sets between draws (`gl_places`; the samples and the primitive 1/16
   of a pixel off, [re-hle.md](re-hle.md#multisampling)), and after the pass `resolve.comp`
   averages the samples it drew into the draw buffer ([re-hle.md](re-hle.md#multisampling)). A pass
   ends where the next record needs another kind. A record is drawn only when
   everything it names lies inside it (its entries, matrix, vertices and blocks, its texture inside
   TEXR, its viewport and scissor on the screen); one whose entries don't fit the list ends it.

**`bin.comp`** ([gfx/shaders/bin.comp](../gfx/shaders/bin.comp)): one workgroup per entry
computes the entry's box (by type, clipped to the screen), and its 64 invocations share the box's
tiles, each taking every eighth column of every eighth row. For every 16 x 16 tile the box covers
(a Tri's or an Edge's, only those its edges reach: `touches`, each edge's greatest and least values
over the tile), it sets the entry's bit in the tile's mask and puts the tile in
the list the first time. Bit
order is entry order, so the atomics can't reorder anything. The workgroups take the entries from
the last to the first, which puts the tiles the last entries touch at the head of the list. Those
tend to have the most to draw, and a heavy tile begun late is waited for alone (a GUESS at why it
takes 1 to 6% off venice JIT's raster passes).

**`raster.comp`** ([gfx/shaders/raster.comp](../gfx/shaders/raster.comp)): one 16 x 16
workgroup per tile in the list, one invocation per pixel.
- Each invocation loads its pixel's whole record into registers (both colour buffers, the depth
  and the stencil), applies the tile's entries in order (its mask's bits from the lowest), and
  stores the pixel once. The accumulation band is read and written in place by the entries that
  use it; a multisampled pixel's samples are held from the first entry that has to do with them to
  the tile's end (`ms_hold`, `ms_store`).
- A read that waits for the one before it costs about a quarter of a microsecond, so a tile does
  few ([perf-ledger.md](perf-ledger.md) section 20): its mask becomes a list in
  shared memory (`list_tile`); each pixel reads eight entries' boxes at once and queues those that
  hold it (`LOOK`); the edges of four of those are tested at once (`edges_hold`), and an entry's
  words read at once (`rec_load`).
- No other invocation touches that pixel in the dispatch, so ordering is by construction: no
  barriers, no image traffic per entry, and no `coherent` needed.
- Everything an entry reads is its own pixel, except a Copy's read of `cb`, which only changes
  between batches.
- The workgroup clears its tile's mask and flag for the next batch.
- Why each invocation owns its pixel: "How a list is drawn".

The per-type semantics are in [re-raster.md](re-raster.md#the-draw-list).

**`vk_present`**:
1. `vk_draw`.
2. Acquire the window's next swapchain image without waiting (timeout 0; its own time into
   `acq_dur`).
3. On success or `VK_SUBOPTIMAL_KHR`: copy the display tables into the slot (`disp_update`),
   record `present.comp` into the open slot (groups of 16 x 16 over the format's active area,
   80 x 64 for 1280 x 1024, [re-display.md](re-display.md#what-presentcomp-does)) and a barrier,
   transition the image to `TRANSFER_DST`, blit `disp` to its place there (`win_draw`; the blit
   converts RGBA8 to BGRA8), transition to `PRESENT_SRC`, submit (wait on acquire, signal done) and
   queue the present. The place is as large as the window lets it be, in the picture's shape
   (`scr_fit`): 1:1, or a whole number of times larger, with the nearest pixel, or else scaled with a
   linear filter; what is left of the window is cleared to black
   ([window.md](window.md#the-picture-in-the-window)).
4. No image free (`VK_NOT_READY`, or `VK_TIMEOUT` from some drivers): submit the draw alone,
   mark the screen changed again (`g_vk_dirty`) and count it (`pr_skip`); `gfx_frame` presents
   once a refresh has passed.
5. The swapchain out of date (`VK_ERROR_OUT_OF_DATE_KHR`, from the acquire or the present): the
   same, uncounted, and the window marked (`win_t.stale`). Its next present makes it another
   swapchain first (`swap_again`), once the queue is idle, in the size the window has then. So it is
   when the window's thread has marked it, which it does at each new size
   ([window.md](window.md#a-swapchain-for-each-size)). A minimised window can't have one, so it
   isn't presented; restored, it is presented once even if nothing is drawn (`WM_SIZE`). A surface
   that is lost (`VK_ERROR_SURFACE_LOST_KHR`) is made anew first, and its swapchain with it
   (`surface_again`). What puts a swapchain out of date is a present tried while its window is
   minimised (CONFIRMED live): with nothing to present until it is restored, the old one is still
   good.
6. Any other result: submit the draw without presenting. The log has the last one at exit.

In a window of more displays `win_draw` blits them all, the other pipes' as they last were; and
whether the window is presented at all comes between steps 1 and 2
([re-pipes.md](re-pipes.md#when-a-window-is-presented)).

**`vk_dump_bmp`**: `vk_draw`, then `present.comp`, then `vkCmdCopyImageToBuffer` into `rb`,
submit, wait on that slot's fence, and write a 54-byte header plus the active area's rows
bottom-up as BGR, each padded to 4 bytes ([vk.asm:100](../gfx/vk.asm#L100)). The dump is of
`disp`, so it is exactly what the window shows (gamma, colormap, popup planes, cursor).

**The gamma table** is the DAC's primary RAM as the guest loads it (`raster.asm` `gfx_vc`): for
each 12-bit value v its DAC entry v >> 2, a word 0x00BBGGRR, and `present.comp` takes each
channel's byte. Until the guest loads one, `fill_lut` ([vk.asm:5058](../gfx/vk.asm#L5058)) puts
IRIX's own there: entry i = floor(255 (i / 1023)^(1/1.7) + 0.5) in each channel, the power as
2^(log2(x) / 1.7) through x87 `fyl2x` / `f2xm1` / `fscale`, as `tools/re/repipe/raster.c` has it
(`imgcmp.py --lut` compares the two tables). See [re-display.md](re-display.md#gamma).

## How the system emulator drives it

([host/b2r.asm](../host/b2r.asm)) With `-G GE8prom.u` the MPG is attached and, after `mpg_init`,
`screen_init` opens the window (a failure is logged, with what a graphics card has to have, and ends
the run with exit code 2; [b2r.asm:4523](../host/b2r.asm#L4523)); then `gfx_rates` reads the
desktop's refresh rate, and with `-2` `vt_start` starts the Vulkan thread. The window's options
([b2r.asm:67](../host/b2r.asm#L67)):

| Option | Effect |
|---|---|
| `-G FILE` | The RealityEngine in MP Bus slot 12, GE8 EEPROM from FILE; opens the window |
| `--pipes 2`, `--layout WORD,...` | A second, and where the two displays are ([re-pipes.md](re-pipes.md#options)) |
| `-g FILE` | Record every MPG access (for `build/repipe.exe`); the pipe then stays on the CPUs' thread |
| `-W FILE` | Write the screen (after gamma) as a BMP at exit; also the base name for screenshots |
| `-F FILE` | Write the frame buffer, every plane, at exit (`vk_dump_fb`; `fbcmp.py` against `rerast`'s dump) |
| `-K PREFIX` | The name captures are made from ("Captures") |
| `-V` | `g_raster_verbose`: log each Triangle Bus register the raster doesn't know, once |
| `-N` | A batch run's window: it shows without taking the focus and never activates (`g_vk_quiet`) |
| `-b` | The guest's vertical retrace at the desktop's refresh rate, which IRIX is told ([Above 60 Hz](#above-60-hz)) |
| `-m` | IRIX's cursor moved only at the retrace, as on the hardware ([re-display.md](re-display.md#sram-display-lists)) |
| `-2` | Vulkan on a thread of its own: the default, which `--vk-inline` turns off |
| `-e` | End the run at console EOF (`tools/drive.py stop`), so `-W` and `-g` are written |

`-H` (the default), `-u`, `-1` and `-a` decide where the pipe and the GEs run
([re-threads.md](re-threads.md#the-pipe-thread), [re-threads.md](re-threads.md#the-ges-on-workers));
the venice HLE is the default for the pairs it knows and `--jit` turns it off
([re-hle.md](re-hle.md)).

Every `IO_CYCLES` (256,000 cycles of CPU 0) the run loop's host side
([b2r.asm:5073](../host/b2r.asm#L5073)) polls the console, flushes the output, then calls `gfx_tick`
and `pace` (with `-M`, `pace_mt`), among others. The retrace and the polls of the mouse and the
keyboard come from the device step after every round instead (`dev_due`; [system.md](system.md)
3.5).

### `gfx_tick` and `gfx_frame`

- **`gfx_tick`** ([b2r.asm:1723](../host/b2r.asm#L1723)): `scr_pump`; a closed window sets
  `g_quit`, which ends the run. Without a pipe thread it then runs `gfx_frame`; with one, the pipe
  thread runs `gfx_frame` between batches, holding the pipe lock. (With two pipes, each pipe's.)
- **`gfx_frame`** ([b2r.asm:1742](../host/b2r.asm#L1742)):
  - `vk_tick_note` (the pacing statistics' gaps between checks).
  - A pending screenshot calls `shot`; a pending capture request calls `capreq`
    ("Captures").
  - `irixcur_tick`: IRIX's cursor where the kernel has it now ([irix-cursor.md](irix-cursor.md));
    a move sets `g_vk_dirty`.
  - **The guest swapped** since the last present (`g_swaps`: raster.asm counts the IMP writes that
    flip a display ID's BUFFER bit): `vk_present` at once, unless the last swap's present was
    under 1 / `gfx_swap_rate` s ago (QueryPerformanceCounter). A present of other drawing doesn't
    hold a swap back ("Pacing" below).
  - **Else, something is pending** (`g_draw_n` != 0 or `g_vk_dirty`: X's drawing,
    single-buffered programs, the cursor) and at least 1 / `gfx_rate` s has passed since any
    present: `vk_present`.
  - `scr_due`: the present of a window of two displays that was put off, if it is time for it now
    ([re-pipes.md](re-pipes.md#when-a-window-is-presented)).

  `gfx_rate` is the Windows desktop's refresh rate and `gfx_swap_rate` 4/3 of it, mailbox or
  FIFO; the rate is the window's monitor's, at most 250 Hz (`gfx_rates`; "Above 60 Hz" below has
  why).

  So a double-buffered program's every frame is shown once, as it is finished. (A fixed 1/60 s
  for every present puts ideas' presents out of step with its swaps, and half of them skip a frame.)
  The guest's
  vertical retrace interrupt is separate, in guest time (`mpg_vsync`, [re-mpg.md](re-mpg.md); `-b`:
  the desktop's rate).
- **The pacing statistics** (`vk_finish`, at exit, in the log): the presents asked for
  (`vk_present`), the gaps between them, the guest swaps and retraces each one covers,
  `vk_present`'s own time and the part of it in `vkAcquireNextImageKHR`, the presents skipped
  because no swapchain image was free, and the gaps between `gfx_frame`'s checks
  (`vk_tick_note`). They show how the guest's frames reach the screen.

  They also count the presents made: those `vkQueuePresentKHR` took (`win_show`). `-P`'s pipe line
  counts them too ("made"), and the timeline (`-L`) marks each one with the guest swaps its display
  shows; [timeline.py](../tools/perf/timeline.py) counts the guest frames a present made carried.
  With a mailbox swapchain a later present can still replace a present made before a refresh shows
  it. The swaps a present covers are, with the Vulkan thread, the poster's count
  ([re-threads.md](re-threads.md#vulkan-on-a-thread-of-its-own)); `g_swaps` can already count later
  ones when `vk_present` runs.
- **`shot`** ([b2r.asm:2571](../host/b2r.asm#L2571)): `vk_dump_bmp` to `-W`'s name with `_nnn`
  inserted before the last `.` (appended if there is none). Without `-W` a screenshot request does
  nothing.
- **`pace`** ([b2r.asm:2416](../host/b2r.asm#L2416)): for 2 host seconds after any window input
  (`g_vk_input`), guest time is held to host time so that key repeat and double clicks behave. See
  [input.md](input.md) and [system.md](system.md).
- **At exit** ([b2r.asm:5574](../host/b2r.asm#L5574)): the pipe and Vulkan threads stop,
  `mpg_finish` writes the trace, then, with the window: the venice HLE's counts, an open capture
  closed, the GE profiling files (`-j`, `-k`), `vk_dump_bmp(-W)` and `vk_dump_fb(-F)` if given,
  then `vk_finish`.

### Pacing

How evenly a 60 Hz program's frames reach the screen. Two rules, built 2026-11-12 on Ty's question,
on a 240 Hz monitor, "is it possible to achieve tighter 60 Hz pacing?":
- **The retrace comes on time:** `mpg_vsync` runs after every round (`dev_due`, on either clock; at
  every device step on host time before that), and `dev_wait`'s nap ends at the retrace
  (`mpg_vsync_due`; [system.md](system.md) 3.5). Raised only from `mpg_tick` at the host side, every
  `IO_CYCLES` of CPU 0, with `dev_wait`'s naps stretching that to about 4 ms of host time, a retrace
  came 0-4.8 ms late (median 2.0).
- **Only a swap's present holds the next swap back** (`gfx_last_swap`). When any present held it,
  23 presents a second showed only ideas drawing its back buffer, nothing new, and held 39% of its
  swaps back, up to 8 ms.

Measured with ideas alone:
`PERF_SCRIPT=tools/perf/ideas.txt sh tools/perf/run.sh TAG -2`, then `tools/perf/pace.py` over the
timeline's steady window. pace.py also works out how many refreshes each frame would stay on a 60,
144 or 240 Hz monitor, each present shown at the next refresh (mailbox), averaged over the
refresh's unknown phase. ideas is steady: 60.00 swaps a second, every frame in one retrace, its swap
reaching the raster stage 2 ms after the retrace (±0.3).

| 2026-11-12 | pace1 (before) | pace2 (after) |
|---|---|---|
| Retrace lateness against a 60 Hz grid, median / p95 / max | 2.0 / 3.85 / 4.84 ms | 0.31 / 0.50 / 1.60 ms |
| ideas' swap spacing, p5-p95 | 13.2-18.0 ms | 16.2-17.1 ms |
| Swap to present, p95 / max | 7.6 / 8.7 ms | 0.01 / 0.04 ms |
| On 240 Hz, frames held exactly 4 refreshes | 21% (2-6) | 94% (3% 3, 3% 5) |
| On 144 Hz | 1-4 refreshes | the even 60/40 of 2 and 3 |
| On 60 Hz, frames shown once | 74% (13% dropped, 13% twice) | 98.5% |

The guest's time and speed didn't change: retraces still keep 60 a second of host time, ideas
still swapped 7,344 times in the window, the CPUs ran as fast. With the presents' rates of
2026-11-13 (below) the same load measured 93.2% of frames at 4 refreshes on 240 Hz, every swap
presented within 0.04 ms (`nb2v`).

Left: the last 6% on 240 Hz is the retrace's and the swap's own sub-millisecond jitter against the
refresh grid, and the emulated 60 Hz drifting against the monitor's. Showing each frame at its
retrace, as the hardware flips in the vertical blank (one frame of latency), and taking the retrace
from the monitor's vertical blank (`D3DKMTWaitForVerticalBlankEvent`) would make it exact; not built.

### Above 60 Hz

For a 240 Hz monitor ([irix-cursor.md](irix-cursor.md) has the whole account).
`gfx_rates` reads the refresh rate of the monitor the window is on (`scr_refresh`:
`EnumDisplaySettingsW`, whole Hz). It uses 60 when Windows doesn't say, and caps the rate at 250
Hz. From that it sets:
- the present caps: other drawing at most once a refresh (`gfx_rate`), a swap's present at most
  every 3/4 of a refresh (`gfx_swap_rate`, 4/3 of the refresh);
- the pipe thread's empty-ring look `g_pipe_wait`: half a refresh, at most 4 ms, on a
  high-resolution timer;
- with `-b`, the guest's vertical retrace, and the rate in the video format IRIX reads
  (`mpg_vsync_hz`; [re-mpg.md](re-mpg.md#vertical-retrace)).

IRIX's cursor is drawn where the kernel has it at each present (`sys/irixcur.asm`; `-m` off).

**Presents never wait for the display.** With the window in front, the swapchain here keeps every
present for a refresh, in turn (FIFO's behaviour, though mailbox was asked for); test runs (`-N`,
the window behind every other) don't see it. Why Windows or the driver differs between the two isn't
known. So:
- The acquire never waits (timeout 0). When no image is free the present is skipped: the draw
  is submitted alone, the screen is marked changed again (`g_vk_dirty`), and `gfx_frame`
  presents it once a refresh has passed. The exit statistics count skipped presents.
- Other drawing is presented at most once a refresh (`gfx_rate`), mailbox or FIFO, because
  presents faster than the monitor only queue up, each a refresh later on the screen.
- A swap is still presented at once, unless the last swap's present went out under 3/4 of a refresh
  ago (`gfx_swap_rate`). Holding swaps to the other drawing's limit would bring back what the second
  rule ended: a present of a program's back-buffer drawing holding its swap's present back, by up to
  a refresh (16.7 ms on a 60 Hz monitor). The 3/4 matters only to a program swapping about every
  refresh (`-b`): a present held back by the swap limit waits for the pipe thread's next look, up to
  half a refresh later (`g_pipe_wait`), so the presents settle about half a refresh behind the
  swaps, one a refresh, evenly. A quarter of a refresh was tried (`nb3v`) and not kept.
- `minImageCount + 1` images. If the swapchain queues frames, a spare image only lets one more
  wait, a refresh later on the screen.

**Measured live** (2026-11-13, `tools/perf/cursor.txt` with `-2`, validation layers: logs empty,
no present or acquire as long as 1 ms, none skipped; build 1707add7f5927d87;
[irix-cursor.md](irix-cursor.md) "Results"):
- **`nb2v`, 60 Hz:** on 240 Hz, 93.2% of ideas' frames stayed 4 refreshes; every swap presented
  within 0.04 ms; presents 121 a second.
- **`nb1v`, `-b`:** ideas drew 240 frames a second, 242 presents a second, almost all of them swaps,
  and 95.4% of frames stayed exactly one refresh. Each swap's present came about 2.1 ms after it.
- **By hand** (`-b`, the window in front): ideas very smooth, and programs that move a step a frame
  very fast, as expected (Ty). There were 34,866 presents in 486 s. Every acquire took under 1 ms,
  and so did every present but one. 2,901 presents (8%) were skipped because no image was free: each
  would have been a wait of about a refresh.

**Still open:** how far behind the screen runs when it queues. With 3 images at most 2 frames
can wait, 8.3 ms at 240 Hz; the presents' limits should keep it nearer one. Only
`VK_KHR_present_wait`, which says when each present reaches the screen, would measure it.

## gfxview.exe

([gfx/gfxview.asm](../gfx/gfxview.asm))

    gfxview FILE.rast|FILE.rcap [FILE1.rast] [-W out.bmp] [-L lut.bin] [-F fb.bin] [-X tex.bin]
            [-O window.bmp] [--layout WORD,...] [--vof FORMAT.u[,FORMAT1.u]] [--rms N[,N1]]
            [--rmtype T[,T1]] [-q] [-v] [-S] [-T] [-R bands.bin] [-C capture.rcap [-K record]]
            [-n records]

Draws a recorded GE output stream with the emulator's own GEF, raster and Vulkan code, with no CPU,
CP or GE. It is how the Vulkan back end is checked against `raster.c`, the first of [the
checks](tools.md#the-checks-one-by-one): no pixel differs on any trace so far. `-X` writes texture
memory at the end, both banks, the words texture copies made read back from the GPU (`vk_read_tm`);
`rerast --tex` writes the model's, which must be equal:

    build/repipe.exe prom.mpgtrace - --rast prom.rast
    build/gfxview.exe prom.rast -W vk.bmp -L lut.bin -q
    build/rerast.exe prom.rast ref.png
    python tools/re/imgcmp.py ref.png vk.bmp --lut lut.bin

**`.rast` format** (written by `repipe --rast`, [pipe.c](../tools/re/repipe/pipe.c)): 8-byte
little-endian records `{u32 address, u32 value}` in order:

- **GE output store:** address = 0x2000000 + ... with bits 31:28 = the GE number. A doubleword
  store is two records, low word first.
- **CPU write to a DG2 register:** address 0x0F000000 \| VC address.
- **A Triangle Bus word given directly:** address 0x0E000000 \| register, value = bits 31:0; the
  next record's value holds bits 47:32 ([tools/re/gef2rast.py](../tools/re/gef2rast.py), from
  SGI's `.gef` test streams).
- **The same word in one record:** address 0x0D000000 \| register << 16 \| bits 47:32, value = bits
  31:0 (`getest -r`, [gfx/test/getest.asm](../gfx/test/getest.asm); it writes only these and the VC
  writes, a GE's MPG-side 0x41 / 0x42 pairs among them: `MPG_VCBUS` / `MPG_VCBUS_FIFO`, SGI's
  names in IRIX 6.0's `ge_mpg.h`).
- **The venice HLE's records** (`getest -r` with `GETEST_HLE`): 0x0C000000 \| k, then k draw records
  (`draw_t`) in the next 14 k records' words, straight into the draw list; 0x0B000000 \| n, a texture
  download of n words; 0x0A000000 \| n, a depth copy into texture memory (gfxview.asm's header has
  each).
- **A cut** (`getest -c`, 2026-12-02): 0x09000000 \| N, value = the trace's record the cut was made
  before. Cut N's frame is the one there: gfxview writes its N-th `-F` / `-W`, rerast its N-th
  `--cut` ([tools.md](tools.md#from-a-trace-to-a-picture-fast)).

**Behaviour**:
- Map the file, then `screen_init` (and with `GFXVIEW_VT=1` the Vulkan thread). A capture (`.rcap`,
  known by its first bytes) has its state restored first ("Captures"). The
  file `-` is standard input, a pipe (`getest -c TRACE - ... | gfxview - ...`, 2026-12-02): it is
  read into a 64 MiB window as it comes, which `pipe_more` refills (keeping the record wanted and
  what follows it, so a group stays in one piece, and growing past 64 MiB for a longer group)
  wherever the loop would find a file's records at an end.
- For each record:
  - **VC write** (top byte 0x0F): `gfx_vc`.
  - **Triangle Bus word** (top byte 0x0E, both records' halves; or 0x0D): to `raster_word`, through
    `g_gef_word` as the GEF's words go, so a capture sees them.
  - **GE store:** when the GE number changes, `gef_flush` then `gef_select(ge)` (each GE has its
    own GEF output register). MPG-side stores (bit 16, `GEF_OUTREGS_DST_PG` in `ge_gef.h`) are
    dropped except `MPG_VCBUS` / `MPG_VCBUS_FIFO` (0x41 / 0x42), which go to `gfx_mpg_vc` (value,
    high = address bit 2). Everything else goes to `gef_store`.
  - **HLE records** (0x0A-0x0C): into the draw list or texture memory as the HLE puts them.
  - **A swap of the guest's buffers** (`g_swaps`, counted by `gfx_vc` and `gfx_mpg_vc`): what has
    been drawn is handed to the card and presented, as the emulator does it, so that no job is
    longer than a frame. When only a full draw buffer ended one, 180 frames of skyfly were a single
    job: too long for a small graphics chip, whose driver Windows reset ([When the driver
    stops](#when-the-driver-stops)).
  - **A cut** (0x09, N): the N-th `-F` and `-W` written now (`dump_cut`: `vk_dump_fb` and
    `vk_dump_bmp` draw what is pending first), nothing else.
- **A second file** is a second pipe's stream: 16,384 records of one are drawn, then as many of the
  other's, each into its own pipe. What an option writes for pipe 1 goes to a file of that name
  with `_p1` before its extension ([re-pipes.md](re-pipes.md#options)).
- At the end: `gef_flush`, log "records drawn: N", `vk_present`.
- Then `-L` writes the gamma table (u32[4096]: each 12-bit value's DAC entry, 0x00BBGGRR), every
  `-F` no cut wrote the frame buffer's planes (`vk_dump_fb`), every such `-W` the displayed image
  as a BMP, and `-q`, which opens no window (`g_vk_nowin`), exits; otherwise the window stays,
  re-presented every 16 ms, until closed.
- `-O` writes the window's picture as a present would draw it, with the displays where `--layout`
  has them (`vk_dump_win`), with or without a window. `--vof`, `--rms` and `--rmtype` are the
  emulator's. `-T` logs the GPU's time in each kind of pass.
- `-v` sets `g_raster_verbose`; `-S` fetches every read's pixels as a host read's packer does and
  prints their sums (for `rerast --snaps`).
- `-C CAP` writes a capture of this stream from record `-K K` on; `-n N` draws only the first N
  records ("Captures").

`gfxview.exe` links `raster`, `gef`, `vk`, `screen`, `vof`, `capture`, `gfxview`, `log`, `logf`,
`pstat`, `vkthread`, `pipes`, `osutil`, `hostcpu`, `ptrs` and `wtext` with `kernel32`, `user32`,
`dwmapi` and `vulkan-1.lib`. Its window
has the same input code as the emulator's, but no consumer: the mouse ring just fills.

### Drawing in another process

The regression draws in its own process ([tools.md](tools.md#one-process)), with
the same objects linked as `build/inproc/gfxview.dll`, loaded once for each drawing that can run at
once and never unloaded. Before a drawing the caller ([tools/re/inproc.py](../tools/re/inproc.py))
writes every variable of the DLL back as its file has it, but those in `vk.asm`'s block `vk_dev`:

- `vk_dev` to `vk_dev_end`, the device: the instance, the physical device, the device and its queue.
  The first drawing in the process makes it and every copy of the DLL gets it. A queue takes one
  submission at a time, so `vkQueueSubmit` is called under a lock of the caller's
  ([test/inproc.asm](../test/inproc.asm), built with `-dVIEWER`).
- `vk_dev_end` to `vk_obj_end`, the copy's own images, buffers, pipelines and frame slots, made at
  its first drawing. They are a pipe's, so `vk_pipe` copies them into the drawing's `pipe_t`
  ([re.md](re.md#a-pipes-state)) and `vk_finish` copies them back here, each pipe's to a place of
  its own (`vk_kept`). Their sizes follow the video format and the RM count, so a copy draws for one
  pair of those.

`vk_pipe` then makes what isn't there and starts the rest as for a first run: the gamma table, the
images' contents. `vk_finish` submits what is recorded, waits for the copy's own submissions instead
of the whole device, and destroys the pixel buffers' images, which `lay_to` makes again.

## Captures

A capture is a window of a RealityEngine session as a file that `gfxview` can redraw on its own,
with no CPU, CP, GE or trace: the state of everything after the GEF at one moment (the raster
stage's memory, the display tables, the frame buffer and the copy buffer), then the Triangle Bus
words and VC writes that followed. It also gives any pixel of the live frame buffer, every plane,
on demand. The code is [gfx/capture.asm](../gfx/capture.asm) (its header has the file format).

- **Built and checked offline:** [tools/re/capcheck.py](../tools/re/capcheck.py) captured and redrew
  11 corpus streams at the start, the middle, mid image span and mid texture download, every redraw
  equal to the straight run byte for byte, screen and every plane. `regress.py` runs it on two
  streams.
- **The live side** (`-K PREFIX`, and `tools/drive.py`'s `state N`, `capture N` and `capture stop`)
  builds, but has never run: `vk_fb_out` reads the whole frame buffer back mid-session, which
  otherwise only `-F` does, at exit: its first run is one to approve ("GPU safety").

### Taking and redrawing one

From `tools/drive.py`'s control file (or `FILE.now`, to act at once), with the emulator started with
`-G ... -K PREFIX`:

```
capture N        start capture number N: PREFIX_NNN.rcap, the state now, then the raster words from here
capture stop     stop and close it (the run's end closes it too)
state N          the state only, one file: any pixel, every plane (livestate.py fb, fbcmp.py)
```

Then:

```
gfxview PREFIX_001.rcap -W out.bmp -F out.fb -q
```

draws the window: state restored, words drawn, with no CP, GE or trace. `tools/livestate.py fb FILE
X Y` reads any pixel of a capture or of a frame-buffer dump, every plane.

`gfxview` writes captures too, from any stream, which is how they are checked:

```
gfxview STREAM.rast -C CAP.rcap -K RECORD -q     the state at record RECORD (the first at or past it), then every word
gfxview CAP.rcap -n N ...                        only the first N of its words
```

### The file (.rcap)

Every section starts on a 4096-byte boundary, zeros between ([gfx/capture.asm](../gfx/capture.asm)
header):

| Offset | Contents |
|---|---|
| +0 | `"B2R-RCAP"` |
| +8 | u32 `CAP_VERSION` (4), u32 the header's bytes (4096); a capture of another version is refused |
| +16 | u64 when raster.asm was assembled |
| +24 | raster.asm's layout: its range's size, its arrays' and the offsets of labels through the range (40 bytes); a capture whose layout differs is refused |
| +72 | u32 `DISPLAY_WORDS`, u32 the frame buffer's width, its bands together (7680 at 1280 x 1024), u32 its height; a capture of another size than the run's (`--vof`) is refused |
| +88 .. +128 | u64 each section's offset: raster.asm's range, its arrays (texture memory, the open image's pixels, the DG2's SRAM: a section each, one after another), the display tables, the frame buffer (every plane, `vk_dump_fb`'s layout), the copy buffer, the words |
| +136 | u64 where it was taken: gfxview's stream record, or the emulator's `-g` trace position (`mpg_trace_pos`, -1 without a trace) |
| +144 | u64 the words' records, written at the end (0 while a capture is open: then the file's end says) |

The words are `getest -r`'s records ("`.rast` format"):
`0x0D000000 | reg << 16 | bits 47:32`, then bits 31:0, a Triangle Bus word; `0x0F000000 | VC
address`, value, a VC write (a GE's 0x41 / 0x42 pair as one). So `rerast` and the other `.rast`
tools read the tail as a `.rast`.

Sizes: about 78 MB of state at 1280 x 1024 (frame buffer 62.9, copy buffer 10.5, `raster.asm` 4.5,
tables 0.15), 112 MB at 1600 x 1200 (measured 2026-12-09), then 8 bytes a word.

### How a capture works

**The request.** The same route as `shot N`: `drive.py` posts a window message (`WM_APP + 1000 +
code`: n for `capture n`, 1000 for `capture stop`, 2000 + n for `state n`; `shot` uses below 1000);
the window thread sets `g_vk_cap`; `gfx_frame` hands it to `capreq` ("`gfx_tick` and `gfx_frame`"),
which names the file `PREFIX_nnn.rcap` and calls `cap_start` or `cap_state` (nothing without `-K`).
When IRIX loads a video format of another size while a capture is open, the capture ends there
(`disp_format`, [window.md](window.md#irixs-screen-in-another-size)): its state is a frame buffer of
the size before.

**Why there is a safe point.** `gfx_frame` runs between the GEs' blocks and the raster stage's words
(host/b2r.asm): on the pipe thread between batches, after the batch's sends are merged
([re-threads.md](re-threads.md#the-ges-on-workers)), or on the CPUs' thread. A CP may be in the
middle of a handler, and a GEF may hold half a store, but neither matters: what is captured is the
words after the GEF. An image span may be half delivered, and `raster.asm` copes with that
(`vk_draw` happens mid-span whenever the draw list fills, and the image state is part of the copy).
The draws pending are drawn first (`vk_fb_out`), so the draw list is empty and isn't saved.

**The state:**

| What | How it's got |
|---|---|
| Frame buffer: both colour buffers, depth, stencil, clip IDs, accumulation buffer | `vk_fb_out(0)`: the whole image to the host, the GPU waited for, as for `-F` |
| Copy buffer (what the last Snap kept) | `vk_fb_out(1)` |
| Display tables: gamma, colormap, DIDs, cursor, PDID, IMP | `disp_master` (`vk_lut`), a copy |
| The rest of `raster.asm`: registers (`rword`), passthroughs kept, the plane table, glyph rows, texture memory (`g_texw`), image and texture state, DG2 SRAM | a copy of its part of the pipe's state ([re.md](re.md#a-pipes-state)): a range of `pipe_t` between two labels and three arrays (`g_raster_state` lists both), leaving out the draw list |

Things in that copy that can't be restored as bytes (`raster_state_fix`):
- **Pointers into `rb`** (`snap_ptr`, `rc_ptr`): cleared, with `rc_ok` = 0, so a host read fetches
  again.
- **Function pointers** (`g_raster_readback`, `g_gef_word`) and the viewer's `g_raster_verbose`:
  outside the ranges, so `gfxview` keeps its own.
- **The decoded textures** (`tex_ctab`, the GPU's TEXR): forgotten, so the first use decodes from
  `g_texw` (`tex_cgen` != `tex_gen`).
- **The words texture copies made on the GPU** (TMEM): not carried; `tex_own` is cleared, and a copy
  under way is dropped.
- **The DG2 read-back state** sits outside the copied range and arrays
  ([re-display.md](re-display.md)): nothing the display shows depends on it.

**The build check.** The file holds raster.asm's layout (`g_raster_state`: the sizes of the range
and the arrays and the offsets of labels through the range), not a PDB's identity: raster.asm is
assembled once and linked into every emulator and `gfxview`, so their PDBs differ while the layout
is the same. A rebuild that keeps the layout keeps its captures; a different assembly time is only
logged ("capture: from another assembly of raster.asm, same layout: loading").

**The words.** `g_gef_word` already goes through a pointer, so capture costs nothing while it's off:
starting it points `g_gef_word` at `cap_word`, which writes a record and goes on to `raster_word`;
stopping restores it. With the GEs on worker threads, the merge's replay and the output bus's
drains (`bus_drain`, `bus_flush`) read `g_gef_word` at each word too. `gfxview` sends its own
word records through `g_gef_word` too, so `gfxview X
-C CAP -K K` writes a capture exactly as the emulator would. VC writes have two doors, the CPU's
(`gfx_vc`, VCWRITE) and the GE's (`gfx_mpg_vc`), and their callers in `sys/mpg.asm` call `cap_vc` /
`cap_mpg_vc` first while `g_cap_on` (`gfx_vc`'s own display-list calls aren't a door: they are
replayed from the SRAM's words). Records go into a 16 MiB buffer, written when it fills, on the
caller's thread, as `-g`'s trace is.

**Restoring** (`gfxview FILE.rcap`, `cap_load`): read the header, check the layout, `vk_init`,
restore the tables and `raster.asm`'s state, then copy the frame buffer and copy buffer in
(`vk_fb_in`: `vkCmdCopyBufferToImage`, whole images, from `rb`, which has `TRANSFER_SRC`; both
images have `TRANSFER_DST`). That copy is the one Vulkan copy into an image; by the GPU safety rules
it ran offline in `gfxview` under validation first ("Validation").

### What a capture can't show

- It doesn't show why the words were wrong: it starts at the raster stage. (Saving the CP and the
  GEs too, `cp_t` and eight `ge_t` with their DRAM, 17 MB, would let `getest -r` and `tracescan`
  start from it: not built.)
- It doesn't go through `rerast`: copying `raster.asm`'s state is exact by construction, but only
  `gfxview` can load it, so a captured window can't be compared with the model. A bug that needs the
  model uses `-g`.
- It doesn't survive a change of raster.asm's layout: a capture is for the build that made it.
  Long-lived test material stays as traces.
- The words that texture copies made on the GPU aren't carried: after a restore they read as the
  GEs' stand-ins until the next copy.

`-g FILE`, the trace of everything from boot, stays for what a capture doesn't reach: a bug in the
CP or a GE, or one that needs the model. A trace that doesn't start at boot can't be replayed,
because the GEs' state lives only in the stream.

## Building the shaders

[build.ps1:140-166](../build.ps1#L140):

- [gfx/layout.py](../gfx/layout.py) writes `build\gfx\layout.inc` and `layout.glsl` first, from one
  table: the layouts the assembly and the shaders share (the frame buffer image's bands, the bins
  buffer, the display tables, the draw list's records). gfx.inc includes the first and the shaders
  the second, both found through `build\gfx`.
- Every `gfx\shaders\*.comp` is compiled by [gfx/shrink.py](../gfx/shrink.py) to
  `build\gfx\<name>.spv`, and `gl.vert` / `gl.frag` to `gl_vert.spv` / `gl_frag.spv`, all nine at
  once: 299 KB in all, 307 KB with the interface's two. It takes the Vulkan SDK's `glslc -O0
  --target-env=vulkan1.3` (`-I build\gfx`), which leaves every function a function, and makes the
  module small itself ([below](#small-shaders)). The SDK's path is `$env:VULKAN_SDK`, else the one
  at the top of build.ps1.
- `vk.asm` `incbin`s all nine (`raster`, `present`, `bin`, `texdec`, `edgerun`, `tcopy`,
  `resolve`, `gl_vert`, `gl_frag`), found through `-I build\gfx\`; what differs between the
  pipelines made from one is its specialization constants ([Specialized
  pipelines](#specialized-pipelines)). The gfx modules are assembled once, independent of the board.

- The driver compiles the pipelines at the first run with new shaders, or with a frame buffer size
  not used before: `gfxview`'s first run took 6 s on the development machine under the validation
  layer, the next ones 0.9 s (2026-12-10). It keeps what it compiled on disk (INFERRED from those
  times). The validation layer checks a shader with specialization constants again for every
  pipeline made from it, 30-40 ms each.
- `b2r.exe` links all gfx modules with `user32.lib` and `dwmapi.lib`, and loads `vulkan-1.dll`
  itself before it draws ([gfx/vkload.asm](../gfx/vkload.asm)). Without `-G` it isn't needed; with
  it a missing one is said in the log and a message box
  ([system.md](system.md#33-start-up-sequence)), and so is one that is too old to have all the
  functions. `gfxview.exe` needs it to start.
- `getest.exe` links `raster.asm` without `vk.asm`, using stub `vk_draw` / `vk_lut` / `g_vk_dirty`
  ([gfx/test/getest.asm:650](../gfx/test/getest.asm#L650)).

### Small shaders

`glslc -O` puts every function into each place that calls it. raster.comp became 268 KB that way,
and the shaders were a third of the program (702 KB of 2,032, 2026-12-28). A graphics driver's
compiler does the same by itself, so the file needn't have it done:
[gfx/shrink.py](../gfx/shrink.py) keeps the functions, marked `Inline`, which asks the driver to put
them in their places, and tidies up the rest. The eleven shaders are 307 KB.
Nothing is packed: Vulkan gets the module as it lies in the program.

What the passes do, in their order, with what each is worth of the 395 KB saved (measured by leaving
it out; the rest is what `Inline` functions and `OPT` do together):

| pass | what | KB |
|---|---|---|
| `by_value` | a function is given its parameters' values, not places in memory that the caller fills first | 74 |
| `inline` | a function called once, or smaller than its call, goes into its place after all | 11 |
| (`OPT`) | spirv-opt's own passes, all that `-O` has but putting functions into their places | |
| `casts`, `fields`, `nots`, `vectors` | the same value by fewer instructions: conversions between int and uint, shift and mask as one bit-field extract, an inverted condition as the branch's other way, vectors built from parts of one | 4 for `casts`, 1 or 2 each |
| `eager` | an if with up to six simple instructions becomes a selection between two values | 14 |
| `direct` | a branch to an empty block goes on to where that leads | 1 |
| `outline` | an expression that stands in several places becomes a function of what differs | 16 |

- **Checked** by [tools/re/spvsame.py](../tools/re/spvsame.py): it translates both versions of a
  shader to C++, runs them on the same made-up buffers, images and constants, and compares what they
  write bit for bit; it also says which blocks were reached. Over a hundred million runs of the
  eleven: no difference (2026-12-29). The regression's drawing checks, with the shaders run on the
  CPU, gave what they gave before.
- **As fast on a graphics card.** The driver gets functions to put in place where it had them in
  place, and selections where it had small branches. 15 recorded streams took 0.978 of the GPU's
  time they had taken with the shaders before (0.945 to 1.003), and each frame buffer was the same
  to the bit (MEASURED 2026-12-29 on an RTX PRO 6000; [perf-ledger.md](perf-ledger.md) section 39).
  On other makers' cards the two haven't been timed.
- A shader's push constants keep their places (`Offset`), but members that nothing reads are gone
  from the module: a tool that translates a shader has to go by the offsets.
- Loops with constant bounds stay loops, with the hint `Unroll` for the driver. Unrolling them in
  the file would cost 45 KB.

### Other graphics cards

Each graphics card's driver compiles the shaders for itself. So far that is NVIDIA's, and AMD's for
the Radeon that is part of a Ryzen 9 9950X3D (driver of April 2026, two compute units, subgroups of
64 where the NVIDIA card has 32). On it, on 2026-12-31 and under the validation layer:

- venice JIT's pictures of 12 recorded sessions were the reference model's, pixel for pixel and in
  every plane;
- venice HLE's of four were the model's too, and four others' had only differences of the known
  kinds (edges, ties in depth: [re-hle.md](re-hle.md#known-differences-from-the-jit)), at most 210
  visible pixels in a colour buffer;
- an Onyx with four R10000s and IRIX 6.5.22 came up to its desktop in a window, with gr_osview and
  SGI's demo atlantis.

The chip has no 16 samples a pixel, so `gl_msok` is 0 and multisampled records are drawn a fragment
a pixel, as with `gfxview -M`. That path and the regression's drawing tests haven't been tried on
it. Its driver makes the interface's pipeline too, which hasn't drawn there yet. Intel's cards
haven't been tried at all.

**A valid shader can still stop a driver's compiler.** The one from AMD crashed (an access violation
in `amdvlk64.dll`, while the pipeline was made; the validation layer had nothing to say) on one
expression in raster.comp's `acc`: a 64-bit number clamped to 16 bits, made an int, and masked with
0xFFFF for `imageStore`. In any other form that line compiles (CONFIRMED by leaving out the rest of
the shader piece by piece). So the number is made an int first, which its range allows. For a new or
changed shader:

- a 64-bit number is made a 32-bit one as soon as its range allows, and not after the last
  operation;
- a change that is there only for a compiler has a comment that says so, and `spvsame.py` shows that
  the shader does the same as before;
- a new shader runs on another maker's card before a release, where there is one.

## GPU safety

An unclipped copy for a host read once hung the whole machine (2026-11-02). The rules since:
- every loop in the shaders is bounded by data the CPU has already clipped;
- every copy region is clipped to its image (`vk_read_fb` refuses a rectangle not wholly inside);
- a job ends with the guest's frame, in the emulator and in gfxview, since Windows ends one of more
  than two seconds and resets the driver for every program ([When the driver
  stops](#when-the-driver-stops));
- new passes run in gfxview under validation, with synchronisation validation and BREAK, before
  any live run ("Validation").

## Validation

The Khronos validation layer is turned on without code changes, through the loader's environment
(SDK 1.4.363.0; bash syntax):

    export VK_LOADER_LAYERS_ENABLE='*khronos_validation'
    export VK_KHRONOS_VALIDATION_DEBUG_ACTION=VK_DBG_LAYER_ACTION_LOG_MSG,VK_DBG_LAYER_ACTION_BREAK
    export VK_KHRONOS_VALIDATION_LOG_FILENAME='C:\path\to\vvl.log'
    export VK_KHRONOS_VALIDATION_REPORT_FLAGS=error,warn
    export VK_KHRONOS_VALIDATION_VALIDATE_SYNC=true

`tools/perf/run.sh` sets the same with `PERF_VVL=1`, and the regression
([tools/re/inproc.py](../tools/re/inproc.py)) for everything it draws. BREAK makes the first error
end the process (DebugBreak with no debugger; in the regression, all its drawing) before the call
reaches the driver; an empty log means none.

**Without a graphics card.** What a window does (its size, its swapchain, what is drawn where in it)
can be checked with no card and nothing on the screen: Khronos' own loader and validation layer take a
driver of the project's own that draws nothing, only notes what goes to each window
(build/headless/nullicd, not in git; `VK_DRIVER_FILES` names it), and B2R runs on
a Windows desktop of its own that nobody sees. Its test drags, maximises and closes that window as a
person does, and looks in the driver's notes for the picture that has to be there. The loader ignores
`VK_DRIVER_FILES` in a process with administrator's rights (its documentation says so), so the test
looks each time that no card's driver is loaded. A second driver beside it carries out the compute
shaders and venice HLE's GL records on the processor, so that gfxview makes whole pictures with no
card: the injected probes come out as on a card, but for a colour's last steps here and there. It
has one sample a pixel only.

New Vulkan commands are run under the layer first, in `gfxview` offline and then live: an unclipped
copy region once hung the host (2026-11-02, [re/demos.md](re/demos.md) issue 8). Found and fixed this
way: `fb_img` and the copy buffer lacked TRANSFER_SRC for the copies out of them, and `vk_present`
reused one render-done semaphore for every swapchain image (now one per image, `win_t.done`).

**A fault is looked for in B2R's own code before the driver is suspected** (Ty, 2026-11-03): in the
use of the Vulkan and GLSL memory model (`coherent`, barriers, availability and visibility), the
synchronisation, the stack's alignment, the bounds. Twice the driver had been suspected and the
fault was B2R's: images without `coherent`
("The GPU: batches, each pixel owned by one invocation"), and a crash inside the driver
from a stack that wasn't aligned. "Driver bug" is written only with evidence, and as a GUESS.

## Open questions

- **What a change of the host's display mode does** to a swapchain isn't known.
- **`WM_CLOSE` doesn't destroy the window;** the UI thread's loop only ends with the process.
- **A device that is lost isn't made anew,** and a job of a program that never swaps its buffers can
  get long on a small graphics chip ([ideas.md](ideas.md#drawing)).
- **How far behind the screen runs** when the swapchain queues ([Above 60 Hz](#above-60-hz)).

## Sources

- [gfx/vk.asm](../gfx/vk.asm): Vulkan, drawing, presenting, dumps (its header is the overview).
- [gfx/screen.asm](../gfx/screen.asm), [gfx/screen.inc](../gfx/screen.inc): the windows, which
  display is where in them, when one is presented.
- [gfx/shaders/edgerun.comp](../gfx/shaders/edgerun.comp),
  [gfx/shaders/bin.comp](../gfx/shaders/bin.comp),
  [gfx/shaders/raster.comp](../gfx/shaders/raster.comp),
  [gfx/shaders/texdec.comp](../gfx/shaders/texdec.comp),
  [gfx/shaders/present.comp](../gfx/shaders/present.comp),
  [gfx/shaders/tcopy.comp](../gfx/shaders/tcopy.comp),
  [gfx/shaders/resolve.comp](../gfx/shaders/resolve.comp): the seven compute shaders, with
  [gfx/shaders/bins.glsl](../gfx/shaders/bins.glsl), [edge.glsl](../gfx/shaders/edge.glsl),
  [ms.glsl](../gfx/shaders/ms.glsl) and [tex.glsl](../gfx/shaders/tex.glsl) shared among them;
  [gl.vert](../gfx/shaders/gl.vert) and [gl.frag](../gfx/shaders/gl.frag), the GL pipeline's;
  [frag.glsl](../gfx/shaders/frag.glsl), the fragment stage raster.comp and gl.frag share; and
  build/gfx/layout.glsl, the records' and the buffers' layouts, which
  [gfx/layout.py](../gfx/layout.py) writes.
- [gfx/vkthread.asm](../gfx/vkthread.asm): Vulkan on a thread of its own (`-2`).
- [gfx/gfxview.asm](../gfx/gfxview.asm): `gfxview.exe`.
- [gfx/gfx.inc](../gfx/gfx.inc): the draw list, display table layout, module interfaces.
- [build.ps1](../build.ps1): shader compilation and linking.
- [host/b2r.asm](../host/b2r.asm): `gfx_tick`, `gfx_frame`, `gfx_rates`, `pace`, `shot`,
  init and exit.
- SGI's names for the GE's output stores (`GEF_OUTREGS_DST_PG`, `MPG_VCBUS`, `MPG_VCBUS_FIFO`):
  IRIX 6.0 `gl_dev`'s `usr/include/VENICE/ge_gef.h` and `ge_mpg.h` (copies in
  `build/re/ucode_versions/include_VENICE_1101386936/`, not in git).

Related: [re.md](re.md), [re-raster.md](re-raster.md) (what the draw list contains),
[re-display.md](re-display.md) (what `present.comp` composes), [re-gef.md](re-gef.md) (the
conversion `gfxview` runs), [re-hle.md](re-hle.md) (the GL records), [input.md](input.md) (the
window's input side: capture, raw mouse, keyboard hook, the input rings and scripted messages, all
in `screen.asm` but documented there), [re-pipes.md](re-pipes.md) (two pipes),
[system.md](system.md) (the run loop), [tools.md](tools.md).
