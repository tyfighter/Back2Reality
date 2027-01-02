;
; vk.asm - Vulkan: the frame buffer, drawing the draw list, presenting
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Compute shaders, but for venice HLE's GL records (gl_run): gfx/raster.asm makes one draw-list
;  record per primitive, and the GPU finds and draws its pixels (docs/re-renderer.md "How a
;  list is drawn"):
;
;    fb       rgba16ui storage image, FB_BANDS bands of w x h pixels side by side (g_recfg's: 1280
;             x 1024, or a larger video format's; the shaders' FB_W and FB_H, spec_set): the
;             frame buffer, 12-bit colour
;             as integers, raster coordinates (row 0 = bottom); colour buffer 0 at x, buffer 1 at
;             x + w (the pixel's words 4-6 and 7-9), the depth at x + 2 w (words 10-11: bits
;             15:0 in R, 31:16 in G) with the stencil in its B (word 12), the accumulation buffer
;             at x + 3 w (R, G, B signed, or a 24-bit buffer's low 12 bits), a 24-bit one's
;             high 12 bits at x + 4 w and the plane words at x + 5 w (R word 3, G word 2, B
;             word 0's bits 13:10 and 2:0: gfx.inc, gfx/shaders/raster.comp)
;    disp     w x h rgba8 storage image: what the display shows (gamma applied, row 0 = top),
;             the video format's active area (g_vof_w x g_vof_h) at its top left
;    cb       w x h rgba16ui storage image: the copy buffer (a readback's pixels, for copies)
;    draw     storage buffer the host writes, in the GPU's own memory where the host can map it:
;             NSLOT frame slots of SLOT_BYTES each, every dispatch's entries (gfx.inc draw_t) and
;             texture download copied into its slot's region
;    lut      host-visible storage buffer: NSLOT copies of the display tables, 4096 gamma entries
;             (12-bit -> 8-bit R, G and B in one word: the DAC's), then the DG2's (gfx.inc:
;             colormap, display IDs, cursor, PDID, IMP).  The emulator writes its own copy in ordinary memory (vk_lut: disp_master); a
;             present takes it into its slot's copy as it is recorded (disp_update), so a present
;             still in flight shows the display as it was then.  With present.comp reading the
;             one copy the emulator writes, a swap the guest made after a present was recorded
;             but before it ran showed the buffer being drawn: the flicker Ty saw in ideas
;    rb       host-visible buffer: disp read back for -W, the frame buffer for -F, a rectangle of
;             the frame buffer or of cb for a host read (vk_read_fb)
;    bins     device-local storage buffer (bins.glsl): bin.comp's tile masks, flags and list,
;             raster.comp's indirect dispatch, the textures (texdec.comp), and texture memory's
;             words that texture copies made (tcopy.comp; TMEM)
;
;    vk_draw     records the pending entries into the open slot (no submit), a batch at a time:
;                edgerun.comp if it has Edge records, bin.comp, raster.comp over the tiles marked;
;                venice HLE's GL records in render passes (gl_run: gl.vert and gl.frag, and
;                resolve.comp after a multisampled one)
;    vk_tex      records texdec.comp: a texture download into the texture, in order with the draws
;    vk_tcopy    records tcopy.comp: a texture copy's words from the frame buffer into texture
;                memory on the GPU, in order with the draws (raster.asm tc_flush); the pixels stay
;                on the GPU
;    vk_read_tm  texture memory as the GPU has it, on the host, the GPU waited for (gfxview -X only)
;    vk_present  present.comp (fb -> lut -> disp: disp_update), then win_show: the displays in the
;                pipe's window blitted to a swapchain image of its, the slot submitted, the image
;                presented
;    vk_show     win_show alone (a window of two displays, its present put off: gfx/screen.asm)
;    vk_read_fb  a clipped rectangle of fb or cb on the host, the GPU waited for (a host read;
;                raster.asm serves what it can from the last one: raster_snap_pixel)
;    vk_finish   at exit: the GPU idle, the host reads' cost and the presents' pacing logged
;
;  The windows are gfx/screen.asm's: which displays each shows, where they are in its picture (win_t:
;  screen.inc), and how large that is in the window (scr_fit).  This file makes each one's surface
;  and swapchain (vk_init, make_swapchain) and draws the displays into its images, scaled where the
;  picture's size and the window's differ (win_draw).  A swapchain has one size for good, so a window
;  that has got another size, or has been minimised, gets another swapchain at its next present
;  (win_t.stale: swap_again).
;
;  IRIX can load a video format of another size while it runs (sys/mpg.asm vof_loaded).  disp_format
;  then makes anew what goes by the display's size or the frame buffer's, the queue idle, and the
;  windows are told (screen.asm scr_sized).  Since 2026-12-27; until then a pipe had for good the
;  format it started with.
;
;  What the pipes share and what each has: the instance, the device, its one queue and the windows'
;  swapchains are made once (vk_init); the rest, from the frame buffer to the frame slots, is each
;  pipe's (vk_pipe).  With two pipes, each one's drawing and presenting is done by a thread of its
;  own, and Vulkan has one thread at a time use a queue or a swapchain: queue_lock is held around
;  each vkQueueSubmit and vkQueuePresentKHR (and while a window gets another swapchain, the queue
;  waited for: swap_again; and while a pipe's display changes its size: disp_format), and show_lock
;  through the present of a window that both pipes' displays are in, and that change.  (A pipe's
;  command buffers, fences and the rest are its threads' alone.)  A present of such a window reads
;  the other pipe's disp, which that pipe's thread writes (present.comp): no hazard, as they are on
;  one queue, in the order submitted, and each submission starts with a full barrier.
;
;  Who presents: host/b2r.asm gfx_frame (the pipe's thread with -H; with -2 its Vulkan calls
;  go to the pipe's Vulkan thread, gfx/vkthread.asm): at once when the guest has swapped (g_swaps),
;  unless a swap's present went out under 3/4 of a refresh ago, else once a refresh of the
;  window's monitor when something changed (gfx_tick's comment has the rules and why); gfxview
;  after its stream, then every 16 ms.  pr_begin, pr_end and vk_tick_note gather the statistics
;  vk_finish logs: how the guest's frames reach the screen.
;
;  Frames in flight (NSLOT): each slot has its own command buffer, fence, acquire semaphore,
;  region of the draw buffer and copy of the display tables.  vk_draw only records; a slot is
;  submitted by a present, when its region is full, or by a read the CPU waits for (a host read,
;  a dump), which waits on that slot's fence alone.  Opening a slot waits only for that slot's
;  previous submission, so the emulator runs up to NSLOT - 1 submissions ahead of the GPU.
;  (Submitting every vk_draw and having the next wait for it stops the emulator for every draw:
;  docs/re-renderer.md.)  Each command buffer starts with a full memory barrier, and each
;  dispatch is followed by one, so everything is ordered as recorded.
;
;  The gamma table is the DG2's RGB DAC's primary RAM, which the guest loads over the VC bus
;  (raster.asm gfx_vc): 1024 entries of 0x00BBGGRR, entry i the display table's words 4 i .. 4 i
;  + 3, one for each 12-bit value it stands for.  Until the guest loads it, fill_lut puts there
;  the table the PROM and IRIX load (5.3 and 6.2 alike, docs/re-display.md "Gamma"),
;      entry i = floor(255 * (i / 1023) ** (1 / 1.7) + 0.5) in each channel,
;  with the power through x87 (2 ** (log2(x) / 1.7)), as tools/re/repipe/raster.c computes it.
;
;  Vulkan structures are written field by field into a scratch area, with offsets from
;  vulkan_core.h (x64 layout).  vulkan-1.dll exports the core and the WSI functions, so they are
;  called by their names: in b2r.exe through gfx/vkload.asm's table, whose list a new one joins.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "pstat.inc"
%include "screen.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern pstat_present, pstat_made                  ; (gfx/pstat.asm)
PIPE_EXTERN g_pps
PIPE_EXTERN g_vt_on, vt_tid, vx_src, vx_n, vx_disp, vx_swaps ; (gfx/vkthread.asm: Vulkan's thread)
extern vt_post_draw, vt_post_tex, vt_post_present, vt_post_read, vt_post_dump_bmp, vt_post_dump_fb
extern vt_post_fb_out, vt_post_fb_in, vt_post_tcopy, vt_post_read_tm, vt_post_show
extern vt_post_format, g_vk_none, vt_none
extern os_thread                                  ; (sys/osutil.asm)
PIPE_EXTERN g_draw_cur, g_draw_n                  ; (gfx/raster.asm: the draw list, the entries in it,
PIPE_EXTERN g_draw_batch                          ; lists sent, for its fog records)

; VT_ROUTE post: with Vulkan on a thread of its own (gfx/vkthread.asm), a call from any other
; thread goes to post, with its arguments as they came (a tail jump); on that thread, or without
; it, the call runs here.
%macro VT_ROUTE 1
  cmp dword [g_vt_on], 0
  je %%here
  mov eax, [gs:0x48]                              ; this thread's id (the TEB's ClientId)
  cmp eax, [vt_tid]
  jne %1
%%here:
%endmacro
extern GetModuleHandleA, CloseHandle, IsIconic
extern AcquireSRWLockExclusive, ReleaseSRWLockExclusive
extern os_create, os_write                        ; (sys/osutil.asm)
extern g_windows, g_nwindows, scr_gate, g_cur_hosted, scr_fit   ; (gfx/screen.asm: the windows)
PIPE_EXTERN scr_win, scr_x, scr_y, scr_asked
PIPE_EXTERN g_cap_on                              ; (gfx/capture.asm: a capture is open)
extern cap_stop
PIPE_EXTERN g_pipe_no                             ; (gfx/pipes.asm)
extern vkCreateInstance, vkEnumeratePhysicalDevices, vkGetPhysicalDeviceProperties
extern vkGetPhysicalDeviceQueueFamilyProperties, vkGetPhysicalDeviceMemoryProperties
extern vkCreateDevice, vkGetDeviceQueue, vkCreateWin32SurfaceKHR
extern vkGetPhysicalDeviceSurfaceSupportKHR, vkGetPhysicalDeviceSurfaceCapabilitiesKHR
extern vkGetPhysicalDeviceSurfacePresentModesKHR
extern vkDestroyImage, vkDestroyImageView, vkDestroyBuffer, vkFreeMemory
extern vkDestroyPipeline, vkDestroyFramebuffer, vkDestroyShaderModule
extern vkCreateSwapchainKHR, vkGetSwapchainImagesKHR, vkAcquireNextImageKHR, vkQueuePresentKHR
extern vkDestroySwapchainKHR, vkDestroySurfaceKHR, vkQueueWaitIdle
extern vkCreateImage, vkGetImageMemoryRequirements, vkAllocateMemory, vkBindImageMemory
extern vkCreateImageView, vkCreateBuffer, vkGetBufferMemoryRequirements, vkBindBufferMemory
extern vkMapMemory, vkCreateShaderModule, vkCreateDescriptorSetLayout, vkCreatePipelineLayout
extern vkCreateComputePipelines, vkCreateDescriptorPool, vkAllocateDescriptorSets
extern vkUpdateDescriptorSets, vkCreateCommandPool, vkAllocateCommandBuffers, vkCreateFence
extern vkCreateSemaphore, vkWaitForFences, vkResetFences, vkBeginCommandBuffer
extern vkEndCommandBuffer, vkQueueSubmit, vkCmdPipelineBarrier, vkCmdBindPipeline
extern vkCmdBindDescriptorSets, vkCmdPushConstants, vkCmdDispatch, vkCmdBlitImage
extern vkCmdCopyImageToBuffer, vkCmdClearColorImage, vkDeviceWaitIdle, vkResetCommandBuffer
extern vkCmdFillBuffer, vkCmdDispatchIndirect, vkCmdCopyBufferToImage, vkCmdCopyBuffer
extern vkGetPhysicalDeviceFeatures, vkGetPhysicalDeviceFeatures2, vkEnumerateDeviceExtensionProperties
extern vkCreateRenderPass, vkCreateFramebuffer, vkCreateGraphicsPipelines, vkCmdBeginRenderPass
extern vkCmdEndRenderPass, vkCmdDraw, vkCmdSetViewport, vkCmdSetScissor
extern vkCmdSetCullMode, vkGetDeviceProcAddr, vkGetPhysicalDeviceProperties2
extern vkCreateQueryPool, vkCmdResetQueryPool, vkCmdWriteTimestamp, vkGetQueryPoolResults
extern log_str, log_hex32, log_nl, log_dec
extern QueryPerformanceCounter, QueryPerformanceFrequency
PIPE_EXTERN g_snap_reads, g_snap_hits, g_swaps    ; (gfx/raster.asm)
extern tex_texels                                 ; (gfx/raster.asm: a GL record's texture's chain)

global vk_tex, vk_read_fb, g_rb_gen, g_retraces, vk_tick_note, vk_fb_out, vk_fb_in, vk_tcopy, vk_read_tm
global vk_choose, vk_init, vk_pipe, vk_draw, vk_present, vk_show, vk_finish
global vk_dump_bmp, vk_dump_fb, vk_dump_win, disp_format, g_vk_pixels
global vk_lut, g_vk_dirty, g_vk_nowin, g_vk_times, g_vk_ms1, g_vk_shot, g_vk_cap, g_vk_told, g_gl_ok
global g_vk_bad
global vk_dev, vk_dev_end, vk_obj_end            ; (tools/re/inproc.py)
PIPE_EXTERN g_vof_w, g_vof_h, g_vof_fx, g_vof_fy, g_vof_hz   ; (gfx/vof.asm)
PIPE_EXTERN g_mss_w, g_mss_h, g_mss_n, g_recfg
extern vof_set, scr_place, scr_sized              ; (disp_format: gfx/vof.asm, screen.asm)

; ── Vulkan constants (vulkan_core.h) ────────────────────────────────────────────────────────────
ST_APPLICATION_INFO     equ 0
ST_INSTANCE_CI          equ 1
ST_DEVICE_QUEUE_CI      equ 2
ST_DEVICE_CI            equ 3
ST_SUBMIT_INFO          equ 4
ST_MEMORY_AI            equ 5
ST_FENCE_CI             equ 8
ST_SEMAPHORE_CI         equ 9
ST_QUERY_POOL_CI        equ 11
ST_BUFFER_CI            equ 12
ST_IMAGE_CI             equ 14
ST_IMAGE_VIEW_CI        equ 15
ST_SHADER_MODULE_CI     equ 16
ST_PIPELINE_STAGE_CI    equ 18
ST_COMPUTE_PIPELINE_CI  equ 29
ST_PIPELINE_LAYOUT_CI   equ 30
ST_DSL_CI               equ 32
ST_DPOOL_CI             equ 33
ST_DSET_AI              equ 34
ST_WRITE_DSET           equ 35
ST_CMDPOOL_CI           equ 39
ST_CMDBUF_AI            equ 40
ST_CMDBUF_BI            equ 42
ST_IMAGE_BARRIER        equ 45
ST_MEMORY_BARRIER       equ 46
ST_SWAPCHAIN_CI         equ 1000001000
ST_PRESENT_INFO         equ 1000001001
ST_WIN32_SURFACE_CI     equ 1000009000

FMT_R16G16B16A16_UINT   equ 95
FMT_R8G8B8A8_UNORM      equ 37
FMT_B8G8R8A8_UNORM      equ 44
LAYOUT_UNDEFINED        equ 0
LAYOUT_GENERAL          equ 1
LAYOUT_TRANSFER_DST     equ 7
LAYOUT_PRESENT_SRC      equ 1000001002
USAGE_TRANSFER_SRC      equ 1
USAGE_TRANSFER_DST      equ 2
USAGE_STORAGE           equ 8
BUF_USAGE_TRANSFER_SRC  equ 1
BUF_USAGE_TRANSFER_DST  equ 2
BUF_USAGE_STORAGE       equ 0x20
BUF_USAGE_INDIRECT      equ 0x100
PS_DRAW_INDIRECT        equ 0x2
MEM_DEVICE_LOCAL        equ 1
MEM_HOST_VISIBLE        equ 2
MEM_HOST_COHERENT       equ 4
MEM_HOST_CACHED         equ 8
DESC_STORAGE_IMAGE      equ 3
DESC_STORAGE_BUFFER     equ 7
STAGE_COMPUTE           equ 0x20
STAGE_VERTEX            equ 0x1
STAGE_FRAGMENT          equ 0x10
ST_GRAPHICS_PIPELINE_CI equ 28
ST_VERTEX_INPUT_CI      equ 19
ST_INPUT_ASSEMBLY_CI    equ 20
ST_VIEWPORT_CI          equ 22
ST_RASTER_CI            equ 23
ST_MULTISAMPLE_CI       equ 24
ST_DYNAMIC_CI           equ 27
ST_FRAMEBUFFER_CI       equ 37
ST_RENDER_PASS_CI       equ 38
ST_RP_BEGIN             equ 43
ST_PHYS_FEATURES2       equ 1000059000
ST_PHYS_PROPERTIES2     equ 1000059001
ST_ILK_FEATURES         equ 1000251000         ; VkPhysicalDeviceFragmentShaderInterlockFeaturesEXT
ST_SL_INFO              equ 1000143000         ; VkSampleLocationsInfoEXT
ST_SL_STATE             equ 1000143002         ; VkPipelineSampleLocationsStateCreateInfoEXT
ST_SL_PROPERTIES        equ 1000143003         ; VkPhysicalDeviceSampleLocationsPropertiesEXT
DYN_VIEWPORT            equ 0                   ; VkDynamicState
DYN_SCISSOR             equ 1
DYN_SAMPLE_LOCATIONS    equ 1000143000
DYN_CULL_MODE           equ 1000267000
CULL_FRONT              equ 1                   ; VkCullModeFlagBits
CULL_BACK               equ 2
EXT_MAX                 equ 512                 ; device extensions gl_caps looks through
PS_TRANSFER             equ 0x1000
PS_ALL_COMMANDS         equ 0x10000
PS_HOST                 equ 0x4000
ACCESS_TRANSFER_WRITE   equ 0x1000
ACCESS_HOST_READ        equ 0x2000
ACCESS_MEMORY_READ      equ 0x8000
ACCESS_MEMORY_WRITE     equ 0x10000
PRESENT_MAILBOX         equ 1
PRESENT_FIFO            equ 2
QUEUE_GRAPHICS          equ 1
QUEUE_COMPUTE           equ 2
API_1_3                 equ (1 << 22) | (3 << 12)
CARDS_MOST              equ 16                  ; the graphics cards looked at (vk_choose)

GAMMA_LUT               equ 4096
NSLOT                   equ 3                   ; frames in flight (the header)
SLOT_BYTES              equ 32 << 20            ; a slot's region of the draw buffer: its
                                                ; dispatches' entries and textures
VK_NOT_READY            equ 1
VK_TIMEOUT              equ 2
VK_SUBOPTIMAL           equ 1000001003          ; (_KHR: a swapchain its window has changed under)
VK_OUT_OF_DATE          equ -1000001004         ; (VK_ERROR_OUT_OF_DATE_KHR: one that can't be used)
VK_SURFACE_LOST         equ -1000000000         ; (VK_ERROR_SURFACE_LOST_KHR: nor its window's surface)
VK_DEVICE_LOST          equ -4
FENCE_NS                equ 2000000000          ; wait_fence: log after this long, then go on waiting,
LOST_WAITS              equ 15                  ;   but not more often than this
; The GPU's time in each kind of pass (g_vk_times: ts_mark): a slot's timestamps at most, and
; the kinds (TK_PRESENT and those up to TK_GL in the order of the pipelines' handles, pipe_present on)
TS_MAX                  equ 4096
TK_BEGIN                equ 0                   ; (a command buffer's start: nothing before it)
TK_RASTER               equ 1
TK_PRESENT              equ 2
TK_GL                   equ 7                   ; gl_run's render passes
TK_RESOLVE              equ 8                   ; what follows its multisampled ones (gl_end)
TK_OTHER                equ 9                   ; what comes after the last pass: copies, the blit
TK_N                    equ 10
; (BATCH, entries a bin.comp / raster.comp pass takes, NTILES, BINS_WORDS, the bins buffer's
; words, and TMEM, texture memory's place in it: layout.inc)

section .rdata
align 8
s_app:       db "Back2Reality", 0
s_main:      db "main", 0
s_ext_surf:  db "VK_KHR_surface", 0
s_ext_win32: db "VK_KHR_win32_surface", 0
s_ext_swap:  db "VK_KHR_swapchain", 0
s_ext_ilk:   db "VK_EXT_fragment_shader_interlock", 0
s_ext_sl:    db "VK_EXT_sample_locations", 0
s_set_sl:    db "vkCmdSetSampleLocationsEXT", 0
align 8
inst_exts:   ADDRS s_ext_surf, s_ext_win32
dev_exts:    ADDRS s_ext_swap, s_ext_ilk, s_ext_sl       ; (the second with the GL pipeline, the third
                                                ; with its multisampled ones too: gl_caps)
; The pipelines' specialization constants (gfx/layout.py SPEC): a spec_t each, of which spec_set
; fills in the first three words.  Each says what its pipeline's records have, and the pipeline has
; no code for the rest.  raster.comp's (pipe_raster) and the GL triangles' (pipe_gl) go from the
; least to one for anything: a batch or a record is drawn with the first that has all it does
; (spec_pick).
%macro SPEC_ROW 5                               ; the kinds, the flags, Edges', [DR_WID], [DR_BLEND]
  dd 0, 0, 0, %1, %2, %3, %4, %5
%endmacro
SPEC_ANY                equ 0xFFFFFFFF
; raster.comp's, the kinds the records' types
RV_2D                   equ (1 << DRAW_FILL) | (1 << DRAW_SNAP) | (1 << DRAW_IMAGE) | (1 << DRAW_EDGE)
RV_3D                   equ RV_2D | (1 << DRAW_TRI)
RV_ALL                  equ RV_3D | (1 << DRAW_MSFILL)   ; (every type drawn: the rest are tables)
rv_spec:
  SPEC_ROW RV_2D & ~(1 << DRAW_EDGE) | (1 << DRAW_MSFILL), 0, 0, 0, 0   ; fills and images alone:
                                                ;   no edges to test
  SPEC_ROW RV_2D, 0, 0x47, 0, 0                 ; X's drawing: no Tris, no Edge with a fragment
                                                ;   block
  SPEC_ROW RV_3D, 8, 0x7F, 0, 0                 ; shaded Tris, patterned or not, and every Edge but
                                                ;   a multisample line or point
  SPEC_ROW RV_3D, 0x83F, 0x7F, 0, 0             ; and textured ones, but by a shadow map
  SPEC_ROW RV_ALL, 0xC008, 0xFF, 0, 0           ; multisampled ones, not textured, and every Edge
spec_any:                                       ; and anything (the other compute pipelines' as well)
  SPEC_ROW SPEC_ANY, SPEC_ANY, SPEC_ANY, SPEC_ANY, SPEC_ANY
RV_N                    equ ($ - rv_spec) / spec_t_size
; the GL pipelines', the kinds the records' [GL_KIND] (gfx.inc DRAW_GL): GV_N for all that is drawn as
; triangles, then the points'
GV_PLAIN                equ GL_F_RGB | GL_F_SNAP | GL_F_GLSNAP | GL_F_CENTRE | GL_F_CULLB | \
                            GL_F_CULLF | GL_F_LIT | GL_F_TWOSIDE | GL_F_LPOS | GL_F_PAT
GV_TEX                  equ GV_PLAIN | GL_F_TEX | GL_F_FRAG
GV_TRIS                 equ (1 << 0) | (1 << 9)          ; (triangles, and wide lines')
gv_spec:
  SPEC_ROW GV_TRIS, GV_PLAIN, 0, 0x3F000400, 0  ; RGB, lit or not, patterned or not, with the clip-ID
                                                ;   test; no blending, no logic op
  SPEC_ROW GV_TRIS, GV_TEX, 0, SPEC_ANY, SPEC_ANY   ; and those textured, stencilled or blended
  SPEC_ROW SPEC_ANY, SPEC_ANY, 0, SPEC_ANY, SPEC_ANY
GV_N                    equ ($ - gv_spec) / spec_t_size
  SPEC_ROW 0x10001 << 2, SPEC_ANY, 0, SPEC_ANY, SPEC_ANY
GM_FIRST                equ ($ - gv_spec) / spec_t_size
; the multisampled ones (gl_pass's), GM_N for 4 samples a pixel, then for 8 and for 16: triangles,
; lines' rectangles and points' squares, each with the three rows triangles have.  The third word is
; how many samples (SP_RS: GL records have no Edges)
GM_KINDS                equ (1 << 0) | (0x10001 << 11) | (0x10001 << 12)
%macro GM_ROWS 1
  SPEC_ROW GM_KINDS, GV_PLAIN | GL_F_MS, %1, 0x3F010400, 0
  SPEC_ROW GM_KINDS, GV_TEX | GL_F_MS, %1, SPEC_ANY, SPEC_ANY
  SPEC_ROW GM_KINDS, SPEC_ANY, %1, SPEC_ANY, SPEC_ANY
%endmacro
  GM_ROWS 4
GM_N                    equ ($ - gv_spec) / spec_t_size - GM_FIRST
  GM_ROWS 8
  GM_ROWS 16
GL_PIPES                equ ($ - gv_spec) / spec_t_size
gl_mids:     times 2 * 16 dd 0.5                ; (places for a pipeline's samples, dynamic: gl_run
                                                ; sets a record's own), and the bits of a word of
gl_cells:    times 4 dd 0xFFFFFF                ; those (GL_MB_POS)
; the kinds a record may have, whatever its flags, with a smooth block and with a multisample one
GK_PLAIN                equ (1 << 0) | (1 << 7) | (0x10001 << 2) | (0x10001 << 9)
GK_SMOOTH               equ (0x10001 << 5) | (0x10001 << 6)
GK_MS                   equ (0x10001 << 11) | (0x10001 << 12)
; a kind's primitive (its low four bits): the record's vertices it has, and those gl.vert makes of it
gl_per:      db 3, 3,  0, 0,  1, 1,  0, 0,  0, 0,  2, 6,  1, 6,  3, 3
             db 0, 0,  2, 6,  0, 0,  2, 6,  1, 6
gl_blk:      GL_BLK_TABLE                       ; the blocks from [GL_BLOCKS] on, in order: flag,
                                                ; words (layout.inc; the line stipple block's
                                                ; fixed words: kinds 1, 5, 9 and 11 add one a
                                                ; segment)
f_gl_lo:     dd 0.0625
f_gl_hi:     dd 0.9375
f_gl_one:    dd 1.0
f_gl_max:    dd 64.0
f_gl_lim:    dd 16384.0
f_gl_nlim:   dd -16384.0
f_prio:      dd 1.0
align 8
d_1023:      dq 1023.0
d_inv_gamma: dq 0.5882352941176471            ; 1 / 1.7
d_255:       dq 255.0
d_half:      dq 0.5
; the GPU's time (ts_log), by kind from TK_RASTER
s_tk_raster: db "raster ", 0
s_tk_pres:   db "present ", 0
s_tk_bin:    db "bin ", 0
s_tk_tex:    db "texture ", 0
s_tk_run:    db "edge rows ", 0
s_tk_tcopy:  db "texture copy ", 0
s_tk_gl:     db "GL ", 0
s_tk_res:    db "resolve ", 0
s_tk_other:  db "other ", 0
align 8
ts_names:    ADDRS s_tk_raster, s_tk_pres, s_tk_bin, s_tk_tex, s_tk_run, s_tk_tcopy, s_tk_gl, s_tk_res, s_tk_other
d_1000:      dq 1000.0
; the presents' pacing (vk_finish): presents asked for and those made, then three histograms,
; vk_present's own time, the part of it in vkAcquireNextImageKHR, the presents skipped for want
; of a free image, and the host loop's checks
s_pr_gap:    db "vk: gaps between presents (ms) <14 ", 0
s_pr_g1:     db ", 14-18 ", 0
s_pr_g2:     db ", 18-22 ", 0
s_pr_g3:     db ", 22-34 ", 0
s_pr_g4:     db ", 34-50 ", 0
s_pr_g5:     db ", 50-100 ", 0
s_pr_g6:     db ", >=100 ", 0
s_pr_sw:     db "vk: guest swaps a present 0: ", 0
s_pr_rt:     db "vk: retraces a present 0: ", 0
s_pr_1:      db ", 1: ", 0
s_pr_2:      db ", 2: ", 0
s_pr_3:      db ", 3+: ", 0
s_pr_dur:    db "vk: vk_present's own time (ms) <1 ", 0
s_pr_d1:     db ", 1-4 ", 0
s_pr_d2:     db ", 4-10 ", 0
s_pr_d3:     db ", >=10 ", 0
s_acq:       db "vk: of which in vkAcquireNextImageKHR (ms) <1 ", 0

s_sc_fifo:   db "), FIFO", 0
s_sc_mbox:   db "), mailbox", 0
s_tk:        db "vk: gaps between the host loop's display checks (ms) <2 ", 0
s_tk1:       db ", 2-5 ", 0
s_tk2:       db ", 5-10 ", 0
s_tk3:       db ", 10-17 ", 0
s_tk4:       db ", 17-34 ", 0
s_tk5:       db ", >=34 ", 0
; Each shader's SPIR-V (build.ps1 FILE.spv)
%macro SPV 2
  %strcat SPV_F %2, ".spv"
align 4
spv_%1:      incbin SPV_F
spv_%1_end:
%endmacro
  SPV raster, "raster"
  SPV present, "present"
  SPV bin, "bin"
  SPV tex, "texdec"
  SPV run, "edgerun"
  SPV tcopy, "tcopy"
  SPV resolve, "resolve"
  SPV glv, "gl_vert"
  SPV glf, "gl_frag"
align 8
spec_map:                                         ; VkSpecializationMapEntry[SPEC_N] (spec_set): a
%assign SPEC_K 0                                  ; constant's id, its offset in the pipeline's
%rep SPEC_N                                       ; spec_t, its bytes (a shader that has none of
  dd SPEC_K, SPEC_K * 4                           ; the id passes it over)
  dq 4
%assign SPEC_K SPEC_K + 1
%endrep

section .data
align 4
g_vk_nowin:  dd 0                             ; 1: no window at all (gfxview -q, a batch run): no
                                              ; surface and no swapchain, and vk_present only
                                              ; submits what is drawn; set before screen_init
g_vk_times:  dd 0                             ; 1: the GPU's time in each kind of pass measured and
                                              ; logged at the end (gfxview -T: ts_mark)
g_vk_ms1:    dd 0                             ; 1: multisampled GL records drawn a fragment a pixel,
                                              ; as without gl_msok (gfxview -M: gl_pass)

align 8
g_vk_told:   dq 0                             ; where the thread begins that tells the person that the
                                              ; displays have ended (vk_gone), 0: nobody is told

; What each pipe has of its own: what it draws into and with, its frame slots, and what it counts
PIPE_STATE vk
g_vk_dirty:  resd 1                           ; the frame buffer or tables changed since the last present
g_vk_shot:   resd 1                             ; 1 + n: screenshot n asked for (WM_APP + n)
g_vk_cap:    resd 1                             ; 1 + code: a capture request (WM_APP + 1000 + code:
                                                ; host/b2r.asm capreq has the codes)
g_rb_gen:    resd 1                             ; rb's contents changed (vk_read_fb, the dumps)
g_retraces:  resd 1                             ; vertical retraces (sys/mpg.asm mpg_vsync)
alignb 8
vk_lut:      resq 1                             ; host pointer to the display tables (disp_master)
disp_master_ptr: array DISPLAY_WORDS * 4       ; the display tables the emulator writes (vk_lut)
alignb 64
scratch:     resb 4096                         ; Vulkan structures under construction
img_index:   resd 1                             ; win_show: the swapchain image, for Vulkan to write
alignb 8
vk_obj:                                         ; (from here to vk_obj_last: vk_kept)
draw_buf:    resq 1                             ; (each buffer and its memory: make_buffer)
draw_mem:    resq 1
draw_ptr:    resq 1
lut_buf:     resq 1
lut_mem:     resq 1
lut_map:     resq 1                             ; host pointer to lut_buf: the slots' copies
rb_buf:      resq 1
rb_mem:      resq 1
rb_ptr:      resq 1
dsl:         resq 1
plyt:        resq 1
pipe_present: resq 1
pipe_bin:    resq 1
pipe_tex:    resq 1
pipe_run:    resq 1
pipe_tcopy:  resq 1
pipe_resolve: resq 1
pipe_raster: resq RV_N                          ; (rv_spec's)
bins_buf:    resq 1                             ; device-local: the bins (the header, bins.glsl)
bins_mem:    resq 1
mss_buf:     resq 1                             ; device-local: the multisample store (g_mss_n)
mss_mem:     resq 1
dpool:       resq 1
dset:        resq 1 + LAYERS                    ; the frame buffer's descriptor set, and each layer's
dump_img:    resq 1                             ; vk_dump_win's, once it has been called: room for
dump_view:   resq 1                             ;   any two displays, side by side or stacked
dump_mem:    resq 1
gl_plyt:     resq 1                             ; its layout, modules, render pass, framebuffer
gl_vmod:     resq 1
gl_fmod:     resq 1
gl_rp:       resq 1
gl_fbuf:     resq 1
pipe_gl:     resq GL_PIPES                      ; (gv_spec's: a multisampled one 0 where the store
                                                ; or the device hasn't its samples)
ts_pool:     resq 1                             ; the timestamps (g_vk_times), and how many
ts_n:        resd NSLOT                         ; each slot has
alignb 8
cmdpool:     resq 1
cmdbufs:     resq NSLOT + 1                     ; the frame slots (the header), and one never submitted
fences:      resq NSLOT
sem_acqs:    resq NSLOT
cmdbuf:      resq 1                             ; the open slot's (begin_cmd sets them)
fence:       resq 1
sem_acq:     resq 1
last_fence:  resq 1                             ; the slot submit last submitted (wait_last)
cur:         resd 1                             ; the slot being recorded
rec_open:    resd 1                             ; 1: its command buffer is recording
slot_off:    resd 1                             ; bytes of its region used
lay_ok:      resd 1                             ; the sets that can be bound, a bit each (lay_to)
alignb 8
disp_img:    resq 1                             ; (each image, its view and its memory: make_image)
disp_view:   resq 1
disp_mem:    resq 1
cb_img:      resq 1                             ; the copy buffer (raster.comp: Snap / Copy)
cb_view:     resq 1
cb_mem:      resq 1
fb_img:      resq 1
fb_view:     resq 1
fb_mem:      resq 1
vk_obj_last:
lay_img:     resq 3 * LAYERS                    ; the same of the layers, n's at fb_img + 24 n (lay_to)
IMAGES       equ 3 + LAYERS                     ; (those from disp_img on)
ts_kind_ptr: array NSLOT * TS_MAX               ; g_vk_times: the kind of pass before each timestamp,
ts_val_ptr:  array TS_MAX * 8                   ;   a slot's as read back,
ts_sum:      resq TK_N                          ;   and each kind's time (ticks) and passes
ts_cnt:      resq TK_N
gl_badlog:   resd 1                             ; (a malformed record logged once)
; gl_run's render pass: its kind (gl_pass's key, -1 no pass open), and what it has set in it, so that
; a record that needs the same doesn't set it again (gl_begin: -1, nothing yet)
gr_key:      resd 1
gr_pipe:     resd 1                             ; the pipeline (pipe_gl's),
gr_cull:     resd 1                             ; the cull mode,
gr_places:   resd 4                             ; the samples' places (a multisample block's
gr_scissor:  resd 4                             ; MaskSel1-4), the scissor
GR_WORDS     equ 10                             ; (those from gr_pipe on)
pcv:         resd 4                             ; the passes' push constants: n, base, tex (texdec's)
pc_slot:     resd 1                             ; present.comp's push constants (disp_update): the
pc_wh:       resd 1                             ; slot, the active area (w | h << 16) and the
pc_fudge:    resd 1                             ; cursor's offsets (x & 0xFFFF | y << 16)
bmp_row:     resd 1                             ; bmp_write: a row's bytes in the file,
bmp_line_ptr: array PIPES_MAX * FB_XW * 3 + 8   ; and the row
draw_base:   resd 1                             ; vk_draw: its entries' first word in the draw buffer
lay:         resd 1                             ; what is drawn into: 0 the frame buffer, n layer n
bflags:      resd 1                             ; vk_draw: the batch's kinds (its scan's r10d)
alignb 32
spec_has:    resb spec_t_size                   ; what a batch or a GL record has (spec_pick: its
                                                ; first three words 0)
spec_data:   resb spec_t_size                   ; a pipeline's being made (spec_set), and its
spec_info:   resq 4                             ; VkSpecializationInfo
mod_spv:     resq 1                             ; make_pipeline: the last one's SPIR-V and module
mod_last:    resq 1
st_rt:       resd 1                             ; vk_read_fb's round trips (vk_finish logs them)
pr_n:        resd 1                             ; the presents' pacing (pr_begin, vk_finish):
pr_swaps:    resd 1                             ;   presents asked for; pr_tabsw / g_retraces at
pr_ret:      resd 1                             ;   the last one and the first
pr_sw0:      resd 1
pr_rt0:      resd 1
pr_gap:      resd 8                             ;   gaps (ms) <14 14-18 18-22 22-34 34-50 50-100 >=100
pr_sw:       resd 4                             ;   guest swaps since the last present: 0 1 2 3+
pr_rt:       resd 4                             ;   retraces since the last: 0 1 2 3+
pr_dur:      resd 4                             ;   vk_present's own time (ms): <1 1-4 4-10 >=10
acq_dur:     resd 4                             ;   its vkAcquireNextImageKHR's, the same buckets
pr_skip:     resd 1                             ;   presents skipped: no swapchain image free
pr_tabsw:    resd 1                             ;   the guest swaps this present's display tables
                                                ;   show (vk_present)
pr_dispsw:   resd 1                             ;   ... and those the display shows, as
                                                ;   disp_update last brought it up to date
tk_gap:      resd 8                             ;   gaps between vk_tick_note calls (ms) <2 2-5 5-10 10-17 17-34 >=34
alignb 8
tk_last:     resq 1
alignb 8
pr_freq:     resq 1
acq_t0:      resq 1                             ;   QPC: this present's acquire's start
pr_t0:       resq 1                             ;   QPC: this present's start, the last one's,
pr_last:     resq 1                             ;   the first's, the longest gap
pr_first:    resq 1
pr_max:      resq 1
alignb 8
st_wait:     resq 1                             ; the QPC ticks spent waiting for st_rt's round trips
st_t0:       resq 1
st_t1:       resq 1
vkd_t0:      resq 1                             ; (pstat: vk_draw's and vk_present's starts)
vkp_t0:      resq 1
sem_i:       resd 1
step:        resd 1                             ; init progress, for the failure message
             resd 1
tmp:         resq 4
mk_w:        resd 1                             ; make_image: the width and height (g_recfg's unless
mk_h:        resd 1                             ; set)
mk_also:     resd 1                             ; make_buffer: what its memory is to be besides,
                                                ; if there is any such (MEM_*)
PIPE_STATE_END

VK_OBJ_BYTES equ vk_obj_last - vk_obj

; and what they share: the device, the Vulkan objects a batch run leaves
section .bss
alignb 8
queue_lock:  resq 1                             ; SRWLOCKs (the header): the queue's, and that of a
show_lock:   resq 1                             ; window of two displays
sc_again:    resd 1                             ; the swapchains made again (swap_again), and the
sc_err:      resd 1                             ; last result of an acquire or a present that win_show
                                                ; has no answer to (0: none)
props:       resb 1024                         ; VkPhysicalDeviceProperties
qfprops:     resb 24 * 32
modes:       resd 16
gl_next:     resd 1                             ; (gl_caps: the extension count)
alignb 8
gl_feat:     resb 224                           ; VkPhysicalDeviceFeatures (gl_caps)
gl_feat2:    resb 240                           ; VkPhysicalDeviceFeatures2
gl_ilkq:     resb 32                            ; its interlock features
gl_props2:   resb 840                           ; VkPhysicalDeviceProperties2
gl_slp:      resb 48                            ; its sample locations' properties
ext_props_ptr: array EXT_MAX * 260              ; VkExtensionProperties (gl_caps)
alignb 8
; What a batch run leaves for the next one in the same process (vk_init, vk_pipe; the regression's
; process, tools/re/inproc.py, keeps these words while it writes every other variable back as the
; file has it): to vk_dev_end the device, which every viewer in the process shares, and to
; vk_obj_end this viewer's pipes' own images, buffers, pipelines and frame slots, as vk_finish left
; them (the layers' images aren't among them: it drops those).
vk_dev:
instance:    resq 1
g_vk_pixels: resq 1                             ; where vk_dump_bmp puts a picture without a file
phys:        resq 1
device:      resq 1
queue:       resq 1
qfi:         resd 1
g_gl_ok:     resd 1                             ; venice HLE's GL pipeline exists (gl_caps, gl_setup)
g_vk_bad:    resd 1                             ; the result that an init failed with (init_failed)
gl_large:    resd 1                             ; the device has large points
gl_msok:     resd 1                             ; ... and what the multisampled GL pipelines take
gl_set_sl:   resq 1                             ; vkCmdSetSampleLocationsEXT, with gl_msok
memprops:    resb 528                          ; VkPhysicalDeviceMemoryProperties
alignb 8
vk_dev_end:
vk_kept:     resb VK_OBJ_BYTES * PIPES_MAX
vk_obj_end:

section .rdata
align 8
; The presents' pacing, as vk_finish logs it (pr_list).  PR_TAB the counts, the string in front of
; each: {the string, its count's place in the pipe} pairs, then 0
%macro PR_TAB 2-*
  %xdefine PR_COUNT PIPE_OFS(%1)
  %rep %0 - 1
  %rotate 1
  ADDRS %1
  NUMS PR_COUNT
  %xdefine PR_COUNT PR_COUNT + 4
  %endrep
  ADDRS 0
%endmacro
pr_tab_gap: ADDRS
            PR_TAB pr_gap, s_pr_gap, s_pr_g1, s_pr_g2, s_pr_g3, s_pr_g4, s_pr_g5, s_pr_g6
pr_tab_sw:  ADDRS
            PR_TAB pr_sw, s_pr_sw, s_pr_1, s_pr_2, s_pr_3
pr_tab_rt:  ADDRS
            PR_TAB pr_rt, s_pr_rt, s_pr_1, s_pr_2, s_pr_3
pr_tab_dur: ADDRS
            PR_TAB pr_dur, s_pr_dur, s_pr_d1, s_pr_d2, s_pr_d3
pr_tab_acq: ADDRS
            PR_TAB acq_dur, s_acq, s_pr_d1, s_pr_d2, s_pr_d3
pr_tab_tk:  ADDRS
            PR_TAB tk_gap, s_tk, s_tk1, s_tk2, s_tk3, s_tk4, s_tk5
; vk_pipe's compute pipelines (make_pipeline), a row each: {the shader's SPIR-V, its bytes, the
; handle's place in the pipe, the specialization constants' SPEC_ROW}
%macro PIPE_ROW 3                                 ; the shader, the handle, the SPEC_ROW
  ADDRS spv_%1
  NUMS spv_%1_end - spv_%1, PIPE_OFS(%2)
  ADDRS %3
%endmacro
pipes: ADDRS
%assign RV_K 0
%rep RV_N                                         ; (raster.comp's together: they share its module)
  PIPE_ROW raster, pipe_raster + RV_K * 8, rv_spec + RV_K * spec_t_size
%assign RV_K RV_K + 1
%endrep
  PIPE_ROW present, pipe_present, spec_any
  PIPE_ROW bin, pipe_bin, spec_any
  PIPE_ROW tex, pipe_tex, spec_any
  PIPE_ROW run, pipe_run, spec_any
  PIPE_ROW tcopy, pipe_tcopy, spec_any
  PIPE_ROW resolve, pipe_resolve, spec_any
  ADDRS 0

section .text

; ── helpers ─────────────────────────────────────────────────────────────────────────────────────

; zero_scratch(): clear the first 1 KiB of scratch.  Preserves every register but the flags.
zero_scratch:
  push rax
  push rcx
  push rdi
  lea rdi, [scratch]
  mov ecx, 1024 / 8
  xor eax, eax
  rep stosq
  pop rdi
  pop rcx
  pop rax
  ret

; mem_type(ecx = type bits, edx = wanted property flags) -> eax = memory type index (-1: none)
mem_type:
  xor eax, eax
.loop:
  cmp eax, [memprops]
  jae .none
  bt ecx, eax
  jnc .next
  lea r8, [memprops]
  mov r8d, [r8 + 4 + rax*8]
  and r8d, edx
  cmp r8d, edx
  je .done
.next:
  inc eax
  jmp .loop
.none:
  mov eax, -1
.done:
  ret

; alloc_bind(rcx = VkMemoryRequirements *, edx = property flags, r8 = &mem out) -> eax = result
; Allocates the memory (scratch + 512 for the allocate info; 0 when there is none); the caller binds
; it.
alloc_bind:
  push rbx
  sub rsp, 32
  mov rbx, r8
  mov r9, rcx
  mov ecx, [r9 + 16]                              ; memoryTypeBits
  call mem_type
  lea r8, [scratch + 512]
  mov dword [r8], ST_MEMORY_AI
  mov qword [r8 + 8], 0
  mov rcx, [r9]                                   ; size
  mov [r8 + 16], rcx
  mov [r8 + 24], eax
  mov rcx, [device]
  mov rdx, r8
  xor r8d, r8d
  mov r9, rbx
  call vkAllocateMemory
  test eax, eax
  jz .out
  mov qword [rbx], 0                              ; (a failed call's handles are undefined)
.out:
  BACK 32, rbx

; make_image(ecx = format, edx = usage, r8 = &{image, its view, its memory}) -> eax = result
; Device-local, optimal tiling, mk_w wide and mk_h high (g_recfg's w and h when 0; it clears them).
; What it couldn't make is 0 (drop_image)
make_image:
  push rbx
  push r12
  push r13
  sub rsp, 32
  mov r12d, ecx
  mov r13d, edx
  mov rbx, r8
  call zero_scratch
  lea rdx, [scratch]                              ; VkImageCreateInfo
  mov dword [rdx], ST_IMAGE_CI
  mov dword [rdx + 20], 1                         ; VK_IMAGE_TYPE_2D
  mov [rdx + 24], r12d
  mov eax, [mk_w]
  test eax, eax
  cmovz eax, [g_recfg + recfg.w]
  mov [rdx + 28], eax
  mov dword [mk_w], 0
  mov eax, [mk_h]
  test eax, eax
  cmovz eax, [g_recfg + recfg.h]
  mov [rdx + 32], eax
  mov dword [mk_h], 0
  mov dword [rdx + 36], 1
  mov dword [rdx + 40], 1                         ; mipLevels
  mov dword [rdx + 44], 1                         ; arrayLayers
  mov dword [rdx + 48], 1                         ; samples
  mov [rdx + 56], r13d                            ; usage (tiling optimal 0, exclusive 0)
  mov rcx, [device]
  xor r8d, r8d
  mov r9, rbx
  call vkCreateImage
  test eax, eax
  jnz .no_image
  mov rcx, [device]
  mov rdx, [rbx]
  lea r8, [scratch + 256]
  call vkGetImageMemoryRequirements
  lea rcx, [scratch + 256]
  mov edx, MEM_DEVICE_LOCAL
  lea r8, [rbx + 16]
  call alloc_bind
  test eax, eax
  jnz .out
  mov rcx, [device]
  mov rdx, [rbx]
  mov r8, [rbx + 16]
  xor r9d, r9d
  call vkBindImageMemory
  test eax, eax
  jnz .out
  call zero_scratch
  lea rdx, [scratch]                              ; VkImageViewCreateInfo
  mov dword [rdx], ST_IMAGE_VIEW_CI
  mov rax, [rbx]
  mov [rdx + 24], rax
  mov dword [rdx + 32], 1                         ; VK_IMAGE_VIEW_TYPE_2D
  mov [rdx + 36], r12d
  mov dword [rdx + 56], 1                         ; aspect colour
  mov dword [rdx + 64], 1                         ; levelCount
  mov dword [rdx + 72], 1                         ; layerCount
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [rbx + 8]
  call vkCreateImageView
  test eax, eax
  jz .out
  mov qword [rbx + 8], 0
  jmp .out
.no_image:
  mov qword [rbx], 0
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rbx
  ret

; make_buffer(rcx = size, edx = usage, r8 = &{buffer, its memory}, r9 = &mapped pointer) -> eax =
; result
; Host-visible, coherent, persistently mapped; with r9 = 0, device-local and not mapped (the GPU's
; own working memory: its atomics stay on the card).  mk_also, which it clears, says what the
; memory is to be besides when there is any such; when there isn't, or it has run out, it isn't:
;   - MEM_HOST_CACHED, for what the host reads back.  The first host-visible, coherent type is
;     write-combined on the RTX PRO 6000 (type 2, flags 0x6; 0xE is type 3): good for what the host
;     writes and the GPU reads once (the display tables), but the host reads it uncached, and
;     vk_dump_fb's 40 MB took 0.27 s, over a quarter of a gfxview -q run (2026-12-02).
;   - MEM_DEVICE_LOCAL, for what the host writes and the GPU reads again and again: the draws, of
;     which every pixel in a tile reads every record.  The host's writes go over the bus either way; from
;     the host's memory each read the GPU's caches don't hold does too (gt5's and qt3's passes took
;     1.2 to 2 times as long: 2026-12-11, docs/perf-ledger.md section 20).
make_buffer:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56
  mov r12, rcx
  mov rbx, r8
  mov rsi, r9
  mov edi, edx
  call zero_scratch
  lea rdx, [scratch]                              ; VkBufferCreateInfo
  mov dword [rdx], ST_BUFFER_CI
  mov [rdx + 24], r12
  mov [rdx + 32], edi
  mov rcx, [device]
  xor r8d, r8d
  mov r9, rbx
  call vkCreateBuffer
  test eax, eax
  jnz .no_buffer
  mov rcx, [device]
  mov rdx, [rbx]
  lea r8, [scratch + 256]
  call vkGetBufferMemoryRequirements
  mov edi, MEM_DEVICE_LOCAL                       ; edi = what the memory must be
  test rsi, rsi
  jz .mem
  mov edi, MEM_HOST_VISIBLE | MEM_HOST_COHERENT
.mem:
  mov ecx, [scratch + 256 + 16]                   ; memoryTypeBits
  mov edx, edi
  or edx, [mk_also]
  call mem_type
  cmp eax, -1
  je .no_mem
  lea rcx, [scratch + 256]
  mov edx, edi
  or edx, [mk_also]
  lea r8, [rbx + 8]
  call alloc_bind
  test eax, eax
  jz .bind
.no_mem:
  cmp dword [mk_also], 0                          ; (none of that: without what it was to be
  mov dword [mk_also], 0                          ; besides)
  jne .mem
  jmp .out
.bind:
  mov dword [mk_also], 0
  mov rcx, [device]
  mov rdx, [rbx]
  mov r8, [rbx + 8]
  xor r9d, r9d
  call vkBindBufferMemory
  test eax, eax
  jnz .out
  test rsi, rsi                                   ; (device-local: not mapped)
  jz .out
  mov rcx, [device]
  mov rdx, [rbx + 8]
  xor r8d, r8d                                    ; offset
  mov r9, -1                                      ; VK_WHOLE_SIZE
  mov qword [rsp + 32], 0                         ; flags
  mov [rsp + 40], rsi                             ; ppData
  call vkMapMemory
  jmp .out
.no_buffer:
  mov qword [rbx], 0
.out:
  BACK 56, rbx, rsi, rdi, r12

; drop_image(rbx = {an image, its view, its memory}), drop_buffer(rbx = {a buffer, its memory}): what
; make_image and make_buffer made, no longer in use on the GPU, destroyed, and the handles 0 (Vulkan
; passes over one that is 0 already)
drop_image:
  sub rsp, 40
  mov rcx, [device]
  mov rdx, [rbx + 8]
  xor r8d, r8d
  call vkDestroyImageView
  mov rcx, [device]
  mov rdx, [rbx]
  xor r8d, r8d
  call vkDestroyImage
  mov rcx, [device]
  mov rdx, [rbx + 16]
  xor r8d, r8d
  call vkFreeMemory
  xor eax, eax
  mov [rbx], rax
  mov [rbx + 8], rax
  mov [rbx + 16], rax
  add rsp, 40
  ret
drop_buffer:
  sub rsp, 40
  mov rcx, [device]
  mov rdx, [rbx]
  xor r8d, r8d
  call vkDestroyBuffer
  mov rcx, [device]
  mov rdx, [rbx + 8]
  xor r8d, r8d
  call vkFreeMemory                               ; (mapped or not)
  xor eax, eax
  mov [rbx], rax
  mov [rbx + 8], rax
  add rsp, 40
  ret

; spec_set(rcx = a pipeline's SPEC_ROW) -> rax = its stages' pSpecializationInfo: the row with the
; frame buffer's size (g_recfg's) and the multisample store's samples (g_mss_n), both settled before
; it (make_pipes).  Good until the next call.  Clobbers rcx
spec_set:
  vmovdqu xmm0, [rcx]
  vmovdqu [spec_data], xmm0
  vmovdqu xmm0, [rcx + 16]
  vmovdqu [spec_data + 16], xmm0
  mov eax, [g_recfg + recfg.w]
  mov [spec_data + spec_t.fb_w], eax
  mov eax, [g_recfg + recfg.h]
  mov [spec_data + spec_t.fb_h], eax
  mov eax, [g_mss_n]
  mov [spec_data + spec_t.mss], eax
  lea rax, [spec_info]                            ; VkSpecializationInfo
  mov dword [rax], SPEC_N                         ; mapEntryCount
  lea rcx, [spec_map]
  mov [rax + 8], rcx
  mov qword [rax + 16], spec_t_size               ; dataSize
  lea rcx, [spec_data]
  mov [rax + 24], rcx
  ret
%if spec_t_size != 32 || spec_t.mss != 8
%error "vk.asm: spec_set and spec_pick take a spec_t of eight words, the sizes first"
%endif

; spec_pick(rcx = SPEC_ROWs, one of them SPEC_ANY's) -> eax = the first that has all that spec_has
; does.  Clobbers rcx
spec_pick:
  vmovdqu ymm0, [spec_has]
  xor eax, eax
.row:
  vmovdqu ymm1, [rcx]
  vptest ymm1, ymm0                               ; CF: ymm0 has nothing that ymm1 hasn't
  jc .out
  inc eax
  add rcx, spec_t_size
  jmp .row
.out:
  vzeroupper
  ret

; make_pipeline(rcx = spv, edx = bytes, r8 = &pipeline, r9 = its SPEC_ROW) -> eax = result
make_pipeline:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56
  mov rbx, r8
  mov rsi, r9
  cmp rcx, [mod_spv]                              ; (the last one's shader again: raster.comp's)
  je .module
  mov rdi, rcx
  mov r12d, edx
  mov rcx, [device]                               ; (the last one's module, which its pipelines
  mov rdx, [mod_last]                             ; don't need any more)
  mov qword [mod_last], 0
  mov qword [mod_spv], 0
  xor r8d, r8d
  call vkDestroyShaderModule
  mov rcx, rdi
  mov edx, r12d
  lea r8, [mod_last]
  call make_module
  test eax, eax
  jnz .out
  mov [mod_spv], rdi
.module:
  call zero_scratch
  mov rcx, rsi
  call spec_set
  lea r9, [scratch]                               ; VkComputePipelineCreateInfo
  mov [r9 + 24 + 40], rax                         ; pSpecializationInfo
  mov dword [r9], ST_COMPUTE_PIPELINE_CI
  mov dword [r9 + 24], ST_PIPELINE_STAGE_CI       ; .stage
  mov dword [r9 + 24 + 20], STAGE_COMPUTE
  mov rax, [mod_last]
  mov [r9 + 24 + 24], rax                         ; module
  lea rax, [s_main]
  mov [r9 + 24 + 32], rax                         ; pName
  mov rax, [plyt]
  mov [r9 + 72], rax                              ; layout
  mov dword [r9 + 88], -1                         ; basePipelineIndex
  mov rcx, [device]
  xor edx, edx                                    ; pipeline cache
  mov r8d, 1
  mov qword [rsp + 32], 0                         ; allocator
  mov [rsp + 40], rbx
  call vkCreateComputePipelines                   ; (one that it can't make it says is 0)
.out:
  BACK 56, rbx, rsi, rdi, r12

; ── venice HLE's GL pipeline (gl.vert, gl.frag; gfx.inc DRAW_GL) ─────────────────────────────────

; gl_caps(): whether the GL pipelines can be made (g_gl_ok): fragmentStoresAndAtomics (gl.frag
; writes fb), the VK_EXT_fragment_shader_interlock extension and its fragmentShaderSampleInterlock
; feature; and whether there are large points (gl_large), and whether the multisampled ones can be
; (gl_msok): VK_EXT_sample_locations, 4, 8 and 16 samples a pixel, at any 1/16 of it, set between a
; pass's draws.  vk_init asks for what is there when it makes the device.
gl_caps:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov dword [g_gl_ok], 0
  mov dword [gl_msok], 0
  mov rcx, [phys]
  lea rdx, [gl_feat]
  call vkGetPhysicalDeviceFeatures
  mov eax, [gl_feat + 16*4]                       ; largePoints
  mov [gl_large], eax
  cmp dword [gl_feat + 26*4], 0                   ; fragmentStoresAndAtomics
  je .out
  mov dword [gl_next], EXT_MAX                    ; the extensions (VK_INCOMPLETE past EXT_MAX:
  mov rcx, [phys]                                 ; the first ones are looked through)
  xor edx, edx
  lea r8, [gl_next]
  mov r9, [ext_props_ptr]
  call vkEnumerateDeviceExtensionProperties
  cmp dword [gl_next], EXT_MAX
  jbe .count
  mov dword [gl_next], EXT_MAX
.count:
  lea rdx, [s_ext_ilk]
  call .has
  jne .out
  lea rax, [gl_ilkq]                              ; its features, through
  mov dword [rax], ST_ILK_FEATURES                ; VkPhysicalDeviceFeatures2
  mov qword [rax + 8], 0
  mov dword [rax + 16], 0
  mov dword [rax + 20], 0
  mov dword [rax + 24], 0
  lea rdx, [gl_feat2]
  mov dword [rdx], ST_PHYS_FEATURES2
  mov [rdx + 8], rax
  mov rcx, [phys]
  call vkGetPhysicalDeviceFeatures2
  cmp dword [gl_ilkq + 16], 0                     ; fragmentShaderSampleInterlock
  je .out
  mov dword [g_gl_ok], 1
  lea rdx, [s_ext_sl]
  call .has
  jne .out
  lea rax, [gl_slp]                               ; its properties, through
  mov dword [rax], ST_SL_PROPERTIES               ; VkPhysicalDeviceProperties2
  mov qword [rax + 8], 0
  lea rdx, [gl_props2]
  mov dword [rdx], ST_PHYS_PROPERTIES2
  mov [rdx + 8], rax
  mov rcx, [phys]
  call vkGetPhysicalDeviceProperties2
  mov eax, [gl_slp + 16]                          ; sampleLocationSampleCounts, and those of a pass
  and eax, [gl_props2 + 16 + 296 + 97*4]          ; with no attachments (limits.framebufferNo-
  and eax, 4 | 8 | 16                             ; AttachmentsSampleCounts)
  cmp eax, 4 | 8 | 16
  jne .out
  cmp dword [gl_slp + 36], 4                      ; sampleLocationSubPixelBits,
  jb .out
  cmp dword [gl_slp + 40], 0                      ; variableSampleLocations
  je .out
  movss xmm0, [gl_slp + 28]                       ; sampleLocationCoordinateRange: 1/16 .. 15/16
  ucomiss xmm0, [f_gl_lo]
  ja .out
  movss xmm0, [gl_slp + 32]
  ucomiss xmm0, [f_gl_hi]
  jb .out
  mov dword [gl_msok], 1
.out:
  BACK 32, rbx, rsi, rdi

.has:                                             ; rdx = an extension's name: ZF: it's there
  xor ebx, ebx
.ext:
  cmp ebx, [gl_next]
  jae .none
  imul eax, ebx, 260
  mov rsi, [ext_props_ptr]
  add rsi, rax
  mov rdi, rdx
.cmp:
  mov al, [rsi]
  cmp al, [rdi]
  jne .ext_next
  inc rsi
  inc rdi
  test al, al
  jnz .cmp
  ret                                             ; (ZF)
.ext_next:
  inc ebx
  jmp .ext
.none:
  or ebx, 1                                       ; (NZ)
  ret

; make_module(rcx = spv, edx = bytes, r8 = &module) -> eax = result
make_module:
  push rbx
  sub rsp, 32
  mov rbx, r8
  call zero_scratch
  lea r9, [scratch]                               ; VkShaderModuleCreateInfo
  mov dword [r9], ST_SHADER_MODULE_CI
  mov edx, edx
  mov [r9 + 24], rdx                              ; codeSize
  mov [r9 + 32], rcx
  mov rdx, r9
  mov rcx, [device]
  xor r8d, r8d
  mov r9, rbx
  call vkCreateShaderModule
  test eax, eax
  jz .out
  mov qword [rbx], 0
.out:
  BACK 32, rbx

; gl_setup(): with g_gl_ok, what the GL pipelines (gl_pipes) are made with: their layout (the
; descriptor set, and one push constant word, the record's first word in the draw buffer), the two
; shaders' modules, and a render pass of one subpass with no attachments.  Any failure: g_gl_ok = 0
; (the records are skipped).
gl_setup:
  sub rsp, 40
  cmp dword [g_gl_ok], 0
  je .none
  call zero_scratch
  lea rax, [scratch + 256]                        ; VkPushConstantRange
  mov dword [rax], STAGE_VERTEX | STAGE_FRAGMENT
  mov dword [rax + 4], 0
  mov dword [rax + 8], 4
  lea rdx, [scratch]                              ; VkPipelineLayoutCreateInfo
  mov dword [rdx], ST_PIPELINE_LAYOUT_CI
  mov dword [rdx + 20], 1
  lea rcx, [dsl]
  mov [rdx + 24], rcx
  mov dword [rdx + 32], 1
  mov [rdx + 40], rax
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [gl_plyt]
  call vkCreatePipelineLayout
  test eax, eax
  jnz .fail
  lea rcx, [spv_glv]
  mov edx, spv_glv_end - spv_glv
  lea r8, [gl_vmod]
  call make_module
  test eax, eax
  jnz .fail
  lea rcx, [spv_glf]
  mov edx, spv_glf_end - spv_glf
  lea r8, [gl_fmod]
  call make_module
  test eax, eax
  jnz .fail
  call zero_scratch                               ; the render pass: one graphics subpass
  lea rax, [scratch + 256]                        ; VkSubpassDescription (all 0: graphics, no
  lea rdx, [scratch]                              ; attachments)
  mov dword [rdx], ST_RENDER_PASS_CI              ; VkRenderPassCreateInfo
  mov dword [rdx + 32], 1
  mov [rdx + 40], rax
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [gl_rp]
  call vkCreateRenderPass
  test eax, eax
  jnz .fail
.out:
  add rsp, 40
  ret
.fail:
  mov dword [g_gl_ok], 0
.none:
  call gl_none
  jmp .out

; gl_none(): there is no GL pipeline: said in the log.  (b2r goes over to venice JIT then: host/b2r.asm)
gl_none:
  sub rsp, 40
  LOG "vk: this graphics driver can't draw venice HLE's GL records (fragment stores, ", \
      "VK_EXT_fragment_shader_interlock)", NL
  add rsp, 40
  ret

; gl_pipes(): with g_gl_ok, venice HLE's GL pipelines, and the framebuffer their render pass is run
; over, g_recfg's w x h and no attachments: gv_spec's, the triangles', the points', then the
; multisampled ones, where the store has as many samples a pixel; with the viewport, scissor and
; culling dynamic, and a multisampled one's samples' places; no vertex input, one sample but for
; those.  Any failure: g_gl_ok = 0 (the records are skipped).
gl_pipes:
  push rbx
  push rsi
  sub rsp, 56
  cmp dword [g_gl_ok], 0
  je .out
  call zero_scratch                               ; the framebuffer
  lea rdx, [scratch]                              ; VkFramebufferCreateInfo
  mov dword [rdx], ST_FRAMEBUFFER_CI
  mov rax, [gl_rp]
  mov [rdx + 24], rax
  mov eax, [g_recfg + recfg.w]
  mov [rdx + 48], eax
  mov eax, [g_recfg + recfg.h]
  mov [rdx + 52], eax
  mov dword [rdx + 56], 1
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [gl_fbuf]
  call vkCreateFramebuffer
  test eax, eax
  jnz .no_fbuf
  xor ebx, ebx                                    ; the pipelines
.pipe:
  cmp ebx, GM_FIRST
  jb .make
  imul eax, ebx, spec_t_size                      ; (a multisampled one: if the device can, and
  lea rcx, [gv_spec]                              ; the store has the samples)
  mov eax, [rcx + rax + spec_t.edge]
  cmp eax, [g_mss_n]
  ja .pipe_next
  cmp dword [gl_msok], 0
  je .pipe_next
.make:
  call zero_scratch
  lea rsi, [scratch]
  lea rax, [rsi + 144]                            ; VkPipelineShaderStageCreateInfo[2]
  mov dword [rax], ST_PIPELINE_STAGE_CI
  mov dword [rax + 20], STAGE_VERTEX
  mov rcx, [gl_vmod]
  mov [rax + 24], rcx
  lea rcx, [s_main]
  mov [rax + 32], rcx
  mov dword [rax + 48], ST_PIPELINE_STAGE_CI
  mov dword [rax + 48 + 20], STAGE_FRAGMENT
  mov rcx, [gl_fmod]
  mov [rax + 48 + 24], rcx
  lea rcx, [s_main]
  mov [rax + 48 + 32], rcx
  imul ecx, ebx, spec_t_size                      ; (their pSpecializationInfo)
  lea rax, [gv_spec]
  add rcx, rax
  call spec_set
  mov [rsi + 144 + 40], rax
  mov [rsi + 144 + 48 + 40], rax
  mov dword [rsi + 240], ST_VERTEX_INPUT_CI       ; none
  mov dword [rsi + 288], ST_INPUT_ASSEMBLY_CI
  mov ecx, 3                                      ; TRIANGLE_LIST, the points' POINT_LIST
  cmp ebx, GV_N
  jne .topo
  xor ecx, ecx
.topo:
  mov [rsi + 288 + 20], ecx
  mov dword [rsi + 320], ST_VIEWPORT_CI           ; one viewport, one scissor (dynamic)
  mov dword [rsi + 320 + 20], 1
  mov dword [rsi + 320 + 32], 1
  mov dword [rsi + 368], ST_RASTER_CI             ; fill, no culling (dynamic), width 1; the
  mov dword [rsi + 368 + 36], 1                   ; front face clockwise in Vulkan's terms: its
  mov dword [rsi + 368 + 56], 0x3f800000          ; y is the raster row, up, so gl_FrontFacing is
                                                  ; IRIS GL's front (counter-clockwise, y up)
  mov dword [rsi + 432], ST_MULTISAMPLE_CI        ; one sample
  mov dword [rsi + 432 + 20], 1
  mov dword [rsi + 480], ST_DYNAMIC_CI            ; what gl_run sets
  mov dword [rsi + 480 + 20], 3
  lea rcx, [rsi + 512]
  mov [rsi + 480 + 24], rcx
  mov dword [rsi + 512], DYN_VIEWPORT
  mov dword [rsi + 516], DYN_SCISSOR
  mov dword [rsi + 520], DYN_CULL_MODE
  mov eax, [spec_data + spec_t.edge]              ; a multisampled one: its samples, at places
  test eax, eax                                   ; gl_run sets too (the layer reads the ones
  jz .one_sample                                  ; here all the same)
  mov [rsi + 432 + 20], eax
  lea rcx, [rsi + 560]                            ; VkPipelineSampleLocationsStateCreateInfoEXT
  mov [rsi + 432 + 8], rcx
  mov dword [rcx], ST_SL_STATE
  mov dword [rcx + 16], 1                         ; sampleLocationsEnable
  mov dword [rcx + 24], ST_SL_INFO                ; its VkSampleLocationsInfoEXT
  mov [rcx + 24 + 16], eax
  mov dword [rcx + 24 + 20], 1                    ; (a grid of one pixel)
  mov dword [rcx + 24 + 24], 1
  mov [rcx + 24 + 28], eax
  lea rax, [gl_mids]
  mov [rcx + 24 + 32], rax
  mov dword [rsi + 524], DYN_SAMPLE_LOCATIONS
  mov dword [rsi + 480 + 20], 4
.one_sample:
  mov dword [rsi], ST_GRAPHICS_PIPELINE_CI        ; VkGraphicsPipelineCreateInfo
  mov dword [rsi + 20], 2
  lea rcx, [rsi + 144]
  mov [rsi + 24], rcx
  lea rcx, [rsi + 240]
  mov [rsi + 32], rcx
  lea rcx, [rsi + 288]
  mov [rsi + 40], rcx
  lea rcx, [rsi + 320]
  mov [rsi + 56], rcx
  lea rcx, [rsi + 368]
  mov [rsi + 64], rcx
  lea rcx, [rsi + 432]
  mov [rsi + 72], rcx
  lea rcx, [rsi + 480]
  mov [rsi + 96], rcx
  mov rcx, [gl_plyt]
  mov [rsi + 104], rcx
  mov rcx, [gl_rp]
  mov [rsi + 112], rcx
  mov dword [rsi + 136], -1                       ; basePipelineIndex
  mov rcx, [device]
  xor edx, edx                                    ; pipeline cache
  mov r8d, 1
  mov r9, rsi
  mov qword [rsp + 32], 0                         ; allocator
  lea rax, [pipe_gl]
  lea rax, [rax + rbx*8]
  mov [rsp + 40], rax
  call vkCreateGraphicsPipelines
  test eax, eax
  jnz .fail
.pipe_next:
  inc ebx
  cmp ebx, GL_PIPES
  jb .pipe
  jmp .out
.no_fbuf:
  mov qword [gl_fbuf], 0
.fail:
  mov dword [g_gl_ok], 0
  call gl_none
.out:
  BACK 56, rbx, rsi

; begin_cmd() -> eax = result: open the current slot if it isn't open: wait for that slot's own
; previous submission (only), start recording, put a full memory barrier first (every command
; buffer sees everything earlier submissions wrote) and bind the descriptor set for compute: every
; compute pipeline has the one layout (plyt), so it stays bound for each dispatch recorded in the
; buffer, whatever pipeline is bound (gl_run's render pass binds the set for graphics itself).
; Nothing when it is open already.
;   Once the displays have ended (g_vk_none: vk_lost, vk_gone) the slot may stay the GPU's for good, or
; for a while yet if the card was only busy.  So it is left alone: what the caller still records goes
; into a command buffer that is never submitted, and submit submits nothing any more.
begin_cmd:
  xor eax, eax
  cmp dword [rec_open], 0
  jne .open
  sub rsp, 88
  mov eax, [cur]
  lea rcx, [cmdbufs]
  mov rdx, [rcx + rax*8]
  mov [cmdbuf], rdx
  lea rcx, [fences]
  mov rdx, [rcx + rax*8]
  mov [fence], rdx
  lea rcx, [sem_acqs]
  mov rdx, [rcx + rax*8]
  mov [sem_acq], rdx
  mov dword [slot_off], 0
  mov rcx, [fence]
  call wait_fence
  mov rax, [cmdbufs + NSLOT*8]                    ; (the one never submitted)
  cmp dword [g_vk_none], 0
  jne .open_it
  mov ecx, [cur]
  call ts_take                                    ; (its timestamps are all there now)
  mov rcx, [device]
  mov edx, 1
  lea r8, [fence]
  call vkResetFences
  mov rax, [cmdbuf]
.open_it:
  mov [cmdbuf], rax
  mov rcx, rax
  xor edx, edx
  call vkResetCommandBuffer
  lea rdx, [scratch + 1024]                       ; VkCommandBufferBeginInfo
  mov dword [rdx], ST_CMDBUF_BI
  mov qword [rdx + 8], 0
  mov dword [rdx + 16], 1                         ; ONE_TIME_SUBMIT
  mov qword [rdx + 24], 0
  mov rcx, [cmdbuf]
  call vkBeginCommandBuffer
  call ts_begin
  call full_barrier
  mov dword [rec_open], 1
  mov ecx, [lay]
  call lay_in
  xor eax, eax
  add rsp, 88
.open:
  ret

; lay_to(ecx = a pixel buffer's number, 0 the frame buffer): what is recorded from here on draws
; into it and reads from it (a DRAW_TO record: raster.asm draw_to, hlegl.asm gl_to).  A
; RealityEngine's pixel buffer is words of the screen's own pixels that no window has; here it is a
; layer: one of LAYERS more images like fb, with a descriptor set of its own, the shaders and
; pipelines the same, so whoever has no pixel buffer pays nothing.  Each has two words or more, so
; numbers 2 k and 2 k + 1 are never both in use, and share a layer.  A layer is made at its first
; use, all 0, and stays.  If the device has no room for it, its set has the copy buffer in its
; place, a band wide: what is drawn is lost, and nothing on the screen suffers.  lay_in(ecx = the
; layer): the same for a command buffer that has nothing bound yet
lay_to:
  xor eax, eax
  and ecx, 63
  shr ecx, 1
  sub ecx, 2
  cmovs ecx, eax
  cmp ecx, [lay]
  je set_bind.out
lay_in:
  mov [lay], ecx
  bts dword [lay_ok], ecx
  jc lay_bind
  push rbx
  sub rsp, 32
  lea ebx, [rcx + rcx*2]
  lea rbx, [rbp + rbx*8 + PIPE_OFS(fb_img)]
  call make_fb
  test eax, eax
  jz .clear
  call drop_image
  LOG "vk: no room for a pixel buffer's picture: what is drawn into it is lost", NL
.clear:
  call clear_image
  call full_barrier
  mov ecx, [lay]
  call write_dset
  mov ecx, [lay]
  add rsp, 32
  pop rbx
lay_bind:                                         ; (ecx: bound, for compute)
  mov edx, 1                                      ; VK_PIPELINE_BIND_POINT_COMPUTE
  mov r8, [plyt]

; set_bind(ecx = a layer, edx = the bind point, r8 = its pipelines' layout): the layer's descriptor
; set, bound for what is recorded next
set_bind:
  sub rsp, 72
  lea rax, [rbp + rcx*8 + PIPE_OFS(dset)]
  mov rcx, [cmdbuf]
  xor r9d, r9d
  mov dword [rsp + 32], 1
  mov [rsp + 40], rax
  mov [rsp + 48], r9d
  mov [rsp + 56], r9
  call vkCmdBindDescriptorSets
  add rsp, 72
.out:
  ret

; wait_fence(rcx = a fence): wait for it, logging every FENCE_NS that the GPU still hasn't
; finished (a GPU fault then shows in the log instead of as a silent hang; the wait goes on, as
; the slot's memory can't be reused before it signals)
wait_fence:
  push rbx
  sub rsp, 48
  mov [rsp + 40], rcx                             ; (pFences points here)
  mov ebx, LOST_WAITS
.again:
  cmp dword [g_vk_none], 0                        ; (no fence comes any more)
  jne .lost
  mov rcx, [device]
  mov edx, 1
  lea r8, [rsp + 40]
  mov r9d, 1                                      ; waitAll
  mov rax, FENCE_NS
  mov [rsp + 32], rax                             ; timeout
  call vkWaitForFences
  cmp eax, VK_TIMEOUT
  jne .answer
  LOG "vk: still waiting for the GPU (2 s)", NL
  dec ebx
  jnz .again
.answer:
  test eax, eax
  jz .done
.lost:
  call vk_lost
.done:
  BACK 48, rbx

; vk_lost(): the device is gone.  Windows resets a graphics driver when a job of anybody's takes more
; than two seconds, and a driver can be replaced while B2R runs.  Vulkan's answers are errors from
; then on, or a fence never comes (INFERRED for AMD's driver, whose reset on 2026-12-31 left a replay
; waiting for good).  vk_gone(), after which there is no display for whatever reason: this pipe drops
; what comes, as with --no-display (vt_none), and so do the others, which find out by themselves; the
; windows keep their last picture, and the machine goes on.  The first time the person is told, by a
; thread that begins at g_vk_told (its argument: the window), if the program has such a one
vk_lost:
  cmp dword [g_vk_none], 0
  jne vk_gone
  sub rsp, 40                                     ; (LOG wants the stack aligned, as any call)
  LOG "vk: the graphics driver was reset or replaced: the machine goes on without a display", NL, FLUSH
  add rsp, 40
vk_gone:
  sub rsp, 40
  call vt_none
  mov ecx, 1
  xchg ecx, [g_vk_none]
  test ecx, ecx
  jnz .out
  mov rcx, [g_vk_told]
  test rcx, rcx
  jz .out
  mov rdx, [scr_win]
  mov rdx, [rdx + win_t.hwnd]
  xor r8d, r8d                                    ; (the default stack)
  call os_thread
.out:
  add rsp, 40
  ret

; wait_last(): wait for the slot submit last submitted (a host read, a dump: the CPU needs its
; results)
wait_last:
  mov rcx, [last_fence]
  jmp wait_fence

; queue_still() -> ZF set: the graphics card has done all it was given, and the caller holds queue_lock;
; ZF clear: the displays have ended (g_vk_none), and nobody holds it.  vkQueueWaitIdle has no timeout:
; with a driver that doesn't answer the caller would stay in it for good, and with it the locks that the
; other pipes want.  So this pipe's last job is waited for first, which notices such a driver
; (wait_fence).  Clobbers the volatile registers
queue_still:
  sub rsp, 40
  call wait_last
  lea rcx, [queue_lock]
  call AcquireSRWLockExclusive
  cmp dword [g_vk_none], 0
  jne .lost
  mov rcx, [queue]
  call vkQueueWaitIdle
  test eax, eax
  jz .out
.lost:
  lea rcx, [queue_lock]
  call ReleaseSRWLockExclusive
  call vk_lost
  or eax, 1
.out:
  lea rsp, [rsp + 40]                             ; (keeps ZF)
  ret

; mem_barrier(ecx = srcAccessMask, edx = dstAccessMask, r8d = srcStageMask, r9d = dstStageMask):
; one VkMemoryBarrier recorded.  full_barrier(): all earlier commands' writes visible to all later
; commands; host_barrier(): earlier copies' writes visible to the host's reads (after the fence)
full_barrier:
  mov ecx, ACCESS_MEMORY_WRITE
  mov edx, ACCESS_MEMORY_READ | ACCESS_MEMORY_WRITE
  mov r8d, PS_ALL_COMMANDS
  mov r9d, PS_ALL_COMMANDS
  jmp mem_barrier
host_barrier:
  mov ecx, ACCESS_TRANSFER_WRITE
  mov edx, ACCESS_HOST_READ
  mov r8d, PS_TRANSFER
  mov r9d, PS_HOST
mem_barrier:
  sub rsp, 88
  lea rax, [scratch + 1088]                       ; VkMemoryBarrier
  mov dword [rax], ST_MEMORY_BARRIER
  mov qword [rax + 8], 0
  mov [rax + 16], ecx
  mov [rax + 20], edx
  mov rcx, [cmdbuf]
  mov edx, r8d
  mov r8d, r9d
  xor r9d, r9d                                    ; dependency flags
  mov dword [rsp + 32], 1                         ; memoryBarrierCount
  mov [rsp + 40], rax
  mov dword [rsp + 48], 0
  mov qword [rsp + 56], 0
  mov dword [rsp + 64], 0
  mov qword [rsp + 72], 0
  call vkCmdPipelineBarrier
  add rsp, 88
  ret

; image_barrier(rcx = image, edx = old layout, r8d = new layout)
image_barrier:
  sub rsp, 88
  lea rax, [scratch + 1152]                       ; VkImageMemoryBarrier
  mov dword [rax], ST_IMAGE_BARRIER
  mov qword [rax + 8], 0
  mov dword [rax + 16], ACCESS_MEMORY_WRITE
  mov dword [rax + 20], ACCESS_MEMORY_READ | ACCESS_MEMORY_WRITE
  mov [rax + 24], edx
  mov [rax + 28], r8d
  mov dword [rax + 32], -1                        ; VK_QUEUE_FAMILY_IGNORED
  mov dword [rax + 36], -1
  mov [rax + 40], rcx
  mov dword [rax + 48], 1                         ; aspect colour
  mov dword [rax + 52], 0
  mov dword [rax + 56], 1
  mov dword [rax + 60], 0
  mov dword [rax + 64], 1
  mov rcx, [cmdbuf]
  mov edx, PS_ALL_COMMANDS
  mov r8d, PS_ALL_COMMANDS
  xor r9d, r9d
  mov dword [rsp + 32], 0
  mov qword [rsp + 40], 0
  mov dword [rsp + 48], 0
  mov qword [rsp + 56], 0
  mov dword [rsp + 64], 1                         ; imageMemoryBarrierCount
  mov [rsp + 72], rax
  call vkCmdPipelineBarrier
  add rsp, 88
  ret

; submit(rcx = wait semaphore or 0, rdx = signal semaphore or 0) -> eax = result: end and submit
; the open slot with its fence, then go on to the next slot (closed: begin_cmd opens it).  Once the
; displays have ended nothing is submitted (begin_cmd)
submit:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov [tmp + 24], rdx
  mov ecx, TK_OTHER
  call ts_mark
  mov rcx, [cmdbuf]
  call vkEndCommandBuffer
  lea rdx, [scratch + 1280]                       ; VkSubmitInfo
  mov dword [rdx], ST_SUBMIT_INFO
  mov qword [rdx + 8], 0
  xor eax, eax
  mov [rdx + 16], eax
  mov qword [rdx + 24], 0
  test rbx, rbx
  jz .nowait
  mov [scratch + 1400], rbx
  lea rax, [scratch + 1400]
  mov [rdx + 24], rax
  mov dword [rdx + 16], 1
.nowait:
  mov dword [scratch + 1408], PS_ALL_COMMANDS     ; wait stage mask
  lea rax, [scratch + 1408]
  mov [rdx + 32], rax
  mov dword [rdx + 40], 1
  lea rax, [cmdbuf]
  mov [rdx + 48], rax
  mov dword [rdx + 56], 0
  mov qword [rdx + 64], 0
  mov rax, [tmp + 24]
  test rax, rax
  jz .nosig
  mov [scratch + 1416], rax
  lea rax, [scratch + 1416]
  mov [rdx + 64], rax
  mov dword [rdx + 56], 1
.nosig:
  mov ebx, VK_DEVICE_LOST
  cmp dword [g_vk_none], 0
  jne .taken
  lea rcx, [queue_lock]                           ; (the other pipe's thread submits too)
  call AcquireSRWLockExclusive
  mov rcx, [queue]                                ; vkQueueSubmit(queue, 1, pSubmits, fence)
  mov edx, 1
  lea r8, [scratch + 1280]
  mov r9, [fence]
  call vkQueueSubmit
  mov ebx, eax
  lea rcx, [queue_lock]
  call ReleaseSRWLockExclusive
  test ebx, ebx
  jns .taken
  call vk_lost
.taken:
  mov eax, ebx
  mov rcx, [fence]
  mov [last_fence], rcx
  mov dword [rec_open], 0
  mov ecx, [cur]                                  ; the next slot
  inc ecx
  cmp ecx, NSLOT
  jb .slot
  xor ecx, ecx
.slot:
  mov [cur], ecx
  BACK 32, rbx

; ── the GPU's time in each kind of pass (g_vk_times: gfxview -T) ─────────────────────────────────
;
; ts_mark writes a timestamp after each pass recorded.  Every pass ends in a full barrier, so from
; one timestamp to the next is the pass between them.  Once a slot's fence says they are all there,
; ts_take adds them up by kind, and ts_log logs the sums (vk_finish).  Without g_vk_times each
; returns at once.

; ts_begin(): a command buffer begun: the open slot's timestamps reset (they can't be written again
; before that), and its start's written
ts_begin:
  cmp dword [g_vk_times], 0
  je .out
  sub rsp, 40
  mov rcx, [cmdbuf]
  mov rdx, [ts_pool]
  imul r8d, [cur], TS_MAX
  mov r9d, TS_MAX
  call vkCmdResetQueryPool
  mov ecx, TK_BEGIN
  call ts_mark
  add rsp, 40
.out:
  ret

; ts_mark(ecx = TK_*): a timestamp in the open slot: what was recorded since the one before it is
; of this kind.  A slot's past TS_MAX aren't written (what they would have timed goes uncounted)
ts_mark:
  cmp dword [g_vk_times], 0
  je .out
  mov eax, [cur]
  lea rdx, [ts_n]
  mov r9d, [rdx + rax*4]
  cmp r9d, TS_MAX
  jae .out
  inc dword [rdx + rax*4]
  imul eax, eax, TS_MAX
  add r9d, eax                                    ; the query
  mov rdx, [ts_kind_ptr]
  mov [rdx + r9], cl
  mov rcx, [cmdbuf]
  mov edx, PS_ALL_COMMANDS
  mov r8, [ts_pool]
  sub rsp, 40
  call vkCmdWriteTimestamp
  add rsp, 40
.out:
  ret

; ts_take(ecx = a slot the GPU is done with): its timestamps read and added up (ts_sum, ts_cnt)
ts_take:
  cmp dword [g_vk_times], 0
  je .out
  push rbx
  push rsi
  sub rsp, 72
  mov ebx, ecx
  lea rax, [ts_n]
  mov r9d, [rax + rbx*4]
  mov dword [rax + rbx*4], 0
  mov esi, r9d
  cmp esi, 2
  jb .none
  imul ebx, ebx, TS_MAX                           ; its first
  mov rcx, [device]
  mov rdx, [ts_pool]
  mov r8d, ebx
  lea eax, [rsi*8]
  mov [rsp + 32], rax                             ; dataSize
  mov rax, [ts_val_ptr]
  mov [rsp + 40], rax
  mov qword [rsp + 48], 8                         ; stride
  mov dword [rsp + 56], 1                         ; VK_QUERY_RESULT_64_BIT
  call vkGetQueryPoolResults
  test eax, eax
  jnz .none
  mov ecx, 1
.add:
  mov rdx, [ts_val_ptr]
  mov rax, [rdx + rcx*8]
  sub rax, [rdx + rcx*8 - 8]
  mov rdx, [ts_kind_ptr]
  add rdx, rbx
  movzx edx, byte [rdx + rcx]
  lea r8, [ts_sum]
  add [r8 + rdx*8], rax
  lea r8, [ts_cnt]
  inc qword [r8 + rdx*8]
  inc ecx
  cmp ecx, esi
  jb .add
.none:
  add rsp, 72
  pop rsi
  pop rbx
.out:
  ret

; ts_log(): each kind's time, the GPU idle: "vk: the GPU's time: raster U us in N passes"
ts_log:
  cmp dword [g_vk_times], 0
  je .out
  push rbx
  sub rsp, 48
  xor ebx, ebx
.slot:
  cmp dword [rec_open], 0                         ; (what isn't submitted isn't counted)
  je .take
  cmp ebx, [cur]
  je .slot_next
.take:
  mov ecx, ebx
  call ts_take
.slot_next:
  inc ebx
  cmp ebx, NSLOT
  jb .slot
  mov rcx, [phys]
  lea rdx, [props]
  call vkGetPhysicalDeviceProperties
  mov ebx, TK_RASTER
.kind:
  lea rax, [ts_cnt]
  cmp qword [rax + rbx*8], 0
  je .next
  lea rax, [ts_names]
  mov rcx, [rax + rbx*8 - TK_RASTER*8]
  LOG "vk: the GPU's time: ", STR rcx
  lea rax, [ts_sum]
  cvtsi2sd xmm0, qword [rax + rbx*8]
  cvtss2sd xmm1, dword [props + 720]              ; (limits.timestampPeriod: ns a tick)
  mulsd xmm0, xmm1
  divsd xmm0, [d_1000]
  cvtsd2si ecx, xmm0
  call log_dec
  lea rax, [ts_cnt]
  mov ecx, [rax + rbx*8]
  LOG " us in ", DEC ecx, " passes", NL
.next:
  inc ebx
  cmp ebx, TK_N
  jb .kind
  add rsp, 48
  pop rbx
.out:
  ret

; u32 slot_put(void *src rcx, u32 bytes edx) -> eax = where they are in the draw buffer, in words:
; copied into the open slot's region (begin_cmd opens it; a full region is submitted and the next
; slot's taken), for the dispatches recorded next to read (vk_draw's entries, vk_tex's and
; vk_tcopy's words).  Each starts at a multiple of 16 bytes: the shaders read the entries four
; words at a time (raster.comp d4).  Once the displays have ended nothing is copied (begin_cmd).
slot_put:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov ebx, edx
  call begin_cmd                                  ; (opens the slot: waits for that slot only)
  mov eax, [slot_off]
  add eax, 15
  and eax, -16
  mov [slot_off], eax
  add eax, ebx
  cmp eax, SLOT_BYTES
  jbe .fits
  xor ecx, ecx                                    ; the region is full: submit the slot, go on
  xor edx, edx                                    ; in the next
  call submit
  call begin_cmd
.fits:
  mov eax, [cur]
  imul eax, eax, SLOT_BYTES                       ; the slot's region, then its next byte
  add eax, [slot_off]
  mov rdi, [draw_ptr]
  add rdi, rax
  add [slot_off], ebx
  mov ecx, ebx
  cmp dword [g_vk_none], 0
  jne .left
  rep movsb
.left:
  shr eax, 2
  BACK 32, rbx, rsi, rdi

; push_pc(rcx = 12 bytes): the compute shaders' push constants (pcv: n, the base in words, a
; count; present.comp's pc_slot)
push_pc:
  sub rsp, 56
  mov rax, rcx
  mov rcx, [cmdbuf]
  mov rdx, [plyt]
  mov r8d, STAGE_COMPUTE
  xor r9d, r9d
  mov dword [rsp + 32], 12
  mov [rsp + 40], rax
  call vkCmdPushConstants
  add rsp, 56
  ret

; dispatch(rcx = a compute pipeline, edx = workgroups in x, r8d = in y): bound and dispatched
; (pstat counts it), then a full barrier: what is recorded next sees its writes
dispatch:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, edx
  mov esi, r8d
  mov rdi, rcx
  mov r8, rcx
  mov rcx, [cmdbuf]
  mov edx, 1                                      ; VK_PIPELINE_BIND_POINT_COMPUTE
  call vkCmdBindPipeline
  mov rcx, [cmdbuf]
  mov edx, ebx
  mov r8d, esi
  mov r9d, 1
  call vkCmdDispatch
  inc qword [g_pps + PS_DISP]
  call full_barrier
  lea rax, [pipe_present - TK_PRESENT*8]          ; (its kind: its handle's place)
  mov ecx, TK_PRESENT
.kind:
  cmp rdi, [rax + rcx*8]
  je .mark
  inc ecx
  cmp ecx, TK_GL
  jb .kind
  mov ecx, TK_OTHER
.mark:
  call ts_mark
  BACK 32, rbx, rsi, rdi

; rb_submit(): the copies into rb recorded so far made visible to the host's reads (host_barrier),
; the slot submitted; the caller waits (wait_last) before it reads rb
rb_submit:
  sub rsp, 40
  call host_barrier
  xor ecx, ecx
  xor edx, edx
  call submit
  add rsp, 40
  ret

; ── init ────────────────────────────────────────────────────────────────────────────────────────

%macro STEP 1
  mov dword [step], %1
%endmacro
%macro CHECK 0
  test eax, eax
  jnz .fail
%endmacro

; vk_choose(rcx = an instance, rdx = room for a VkPhysicalDeviceProperties) -> rax = the graphics card to
; draw on, its properties there; 0: there is none.  Of those that Vulkan names, one with Vulkan 1.3
; comes before the others, then one with memory of its own (a discrete one), then one that is part of
; the processor, then what only plays a card; the first of equals.  (For the interface too:
; ui/vulkan.asm dr_start)
vk_choose:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40 + CARDS_MOST * 8                    ; [rsp + 32]: how many there are, + 40: they
  mov rbx, rdx
  mov dword [rsp + 32], CARDS_MOST
  lea rdx, [rsp + 32]
  lea r8, [rsp + 40]
  call vkEnumeratePhysicalDevices                 ; (VK_INCOMPLETE, a number above 0, is fine)
  xor edi, edi                                    ; the best so far,
  or r12d, -1                                     ; and what it counts
  sar eax, 31
  not eax
  and eax, [rsp + 32]
  mov esi, eax
.card:
  dec esi
  js .chosen
  mov rcx, [rsp + 40 + rsi*8]
  mov rdx, rbx
  call vkGetPhysicalDeviceProperties
  mov eax, [rbx + 16]                             ; VkPhysicalDeviceType: 2 discrete, 1 integrated,
  cmp eax, 3                                      ; 3 virtual, 4 the processor itself, 0 another
  sbb ecx, ecx
  and eax, ecx
  cmp dword [rbx], API_1_3
  jb .old
  or al, 4
.old:
  cmp eax, r12d
  jl .card
  mov r12d, eax
  mov rdi, [rsp + 40 + rsi*8]
  jmp .card
.chosen:
  mov rcx, rdi
  test rdi, rdi
  jz .none
  mov rdx, rbx
  call vkGetPhysicalDeviceProperties
.none:
  mov rax, rdi
  add rsp, 40 + CARDS_MOST * 8
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 vk_init(): 0 = ok: what the pipes share, made once: the instance, the device, and each
; window's swapchain.  With a device there already, nothing: a process that keeps it from a batch
; run to the next (vk_dev)
vk_init:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 112
  xor eax, eax
  cmp qword [device], 0
  jne .out
  ; the instance (without a window it and the device have no extension to show one with)
  call zero_scratch
  lea rax, [scratch + 128]                        ; VkApplicationInfo
  mov dword [rax], ST_APPLICATION_INFO
  lea rcx, [s_app]
  mov [rax + 16], rcx
  mov [rax + 32], rcx
  mov dword [rax + 44], API_1_3
  lea rcx, [scratch]                              ; VkInstanceCreateInfo
  mov dword [rcx], ST_INSTANCE_CI
  mov [rcx + 24], rax
  cmp dword [g_vk_nowin], 0
  jne .inst_go
  mov dword [rcx + 48], 2
  lea rax, [inst_exts]
  mov [rcx + 56], rax
.inst_go:
  xor edx, edx
  lea r8, [instance]
  STEP 2
  call vkCreateInstance
  CHECK

  ; the graphics card
  STEP 3
  mov rcx, [instance]
  lea rdx, [props]
  call vk_choose
  mov [phys], rax
  test rax, rax
  jz .fail_null
  cmp dword [props], API_1_3                      ; (the shaders are Vulkan 1.3's: what an older driver
  jb .fail_null                                   ; makes of them nobody knows.  ui/vulkan.asm dr_start)
  mov rcx, rax
  lea rdx, [memprops]
  call vkGetPhysicalDeviceMemoryProperties

  ; a surface a window
  cmp dword [g_vk_nowin], 0
  jne .qfs
  lea rbx, [g_windows]
  xor esi, esi
.surface:
  STEP 4
  call make_surface
  CHECK
  add rbx, win_t_size
  inc esi
  cmp esi, [g_nwindows]
  jb .surface

  ; a queue family with graphics and compute that presents to the surfaces (if there are any)
.qfs:
  mov dword [tmp], 32
  mov rcx, [phys]
  lea rdx, [tmp]
  lea r8, [qfprops]
  call vkGetPhysicalDeviceQueueFamilyProperties
  xor ebx, ebx
.qf:
  STEP 5
  cmp ebx, [tmp]
  jae .fail_null
  imul eax, ebx, 24
  lea rcx, [qfprops]
  mov eax, [rcx + rax]
  and eax, QUEUE_GRAPHICS | QUEUE_COMPUTE
  cmp eax, QUEUE_GRAPHICS | QUEUE_COMPUTE
  jne .qf_next
  cmp dword [g_vk_nowin], 0
  jne .qf_ok
  lea rsi, [g_windows]
  xor edi, edi
.qf_win:
  mov rcx, [phys]
  mov edx, ebx
  mov r8, [rsi + win_t.surface]
  lea r9, [tmp + 8]
  call vkGetPhysicalDeviceSurfaceSupportKHR
  cmp dword [tmp + 8], 0
  je .qf_next
  add rsi, win_t_size
  inc edi
  cmp edi, [g_nwindows]
  jb .qf_win
  jmp .qf_ok
.qf_next:
  inc ebx
  jmp .qf
.qf_ok:
  mov [qfi], ebx

  ; venice HLE's GL pipeline: what the device has for it (gl_caps)
  call gl_caps

  ; the device
  call zero_scratch
  lea rax, [scratch + 128]                        ; VkDeviceQueueCreateInfo
  mov dword [rax], ST_DEVICE_QUEUE_CI
  mov [rax + 20], ebx
  mov dword [rax + 24], 1
  lea rcx, [f_prio]
  mov [rax + 32], rcx
  lea rdx, [scratch]                              ; VkDeviceCreateInfo
  mov dword [rdx], ST_DEVICE_CI
  mov dword [rdx + 20], 1
  mov [rdx + 24], rax
  mov dword [rdx + 48], 1                         ; (dev_exts: the swapchain, and the interlock
  lea rax, [dev_exts]                             ; with the GL pipeline; no swapchain without a
  cmp dword [g_vk_nowin], 0                       ; window)
  je .exts
  mov dword [rdx + 48], 0
  add rax, 8
.exts:
  mov [rdx + 56], rax
  lea rax, [scratch + 512]                        ; VkPhysicalDeviceFeatures: shaderInt64 (its
  mov dword [rax + 40*4], 1                       ; 41st VkBool32), raster.comp's, bin.comp's and
  mov dword [rax + 41*4], 1                       ; edgerun.comp's 64-bit edge functions and depth;
  mov [rdx + 64], rax                             ; shaderInt16, raster.comp's lists of entries
  cmp dword [g_gl_ok], 0                          ; the GL pipelines' (gl_caps found them):
  je .dev_go                                      ; VK_EXT_fragment_shader_interlock, its
  inc dword [rdx + 48]                            ; sample-ordered interlock (pNext), fragment
  mov dword [rax + 26*4], 1                       ; stores, and large points when the device has
  mov ecx, [gl_large]                             ; them
  mov [rax + 16*4], ecx
  lea rcx, [scratch + 768]
  mov dword [rcx], ST_ILK_FEATURES
  mov dword [rcx + 16], 1                         ; fragmentShaderSampleInterlock
  mov [rdx + 8], rcx
  mov eax, [gl_msok]                              ; and the multisampled ones':
  add [rdx + 48], eax                             ; VK_EXT_sample_locations
.dev_go:
  mov rcx, [phys]
  xor r8d, r8d
  lea r9, [device]
  STEP 6
  call vkCreateDevice
  CHECK
  cmp dword [gl_msok], 0
  je .dev_queue
  mov rcx, [device]
  lea rdx, [s_set_sl]
  call vkGetDeviceProcAddr
  mov [gl_set_sl], rax
  test rax, rax
  jnz .dev_queue
  mov [gl_msok], eax                              ; (the extension without its command)
.dev_queue:
  mov rcx, [device]
  mov edx, [qfi]
  xor r8d, r8d
  lea r9, [queue]
  call vkGetDeviceQueue

  ; a swapchain a window
  xor eax, eax
  cmp dword [g_vk_nowin], 0
  jne .out
  lea rbx, [g_windows]
  xor esi, esi
.swapchain:
  STEP 7
  mov dword [rbx + win_t.stale], 0
  call sc_size
  test eax, eax
  jnz .sized
  mov dword [rbx + win_t.stale], STALE_OLD        ; (none yet, minimised already: swap_again)
  jmp .sc_next
.sized:
  call make_swapchain
  CHECK
  ; its images, the count the driver made, in the log (sc_size's: minImageCount)
  LOG "vk: swapchain images ", DEC dword [rbx + win_t.n], " (the surface's minimum ", \
      DEC dword [scratch + 2048]
  lea rcx, [s_sc_fifo]
  cmp dword [rbx + win_t.mode], PRESENT_MAILBOX
  jne .sc_log
  lea rcx, [s_sc_mbox]
.sc_log:
  call log_str
  call log_nl
.sc_next:
  add rbx, win_t_size
  inc esi
  cmp esi, [g_nwindows]
  jb .swapchain
  xor eax, eax
  jmp .out
.fail_null:
  mov eax, -9                                     ; VK_ERROR_INCOMPATIBLE_DRIVER
.fail:
  call init_failed
.out:
  BACK 112, rbx, rsi, rdi, r12, r13

; init_failed(eax = a Vulkan result) -> eax = 1, the step of the init it came from logged with it.
; It is kept in g_vk_bad: host/b2r.asm says what it means
init_failed:
  push rbx
  sub rsp, 32
  mov ebx, eax
  mov [g_vk_bad], eax
  LOG "vk: failed at step ", HEX32 dword [step], ", result ", HEX32 ebx, NL
  mov eax, 1
  BACK 32, rbx

; make_surface(rbx = a window) -> eax = result: its surface (win_t.surface)
make_surface:
  sub rsp, 40
  xor ecx, ecx
  call GetModuleHandleA
  call zero_scratch
  lea rdx, [scratch]
  mov dword [rdx], ST_WIN32_SURFACE_CI
  mov [rdx + 24], rax
  mov rax, [rbx + win_t.hwnd]
  mov [rdx + 32], rax
  mov rcx, [instance]
  xor r8d, r8d
  lea r9, [rbx + win_t.surface]
  call vkCreateWin32SurfaceKHR
  add rsp, 40
  ret

; sc_stale(rbx = a window, eax = what Vulkan said of its surface or swapchain) -> ZF: that it can't be used
; any more, and so the next present makes another (win_t.stale: swap_again): out of date, or the surface
; itself is lost, which a driver may say at any time (the displays' set-up or the session has changed).
; Without this such a window would keep its last picture for good.  Clobbers ecx
sc_stale:
  mov ecx, STALE_OLD
  cmp eax, VK_OUT_OF_DATE
  je .mark
  mov ecx, STALE_LOST
  cmp eax, VK_SURFACE_LOST
  jne .ret
.mark:
  lock or [rbx + win_t.stale], ecx
  cmp eax, eax
.ret:
  ret

; surface_again(rbx = a window that is another one since its surface was made, or whose surface is lost:
; STALE_LOST) -> eax = result: a surface of the window's as it is now.  The old one's window may have gone
; with the interface's that it lay in (gfx/screen.asm win_own); it goes too, and its swapchain first
surface_again:
  sub rsp, 40
  call queue_still
  mov eax, VK_DEVICE_LOST
  jnz .lost
  mov rcx, [device]
  mov rdx, [rbx + win_t.swapchain]
  xor r8d, r8d
  call vkDestroySwapchainKHR
  mov qword [rbx + win_t.swapchain], 0
  mov rcx, [instance]
  mov rdx, [rbx + win_t.surface]
  xor r8d, r8d
  call vkDestroySurfaceKHR
  mov qword [rbx + win_t.surface], 0
  call make_surface
  test eax, eax
  jnz .out
  mov dword [rsp + 32], 0                         ; (the queue presents to it: the graphics card has
  mov rcx, [phys]                                 ; said so of the first one, but it is to be asked of
  mov edx, [qfi]                                  ; each)
  mov r8, [rbx + win_t.surface]
  lea r9, [rsp + 32]
  call vkGetPhysicalDeviceSurfaceSupportKHR
.out:
  mov [rsp + 32], eax
  lea rcx, [queue_lock]
  call ReleaseSRWLockExclusive
  mov eax, [rsp + 32]
.lost:
  add rsp, 40
  ret

; sc_size(rbx = a window, its surface made) -> eax = 1: the size that a swapchain of its has now, its
; client area's, in win_t.sw and .sh, and the surface's capabilities in scratch + 2048; 0: it can't have
; one (minimised it is 0 x 0), or Windows doesn't say
sc_size:
  sub rsp, 40
  mov rcx, [phys]
  mov rdx, [rbx + win_t.surface]
  lea r8, [scratch + 2048]                        ; VkSurfaceCapabilitiesKHR
  call vkGetPhysicalDeviceSurfaceCapabilitiesKHR
  add rsp, 40
  test eax, eax
  jnz .none
  mov eax, [scratch + 2048 + 8]                   ; currentExtent: the client area
  mov ecx, [scratch + 2048 + 12]
  cmp eax, -1
  jne .said
  mov eax, [rbx + win_t.cw]                       ; (any will do, which Windows' surfaces never
  mov ecx, [rbx + win_t.ch]                       ; say)
.said:
  test eax, eax
  jz .none
  test ecx, ecx
  jz .none
  mov [rbx + win_t.sw], eax
  mov [rbx + win_t.sh], ecx
  mov eax, 1
  ret
.none:                                            ; (eax: the result, or 0 or a width)
  call sc_stale
  xor eax, eax
  ret

; swap_again(rbx = a window whose swapchain is to be looked at: win_t.stale) -> eax = 1: it has one
; that will do; 0: not now, the window is minimised, or out of sight in the interface (win_t.hidden);
; -1: it couldn't be made, for the next present to try again.
; It is out of date, or the window has another size (STALE_*).  A present tried while a window is
; minimised puts its swapchain out of date, for good (CONFIRMED on Ty's NVIDIA driver, live runs dp3
; to dp5; a 0 x 0 surface can't have one): until 2026-12-11 a window restored kept the picture it had.
; And the window's thread says when its client area gets another size, which one that is being dragged
; larger does at every step (gfx/screen.asm win_sized); a swapchain has one size for good.  What
; the two threads say goes by win_t.stale alone: it is taken before the size is asked for, so that a
; size that comes later is looked at the next time.
; The queue is waited for first, as the old one's images may be in use, and the semaphores its
; presents wait on (win_t.done) are the new one's too; with the queue's lock held, as it has to be for
; that.  In a window of more displays the caller holds show_lock
swap_again:
  push rsi
  push rdi
  sub rsp, 40
  mov rcx, [rbx + win_t.hwnd]
  call IsIconic
  xor esi, esi
  or eax, [rbx + win_t.hidden]
  jnz .out
  xor edi, edi
  xchg edi, [rbx + win_t.stale]
  test edi, STALE_LOST
  jz .size
  call surface_again
  test eax, eax
  jnz .back
  mov edi, STALE_OLD
.size:
  mov eax, [rbx + win_t.sw]
  mov [rsp + 32], eax
  mov eax, [rbx + win_t.sh]
  mov [rsp + 36], eax
  call sc_size
  test eax, eax
  jz .back
  inc esi
  test edi, STALE_OLD
  jnz .make
  mov eax, [rbx + win_t.sw]                       ; (its size was all there was to say, and it has
  cmp eax, [rsp + 32]                             ; that already)
  jne .make
  mov eax, [rbx + win_t.sh]
  cmp eax, [rsp + 36]
  je .out
.make:
  call queue_still
  jnz .out
  mov rcx, [device]
  mov rdx, [rbx + win_t.swapchain]                ; (0: one that couldn't be made, the last time)
  xor r8d, r8d
  call vkDestroySwapchainKHR
  mov qword [rbx + win_t.swapchain], 0
  call make_swapchain
  inc dword [sc_again]
  test eax, eax
  jz .unlock
  mov esi, -1
  call sc_stale
  lock or dword [rbx + win_t.stale], STALE_OLD
.unlock:
  lea rcx, [queue_lock]
  call ReleaseSRWLockExclusive
.out:
  mov eax, esi
  add rsp, 40
  pop rdi
  pop rsi
  ret
.back:                                            ; (0 x 0 without being minimised, or no answer: what
  lock or [rbx + win_t.stale], edi                ; it was marked with stays; without a surface the next
  test dword [rbx + win_t.stale], STALE_LOST      ; present is to try again)
  jz .out
  dec esi
  jmp .out

; make_swapchain(rbx = a window, its size and its surface's capabilities as sc_size has just left
; them) -> eax = result: its swapchain, B8G8R8A8_UNORM (the table already did
; the gamma), mailbox if there is that; and a semaphore an image, those of the swapchain before it
; kept: a present of image n waits on done[n], which may still be in use until n is acquired again,
; so one for them all broke VUID-vkQueueSubmit-pSignalSemaphores-00067 (validation, 2026-11-02)
make_swapchain:
  push rsi
  sub rsp, 32
  mov dword [rbx + win_t.mode], PRESENT_FIFO
  mov dword [tmp], 16
  mov rcx, [phys]
  mov rdx, [rbx + win_t.surface]
  lea r8, [tmp]
  lea r9, [modes]
  call vkGetPhysicalDeviceSurfacePresentModesKHR
  xor ecx, ecx
.pm:
  cmp ecx, [tmp]
  jae .pm_done
  lea rax, [modes]
  cmp dword [rax + rcx*4], PRESENT_MAILBOX
  jne .pm_next
  mov dword [rbx + win_t.mode], PRESENT_MAILBOX
.pm_next:
  inc ecx
  jmp .pm
.pm_done:
  call zero_scratch
  lea rdx, [scratch]                              ; VkSwapchainCreateInfoKHR
  mov dword [rdx], ST_SWAPCHAIN_CI
  mov rax, [rbx + win_t.surface]
  mov [rdx + 24], rax
  ; the images: the surface's minimum + 1 (one shown, one being drawn into), at most maxImageCount
  ; (0: no limit) and the SWAP_MAX a win_t holds.  A spare with mailbox (minimum + 2) was tried on
  ; 2026-11-13 and taken out the same day: with the window in front, the swapchain on this PC is one
  ; that keeps every present for a refresh, in turn, and with -b 65% of the acquires still waited
  ; about a refresh.  There a spare image only lets one more frame queue up, a refresh later on the
  ; screen.  (win_show's acquire no longer waits.)
  mov eax, [scratch + 2048]                       ; minImageCount
  inc eax
  mov ecx, [scratch + 2048 + 4]                   ; maxImageCount
  test ecx, ecx
  jz .cnt_max
  cmp eax, ecx
  jbe .cnt_max
  mov eax, ecx
.cnt_max:
  mov ecx, SWAP_MAX
  cmp eax, ecx
  cmova eax, ecx
  mov [rdx + 32], eax
  mov dword [rdx + 36], FMT_B8G8R8A8_UNORM
  mov dword [rdx + 40], 0                         ; SRGB_NONLINEAR (the only colour space)
  mov eax, [rbx + win_t.sw]
  mov [rdx + 44], eax
  mov eax, [rbx + win_t.sh]
  mov [rdx + 48], eax
  mov dword [rdx + 52], 1
  mov dword [rdx + 56], USAGE_TRANSFER_DST
  mov eax, [scratch + 2048 + 40]                  ; currentTransform
  mov [rdx + 80], eax
  mov dword [rdx + 84], 1                         ; COMPOSITE_ALPHA_OPAQUE
  mov eax, [rbx + win_t.mode]
  mov [rdx + 88], eax
  mov dword [rdx + 92], 1                         ; clipped
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [rbx + win_t.swapchain]
  call vkCreateSwapchainKHR
  test eax, eax
  jz .made
  mov qword [rbx + win_t.swapchain], 0            ; (whatever it left there)
  jmp .out
.made:
  mov dword [rbx + win_t.n], SWAP_MAX
  mov rcx, [device]
  mov rdx, [rbx + win_t.swapchain]
  lea r8, [rbx + win_t.n]
  lea r9, [rbx + win_t.imgs]
  call vkGetSwapchainImagesKHR
  test eax, eax                                   ; (VK_INCOMPLETE: the driver made more)
  jnz .out
  xor esi, esi                                    ; the semaphores it hasn't got yet
.sem:
  lea r9, [rbx + win_t.done]
  lea r9, [r9 + rsi*8]
  cmp qword [r9], 0
  jne .has
  call zero_scratch
  lea rdx, [scratch]
  mov dword [rdx], ST_SEMAPHORE_CI
  mov rcx, [device]
  xor r8d, r8d
  call vkCreateSemaphore
  test eax, eax
  jnz .out
.has:
  inc esi
  cmp esi, [rbx + win_t.n]
  jb .sem
  xor eax, eax
.out:
  add rsp, 32
  pop rsi
  ret

; ── what is as large as the frame buffer ────────────────────────────────────────────────────────
; The images, the two buffers and the pipelines that go by the frame buffer's size (g_recfg's) or the
; multisample store's (g_mss_*): made at the start (vk_pipe), and again once IRIX has loaded a video
; format of another size (disp_format)

; make_fb(rbx = its place) -> eax = result: a frame buffer's image: fb, or a layer (lay_to)
make_fb:
  mov ecx, FMT_R16G16B16A16_UINT
  mov edx, USAGE_STORAGE | USAGE_TRANSFER_DST | USAGE_TRANSFER_SRC   ; (cleared; dumps and host reads)
  mov r8, rbx
  imul eax, [g_recfg + recfg.w], FB_BANDS         ; (the colour buffers, the depth, the accumulators,
  mov [mk_w], eax                                 ; the plane words)
  jmp make_image

; make_sized() -> eax = result: the images fb, disp and cb, and the buffers rb and mss (the header)
make_sized:
  push rbx
  sub rsp, 32
  STEP 8
  lea rbx, [fb_img]
  call make_fb
  CHECK
  mov dword [lay_ok], 1                           ; (the layers: made again when they are used)
  mov ecx, FMT_R8G8B8A8_UNORM
  mov edx, USAGE_STORAGE | USAGE_TRANSFER_SRC | USAGE_TRANSFER_DST   ; (cleared)
  lea r8, [disp_img]
  STEP 9
  call make_image
  CHECK
  mov ecx, FMT_R16G16B16A16_UINT
  mov edx, USAGE_STORAGE | USAGE_TRANSFER_SRC | USAGE_TRANSFER_DST   ; (a host read copies it:
  lea r8, [cb_img]                                ; vk_read_fb; a capture's restore fills it: vk_fb_in)
  call make_image
  CHECK
  call fb_bytes                                   ; (the frame buffer's pixels, vk_dump_fb; the
  imul ecx, eax, FB_BANDS                         ; source of a restore's, vk_fb_in)
  mov edx, BUF_USAGE_TRANSFER_DST | BUF_USAGE_TRANSFER_SRC
  lea r8, [rb_buf]
  lea r9, [rb_ptr]
  mov dword [mk_also], MEM_HOST_CACHED            ; (the host reads it: dumps, host reads, captures)
  STEP 16
  call make_buffer
  CHECK
  mov ecx, [g_mss_n]                              ; the multisample store: g_mss_n x g_mss_w x
  imul ecx, [g_mss_w]                             ; g_mss_h samples of 16 bytes (raster.comp's sm:
  imul ecx, [g_mss_h]                             ; colour, depth, stencil), one when there are none
  shl ecx, 4                                      ; (a format's tiles bound it, 80 x 8 pixels a
  mov eax, 16                                     ; tile and RM: 80 MiB an RM at most)
  cmp ecx, eax
  cmovb ecx, eax
  mov edx, BUF_USAGE_STORAGE | BUF_USAGE_TRANSFER_DST   ; (cleared: clear_sized)
  lea r8, [mss_buf]
  xor r9d, r9d
  call make_buffer
.fail:
  BACK 32, rbx

; each_image(rcx = a routine, edx = how many): the routine for so many images, the last layer's first,
; rbx = its place (the handles 0 where there is none): IMAGES for all of them, LAYERS for the layers'
; alone.  Keeps rsi
each_image:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  lea rbx, [lay_img + 24 * LAYERS]
.image:
  sub rbx, 24
  call rsi
  dec edi
  jnz .image
  BACK 32, rbx, rsi, rdi

; drop_sized(): those destroyed, and the layers; nothing on the GPU uses them any more
drop_sized:
  push rbx
  sub rsp, 32
  lea rcx, [drop_image]
  mov edx, IMAGES
  call each_image
  lea rbx, [rb_buf]
  call drop_buffer
  lea rbx, [mss_buf]
  call drop_buffer
  BACK 32, rbx

; make_pipes() -> eax = result: the compute pipelines, and venice HLE's GL ones if they can be
; (gl_pipes), each compiled for the frame buffer's size and the store's samples (spec_set)
make_pipes:
  push rbx
  sub rsp, 32
  STEP 15
  lea rbx, [pipes]
.pipe:
  mov rcx, [rbx]
  mov edx, [rbx + 8]
  mov r8, [rbx + 16]
  add r8, rbp
  mov r9, [rbx + 24]
  call make_pipeline
  CHECK
  add rbx, 32
  cmp qword [rbx], 0
  jne .pipe
  call gl_pipes
  xor eax, eax
.fail:
  BACK 32, rbx

; drop_pipes(): those destroyed, and the GL ones' framebuffer
drop_pipes:
  push rbx
  sub rsp, 32
  lea rbx, [pipes]
.pipe:
  mov rcx, [rbx + 16]                             ; (its handle's place in the pipe)
  add rcx, rbp
  call .drop
  add rbx, 32
  cmp qword [rbx], 0
  jne .pipe
  xor ebx, ebx
.gl:
  lea rcx, [pipe_gl]
  lea rcx, [rcx + rbx*8]
  call .drop
  inc ebx
  cmp ebx, GL_PIPES
  jb .gl
  mov rcx, [device]
  mov rdx, [gl_fbuf]
  mov qword [gl_fbuf], 0
  xor r8d, r8d
  call vkDestroyFramebuffer
  BACK 32, rbx
.drop:                                            ; rcx = &pipeline: destroyed, its handle 0
  mov rdx, [rcx]
  mov qword [rcx], 0
  mov rcx, [device]
  xor r8d, r8d
  jmp vkDestroyPipeline                           ; (this call's shadow space is .drop's caller's)

; write_dset(ecx = a layer): its descriptor set's seven, what they are now: the frame buffer's (0)
; or its own image, or for one that there was no room for the copy buffer (lay_to)
write_dset:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov ebx, ecx
  call zero_scratch
  lea rsi, [scratch + 512]                        ; image infos at +0 / +24 / +48, buffer infos at +96 / +120 / +144 / +168
  lea eax, [rbx + rbx*2]
  mov rax, [rbp + rax*8 + PIPE_OFS(fb_view)]
  test rax, rax
  cmovz rax, [cb_view]
  mov [rsi + 8], rax
  mov dword [rsi + 16], LAYOUT_GENERAL
  mov rax, [disp_view]
  mov [rsi + 24 + 8], rax
  mov dword [rsi + 24 + 16], LAYOUT_GENERAL
  mov rax, [cb_view]
  mov [rsi + 48 + 8], rax
  mov dword [rsi + 48 + 16], LAYOUT_GENERAL
  mov rax, [draw_buf]
  mov [rsi + 96], rax
  mov qword [rsi + 96 + 16], -1                   ; range VK_WHOLE_SIZE
  mov rax, [lut_buf]
  mov [rsi + 120], rax
  mov qword [rsi + 120 + 16], -1
  mov rax, [bins_buf]
  mov [rsi + 144], rax
  mov qword [rsi + 144 + 16], -1
  mov rax, [mss_buf]
  mov [rsi + 168], rax
  mov qword [rsi + 168 + 16], -1
  mov r8, [rbp + rbx*8 + PIPE_OFS(dset)]
  lea rdi, [scratch]                              ; VkWriteDescriptorSet[7]
  xor ecx, ecx
.wr:
  imul edx, ecx, 64
  lea rbx, [rdi + rdx]
  mov dword [rbx], ST_WRITE_DSET
  mov [rbx + 16], r8
  mov [rbx + 24], ecx
  mov dword [rbx + 32], 1
  cmp ecx, 6                                      ; (6: a buffer, its info at +168)
  je .wr_buf
  test ecx, 1
  jnz .wr_buf
  mov dword [rbx + 36], DESC_STORAGE_IMAGE
  mov eax, ecx
  shr eax, 1
  imul eax, eax, 24
  lea rax, [rsi + rax]
  mov [rbx + 40], rax
  jmp .wr_next
.wr_buf:
  mov dword [rbx + 36], DESC_STORAGE_BUFFER
  mov eax, ecx
  shr eax, 1
  imul eax, eax, 24
  lea rax, [rsi + 96 + rax]
  mov [rbx + 48], rax
.wr_next:
  inc ecx
  cmp ecx, 7
  jb .wr
  mov rcx, [device]
  mov edx, 7
  mov r8, rdi
  xor r9d, r9d
  mov qword [rsp + 32], 0
  call vkUpdateDescriptorSets
  BACK 48, rbx, rsi, rdi

; clear_image(rbx = an image's place): recorded into the open command buffer: the image to GENERAL and
; cleared to 0; nothing when there is none
clear_image:
  mov rcx, [rbx]
  test rcx, rcx
  jz set_bind.out
  sub rsp, 56
  mov edx, LAYOUT_UNDEFINED
  mov r8d, LAYOUT_GENERAL
  call image_barrier
  lea rax, [scratch + 1536]                       ; VkClearColorValue (zero) + range
  vpxor xmm0, xmm0, xmm0
  vmovdqu [rax], xmm0
  mov dword [rax + 16], 1
  mov dword [rax + 20], 0
  mov dword [rax + 24], 1
  mov dword [rax + 28], 0
  mov dword [rax + 32], 1
  mov rcx, [cmdbuf]
  mov rdx, [rbx]
  mov r8d, LAYOUT_GENERAL
  mov r9, rax
  mov dword [rsp + 32], 1
  lea rax, [rax + 16]
  mov [rsp + 40], rax
  call vkCmdClearColorImage
  add rsp, 56
  ret

; clear_sized(): every image cleared (the display too: a present of the other pipe's can come before
; its first), and the multisample store
clear_sized:
  sub rsp, 56
  lea rcx, [clear_image]
  mov edx, IMAGES
  call each_image
  mov rcx, [cmdbuf]                               ; the multisample store: zeros (raster.c ms_alloc's
  mov rdx, [mss_buf]                              ; calloc: depth 0, stencil 0)
  xor r8d, r8d
  mov r9, -1                                      ; VK_WHOLE_SIZE
  mov dword [rsp + 32], 0
  call vkCmdFillBuffer
  add rsp, 56
  ret

; u32 vk_pipe(): 0 = ok (after vk_init): what a pipe draws with, its images, buffers, pipelines and
; frame slots, and the state a run starts from.  In a process that keeps them from a batch run to
; the next (vk_kept), only the last
vk_pipe:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 112
  call kept                                       ; (none yet: zeros)
  mov rsi, rax
  lea rdi, [rbp + vk_obj]
  mov ecx, VK_OBJ_BYTES
  rep movsb
  cmp qword [cmdpool], 0
  je .images
  call fill_lut
  jmp .start

  ; images and buffers
.images:
  mov ecx, NSLOT * SLOT_BYTES + 2 * draw_t_size   ; the slots' regions (the header), and what
  mov edx, BUF_USAGE_STORAGE                      ; raster.comp reads past the last record
  mov dword [mk_also], MEM_DEVICE_LOCAL           ; (rec_load)
  lea r8, [draw_buf]
  lea r9, [draw_ptr]
  STEP 10
  call make_buffer
  CHECK
  mov ecx, NSLOT * DISPLAY_WORDS * 4              ; gamma, colormap, display IDs: a copy a slot
  mov edx, BUF_USAGE_STORAGE
  lea r8, [lut_buf]
  lea r9, [lut_map]
  STEP 11
  call make_buffer
  CHECK
  mov ecx, BINS_WORDS * 4                         ; the bins (device-local; bins.glsl; the source of
  mov edx, BUF_USAGE_STORAGE | BUF_USAGE_INDIRECT | BUF_USAGE_TRANSFER_DST | BUF_USAGE_TRANSFER_SRC   ; vk_read_tm's copy)
  lea r8, [bins_buf]
  xor r9d, r9d
  STEP 12
  call make_buffer
  CHECK
  call make_sized
  CHECK
  call fill_lut

  ; descriptors: 0 fb, 1 draw, 2 disp, 3 lut, 4 the copy buffer, 5 the bins, 6 the multisample
  ; store, one layout for every pipeline (the GL pipeline's vertex and fragment stages too: fb and
  ; the draw buffer)
  call zero_scratch
  lea rax, [scratch + 256]                        ; VkDescriptorSetLayoutBinding[7]
  xor ecx, ecx
.bind:
  imul edx, ecx, 24
  mov [rax + rdx], ecx                            ; binding
  mov dword [rax + rdx + 4], DESC_STORAGE_IMAGE
  cmp ecx, 6                                      ; (the odd ones and 6: buffers)
  je .bind_buf
  test ecx, 1
  jz .bind_img
.bind_buf:
  mov dword [rax + rdx + 4], DESC_STORAGE_BUFFER
.bind_img:
  mov dword [rax + rdx + 8], 1
  mov dword [rax + rdx + 12], STAGE_COMPUTE | STAGE_VERTEX | STAGE_FRAGMENT
  inc ecx
  cmp ecx, 7
  jb .bind
  lea rdx, [scratch]                              ; VkDescriptorSetLayoutCreateInfo
  mov dword [rdx], ST_DSL_CI
  mov dword [rdx + 20], 7
  mov [rdx + 24], rax
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [dsl]
  STEP 13
  call vkCreateDescriptorSetLayout
  CHECK
  call zero_scratch
  lea rax, [scratch + 256]                        ; VkPushConstantRange
  mov dword [rax], STAGE_COMPUTE
  mov dword [rax + 4], 0
  mov dword [rax + 8], 12                         ; pcv: n, base, tex (present.comp: pc_slot)
  lea rdx, [scratch]                              ; VkPipelineLayoutCreateInfo
  mov dword [rdx], ST_PIPELINE_LAYOUT_CI
  mov dword [rdx + 20], 1
  lea rcx, [dsl]
  mov [rdx + 24], rcx
  mov dword [rdx + 32], 1
  mov [rdx + 40], rax
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [plyt]
  STEP 14
  call vkCreatePipelineLayout
  CHECK
  call gl_setup                                   ; (venice HLE's GL pipelines', if they can be)
  call make_pipes
  CHECK
  call zero_scratch
  lea rax, [scratch + 256]                        ; VkDescriptorPoolSize[2]
  mov dword [rax], DESC_STORAGE_IMAGE
  mov dword [rax + 4], 3 * (1 + LAYERS)
  mov dword [rax + 8], DESC_STORAGE_BUFFER
  mov dword [rax + 12], 4 * (1 + LAYERS)
  lea rdx, [scratch]                              ; VkDescriptorPoolCreateInfo
  mov dword [rdx], ST_DPOOL_CI
  mov dword [rdx + 20], 1 + LAYERS                ; maxSets
  mov dword [rdx + 24], 2
  mov [rdx + 32], rax
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [dpool]
  STEP 17
  call vkCreateDescriptorPool
  CHECK
  call zero_scratch
  lea rdi, [scratch + 256]                        ; (the layout, for each set)
  mov ecx, 1 + LAYERS
  mov rax, [dsl]
  rep stosq
  lea rdx, [scratch]                              ; VkDescriptorSetAllocateInfo
  mov dword [rdx], ST_DSET_AI
  mov rax, [dpool]
  mov [rdx + 16], rax
  mov dword [rdx + 24], 1 + LAYERS
  lea rax, [scratch + 256]
  mov [rdx + 32], rax
  mov rcx, [device]
  lea r8, [dset]
  STEP 18
  call vkAllocateDescriptorSets
  CHECK
  xor ecx, ecx
  call write_dset

  ; commands and synchronisation
  call zero_scratch
  lea rdx, [scratch]
  mov dword [rdx], ST_CMDPOOL_CI
  mov dword [rdx + 16], 2                         ; RESET_COMMAND_BUFFER
  mov eax, [qfi]
  mov [rdx + 20], eax
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [cmdpool]
  STEP 19
  call vkCreateCommandPool
  CHECK
  call zero_scratch
  lea rdx, [scratch]
  mov dword [rdx], ST_CMDBUF_AI
  mov rax, [cmdpool]
  mov [rdx + 16], rax
  mov dword [rdx + 28], NSLOT + 1
  mov rcx, [device]
  lea r8, [cmdbufs]
  STEP 20
  call vkAllocateCommandBuffers
  CHECK
  mov dword [sem_i], 0                            ; each slot's fence and acquire semaphore
.slot_next:
  call zero_scratch
  lea rdx, [scratch]
  mov dword [rdx], ST_FENCE_CI
  mov dword [rdx + 16], 1                         ; signalled: the first wait passes
  mov rcx, [device]
  xor r8d, r8d
  mov eax, [sem_i]
  lea r9, [fences]
  lea r9, [r9 + rax*8]
  STEP 21
  call vkCreateFence
  CHECK
  lea rdx, [scratch]
  mov dword [rdx], ST_SEMAPHORE_CI
  mov dword [rdx + 16], 0
  mov rcx, [device]
  xor r8d, r8d
  mov eax, [sem_i]
  lea r9, [sem_acqs]
  lea r9, [r9 + rax*8]
  call vkCreateSemaphore
  CHECK
  inc dword [sem_i]
  cmp dword [sem_i], NSLOT
  jb .slot_next

  ; the images to GENERAL, the frame buffer and the display cleared to 0
.start:
  STEP 23
  cmp dword [g_vk_times], 0                       ; the timestamps
  je .no_times
  cmp qword [ts_pool], 0                          ; (kept from the last run)
  jne .no_times
  call zero_scratch
  lea rdx, [scratch]                              ; VkQueryPoolCreateInfo
  mov dword [rdx], ST_QUERY_POOL_CI
  mov dword [rdx + 20], 2                         ; VK_QUERY_TYPE_TIMESTAMP
  mov dword [rdx + 24], NSLOT * TS_MAX
  mov rcx, [device]
  xor r8d, r8d
  lea r9, [ts_pool]
  call vkCreateQueryPool
  CHECK
.no_times:
  STEP 22
  call begin_cmd
  call clear_sized
  mov rcx, [cmdbuf]                               ; the bins: all clear, then the indirect
  mov rdx, [bins_buf]                             ; dispatch's y and z = 1 (bins.glsl)
  xor r8d, r8d
  mov r9, -1                                      ; VK_WHOLE_SIZE
  mov dword [rsp + 32], 0
  call vkCmdFillBuffer
  call full_barrier
  mov rcx, [cmdbuf]
  mov rdx, [bins_buf]
  mov r8d, 4
  mov r9d, 8
  mov dword [rsp + 32], 1
  call vkCmdFillBuffer
  call full_barrier
  xor ecx, ecx
  xor edx, edx
  call submit
  CHECK
  xor eax, eax
  jmp .out
.fail:
  call init_failed
.out:
  BACK 112, rbx, rsi, rdi, r12, r13

; void disp_format(u8 *info rcx): while the machine runs: the display has another format from here on,
; the file info's (gfx/vof.asm vof_fits has taken it): IRIX has loaded one of another size
; (sys/mpg.asm vof_loaded).  The caller holds the pipe, which has run all it was given.
;   - What is recorded is submitted, and the queue waited for: the GPU may still use what goes.
;   - The sizes (vof_set, the windows' layout scr_place), then what is as large as the frame buffer
;     or the multisample store, and the pipelines when they were compiled for another frame buffer or
;     other samples (vof.asm recfg_fb keeps the frame buffer 1280 x 1024 up to that size, and a larger
;     one in steps, so that mostly they weren't).  All of it is cleared, as at the start; the texture
;     memory (the bins buffer's TMEM) stays.
;   - No present of a window with this display in it meanwhile (show_lock: another pipe's present
;     reads disp).  The window's thread hears of it last (scr_sized), and goes to the new size if it
;     showed the old one 1:1.
;   - Should the device have no room for it, the display goes back to the size it had, cleared; if it
;     has none for that either, this and every display ends, and the machine goes on without
;     (--no-display's way: vt_none).
;   - An open capture (gfx/capture.asm) ends: its state is a frame buffer of the old size.
; It waits for the graphics driver, and the guest for it: mostly some hundredths of a second, and as
; long as the driver compiles for when the pipelines are new to it.  With --no-display, the sizes
; alone.  It aligns its own stack.
disp_format:
  cmp dword [g_cap_on], 0
  je .capped
  push rcx
  call cap_stop
  pop rcx
.capped:
  cmp dword [g_vk_none], 0
  jne .go
  VT_ROUTE vt_post_format
.go:
  push rbx
  push rsi
  push rdi
  push r12
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 64])
  and rsp, -16
  sub rsp, 64 + 16
  mov [rsp + 64], rax
  mov rsi, rcx
  mov eax, [g_vof_w]                              ; the format there was, as a file info, as far as
  bswap eax                                       ; vof_set reads one ([rsp + 32])
  mov [rsp + 32], eax
  mov eax, [g_vof_h]
  bswap eax
  mov [rsp + 36], eax
  mov eax, [g_vof_fx]
  bswap eax
  mov [rsp + 40], eax
  mov eax, [g_vof_fy]
  bswap eax
  mov [rsp + 44], eax
  mov eax, [g_vof_hz]
  bswap eax
  mov [rsp + 32 + 0x1c], eax
  cmp dword [g_vk_none], 0
  je .drawn
  call vt_post_draw                               ; (drops what is pending)
  call .sizes
  jmp .told
.drawn:
  call vk_draw                                    ; what is pending, at the old size
  cmp dword [rec_open], 0
  je .submitted
  xor ecx, ecx
  xor edx, edx
  call submit
.submitted:
  lea rcx, [show_lock]
  call AcquireSRWLockExclusive
  call queue_still
  jz .still
  call .sizes                                     ; (the displays have just ended)
  jmp .shown
.still:
  lea rcx, [queue_lock]
  call ReleaseSRWLockExclusive
  mov ebx, [g_recfg + recfg.w]                    ; what the pipelines were compiled for
  mov edi, [g_recfg + recfg.h]
  mov r12d, [g_mss_n]
.size:
  call .sizes
  call drop_sized
  call make_sized
  test eax, eax
  jnz .failed
  cmp ebx, [g_recfg + recfg.w]
  jne .pipes
  cmp edi, [g_recfg + recfg.h]
  jne .pipes
  cmp r12d, [g_mss_n]
  je .made
.pipes:
  call drop_pipes
  call make_pipes
  test eax, eax
  jnz .failed
.made:
  xor ecx, ecx
  call write_dset
  call begin_cmd
  call clear_sized
  call full_barrier
  xor ecx, ecx
  xor edx, edx
  call submit
  test eax, eax
  jz .shown
.failed:
  cmp dword [g_vk_none], 0                        ; (the displays have ended meanwhile)
  jne .shown
  call init_failed
  xor ebx, ebx                                    ; (whatever pipelines there are: made anew)
  lea rax, [rsp + 32]
  cmp rsi, rax
  mov rsi, rax
  jne .size                                       ; the size there was
  LOG "vk: no room for a display of any size: the machine goes on without one", NL
  call vk_gone
.shown:
  lea rcx, [show_lock]
  call ReleaseSRWLockExclusive
.told:
  inc dword [g_rb_gen]                            ; (nothing read back from the old one is good)
  mov dword [g_vk_dirty], 1
  call scr_sized
  LOG "vk: the display's size from here on: ", DEC dword [g_vof_w], " x ", DEC dword [g_vof_h], \
      ", the frame buffer ", DEC dword [g_recfg + recfg.w], " x ", DEC dword [g_recfg + recfg.h], \
      ", samples a pixel at most ", DEC dword [g_mss_n], NL
  mov rsp, [rsp + 64]
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.sizes:                                           ; the sizes, by the file info rsi
  sub rsp, 40
  mov rcx, rsi
  call vof_set
  call scr_place
  add rsp, 40
  ret

; kept() -> rax = the pipe's place in vk_kept.  Clobbers rdx
kept:
  mov eax, [g_pipe_no]
  imul eax, eax, VK_OBJ_BYTES
  lea rdx, [vk_kept]
  add rax, rdx
  ret

; fill_lut(): vk_lut, the emulator's own display tables, with the gamma table IRIX loads (the
; header) until the guest loads its own: DAC entry i = floor(255 * (i / 1023) ** (1 / 1.7) + 0.5)
; in each of R, G and B (bits 7:0, 15:8, 23:16), the display table's words 4 i .. 4 i + 3
fill_lut:
  sub rsp, 24
  mov rdx, [disp_master_ptr]
  mov [vk_lut], rdx
  xor ecx, ecx                                    ; the entry, i
.loop:
  xor eax, eax
  test ecx, ecx
  jz .put                                         ; (0: 0)
  mov [rsp], ecx
  fld qword [d_inv_gamma]
  fild dword [rsp]
  fdiv qword [d_1023]                             ; x = i / 1023 (> 0)
  fyl2x                                           ; e = log2(x) / 1.7
  fld st0
  frndint
  fsub st1, st0                                   ; st1 = fraction, st0 = integer part
  fxch st1
  f2xm1
  fld1
  faddp st1, st0                                  ; 2 ** fraction
  fscale                                          ; * 2 ** integer part
  fstp st1
  fmul qword [d_255]
  fadd qword [d_half]
  fstp qword [rsp + 8]
  vcvttsd2si eax, [rsp + 8]                       ; floor (positive)
  imul eax, eax, 0x010101                         ; the same in R, G and B
.put:
  mov r8d, ecx
  shl r8d, 4
  mov [rdx + r8], eax                             ; the 12-bit values 4 i .. 4 i + 3
  mov [rdx + r8 + 4], eax
  mov [rdx + r8 + 8], eax
  mov [rdx + r8 + 12], eax
  inc ecx
  cmp ecx, GAMMA_LUT / 4
  jb .loop
  add rsp, 24
  ret

; ── per frame ───────────────────────────────────────────────────────────────────────────────────

; void vk_draw(): record the pending entries' draw into the open slot (submitted later: the
; header), then g_draw_n = 0 (and g_vk_dirty = 1 if there were any).  The entries are copied into
; the slot's region after what its earlier dispatches use; a full region submits the slot first.
; It aligns its own stack: raster.asm calls it from deep in its paths (new_entry, new_entries
; when the list is full), and one of them, raster_word's .fill, called it 8 bytes off; the
; drivers' movaps then faulted (nvoglv64 in vkCmdDispatch, the validation layer in
; vkWaitForFences), 2026-11-03.
vk_draw:
  cmp dword [g_vt_on], 0
  jne .vt
  mov rax, [g_draw_cur]                           ; one thread: raster.asm's list
  mov [vx_src], rax
  mov eax, [g_draw_n]
  mov [vx_n], eax
  mov dword [g_draw_n], 0
  inc dword [g_draw_batch]                        ; (a list sent: raster.asm fog_ensure)
  jmp .run
.vt:
  mov eax, [gs:0x48]                              ; another thread: post the list (vkthread);
  cmp eax, [vt_tid]                               ; on the Vulkan thread vx_src and vx_n are an
  jne vt_post_draw                                ; item's, or 0 (vk_present's own vk_draw)
.run:
  push rbx
  push rsi
  push rdi
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 64])
  and rsp, -16
  sub rsp, 64 + 16
  mov [rsp + 64], rax
  PS_TSC                                          ; (pstat: its time, and the calls with work)
  mov [vkd_t0], rax
  mov ebx, [vx_n]
  test ebx, ebx
  jz .out
  inc qword [g_pps + PS_VKDRAWN]
  mov rcx, [vx_src]                               ; the entries, into the slot's region
  imul edx, ebx, draw_t_size
  call slot_put
  mov [draw_base], eax                            ; (in words)
  ; The batches: BATCH entries at most, and cut before a Copy (an Image record of references)
  ; that follows a Snap and before a Snap that follows a Copy.  A Copy reads the copy buffer at
  ; other pixels than its own, so the Snap that wrote them must be done everywhere first, and no
  ; Snap may write cb while a Copy reads it; everything else an entry reads is its own pixel
  ; (raster.comp).  Each batch: the tile count cleared, edgerun.comp if it has Edge records,
  ; bin.comp, then raster.comp over the tiles it marked, barriers between, with the pipeline that
  ; has what the batch does (rv_spec).
  xor esi, esi                                    ; esi = the batch's first entry
.batch:
  cmp esi, ebx
  jae .batches_done
  mov edi, esi                                    ; edi = past its last
  xor r10d, r10d                                  ; bit 0: it has a Snap, bit 1: a Copy, bit 2:
  xor r8d, r8d                                    ; an Edge record; r8d = its types (a bit each),
  xor r9d, r9d                                    ; r9d its Tris' flags (and its Edges'
  xor r11d, r11d                                  ; fragments'), r11d its Edges'
.scan:
  cmp edi, ebx
  jae .cut
  mov eax, edi
  sub eax, esi
  cmp eax, BATCH
  jae .cut
  imul eax, edi, draw_t_size
  mov rcx, [vx_src]
  add rcx, rax                                    ; rcx = the entry
  mov eax, [rcx + draw_t.type]
  cmp eax, DRAW_GL                                ; venice HLE's GL records: a render pass of
  jne .not_gl                                     ; their own (gl_run), after the compute
  cmp edi, esi                                    ; entries before them
  jne .cut
  mov ecx, esi
  mov edx, ebx
  call gl_run
  mov esi, eax
  jmp .batch
.not_gl:
  cmp eax, DRAW_TRI
  jne .not_tri
  or r9d, [rcx + TRI_FLAGS*4]
  jmp .scan_next
.not_tri:
  cmp eax, DRAW_EDGE
  jne .not_edge
  or r10d, 4
  mov edx, [rcx + EDGE_FLAGS*4]
  or r11d, edx
  test edx, 32                                    ; its fragment block, a Tri's words: past its
  jz .scan_next                                   ; own two entries, or three with the rows or a
  add rcx, 2 * draw_t_size                        ; smooth line's table, or four with a smooth
  test edx, 14                                    ; point's (raster.comp edge)
  jz .edge_rows
  add rcx, draw_t_size
.edge_rows:
  test edx, 16
  jz .edge_point
  add rcx, 2 * draw_t_size
.edge_point:
  or r9d, [rcx + TRI_FLAGS*4]
  jmp .scan_next
.not_edge:
  cmp eax, DRAW_SNAP
  jne .not_snap
  test r10d, 2
  jnz .cut
  or r10d, 1
  jmp .scan_next
.not_snap:
  cmp eax, DRAW_IMAGE                             ; (a copy: an Image record of references)
  jne .not_image
  cmp dword [rcx + IMG_KIND*4], IMAGE_REF
  jne .scan_next
  test r10d, 1
  jnz .cut
  or r10d, 2
  jmp .scan_next
.not_image:
  cmp eax, DRAW_TO                                ; what comes next goes into another layer
  jne .scan_next
  cmp edi, esi
  jne .cut
  mov ecx, [rcx + draw_t.x0]
  call lay_to
  inc esi
  jmp .batch
.scan_next:
  bts r8d, eax
  inc edi
  jmp .scan
.cut:
  mov [bflags], r10d                              ; (the calls below clobber r8 - r11)
  and r8d, RV_ALL
  mov [spec_has + spec_t.kinds], r8d
  movzx r9d, r9w                                  ; (past bit 15: where a fog record is)
  mov [spec_has + spec_t.flags], r9d
  mov [spec_has + spec_t.edge], r11d
  mov dword [spec_has + spec_t.wid], 0
  mov dword [spec_has + spec_t.blend], 0
  mov rcx, [cmdbuf]                               ; the tile count = 0 (bins.glsl COUNT)
  mov rdx, [bins_buf]
  xor r8d, r8d
  mov r9d, 4
  mov dword [rsp + 32], 0
  call vkCmdFillBuffer
  call full_barrier
  mov eax, edi
  sub eax, esi
  mov [pcv], eax                                  ; n
  imul eax, esi, DRAW_WORDS
  add eax, [draw_base]
  mov [pcv + 4], eax                              ; base (words)
  lea rcx, [pcv]
  call push_pc
  test dword [bflags], 4                          ; Edge records: their rows first (edgerun.comp,
  jz .no_edge                                     ; a workgroup per entry)
  mov rcx, [pipe_run]
  mov edx, [pcv]
  mov r8d, 1
  call dispatch
.no_edge:
  mov rcx, [pipe_bin]
  mov edx, [pcv]                                  ; (a workgroup per entry)
  mov r8d, 1
  call dispatch
  lea rcx, [rv_spec]
  call spec_pick
  lea r8, [pipe_raster]
  mov r8, [r8 + rax*8]
  mov rcx, [cmdbuf]
  mov edx, 1
  call vkCmdBindPipeline
  mov rcx, [cmdbuf]                               ; a workgroup per tile marked
  mov rdx, [bins_buf]
  xor r8d, r8d
  call vkCmdDispatchIndirect
  inc qword [g_pps + PS_DISP]
  call full_barrier                               ; (what is recorded next sees its writes)
  mov ecx, TK_RASTER
  call ts_mark
  mov esi, edi
  jmp .batch
.batches_done:
  cmp dword [g_vt_on], 0                          ; (with the Vulkan thread its poster said so)
  jne .out
  mov dword [g_vk_dirty], 1
.out:
  mov dword [vx_n], 0
  PS_TSC
  sub rax, [vkd_t0]
  add [g_pps + PS_VKDRAW], rax
  mov rsp, [rsp + 64]
  pop rdi
  pop rsi
  pop rbx
  ret

; gl_begin(ecx = the pass's key, gl_pass's): gl_run's render pass begun, the descriptor set bound
; for graphics and the viewport the screen's (gl.vert maps the record's viewport itself: x and y
; aren't clipped to it on the RE), everything else a record needs yet to be set (gr_pipe ..); for
; a multisampled one the tile count cleared first, for the tiles its fragments mark (gl.frag
; tile_mark)
gl_begin:
  push rdi
  sub rsp, 64
  mov [gr_key], ecx
  test ecx, ecx
  jz .barrier
  mov rcx, [cmdbuf]                               ; (bins.glsl COUNT)
  mov rdx, [bins_buf]
  xor r8d, r8d
  mov r9d, 4
  mov dword [rsp + 32], 0
  call vkCmdFillBuffer
.barrier:
  call full_barrier
  lea rdx, [scratch + 2048]                       ; VkRenderPassBeginInfo
  vpxor xmm0, xmm0, xmm0
  vmovdqu [rdx], xmm0
  vmovdqu [rdx + 16], xmm0
  vmovdqu [rdx + 32], xmm0
  vmovdqu [rdx + 48], xmm0
  mov dword [rdx], ST_RP_BEGIN
  mov rax, [gl_rp]
  mov [rdx + 16], rax
  mov rax, [gl_fbuf]
  mov [rdx + 24], rax
  mov eax, [g_recfg + recfg.w]                    ; the render area: the screen
  mov [rdx + 40], eax
  mov eax, [g_recfg + recfg.h]
  mov [rdx + 44], eax
  mov rcx, [cmdbuf]
  xor r8d, r8d                                    ; VK_SUBPASS_CONTENTS_INLINE
  call vkCmdBeginRenderPass
  mov ecx, [lay]
  xor edx, edx                                    ; VK_PIPELINE_BIND_POINT_GRAPHICS
  mov r8, [gl_plyt]
  call set_bind
  lea r9, [scratch + 2144]                        ; VkViewport: depth 0 .. 1
  mov dword [r9], 0
  mov dword [r9 + 4], 0
  cvtsi2ss xmm0, dword [g_recfg + recfg.w]
  movss [r9 + 8], xmm0
  cvtsi2ss xmm0, dword [g_recfg + recfg.h]
  movss [r9 + 12], xmm0
  mov dword [r9 + 16], 0
  mov dword [r9 + 20], 0x3f800000
  mov rcx, [cmdbuf]
  xor edx, edx
  mov r8d, 1
  call vkCmdSetViewport
  lea rdi, [gr_pipe]
  mov ecx, GR_WORDS
  or eax, -1
  rep stosd
  add rsp, 64
  pop rdi
  ret

; gl_end(): gl_run's render pass ended, if there's one open, and a full barrier: what is recorded
; next sees what it drew.  After a multisampled one, whose fragments drew samples alone, the
; pixels they are of (resolve.comp, over the tiles they marked), and another
gl_end:
  cmp dword [gr_key], -1
  je .none
  push rbx
  sub rsp, 32
  mov ebx, [gr_key]
  mov dword [gr_key], -1
  mov rcx, [cmdbuf]
  call vkCmdEndRenderPass
  call full_barrier
  mov ecx, TK_GL
  call ts_mark
  test ebx, ebx
  jz .out
  mov eax, ebx                                    ; (no colour buffer: none marked)
  shr eax, 16
  cmp eax, 3
  je .out
  mov rcx, [cmdbuf]
  mov edx, 1                                      ; VK_PIPELINE_BIND_POINT_COMPUTE
  mov r8, [pipe_resolve]
  call vkCmdBindPipeline
  mov [pcv], ebx
  mov eax, [g_mss_w]
  mov [pcv + 4], eax
  lea rcx, [pcv]
  call push_pc
  mov rcx, [cmdbuf]
  mov rdx, [bins_buf]
  xor r8d, r8d
  call vkCmdDispatchIndirect
  inc qword [g_pps + PS_DISP]
  call full_barrier
  mov ecx, TK_RESOLVE
  call ts_mark
.out:
  add rsp, 32
  pop rbx
.none:
  ret

; gl_places(): the samples' places of the records drawn next in a multisampled pass (gr_key, gr_places:
; the block's four words, sample s's place (i, j) in bits 6 (s & 3) + 5 .. 6 (s & 3) of word s >> 2, i
; in the low three: signed eighths of a pixel from its middle, frag.glsl ms_pos), turned with the
; framebuffer, 1/2 - i / 8, and 1/16 of a pixel less: (15 - 2 (i ^ 4)) / 16, 1/16 .. 15/16 (the RE's
; -4/8 would be the device's 1, past its range: gl.vert moves the primitive 1/16 of a pixel with
; them, gl.frag at_mid takes its inputs back)
gl_places:
  push rbx
  sub rsp, 32
  lea rdx, [scratch + 2200]                       ; VkSampleLocationsInfoEXT
  mov dword [rdx], ST_SL_INFO
  mov qword [rdx + 8], 0
  mov r8d, [gr_key]
  and r8d, 31
  mov [rdx + 16], r8d                             ; sampleLocationsPerPixel
  mov dword [rdx + 20], 1                         ; (a grid of one pixel)
  mov dword [rdx + 24], 1
  mov [rdx + 28], r8d
  lea r9, [scratch + 2240]                        ; VkSampleLocationEXT[N]
  mov [rdx + 32], r9
  vmovss xmm2, [f_gl_lo]                          ; (1/16)
  lea r10, [gr_places]
  xor ecx, ecx                                    ; the sample
  xor ebx, ebx                                    ; its word's places, from bit 0
.place:
  test ecx, 3
  jnz .cell
  mov eax, ecx
  shr eax, 2
  mov ebx, [r10 + rax*4]
.cell:
  mov eax, ebx
  and eax, 7
  xor eax, 4                                      ; (i + 4: 0 .. 7)
  neg eax
  lea eax, [rax*2 + 15]                           ; (15 - 2 (i + 4): 16 (1/2 - i / 8 - 1/16))
  vcvtsi2ss xmm0, xmm0, eax
  vmulss xmm0, xmm0, xmm2
  vmovss [r9 + rcx*8], xmm0
  mov eax, ebx
  shr eax, 3
  and eax, 7
  xor eax, 4
  neg eax
  lea eax, [rax*2 + 15]
  vcvtsi2ss xmm0, xmm0, eax
  vmulss xmm0, xmm0, xmm2
  vmovss [r9 + rcx*8 + 4], xmm0
  shr ebx, 6
  inc ecx
  cmp ecx, r8d
  jb .place
  mov rcx, [cmdbuf]
  call [gl_set_sl]
  BACK 32, rbx

; gl_pass(rdi = a GL record, its scissor, in raster pixels, at scratch + 2112) -> eax = the key of
; the render pass it is drawn in: 0 one that draws a fragment a pixel (gl.frag itself finds a
; multisampled record's samples in it); or a multisampled one, whose pipelines have the device
; find the samples (gv_spec's GM_ROWS): N | RGB 8/8/8 << 8 | [DR_BUF] << 16, for a multisampled RGB
; record of triangles, lines' rectangles or points' squares whose scissor lies in the
; multisample store, and then rdx = its multisample block.  Clobbers rcx, r8, r9
gl_pass:
  xor eax, eax
  cmp dword [gl_msok], 0
  je .out
  cmp [g_vk_ms1], eax
  jne .out
  mov r8d, [rdi + GL_FLAGS*4]
  mov ecx, r8d
  and ecx, GL_F_MS | GL_F_RGB | GL_F_PLANE
  cmp ecx, GL_F_MS | GL_F_RGB
  jne .out
  mov ecx, [rdi + GL_KIND*4]
  mov edx, GM_KINDS
  bt edx, ecx
  jnc .out
  mov edx, [rdi + GL_BLOCKS*4]                    ; the block: past the ones before it (gl_blk)
  lea r9, [gl_blk]
.block:
  mov ecx, [r9]
  cmp ecx, GL_F_MS
  je .at
  test ecx, r8d
  jz .block_next
  add edx, [r9 + 4]
.block_next:
  add r9, 8
  jmp .block
.at:
  lea rdx, [rdi + rdx*4]
  mov r8d, [rdx + GL_MB_N*4]
  mov ecx, r8d                                    ; N: 4, 8 or 16, and no more than the store has
  and ecx, 31
  cmp ecx, [g_mss_n]
  ja .out
  lea r9d, [rcx - 1]
  test r9d, ecx
  jnz .out
  cmp ecx, 4
  jb .out
  mov ecx, [rdx + GL_MB_W*4]                      ; the store as it is, and the scissor in it
  cmp ecx, [g_mss_w]
  jne .out
  mov r9d, [scratch + 2112]
  add r9d, [scratch + 2112 + 8]
  cmp r9d, ecx
  ja .out
  mov ecx, [rdx + GL_MB_H*4]
  cmp ecx, [g_mss_h]
  jne .out
  mov r9d, [scratch + 2112 + 4]
  add r9d, [scratch + 2112 + 12]
  cmp r9d, ecx
  ja .out
  mov ecx, [rdi + DR_BUF*4]
  cmp ecx, 6
  ja .out
  shl ecx, 16
  mov eax, r8d
  and eax, 0x100 | 31
  or eax, ecx
.out:
  ret

; u32 gl_run(u32 first ecx, u32 n edx) -> eax: venice HLE's GL records (gfx.inc DRAW_GL) from
; entry first of the list vk_draw is drawing (n entries: vx_src, and in the draw buffer from
; draw_base) up to the first entry of another type, the entry after them returned.  Render passes
; (gl_begin, gl_end) with a draw a record, as few as the records allow (gl_pass), and a full
; barrier on each side: the compute passes before and after write fb too.  Inside, the fragment
; shader interlock keeps the records' pixels, or samples, in their order.
; A pass's framebuffer is fb's screen turned half a turn (gl.vert main): its pixel (x, y) is
; raster pixel (w - 1 - x, h - 1 - y), so the scissor is turned too, and the samples' places.
; A record is drawn only when everything it names lies inside it: its entries inside the list,
; its matrix, vertices and blocks inside its entries, its stride 8 to GL_MAXW (16 or more lit or
; textured), its texture inside TEXR, its viewport and scissor on the screen, a point size 1 to
; 64.  The vertex shader reads the draw buffer at the record's offsets, and a read out of range is
; undefined on the GPU (feedback-gpu-safety: an unchecked region hung the host once).  A record
; whose entries don't fit the list ends it: the rest is skipped (its data would otherwise reach the
; compute passes as records).  Without the GL pipeline the records are skipped.
gl_run:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 72
  mov esi, ecx                                    ; the entry
  mov r12d, edx                                   ; the list's entries
  mov dword [gr_key], -1                          ; (no pass open)
  cmp dword [g_gl_ok], 0
  je .skip
.rec:
  cmp esi, r12d
  jae .end
  imul eax, esi, draw_t_size
  mov rdi, [vx_src]
  add rdi, rax                                    ; the record
  cmp dword [rdi], DRAW_GL
  jne .end
  mov r14d, [rdi + GL_ENTS*4]                     ; its entries
  test r14d, r14d
  jz .broken
  mov eax, esi
  add eax, r14d
  jc .broken
  cmp eax, r12d
  ja .broken
  imul ebx, r14d, DRAW_WORDS                      ; its words
  mov eax, [rdi + GL_KIND*4]                      ; the kind, one that there is, the smooth ones
  mov ecx, [rdi + GL_FLAGS*4]                     ; and the multisampled ones with their block
  mov edx, GK_PLAIN
  test ecx, GL_F_SMOOTH
  jz .kind_ms
  or edx, GK_SMOOTH
.kind_ms:
  test ecx, GL_F_MS
  jz .kind
  or edx, GK_MS
.kind:
  cmp eax, 31
  ja .next
  bt edx, eax
  jnc .next
  mov ecx, [rdi + GL_STRIDE*4]                    ; the stride
  cmp ecx, 8
  jb .next
  cmp ecx, GL_MAXW
  ja .next
  mov eax, [rdi + GL_VERTS*4]                     ; the vertices: first + count stride <= words
  test eax, eax
  jz .next
  imul rax, rcx                                   ; (64-bit: no wrap)
  mov ecx, [rdi + GL_VTX*4]
  add rax, rcx
  cmp rax, rbx
  ja .next
  mov eax, [rdi + GL_MAT*4]                       ; the matrix: first + 16 <= words
  add rax, 16
  cmp rax, rbx
  ja .next
  test dword [rdi + GL_FLAGS*4], GL_F_PAT         ; patterned: the pattern block after the
  jz .pb_ok                                       ; texture block (if any) inside the record
  mov eax, [rdi + GL_BLOCKS*4]
  add rax, GL_PB_WORDS
  test dword [rdi + GL_FLAGS*4], GL_F_TEX
  jz .pb_end
  add rax, GL_TB_WORDS
.pb_end:
  cmp rax, rbx
  ja .next
.pb_ok:
  test dword [rdi + GL_FLAGS*4], GL_F_FRAG        ; the fragment block after the texture and
  jz .fb_ok                                       ; pattern blocks (if any) inside the record
  mov eax, [rdi + GL_BLOCKS*4]
  add rax, GL_FB_WORDS
  test dword [rdi + GL_FLAGS*4], GL_F_TEX
  jz .fb_t
  add rax, GL_TB_WORDS
.fb_t:
  test dword [rdi + GL_FLAGS*4], GL_F_PAT
  jz .fb_end
  add rax, GL_PB_WORDS
.fb_end:
  cmp rax, rbx
  ja .next
.fb_ok:
  test dword [rdi + GL_FLAGS*4], GL_F_LIT | GL_F_TEX   ; lit or textured: the vertices' normal and
  jz .blk_ok                                      ; texture words (8-13) are read: a stride of 16
  cmp dword [rdi + GL_STRIDE*4], 16
  jb .next
  test dword [rdi + GL_FLAGS*4], GL_F_LIT         ; the lighting block: first + 74 + 24 lights
  jz .lb_ok                                       ; (gl.vert takes 8 at most) <= words
  mov eax, [rdi + GL_LIGHTS*4]
  mov ecx, 8
  cmp eax, ecx
  cmova eax, ecx
  imul eax, eax, GL_LB_LIGHT
  add rax, GL_LB_BASE
  mov ecx, [rdi + GL_LBLOCK*4]
  add rax, rcx
  cmp rax, rbx
  ja .next
.lb_ok:
  test dword [rdi + GL_FLAGS*4], GL_F_TEX         ; the texture block: first + its words <= words,
  jz .blk_ok                                      ; and its texture (raster.asm raster_gl_tex's, or
  mov eax, [rdi + GL_BLOCKS*4]                    ; none: 0) W x H, each side up to TEX_N_MAX, whose
  add rax, GL_TB_WORDS                            ; chain to its last level (the filter word's, as
  cmp rax, rbx                                    ; tex.glsl takes it: tex_texels) lies inside TEXR
  ja .next
  mov eax, [rdi + GL_BLOCKS*4]
  mov ecx, [rdi + rax*4 + GL_TB_DIMS*4]           ; log2 W | log2 H << 4 | 0x100 (| a 3D
  test ecx, ecx                                   ; texture's log2 D << 12)
  jz .blk_ok
  test ecx, ~0xffff                               ; (bits 9-11: the clamps)
  jnz .next
  mov edx, ecx
  and edx, 15
  cmp edx, TEX_N_LOG
  ja .next
  FIELD edx, ecx, 4, 15
  cmp edx, TEX_N_LOG
  ja .next
  mov edx, ecx
  shr edx, 12
  cmp edx, TEX_N_LOG
  ja .next
  mov r8d, eax
  FIELD edx, [rdi + r8*4 + GL_TB_FILTER*4], 8, 15
  call tex_texels                                 ; (clobbers nothing but eax)
  mov ecx, [rdi + r8*4 + GL_TB_PLACE*4]           ; its place
  add rax, rcx
  cmp rax, TEX_TEXELS
  ja .next
  mov edx, [rdi + r8*4 + GL_TB_FILTER*4]          ; detail (the filter word's bits 4:3 = 2): the
  and edx, 0x18                                   ; sharpen and detail block after the texture
  cmp edx, 0x10                                   ; block, inside the record, and its detail
  jne .blk_ok                                     ; texture, 256 x 256 (raster.asm tex_xfind),
  test dword [rdi + GL_FLAGS*4], GL_F_XMAG        ; inside TEXR
  jz .next
  lea eax, [r8 + GL_TB_WORDS + GL_XB_WORDS]
  cmp rax, rbx
  ja .next
  mov eax, [rdi + r8*4 + (GL_TB_WORDS + GL_XB_DETAIL)*4]
  add rax, 256 * 256
  cmp rax, TEX_TEXELS
  ja .next
.blk_ok:
  mov r8d, [rdi + GL_FLAGS*4]                     ; every block from [GL_BLOCKS] (gl_blk's order)
  test r8d, GL_F_BLOCKS                           ; ends inside the record: the fog, clip-plane,
  jz .ends_ok                                     ; smooth and stipple blocks too (64-bit: no
  mov eax, [rdi + GL_BLOCKS*4]                    ; wrap)
  lea r9, [gl_blk]
  xor ecx, ecx
.ends:
  test r8d, [r9 + rcx*8]
  jz .ends_n
  mov edx, [r9 + rcx*8 + 4]
  add rax, rdx
.ends_n:
  inc ecx
  cmp ecx, GL_BLK_N                               ; (gl_blk's blocks)
  jb .ends
  test r8d, GL_F_STIP                             ; (a line record's stipple block: a count a
  jz .ends_c                                      ; segment, [GL_VERTS] / 2 of them, but for
  cmp dword [rdi + GL_KIND*4], GL_K_POLY          ; polygon mode's edges)
  jae .ends_c
  mov edx, [rdi + GL_VERTS*4]
  shr edx, 1
  add rax, rdx
.ends_c:
  cmp rax, rbx
  ja .next
  test r8d, GL_F_RPT                              ; (a round point record's table: its words by
  jz .ends_ok                                     ; the block's D, 2, 3 or 5, past its last word;
  test r8d, GL_F_STIP                             ; never with the stipple block, whose counts
  jnz .next                                       ; would come between: hlegl.asm rp_block)
  mov edx, [rdi + rax*4 - (GL_RB_WORDS - GL_RB_D)*4]
  mov ecx, GL_RB_T2
  cmp edx, 2
  je .ends_r
  mov ecx, GL_RB_T3
  cmp edx, 3
  je .ends_r
  mov ecx, GL_RB_T5
  cmp edx, 5
  jne .next
.ends_r:
  add rax, rcx
  cmp rax, rbx
  ja .next
.ends_ok:
  movss xmm0, [rdi + (GL_VIEW + 2)*4]             ; the viewport: w, h in 1 .. 16384 (unordered:
  ucomiss xmm0, [f_gl_one]                        ; not drawn), x, y in -16384 .. 16384
  jp .next
  jb .next
  ucomiss xmm0, [f_gl_lim]
  ja .next
  movss xmm0, [rdi + (GL_VIEW + 3)*4]
  ucomiss xmm0, [f_gl_one]
  jp .next
  jb .next
  ucomiss xmm0, [f_gl_lim]
  ja .next
  movss xmm0, [rdi + GL_VIEW*4]
  ucomiss xmm0, [f_gl_nlim]
  jp .next
  jb .next
  ucomiss xmm0, [f_gl_lim]
  ja .next
  movss xmm0, [rdi + (GL_VIEW + 1)*4]
  ucomiss xmm0, [f_gl_nlim]
  jp .next
  jb .next
  ucomiss xmm0, [f_gl_lim]
  ja .next
  mov eax, [rdi + GL_KIND*4]                      ; the device's points (and polygon mode's corners
  and eax, 15                                     ; drawn with them): the size 1 .. 64, 1 without
  cmp eax, 2                                      ; large points (all others are triangles)
  jne .size_ok
  movss xmm0, [rdi + GL_SIZE*4]
  ucomiss xmm0, [f_gl_one]
  jp .next
  jb .next
  ucomiss xmm0, [f_gl_max]
  ja .next
  cmp dword [gl_large], 0
  jne .size_ok
  ucomiss xmm0, [f_gl_one]
  jne .next
.size_ok:
  lea rdx, [scratch + 2112]                       ; the scissor, cut to the screen
  mov eax, [rdi + GL_SCISSOR*4]
  xor ecx, ecx
  cmp eax, ecx
  cmovl eax, ecx
  mov [rdx], eax                                  ; x0
  mov eax, [rdi + (GL_SCISSOR + 1)*4]
  cmp eax, ecx
  cmovl eax, ecx
  mov [rdx + 4], eax                              ; y0
  mov eax, [rdi + (GL_SCISSOR + 2)*4]
  mov ecx, [g_recfg + recfg.xmax]
  cmp eax, ecx
  cmovg eax, ecx
  sub eax, [rdx]
  jl .next
  inc eax
  mov [rdx + 8], eax                              ; width
  mov eax, [rdi + (GL_SCISSOR + 3)*4]
  mov ecx, [g_recfg + recfg.ymax]
  cmp eax, ecx
  cmovg eax, ecx
  sub eax, [rdx + 4]
  jl .next
  inc eax
  mov [rdx + 12], eax                             ; height
  call gl_pass                                    ; the pass it's drawn in, begun if it isn't the
  mov r13, rdx                                    ; one open (r13: its multisample block, in a
  cmp eax, [gr_key]                               ; multisampled pass)
  je .in_pass
  mov ebx, eax
  call gl_end
  mov ecx, ebx
  call gl_begin
.in_pass:
  lea rdx, [scratch + 2112]
  mov eax, [g_recfg + recfg.w]                    ; turned with the framebuffer (gl.vert main:
  sub eax, [rdx]                                  ; raster pixel x is the device's w - 1 - x,
  sub eax, [rdx + 8]                              ; row y its h - 1 - y): the box's corner is
  mov [rdx], eax                                  ; the device's w - x0 - width,
  mov eax, [g_recfg + recfg.h]
  sub eax, [rdx + 4]
  sub eax, [rdx + 12]
  mov [rdx + 4], eax                              ; h - y0 - height
  ; what the record needs set, where it isn't already (gr_pipe ..): the pipeline, the points', or the
  ; first of the others that has what the record does (gv_spec)
  mov edx, [rdi + GL_KIND*4]
  mov ebx, [gr_key]
  xor eax, eax                                    ; eax = the first of those
  test ebx, ebx
  jz .one
  and ebx, 31                                     ; (4, 8 or 16 samples a pixel)
  bsf eax, ebx
  imul eax, eax, GM_N
  add eax, GM_FIRST - 2 * GM_N
  jmp .spec
.one:
  mov ecx, edx
  and ecx, 15
  cmp ecx, 2
  mov ecx, GV_N
  cmove eax, ecx
  je .picked
.spec:
  mov ebx, eax
  xor eax, eax
  bts eax, edx
  mov [spec_has + spec_t.kinds], eax
  mov eax, [rdi + GL_FLAGS*4]
  mov [spec_has + spec_t.flags], eax
  mov dword [spec_has + spec_t.edge], 0
  mov eax, [rdi + DR_WID*4]
  mov [spec_has + spec_t.wid], eax
  mov eax, [rdi + DR_BLEND*4]
  mov [spec_has + spec_t.blend], eax
  imul ecx, ebx, spec_t_size
  lea rax, [gv_spec]
  add rcx, rax
  call spec_pick
  add eax, ebx
.picked:
  cmp eax, [gr_pipe]
  je .bound
  mov [gr_pipe], eax
  mov rcx, [cmdbuf]
  xor edx, edx                                    ; VK_PIPELINE_BIND_POINT_GRAPHICS
  lea r8, [pipe_gl]
  mov r8, [r8 + rax*8]
  call vkCmdBindPipeline
.bound:
  vmovdqu xmm0, [scratch + 2112]                  ; the scissor (filled above)
  vpxor xmm1, xmm0, [gr_scissor]
  vptest xmm1, xmm1
  jz .scissored
  vmovdqu [gr_scissor], xmm0
  mov rcx, [cmdbuf]
  xor edx, edx
  mov r8d, 1
  lea r9, [scratch + 2112]
  call vkCmdSetScissor
.scissored:
  xor edx, edx                                    ; the faces culled: triangles' (kind 0: gl.frag
  mov ecx, [rdi + GL_FLAGS*4]                     ; has the same rule for the rest)
  cmp dword [rdi + GL_KIND*4], 0
  jne .cull
  test ecx, GL_F_CULLB
  jz .cull_front
  or edx, CULL_BACK
.cull_front:
  test ecx, GL_F_CULLF
  jz .cull
  or edx, CULL_FRONT
.cull:
  cmp edx, [gr_cull]
  je .culled
  mov [gr_cull], edx
  mov rcx, [cmdbuf]
  call vkCmdSetCullMode
.culled:
  cmp dword [gr_key], 0                           ; a multisampled one's samples' places
  je .placed
  vmovdqu xmm0, [r13 + GL_MB_POS*4]
  vpand xmm0, xmm0, [gl_cells]                    ; (so never gl_begin's -1)
  vpxor xmm1, xmm0, [gr_places]
  vptest xmm1, xmm1
  jz .placed
  vmovdqu [gr_places], xmm0
  call gl_places
.placed:
  imul eax, esi, DRAW_WORDS                       ; the push constant: the record's first word
  add eax, [draw_base]
  mov [scratch + 2176], eax
  mov rcx, [cmdbuf]
  mov rdx, [gl_plyt]
  mov r8d, STAGE_VERTEX | STAGE_FRAGMENT
  xor r9d, r9d
  mov dword [rsp + 32], 4
  lea rax, [scratch + 2176]
  mov [rsp + 40], rax
  call vkCmdPushConstants
  mov ecx, [rdi + GL_KIND*4]                      ; the vertices gl.vert makes of the record's whole
  mov eax, ecx                                    ; primitives (gl_per)
  and eax, 15
  lea r8, [gl_per]
  movzx r9d, byte [r8 + rax*2]
  movzx r8d, byte [r8 + rax*2 + 1]
  cmp ecx, GL_K_POLY
  jb .count
  mov r9d, 3                                      ; (polygon mode: each of a triangle's outline's
  imul ecx, r8d, 3 + 8                            ; pieces, its edges and its cuts along the clip
  imul r8d, r8d, 3 + 2                            ; planes, 2 or 8: gl.vert main, planes)
  test dword [rdi + GL_FLAGS*4], GL_F_CLIP
  cmovnz r8d, ecx
.count:
  mov eax, [rdi + GL_VERTS*4]
  xor edx, edx
  div r9d
  imul r8d, eax
  mov edx, r8d
  mov rcx, [cmdbuf]
  mov r8d, 1
  xor r9d, r9d
  mov dword [rsp + 32], 0
  call vkCmdDraw
  inc qword [g_pps + PS_DISP]
.next:
  add esi, r14d
  jmp .rec
.broken:
  cmp dword [gl_badlog], 0
  jne .broken_quiet
  mov dword [gl_badlog], 1
  LOG "vk: a malformed GL record: the rest of its list skipped", NL
.broken_quiet:
  mov esi, r12d                                   ; (the rest of the list skipped)
.end:
  call gl_end
  jmp .out
.skip:                                            ; no GL pipeline: the records skipped
  cmp esi, r12d
  jae .out
  imul eax, esi, draw_t_size
  mov rdi, [vx_src]
  cmp dword [rdi + rax], DRAW_GL
  jne .out
  mov ecx, [rdi + rax + GL_ENTS*4]
  test ecx, ecx
  jz .skip_rest
  add ecx, esi
  jc .skip_rest
  cmp ecx, r12d
  ja .skip_rest
  mov esi, ecx
  jmp .skip
.skip_rest:
  mov esi, r12d
.out:
  mov eax, esi
  BACK 72, rbx, rsi, rdi, r12, r13, r14

; void vk_tex(u32 n ecx, u32 *words rdx, u32 count r8d): record the decode of a texture's level into its
; place at the bins buffer's TEXR (texdec.comp, whose n this is: its size, the format and the place; raster.asm
; tex_decode, once a level), in order with the draws around it.  words is texdec.comp's: its flags, the level's
; index in texture memory, its count words, then a bit a word (set: the GPU's word, from a texture copy); it is copied
; into the open slot's region.  It aligns its own stack, as vk_draw.
vk_tex:
  VT_ROUTE vt_post_tex
  push rbx
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 32])
  and rsp, -16
  sub rsp, 32 + 16
  mov [rsp + 32], rax
  mov ebx, ecx                                    ; n
  mov [pcv + 8], r8d                              ; (texdec.comp: the words)
  lea eax, [r8 + 31]                              ; what is copied: 2 + count + count / 32 (up)
  shr eax, 5
  lea eax, [r8 + rax + 2]
  mov rcx, rdx
  lea edx, [rax*4]
  call slot_put
  mov [pcv + 4], eax                              ; base (words)
  mov [pcv], ebx                                  ; n
  lea rcx, [pcv]
  call push_pc
  mov rcx, [pipe_tex]
  mov edx, [pcv + 8]
  add edx, 63
  shr edx, 6                                      ; (texdec.comp: 64 words a workgroup, TEXD_GROUPS a
  mov r8d, 1                                      ; row)
  cmp edx, TEXD_GROUPS
  jbe .row
  lea r8d, [rdx + TEXD_GROUPS - 1]
  shr r8d, __ilog2e__(TEXD_GROUPS)
  mov edx, TEXD_GROUPS
.row:
  call dispatch                                   ; (the draws after it see the texture)
  mov rsp, [rsp + 32]
  pop rbx
  ret

; void vk_tcopy(u32 *buf rcx, u32 runs edx): record a texture copy's words into texture memory on the GPU
; (tcopy.comp: buf is its TC_HDR-word header, then the runs, 2 words each), in order with the draws around it
; (raster.asm tc_flush draws the pending ones first: the copy's pixels are what they drew).  buf is copied into
; the open slot's region.  At most 4096 runs (raster.asm TC_RUNS).  It aligns its own stack, as vk_draw.
vk_tcopy:
  VT_ROUTE vt_post_tcopy
  push rbx
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 32])
  and rsp, -16
  sub rsp, 32 + 16
  mov [rsp + 32], rax
  mov ebx, edx                                    ; the runs
  lea edx, [rbx*2 + TC_HDR]                       ; the words copied: the header and the runs
  shl edx, 2
  call slot_put                                   ; (rcx: buf)
  mov [pcv + 4], eax                              ; base (words)
  mov dword [pcv], 0
  mov [pcv + 8], ebx                              ; (tcopy.comp: the runs)
  lea rcx, [pcv]
  call push_pc
  mov rcx, [pipe_tcopy]
  mov edx, ebx                                    ; (tcopy.comp: a workgroup a run)
  mov r8d, 1
  call dispatch                                   ; (the decodes after it see the words)
  mov rsp, [rsp + 32]
  pop rbx
  ret

; u32 *vk_read_tm(): texture memory as the GPU has it (the bins buffer's TMEM: TEXM_WORDS u32s, both banks) on
; the host, for gfxview -X (raster.asm raster_tex_dump; nothing live reads it): the draws pending drawn, the words
; copied into rb, the slot submitted and waited for, as a dump.  Good until the next read-back or dump (g_rb_gen
; counts it).  The copy is the whole of TMEM, inside both buffers (bins is BINS_WORDS words, TMEM its last
; TEXM_WORDS; rb is 40 MB).  It aligns its own stack.
vk_read_tm:
  VT_ROUTE vt_post_read_tm
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 48])
  and rsp, -16
  sub rsp, 48 + 16
  mov [rsp + 48], rax
  call vk_draw
  call begin_cmd
  lea rax, [scratch + 1800]                       ; VkBufferCopy: srcOffset, dstOffset, size
  mov qword [rax], TMEM * 4
  mov qword [rax + 8], 0
  mov qword [rax + 16], TEXM_WORDS * 4
  mov rcx, [cmdbuf]
  mov rdx, [bins_buf]
  mov r8, [rb_buf]
  mov r9d, 1                                      ; regionCount
  mov [rsp + 32], rax
  call vkCmdCopyBuffer
  call rb_submit
  call wait_last                                  ; (that slot alone)
  inc dword [g_rb_gen]                            ; (rb holds the words now)
  mov rax, [rb_ptr]
  mov rsp, [rsp + 48]
  ret

; disp_update(): record present.comp (fb -> disp) into the open command buffer, with the display
; tables as they are now copied into the open slot's copy (the header: its caller submits the slot
; next, so one a submission, and the slot's previous one has finished, so nothing still reads
; that copy, and nothing is drawn after it with the frame buffer's set)
disp_update:
  push rsi
  push rdi
  sub rsp, 40
  mov eax, [cur]
  imul rax, rax, DISPLAY_WORDS * 4
  mov rdi, [lut_map]
  add rdi, rax
  mov rdx, rdi                                    ; rdx = the slot's copy
  mov rsi, [vx_disp]                              ; (the Vulkan thread: the tables as posted)
  test rsi, rsi
  jnz .tables
  mov rsi, [disp_master_ptr]
.tables:
  mov ecx, DISPLAY_WORDS
  rep movsd
  cmp dword [g_cur_hosted], 0                     ; Windows draws the cursor (cur_build):
  je .cur                                         ; not present.comp
  mov dword [rdx + CUR_CTL*4], 0
.cur:
  mov eax, [cur]
  mov [pc_slot], eax
  mov eax, [g_vof_h]                              ; the active area, the cursor's offsets
  shl eax, 16
  or eax, [g_vof_w]
  mov [pc_wh], eax
  movzx eax, word [g_vof_fx]
  mov ecx, [g_vof_fy]
  shl ecx, 16
  or eax, ecx
  mov [pc_fudge], eax
  lea rcx, [pc_slot]
  call push_pc                                    ; (present.comp's slot)
  xor ecx, ecx                                    ; (the frame buffer, whatever is drawn into)
  call lay_bind
  mov rcx, [pipe_present]
  mov edx, [g_vof_w]                              ; the active area, 16 x 16 a workgroup
  add edx, 15
  shr edx, 4
  mov r8d, [g_vof_h]
  add r8d, 15
  shr r8d, 4
  call dispatch
  add rsp, 40
  pop rdi
  pop rsi
  ret

; void vk_present(u32 flags ecx): the pipe's display, shown: the draws pending, and win_show.
; flags: SHOW_NEW, with SHOW_SWAP if its guest has swapped (screen.inc).  pr_begin and pr_end time
; it for vk_finish.  The guest swaps its display tables show (pr_tabsw) are g_swaps, but with the
; Vulkan thread the poster's (vx_swaps): g_swaps read here can count later swaps, whose tables
; are not these.  Whether the present is made is win_show's to count (PS_MADE).
vk_present:
  VT_ROUTE vt_post_present
  push rsi
  sub rsp, 32
  mov esi, ecx
  mov ecx, [g_swaps]
  cmp dword [g_vt_on], 0
  jne .poster
  call pstat_present                              ; (the timeline's present asked for, which with
  jmp .tabsw                                      ; the Vulkan thread is the poster's; keeps every
.poster:                                          ; register)
  mov ecx, [vx_swaps]
.tabsw:
  mov [pr_tabsw], ecx
  PS_TSC                                          ; (pstat: its time)
  mov [vkp_t0], rax
  call pr_begin
  call vk_draw
  cmp dword [g_vt_on], 0                          ; (with the Vulkan thread: its poster's)
  jne .not_dirty
  mov dword [g_vk_dirty], 0
.not_dirty:
  call begin_cmd
  cmp dword [g_vk_nowin], 0                       ; (no window: what is drawn is submitted, and
  jne .submit                                     ; vk_dump_bmp makes the displayed image itself)
  mov ecx, esi
  call win_show
  jmp .out
.submit:
  xor ecx, ecx
  xor edx, edx
  call submit
.out:
  call pr_end
  PS_TSC
  sub rax, [vkp_t0]
  add [g_pps + PS_PRES], rax
  inc qword [g_pps + PS_PRESN]
  add rsp, 32
  pop rsi
  ret

; void vk_show(): the window of two displays that the pipe's is in, presented with its displays as
; they last were brought up to date (gfx/screen.asm scr_due asks for it: scr_asked)
vk_show:
  VT_ROUTE vt_post_show
  sub rsp, 40
  call begin_cmd
  xor ecx, ecx
  call win_show
  mov dword [scr_asked], 0
  add rsp, 40
  ret

; u32 win_show(u32 flags ecx) -> eax = 1: the window the pipe's display is in is presented, 0: not.
; flags: the pipe's display has something new to show (vk_present's), or 0 (vk_show).  The slot is
; open, and it is submitted but when there is nothing in it (no flags, no present).
;   - Is it time (scr_gate)?  In a window of one display, always.  If it isn't, the display is
;     brought up to date alone, and the window marked (win_t.fresh) for the present to come.
;   - The next swapchain image, without waiting (timeout 0).  It used to wait, and with the window
;     in front the swapchain may be one that keeps each present for a refresh, in turn: with
;     -b, 65% of the acquires waited about a refresh (2026-11-13), this thread fell behind, the
;     pipe thread waited for draw lists (gfx/vkthread.asm) and the GEs starved.  Now when no image
;     is free, what is drawn is submitted alone and the screen marked changed again (g_vk_dirty),
;     so gfx_frame presents it later.  The acquire's own time still goes into acq_dur.
;   - The same when the swapchain turns out to be out of date (the window minimised, or the host's
;     screen changed), and the window is marked (win_t.stale): the next present makes it another
;     (swap_again).  While it stays minimised there is none, and no present; restored, the screen
;     is marked changed once more (gfx/screen.asm), so a guest drawing nothing is shown too.
;   - The display brought up to date (disp_update), the window's picture drawn into the image
;     (win_draw), the slot submitted, the image queued for present.
;   - A present vkQueuePresentKHR takes (VK_SUCCESS, VK_SUBOPTIMAL_KHR) is made: counted
;     (PS_MADE: -P's "made", vk_finish's "presents made") and the timeline's present made, with
;     the guest swaps the pipe's display shows (pr_dispsw).  With a mailbox swapchain a later
;     present can still replace it before a refresh shows it.
win_show:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 72
  mov rbx, [scr_win]
  mov esi, ecx
  xor edi, edi                                    ; edi: 1 with show_lock held
  cmp dword [rbx + win_t.displays], 1
  je .gate
  lea rcx, [show_lock]
  call AcquireSRWLockExclusive
  inc edi
.gate:
  cmp dword [g_vk_none], 0                        ; (the displays have ended: begin_cmd has just found
  jne .not                                        ; it out, or another pipe)
  mov ecx, esi
  call scr_gate
  test eax, eax
  jz .later
  cmp dword [rbx + win_t.stale], 0
  je .acquire
  call swap_again
  test eax, eax
  jz .not                                         ; (minimised)
  js .again                                       ; (another present will have to try it again)
.acquire:
  lea rcx, [acq_t0]
  call QueryPerformanceCounter
  mov rcx, [device]
  mov rdx, [rbx + win_t.swapchain]
  xor r8d, r8d                                    ; timeout 0
  mov r9, [sem_acq]
  mov qword [rsp + 32], 0                         ; no fence
  lea rax, [img_index]
  mov [rsp + 40], rax
  call vkAcquireNextImageKHR
  mov r12d, eax
  cmp qword [pr_freq], 0                          ; (vk_show, before the pipe's first present)
  je .acquired
  lea rcx, [rsp + 56]
  call QueryPerformanceCounter
  mov rax, [rsp + 56]
  sub rax, [acq_t0]
  call ms_bucket
  lea rdx, [acq_dur]
  inc dword [rdx + rcx*4]
.acquired:
  test r12d, r12d
  jz .have
  cmp r12d, VK_SUBOPTIMAL                         ; (still presentable)
  je .have
  cmp r12d, VK_NOT_READY                          ; none free (timeout 0's answer; VK_TIMEOUT
  je .busy                                        ; from some drivers)
  cmp r12d, VK_TIMEOUT
  je .busy
  mov eax, r12d
  call sc_stale
  je .again
  mov [sc_err], r12d
  jmp .not
.busy:
  inc dword [pr_skip]
.again:
  test esi, esi
  jz .not
  mov dword [g_vk_dirty], 1                       ; (the screen marked changed again)
.not:                                             ; no image: no present
  call .unlock
  test esi, esi
  jz .no
  xor ecx, ecx
  xor edx, edx
  call submit
.no:
  xor eax, eax
  jmp .out
.later:                                           ; not yet: the display alone
  call .unlock
  test esi, esi
  jz .no
  call disp_update
  mov eax, [pr_tabsw]
  mov [pr_dispsw], eax
  xor ecx, ecx
  xor edx, edx
  call submit
  mov ecx, [g_pipe_no]                            ; (marked once it is submitted: a present that
  add ecx, ecx                                    ; takes the mark then shows it)
  shl esi, cl
  lock or [rbx + win_t.fresh], esi
  jmp .no
.have:
  test esi, esi
  jz .draw
  call disp_update
  mov eax, [pr_tabsw]
  mov [pr_dispsw], eax
.draw:
  mov ecx, [g_pipe_no]                            ; what it shows: the pipe's own, and what waited
  add ecx, ecx
  mov eax, esi
  shl eax, cl
  xor ecx, ecx
  xchg ecx, [rbx + win_t.fresh]
  or eax, ecx
  inc dword [rbx + win_t.presents]
  mov ecx, [g_npipes]                             ; (a swap of every pipe's: a window of more than
  add ecx, ecx                                    ; one display has every pipe's)
  mov edx, 1
  shl edx, cl
  dec edx
  and edx, SHOW_SWAPS
  and eax, edx
  cmp eax, edx
  jne .one
  inc dword [rbx + win_t.both]
.one:
  mov eax, [img_index]
  mov rcx, [rbx + win_t.imgs + rax*8]
  mov edx, [rbx + win_t.sw]
  mov r8d, LAYOUT_PRESENT_SRC
  mov r9d, [rbx + win_t.sh]
  call win_draw
  mov eax, [img_index]                            ; (its own: done[img_index])
  lea r12, [rbx + win_t.done]
  lea r12, [r12 + rax*8]
  mov rcx, [sem_acq]
  mov rdx, [r12]
  call submit
  test eax, eax                                   ; (not taken: nothing signals what the present would
  js .shown                                       ; wait for)
  lea rcx, [queue_lock]
  call AcquireSRWLockExclusive
  lea rdx, [scratch + 1700]                       ; VkPresentInfoKHR
  and rdx, -8
  mov dword [rdx], ST_PRESENT_INFO
  mov qword [rdx + 8], 0
  mov dword [rdx + 16], 1
  mov [rdx + 24], r12
  mov dword [rdx + 32], 1
  lea rax, [rbx + win_t.swapchain]
  mov [rdx + 40], rax
  lea rax, [img_index]
  mov [rdx + 48], rax
  mov qword [rdx + 56], 0
  mov rcx, [queue]
  call vkQueuePresentKHR
  mov r12d, eax
  lea rcx, [queue_lock]
  call ReleaseSRWLockExclusive
  test r12d, r12d
  jz .made
  cmp r12d, VK_SUBOPTIMAL
  je .made
  mov eax, r12d                                   ; not shown: the screen marked changed again, for
  call sc_stale                                   ; the next present and its new swapchain
  jne .failed
  mov dword [g_vk_dirty], 1
  jmp .shown
.failed:
  mov [sc_err], r12d
  jmp .shown
.made:
  inc qword [g_pps + PS_MADE]
  mov ecx, [pr_dispsw]
  call pstat_made                                 ; (keeps every register)
.shown:
  call .unlock
  mov eax, 1                                      ; (presented)
.out:
  BACK 72, rbx, rsi, rdi, r12
.unlock:
  test edi, edi
  jz .ret
  sub rsp, 40
  lea rcx, [show_lock]
  call ReleaseSRWLockExclusive
  add rsp, 40
.ret:
  ret

; win_draw(rbx = a window, rcx = an image, edx, r9d = the width and height of what is to be drawn of
; it, r8d = the layout to leave it in): the window's picture recorded into the image, whatever was in
; it: each of its displays where the layout has it (scr_x, scr_y), all of that as large as there is
; room for (gfx/screen.asm scr_fit: a swapchain's image has the window's client area's size), and black
; where there is none.  At a whole multiple of its size each pixel is a square, and at any other scale
; the filter makes them (VK_FILTER_LINEAR, which every device has for these two formats)
win_draw:
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 88
  mov rsi, rcx
  mov edi, r8d
  mov [rsp + 64], edx
  mov [rsp + 68], r9d
  mov ecx, edx
  mov edx, r9d
  call scr_fit
  mov [rsp + 72], eax                             ; the picture's corner,
  mov [rsp + 76], edx
  mov r13d, r8d                                   ; and its size
  mov r14d, r9d
  xor r15d, r15d                                  ; r15d: the filter, VK_FILTER_NEAREST or _LINEAR
  mov eax, r13d
  xor edx, edx
  div dword [rbx + win_t.w]
  test edx, edx
  setnz r15b
  mov eax, r14d
  xor edx, edx
  div dword [rbx + win_t.h]
  test edx, edx
  setnz al
  or r15b, al
  mov rcx, rsi
  mov edx, LAYOUT_UNDEFINED
  mov r8d, LAYOUT_TRANSFER_DST
  call image_barrier
  cmp dword [rbx + win_t.covered], 0
  je .black
  cmp r13d, [rsp + 64]
  jne .black
  cmp r14d, [rsp + 68]
  je .displays
.black:
  lea r9, [scratch + 1536]                        ; VkClearColorValue (zero) + range
  vpxor xmm0, xmm0, xmm0
  vmovdqu [r9], xmm0
  mov dword [r9 + 16], 1
  mov dword [r9 + 20], 0
  mov dword [r9 + 24], 1
  mov dword [r9 + 28], 0
  mov dword [r9 + 32], 1
  mov rcx, [cmdbuf]
  mov rdx, rsi
  mov r8d, LAYOUT_TRANSFER_DST
  mov dword [rsp + 32], 1
  lea rax, [r9 + 16]
  mov [rsp + 40], rax
  call vkCmdClearColorImage
  call full_barrier
.displays:
  xor r12d, r12d
.display:
  lea rax, [g_pipes]
  mov r10, [rax + r12*8]
  cmp [r10 + PIPE_OFS(scr_win)], rbx
  jne .next
  mov eax, [r10 + PIPE_OFS(scr_x)]                ; dstOffsets: its edges, where two displays meet
  mov r8d, r13d                                   ; the same for both
  mov r9d, [rbx + win_t.w]
  call .scaled
  add eax, [rsp + 72]
  mov [scratch + 1600 + 56], eax
  mov eax, [r10 + PIPE_OFS(scr_x)]
  add eax, [r10 + PIPE_OFS(g_vof_w)]
  call .scaled
  add eax, [rsp + 72]
  mov [scratch + 1600 + 68], eax
  mov eax, [r10 + PIPE_OFS(scr_y)]
  mov r8d, r14d
  mov r9d, [rbx + win_t.h]
  call .scaled
  add eax, [rsp + 76]
  mov [scratch + 1600 + 60], eax
  mov eax, [r10 + PIPE_OFS(scr_y)]
  add eax, [r10 + PIPE_OFS(g_vof_h)]
  call .scaled
  add eax, [rsp + 76]
  mov [scratch + 1600 + 72], eax
  lea rax, [scratch + 1600]                       ; VkImageBlit: from the active area
  vpxor xmm0, xmm0, xmm0
  vmovdqu [rax], ymm0
  vmovdqu [rax + 32], xmm0
  mov qword [rax + 48], 0
  vzeroupper
  mov dword [rax], 1                              ; src aspect
  mov dword [rax + 12], 1                         ; src layerCount
  mov ecx, [r10 + PIPE_OFS(g_vof_w)]
  mov edx, [r10 + PIPE_OFS(g_vof_h)]
  mov [rax + 28], ecx                             ; srcOffsets[1]
  mov [rax + 32], edx
  mov dword [rax + 36], 1
  mov dword [rax + 40], 1                         ; dst aspect
  mov dword [rax + 52], 1
  mov dword [rax + 64], 0                         ; (dstOffsets' depths)
  mov dword [rax + 76], 1
  mov rcx, [cmdbuf]
  mov rdx, [r10 + PIPE_OFS(disp_img)]
  mov r8d, LAYOUT_GENERAL
  mov r9, rsi
  mov dword [rsp + 32], LAYOUT_TRANSFER_DST
  mov dword [rsp + 40], 1
  mov [rsp + 48], rax
  mov [rsp + 56], r15
  call vkCmdBlitImage
.next:
  inc r12d
  cmp r12d, [g_npipes]
  jb .display
  mov rcx, rsi
  mov edx, LAYOUT_TRANSFER_DST
  mov r8d, edi
  call image_barrier
  add rsp, 88
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret
.scaled:                                          ; eax, of r9d: where that is of r8d
  imul rax, r8
  xor edx, edx
  div r9
  ret

; pr_begin(): a present starts - the gap since the last one, and the guest swaps (those its display
; tables show: pr_tabsw) and retraces between them, into their histograms (vk_finish logs them:
; how the guest's frames reach the screen)
pr_begin:
  sub rsp, 40
  cmp qword [pr_freq], 0
  jne .f
  lea rcx, [pr_freq]
  call QueryPerformanceFrequency
.f:
  lea rcx, [pr_t0]
  call QueryPerformanceCounter
  mov rax, [pr_t0]
  cmp dword [pr_n], 0
  jne .gap
  mov [pr_first], rax
  mov eax, [pr_tabsw]
  mov [pr_sw0], eax
  mov eax, [g_retraces]
  mov [pr_rt0], eax
  jmp .set
.gap:
  sub rax, [pr_last]
  cmp rax, [pr_max]
  jbe .nm
  mov [pr_max], rax
.nm:
  imul rax, rax, 1000
  xor edx, edx
  div qword [pr_freq]                             ; (ms)
  xor ecx, ecx
  cmp eax, 14
  jb .gb
  inc ecx
  cmp eax, 18
  jb .gb
  inc ecx
  cmp eax, 22
  jb .gb
  inc ecx
  cmp eax, 34
  jb .gb
  inc ecx
  cmp eax, 50
  jb .gb
  inc ecx
  cmp eax, 100
  jb .gb
  inc ecx
.gb:
  lea rdx, [pr_gap]
  inc dword [rdx + rcx*4]
  mov eax, [pr_tabsw]
  sub eax, [pr_swaps]
  mov ecx, 3
  cmp eax, ecx
  cmova eax, ecx
  lea rdx, [pr_sw]
  inc dword [rdx + rax*4]
  mov eax, [g_retraces]
  sub eax, [pr_ret]
  cmp eax, ecx
  cmova eax, ecx
  lea rdx, [pr_rt]
  inc dword [rdx + rax*4]
.set:
  mov rax, [pr_t0]
  mov [pr_last], rax
  mov eax, [pr_tabsw]
  mov [pr_swaps], eax
  mov eax, [g_retraces]
  mov [pr_ret], eax
  inc dword [pr_n]
  add rsp, 40
  ret

; vk_tick_note(): the host loop checks the display (host/b2r.asm gfx_tick): the gap since its
; last check into tk_gap (how often a present can start at all); nothing before the first present
; (pr_freq unset)
vk_tick_note:
  sub rsp, 40
  cmp qword [pr_freq], 0
  je .out
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rax, [rsp + 32]
  mov rcx, rax
  xchg rcx, [tk_last]
  test rcx, rcx
  jz .out
  sub rax, rcx
  imul rax, rax, 1000
  xor edx, edx
  div qword [pr_freq]
  xor ecx, ecx
  cmp eax, 2
  jb .b
  inc ecx
  cmp eax, 5
  jb .b
  inc ecx
  cmp eax, 10
  jb .b
  inc ecx
  cmp eax, 17
  jb .b
  inc ecx
  cmp eax, 34
  jb .b
  inc ecx
.b:
  lea rdx, [tk_gap]
  inc dword [rdx + rcx*4]
.out:
  add rsp, 40
  ret

; pr_end(): the present is done - its own time into pr_dur
pr_end:
  sub rsp, 40
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov rax, [rsp + 32]
  sub rax, [pr_t0]
  call ms_bucket
  lea rdx, [pr_dur]
  inc dword [rdx + rcx*4]
  add rsp, 40
  ret

; ms_bucket(rax = QPC ticks) -> ecx = their bucket in pr_dur and acq_dur: 0 <1 ms, 1 1-4, 2 4-10,
; 3 >=10 (pr_freq set: pr_begin).  Clobbers rax, rdx.
ms_bucket:
  imul rax, rax, 1000
  xor edx, edx
  div qword [pr_freq]
  xor ecx, ecx
  cmp eax, 1
  jb .b
  inc ecx
  cmp eax, 4
  jb .b
  inc ecx
  cmp eax, 10
  jb .b
  inc ecx
.b:
  ret

; pr_list(rsi = a PR_TAB): each string, then its value
pr_list:
  push rsi
  sub rsp, 32
.l:
  mov rcx, [rsi]
  test rcx, rcx
  jz .done
  call log_str
  mov rax, [rsi + 8]
  mov ecx, [rbp + rax]
  call log_dec
  add rsi, 16
  jmp .l
.done:
  call log_nl
  add rsp, 32
  pop rsi
  ret

; u32 vk_dump_fb(char *path rcx): the frame buffer itself, every plane, as a file: "B2R-FBUF",
; u32 width (g_recfg's w x FB_BANDS, 7680 for 1280 x 1024: colour buffer 0, then buffer 1 at x + w,
; the depth at x + 2 w, the accumulation buffer at x + 3 w, a 24-bit one's high 12 bits at x + 4 w,
; the plane words at x + 5 w: R word 3, G word 2, B word 0 but its bits 9:8), u32
; height, then the pixels in raster order (row 0 = the bottom row), each four u16: R, G, B
; (12-bit colour; for a colour-index pixel R = the index) and A (bit 0 colour index, bits 15:4
; the alpha planes); the depth's R = bits 15:0, G = bits 31:16, B
; = the stencil, A the clip ID; the accumulation buffer's R, G, B signed (a 24-bit buffer's 12-bit
; halves).  0 = ok.  tools/re/fbcmp.py compares it with raster.c's dump.
vk_dump_fb:
  VT_ROUTE vt_post_dump_fb
  push rbx
  push r12
  sub rsp, 56
  mov r12, rcx
  call vk_draw
  call begin_cmd
  imul ecx, [g_recfg + recfg.w], FB_BANDS         ; the whole image
  call region
  mov rcx, [cmdbuf]
  mov rdx, [fb_img]
  mov r8d, LAYOUT_GENERAL
  mov r9, [rb_buf]
  mov dword [rsp + 32], 1
  mov [rsp + 40], rax
  call vkCmdCopyImageToBuffer
  call rb_submit
  call wait_last                                  ; (that slot alone)
  inc dword [g_rb_gen]                            ; (rb holds the dump now)
  mov rcx, r12
  call os_create
  cmp rax, -1
  je .fail
  mov rbx, rax
  lea rdx, [scratch + 2048]
  mov rax, 'B2R-FBUF'
  mov [rdx], rax
  imul eax, [g_recfg + recfg.w], FB_BANDS
  mov [rdx + 8], eax
  mov eax, [g_recfg + recfg.h]
  mov [rdx + 12], eax
  mov rcx, rbx
  mov r8d, 16
  call os_write
  mov r12d, eax
  call fb_bytes
  imul r8d, eax, FB_BANDS
  mov rcx, rbx
  mov rdx, [rb_ptr]
  call os_write
  and r12d, eax
  mov rcx, rbx
  call CloseHandle
  mov eax, r12d
  xor eax, 1                                      ; (0: both written)
  jmp .out
.fail:
  mov eax, 1
.out:
  add rsp, 56
  pop r12
  pop rbx
  ret

; fb_bytes() -> eax = the bytes of one band of the frame buffer (g_recfg's w x h pixels of four u16),
; the copy buffer's too
fb_bytes:
  mov eax, [g_recfg + recfg.w]
  imul eax, [g_recfg + recfg.h]
  shl eax, 3
  ret

; fb_region(ebx = which) -> rax = region's VkBufferImageCopy, rdx = the image: the whole of the
; frame buffer (which = 0: FB_BANDS bands, every plane, vk_dump_fb's layout) or of the copy
; buffer (else: one band's size).  For vk_fb_out and vk_fb_in.
fb_region:
  imul ecx, [g_recfg + recfg.w], FB_BANDS
  mov rdx, [fb_img]
  test ebx, ebx
  jz region
  mov ecx, [g_recfg + recfg.w]
  mov rdx, [cb_img]
; region(ecx = width) -> rax = a VkBufferImageCopy at scratch + 1800: a whole image, ecx x g_recfg's
; h pixels, tight, from rb's offset 0 (vk_dump_fb, vk_dump_bmp, fb_region).  Keeps rdx.
region:
  lea rax, [scratch + 1800]
  vpxor xmm0, xmm0, xmm0
  vmovdqu [rax], ymm0
  vmovdqu [rax + 32], ymm0
  vzeroupper
  mov dword [rax + 16], 1                         ; aspect colour
  mov dword [rax + 28], 1                         ; layerCount
  mov [rax + 44], ecx
  mov ecx, [g_recfg + recfg.h]
  mov [rax + 48], ecx
  mov dword [rax + 52], 1
  ret

; u8 *vk_fb_out(u32 which ecx): a whole image on the host, for a capture (gfx/capture.asm): which = 0
; the frame buffer, every plane, as vk_dump_fb has it (FB_BANDS bands of fb_bytes, pixels of four u16,
; row 0 the bottom), else the copy buffer (fb_bytes, what the last Snap kept).  The draws pending
; are drawn first and the GPU is waited for, as for a dump.  The pointer is rb's, good until the next
; read-back or dump (g_rb_gen counts this as one).  It aligns its own stack.
vk_fb_out:
  VT_ROUTE vt_post_fb_out
  push rbx
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 64])
  and rsp, -16
  sub rsp, 64 + 16
  mov [rsp + 64], rax
  mov ebx, ecx
  call vk_draw
  call begin_cmd
  inc dword [g_rb_gen]                            ; (rb changes)
  call fb_region
  mov rcx, [cmdbuf]
  mov r8d, LAYOUT_GENERAL
  mov r9, [rb_buf]
  mov dword [rsp + 32], 1
  mov [rsp + 40], rax
  call vkCmdCopyImageToBuffer
  call rb_submit
  call wait_last                                  ; (that slot alone)
  mov rax, [rb_ptr]
  mov rsp, [rsp + 64]
  pop rbx
  ret

; void vk_fb_in(u32 which ecx, u8 *src rdx): a capture's restore (gfx/capture.asm): the whole frame
; buffer (which = 0) or copy buffer (else) from src, in vk_fb_out's layout.  The pixels go into rb
; (host-visible, coherent: the submit makes the host's writes visible to the GPU), then a copy from
; rb into the image (vkCmdCopyBufferToImage: whole images, which is all the region rule asks, see
; vk_read_fb; rb has TRANSFER_SRC and both images TRANSFER_DST for this), then a full barrier, so
; the draws after it see the pixels; the GPU is waited for, as rb is reused at once.  The first
; Vulkan copy into an image here: run under validation first (docs/re-renderer.md "Validation").
; It aligns its own stack.
vk_fb_in:
  VT_ROUTE vt_post_fb_in
  push rbx
  push rsi
  push rdi
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 64])
  and rsp, -16
  sub rsp, 64 + 16
  mov [rsp + 64], rax
  mov ebx, ecx
  mov rsi, rdx
  call vk_draw                                    ; (nothing pending is overwritten later)
  mov rdi, [rb_ptr]                               ; (nothing on the GPU uses rb: every read-back
  call fb_bytes                                   ; and dump waits for its copy)
  mov ecx, eax
  test ebx, ebx
  jnz .n
  imul ecx, ecx, FB_BANDS
.n:
  rep movsb
  call begin_cmd                                  ; (its first barrier orders this after every
  inc dword [g_rb_gen]                            ; draw submitted before)
  call fb_region
  mov r8, rdx                                     ; the image
  mov rcx, [cmdbuf]
  mov rdx, [rb_buf]
  mov r9d, LAYOUT_GENERAL
  mov dword [rsp + 32], 1
  mov [rsp + 40], rax
  call vkCmdCopyBufferToImage
  call full_barrier
  xor ecx, ecx
  xor edx, edx
  call submit
  call wait_last
  mov rsp, [rsp + 64]
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 vk_dump_bmp(char *path rcx): the displayed image (after gamma) as a 24-bit BMP, the video
; format's active area (g_vof_w x g_vof_h); 0 = ok.  path = 0: to where g_vk_pixels says, as pixels
; 0x00RRGGBB, the top row first (host/page.asm)
vk_dump_bmp:
  VT_ROUTE vt_post_dump_bmp
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 88
  mov r12, rcx
  call vk_draw
  call begin_cmd
  call disp_update
  mov ecx, [g_recfg + recfg.w]                    ; the displayed image, whole
  call region
  mov rcx, [cmdbuf]
  mov rdx, [disp_img]
  mov r8d, LAYOUT_GENERAL
  mov r9, [rb_buf]
  mov dword [rsp + 32], 1
  mov [rsp + 40], rax
  call vkCmdCopyImageToBuffer
  call rb_submit
  call wait_last                                  ; (that slot alone)
  inc dword [g_rb_gen]                            ; (rb holds the dump now)
  mov rcx, r12
  mov edx, [g_vof_w]
  mov r8d, [g_vof_h]
  mov r9d, [g_recfg + recfg.w]
  test rcx, rcx
  jz .pixels
  call bmp_write
  jmp .out
.pixels:
  mov rsi, [rb_ptr]
  mov rdi, [g_vk_pixels]
  sub r9d, edx
  shl r9, 2                                       ; (from a row's end to the next)
.row:
  mov ecx, edx
.px:
  lodsd                                           ; R, G, B, A in bytes 0 to 3
  bswap eax
  shr eax, 8
  stosd
  dec ecx
  jnz .px
  add rsi, r9
  dec r8d
  jnz .row
  xor eax, eax
.out:
  BACK 88, rbx, rsi, rdi, r12

; u32 vk_dump_win(char *path rcx): the first window's picture as a 24-bit BMP, drawn as a present
; draws it (win_draw): the pipes' displays, brought up to date first, in the layout (gfxview -O).
; For pipe 0, on the one thread that draws.  0 = ok; 1: the window is wider than the displays of
; every pipe side by side can be, or higher than they can be stacked, or no file
vk_dump_win:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rsi, rcx
  EACH_PIPE .update
  lea rbx, [g_windows]
  call fb_bytes                                   ; (as large as the image can be, and rb)
  imul ecx, eax, FB_BANDS
  mov eax, 1
  mov edx, [rbx + win_t.w]
  cmp edx, PIPES_MAX * FB_XW
  ja .out
  cmp dword [rbx + win_t.h], PIPES_MAX * FB_XH
  ja .out
  imul edx, [rbx + win_t.h]
  shl edx, 2
  cmp edx, ecx
  ja .out
  cmp qword [dump_img], 0
  jne .image
  mov dword [mk_w], PIPES_MAX * FB_XW
  mov dword [mk_h], PIPES_MAX * FB_XH
  mov ecx, FMT_R8G8B8A8_UNORM
  mov edx, USAGE_STORAGE | USAGE_TRANSFER_SRC | USAGE_TRANSFER_DST
  lea r8, [dump_img]
  call make_image
  test eax, eax
  jnz .out
.image:
  call begin_cmd
  mov rcx, [dump_img]
  mov edx, [rbx + win_t.w]                        ; (1:1, whatever the window's size is)
  mov r8d, LAYOUT_GENERAL
  mov r9d, [rbx + win_t.h]
  call win_draw
  mov ecx, [rbx + win_t.w]
  call region
  mov ecx, [rbx + win_t.h]
  mov [rax + 48], ecx
  mov rcx, [cmdbuf]
  mov rdx, [dump_img]
  mov r8d, LAYOUT_GENERAL
  mov r9, [rb_buf]
  mov dword [rsp + 32], 1
  mov [rsp + 40], rax
  call vkCmdCopyImageToBuffer
  call rb_submit
  call wait_last                                  ; (that slot alone)
  inc dword [g_rb_gen]                            ; (rb holds the dump now)
  mov rcx, rsi
  mov edx, [rbx + win_t.w]
  mov r8d, [rbx + win_t.h]
  mov r9d, edx
  call bmp_write
.out:
  BACK 48, rbx, rsi, rdi
.update:
  sub rsp, 40
  call vk_draw
  call begin_cmd
  call disp_update
  xor ecx, ecx
  xor edx, edx
  call submit
  add rsp, 40
  ret

; bmp_write(rcx = path, edx = w, r8d = h, r9d = the pixels from a row to the next) -> eax = 0, or 1:
; the w x h pixels at rb's start (R, G, B, A bytes, the top row first) as a 24-bit BMP, each row
; padded to 4 bytes
bmp_write:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov r13d, edx
  mov esi, r8d
  mov r14d, r9d
  call os_create
  cmp rax, -1
  je .fail
  mov rbx, rax
  lea rdi, [scratch + 2048]                       ; BITMAPFILEHEADER + BITMAPINFOHEADER (54 bytes)
  xor eax, eax
  mov ecx, 54
  rep stosb
  lea rdi, [scratch + 2048]
  mov word [rdi], 'BM'
  imul eax, r13d, 3                               ; a row's bytes, padded to 4
  add eax, 3
  and eax, ~3
  mov [bmp_row], eax
  imul eax, esi
  mov [rdi + 34], eax                             ; the pixels' bytes
  add eax, 54
  mov [rdi + 2], eax
  mov dword [rdi + 10], 54
  mov dword [rdi + 14], 40
  mov [rdi + 18], r13d
  mov [rdi + 22], esi
  mov word [rdi + 26], 1
  mov word [rdi + 28], 24
  mov rcx, rbx
  mov rdx, rdi
  mov r8d, 54
  call os_write
  mov r12d, eax                                   ; (1 while every write is whole)
.row:                                             ; the rows, the bottom one first, as B, G, R
  dec esi
  mov eax, r14d
  imul eax, esi
  shl rax, 2
  add rax, [rb_ptr]
  mov rdi, [bmp_line_ptr]
  xor ecx, ecx
.px:
  mov edx, [rax + rcx*4]                          ; R, G, B, A in bytes 0..3
  mov r8d, edx
  shr r8d, 16
  mov [rdi], r8b                                  ; B
  mov [rdi + 1], dh                               ; G
  mov [rdi + 2], dl                               ; R
  add rdi, 3
  inc ecx
  cmp ecx, r13d
  jb .px
  mov dword [rdi], 0                              ; (the row's padding)
  mov rcx, rbx
  mov rdx, [bmp_line_ptr]
  mov r8d, [bmp_row]
  call os_write
  and r12d, eax
  test esi, esi
  jnz .row
  mov rcx, rbx
  call CloseHandle
  mov eax, r12d
  xor eax, 1                                      ; (0: every row written)
  jmp .out
.fail:
  mov eax, 1
.out:
  BACK 32, rbx, rsi, rdi, r12, r13, r14, r15

; u8 *vk_read_fb(u32 x0 ecx, u32 y0 edx, u32 x1 r8d, u32 y1 r9d, u32 src [rsp + 40]): a rectangle
; (inclusive) of colour buffer src (0 / 1) of the frame buffer, or of the layer drawn into now
; (lay_to; 0 when there was no room for it), with src = 2 of the copy buffer (what the read's Snap
; kept), or with src = 3 of the frame buffer's depth band (R the depth's bits 15:0, G 31:16: venice
; HLE's reads of IRIS GL's readsource(SRC_ZBUFFER), gfx/hlex.asm hx_read), or with src = 4 of its
; plane words' band (R word 3, G word 2: venice HLE's reads of the overlay and underlay planes); src
; = RD_SRC_RAW (16) gives four rectangles, one after another: colour buffers 0 and 1, the depth and
; the plane words (X's ReadDisplay's pixel words: raster.asm raster_snap_pixel and raw_word,
; gfx/hlex.asm hx_read; until 2026-12-07 src | 8 gave a colour buffer's and the plane words'), drawn
; up to date first, on the host: rows y0 up, each x1 - x0 + 1 pixels of four u16 (R, G, B, A as
; stored).  The emulator waits for the GPU here, on this slot's fence alone: a host read
; (raster_snap_pixel) needs the pixels, and only the GPU has them.  raster.asm asks for a colour
; buffer only when nothing has been drawn since the read's Snap, so it is what the Snap saw, with
; the 64 rows either side of the read's: it keeps them for later reads while nothing is drawn,
; without coming here (docs/re-renderer.md "How a list is drawn").  Otherwise it asks for the copy
; buffer, the Snap's rectangle.  The pointer is good until the next readback through rb or a dump
; (g_rb_gen counts those).  A rectangle not wholly inside the band (x0 <= x1 < w, y0 <= y1 < h,
; unsigned, g_recfg's) returns 0 and records nothing: the copy region must lie within the image
; (VUID-vkCmdCopyImageToBuffer-imageOffset-00197/00198), and the first version, which copied
; raster.asm's rectangle unclipped from an image without TRANSFER_SRC, hung the host's GPU and the
; whole machine (2026-11-02).  It fits in rb (fb_bytes at most, four times that for RD_SRC_RAW; rb
; holds FB_BANDS times it).  Like vk_draw, it aligns its own stack for its raster.asm callers.
vk_read_fb:
  VT_ROUTE vt_post_read
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  mov r10d, [rsp + 40 + 40]                       ; the source (above the pushes, the return
  mov r13d, r10d                                  ; address and the shadow space)
  and r13d, 7
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 56])
  and rsp, -16
  sub rsp, 64
  mov [rsp + 56], rax
  mov [rsp + 48], r10d
  mov ebx, ecx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  xor eax, eax
  cmp ebx, edi
  ja .out                                         ; (x0 > x1)
  cmp edi, [g_recfg + recfg.xmax]
  ja .out
  cmp esi, r12d
  ja .out                                         ; (y0 > y1)
  cmp r12d, [g_recfg + recfg.ymax]
  ja .out
  call vk_draw
  call begin_cmd                                  ; (the draws' writes visible: their last barrier,
                                                  ; or this slot's first)
  mov eax, [lay]                                  ; the image
  lea eax, [rax + rax*2]
  mov rax, [rbp + rax*8 + PIPE_OFS(fb_img)]
  cmp r13d, 2
  cmove rax, [cb_img]
  mov [rsp + 40], rax
  test rax, rax
  jz .out
  inc dword [g_rb_gen]                            ; (rb changes)
  inc dword [st_rt]
  lea rax, [scratch + 1800]                       ; VkBufferImageCopy: the rectangle, tight
  vpxor xmm0, xmm0, xmm0
  vmovdqu [rax], ymm0
  vmovdqu [rax + 32], ymm0
  vzeroupper
  mov dword [rax + 16], 1                         ; aspect colour
  mov dword [rax + 28], 1                         ; layerCount
  xor ecx, ecx                                    ; imageOffset x (in the band), y: the band's
  cmp r13d, 1                                     ; first column, w for buffer 1, 2 w for the
  jne .band3                                      ; depth (source 3), 5 w for the plane words
  mov ecx, BAND_C1                                ; (source 4), 0 for buffer 0 and the copy
.band3:                                           ; buffer (cb is one band wide)
  cmp r13d, 3
  jne .band4
  mov ecx, BAND_ZS
.band4:
  cmp r13d, 4
  jne .band
  mov ecx, BAND_PW
.band:
  imul ecx, [g_recfg + recfg.w]
  add ecx, ebx
  mov [rax + 32], ecx
  mov [rax + 36], esi
  mov ecx, edi
  sub ecx, ebx
  inc ecx
  mov [rax + 44], ecx                             ; imageExtent
  mov ecx, r12d
  sub ecx, esi
  inc ecx
  mov [rax + 48], ecx
  mov dword [rax + 52], 1
  mov dword [rsp + 32], 1                         ; (one region)
  test dword [rsp + 48], RD_SRC_RAW
  jz .one
  mov ecx, [rax + 44]                             ; RD_SRC_RAW: buffer 0's (above), then buffer
  imul ecx, [rax + 48]                            ; 1's, the depth's and the plane words', each
  shl rcx, 3                                      ; the rectangle's bytes after the one before
  lea rdx, [rax + 56]
  mov r8d, BAND_C1                                ; (the band)
.raw_reg:
  vmovdqu ymm0, [rax]
  vmovdqu [rdx], ymm0
  vmovdqu ymm0, [rax + 24]
  vmovdqu [rdx + 24], ymm0
  mov r9, [rdx - 56]
  add r9, rcx
  mov [rdx], r9                                   ; bufferOffset
  mov r9d, [g_recfg + recfg.w]                    ; imageOffset x: the band's column + x0
  imul r9d, r8d
  add r9d, ebx
  mov [rdx + 32], r9d
  add rdx, 56
  inc r8d                                         ; (BAND_C1, BAND_ZS, then BAND_PW)
  cmp r8d, BAND_ZS + 1
  jne .raw_next
  mov r8d, BAND_PW
.raw_next:
  cmp r8d, BAND_PW
  jbe .raw_reg
  vzeroupper
  mov dword [rsp + 32], 4
.one:
  mov rcx, [cmdbuf]
  mov rdx, [rsp + 40]
  mov r8d, LAYOUT_GENERAL
  mov r9, [rb_buf]
  mov [rsp + 40], rax
  call vkCmdCopyImageToBuffer
  call rb_submit
  lea rcx, [st_t0]
  call QueryPerformanceCounter
  call wait_last                                  ; (that slot alone)
  lea rcx, [st_t1]
  call QueryPerformanceCounter
  mov rax, [st_t1]
  sub rax, [st_t0]
  add [st_wait], rax
  mov rax, [rb_ptr]
.out:
  mov rsp, [rsp + 56]
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void vk_finish(): let the GPU finish (before the process exits), then log the host reads' cost
; and, after more than one present, the presents' pacing.  Nothing without a device.
vk_finish:
  sub rsp, 40
  mov rcx, [device]
  test rcx, rcx
  jz .no
  cmp dword [g_vk_nowin], 0
  je .idle
  cmp dword [rec_open], 0                         ; (recorded and not submitted: its slot's fence waits
  je .sent                                        ; for that, and it may draw into a layer)
  xor ecx, ecx
  xor edx, edx
  call submit
.sent:
  call wait_last                                  ; (no presents: its own submissions are all there
                                                  ; is, and another viewer may be using the device)
  lea rcx, [drop_image]                           ; its objects stay for the process's next run, but
  mov edx, LAYERS                                 ; the layers' images, a screen's memory each
  call each_image
  mov dword [lay_ok], 1
  push rsi
  push rdi
  call kept
  mov rdi, rax
  lea rsi, [rbp + vk_obj]
  mov ecx, VK_OBJ_BYTES
  rep movsb
  pop rdi
  pop rsi
  jmp .reads
.idle:
  call wait_last                                  ; (it has a timeout, which vkDeviceWaitIdle hasn't)
  cmp dword [g_vk_none], 0
  jne .reads
  mov rcx, [device]
  call vkDeviceWaitIdle
.reads:
  call ts_log
  ; the host reads' cost (docs/re-renderer.md "How a list is drawn"): "vk: host reads R, served from an
  ; earlier read-back H, GPU round trips T, waiting for them M ms"
  LOG "vk: host reads ", DEC dword [g_snap_reads], ", served from an earlier read-back ", \
      DEC dword [g_snap_hits], ", GPU round trips ", DEC dword [st_rt], ", waiting for them "
  lea rcx, [st_t0]
  call QueryPerformanceFrequency
  mov rax, [st_wait]
  imul rax, rax, 1000
  xor edx, edx
  mov rcx, [st_t0]
  test rcx, rcx
  jz .nofreq
  div rcx
.nofreq:
  LOG DEC eax, " ms", NL
  cmp dword [pr_n], 1                             ; the presents' pacing (pr_begin)
  jbe .no
  push rsi
  sub rsp, 8
  mov rax, [pr_last]
  sub rax, [pr_first]
  xor edx, edx
  div qword [pr_freq]
  mov ecx, [pr_swaps]
  sub ecx, [pr_sw0]
  mov r8d, [pr_ret]
  sub r8d, [pr_rt0]
  ; (vk_show's too: a window of two displays)
  LOG "vk: presents ", DEC dword [pr_n], " over ", DEC eax, " s, guest swaps ", DEC ecx, \
      ", retraces ", DEC r8d, NL, "vk: presents made (vkQueuePresentKHR took them) ", \
      DEC dword [g_pps + PS_MADE], NL
  lea rsi, [pr_tab_gap]
  call pr_list
  mov rax, [pr_max]
  imul rax, rax, 1000
  xor edx, edx
  div qword [pr_freq]
  ; (pr_list ended the line: the longest gap has a line of its own)
  LOG "; longest ", DEC eax, " ms", NL
  lea rsi, [pr_tab_sw]
  call pr_list
  lea rsi, [pr_tab_rt]
  call pr_list
  lea rsi, [pr_tab_dur]
  call pr_list
  lea rsi, [pr_tab_acq]
  call pr_list
  LOG "vk: presents skipped, no swapchain image free: ", DEC dword [pr_skip], NL
  lea rsi, [pr_tab_tk]
  call pr_list
  add rsp, 8
  pop rsi
  cmp dword [g_pipe_no], 0                        ; the windows: their swapchains made again, and
  jne .no                                         ; a Vulkan error there has been no answer to
  cmp dword [sc_again], 0
  je .no_again
  LOG "vk: swapchains made again: ", DEC dword [sc_again], NL
.no_again:
  cmp dword [sc_err], 0
  je .no_err
  LOG "vk: an acquire or a present failed, the last result ", HEX32 dword [sc_err], NL
.no_err:                                          ; a window of more displays: the presents that
                                                  ; showed it (each pipe's, above, are its own)
  cmp dword [g_windows + win_t.displays], 1
  jbe .no
  LOG "vk: the two displays' window: presents ", DEC dword [g_windows + win_t.presents], \
      ", with a swap of every pipe's ", DEC dword [g_windows + win_t.both], NL
.no:
  add rsp, 40
  ret

PIPE_STATE_FITS PS_VK
