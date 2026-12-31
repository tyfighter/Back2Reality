;
; vof.asm - SGI's video formats: the display's format and the multisample store's size
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The configuration's RM count (recfg_rms) and RM type (recfg_rmt), a format file's body
;  (vof_body), whether the display takes a format (vof_fits; a size, vof_room, vof_rms) and the display's
;  format set from it (vof_set: the active area, the cursor's offsets, the rate, the frame buffer's
;  size, and the multisample store's), a format file read and set (vof_load), and a format of any
;  size made out of SGI's 1280x1024_60 (vof_make).  The emulators and gfxview (gfx/vk.asm,
;  sys/mpg.asm, gfx/gfxview.asm --rms, --rmtype, --vof) and getest (GETEST_RMS, GETEST_RMTYPE,
;  GETEST_VOF, gfx/test/getest.asm: venice HLE's multisampled records carry the store's size,
;  gfx/hlegl.asm ms_on) share it; it was vk.asm's until 2026-12-08.
; ════════════════════════════════════════════════════════════════════════════════════════════════

%include "gfx.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

extern os_read_file, os_vfree                    ; (sys/osutil.asm)
extern raster_screen                              ; (gfx/raster.asm)

global g_vof_w, g_vof_h, g_vof_fx, g_vof_fy, g_vof_hz, vof_body, vof_fits, vof_set, vof_tiles
global vof_load, vof_room, vof_rms, vof_make, recfg_rms, recfg_rmt
global g_mss_w, g_mss_h, g_mss_n, g_recfg

PIPE_STATE vof
g_recfg:     dd 1                                 ; the configuration (gfx.inc recfg): one RM4's
             dd RM1_W, RM1_H                      ; until recfg_rms (--rms, GETEST_RMS) and
             dd RM1_W - 1, RM1_H - 1              ; recfg_rmt (--rmtype, GETEST_RMTYPE).  In
             dd RM1_ROWM                          ; recfg's order: rms, w, h, xmax, ymax, rowm,
             dd RM1_GRP, RM1_BLK, RM1_TILE        ; grp, blk, tile, rmt, tbank, twords
             dd 4, TEXM_BANK4, 2 * TEXM_BANK4
; The video format the display shows (docs/re-display.md "Video formats (VOF)"): its active area
; (the window's client area, the rows and columns present.comp scans out), the cursor chips'
; offsets (the format's cursor_fudge_x and _y) and its frame rate (sys/mpg.asm's retrace; with
; host -b the Windows desktop's, in the EEPROM's format too: mpg_vsync_hz).
; 1280x1024_60's until vof_set: sys/mpg.asm mpg_init sets the DG2 EEPROM's, before screen_init, and
; vof_loaded another one IRIX loads while it runs; gfxview's --vof a format file's.
g_vof_w:     dd FB_W
g_vof_h:     dd FB_H
g_vof_fx:    dd 330
g_vof_fy:    dd 0
g_vof_hz:    dd 60
; The multisample store (raster.comp's binding 6, mss_buf; docs/re-raster.md "Multisampling"): a
; multisample layout's samples, g_mss_n of them a pixel at most, for the active area's g_mss_w x
; g_mss_h pixels (raster.asm's records carry the two; raster.comp keeps out of it elsewhere).  Set
; by vof_set: a format in large pixels 16 (its 64 words a pixel hold 16 RGB 8/8/8 samples with a
; 24-bit depth each), in medium pixels 8; small pixels hold no multisample layout, 0 (1280x1024_60's).
g_mss_w:     dd 0
g_mss_h:     dd 0
g_mss_n:     dd 0
PIPE_STATE_END
%if recfg.rms != 0 || recfg.w != 4 || recfg.h != 8 || recfg.xmax != 12 || recfg.ymax != 16
%error "vof.asm: g_recfg isn't in recfg's order"
%elif recfg.rowm != 20 || recfg.grp != 24 || recfg.blk != 28 || recfg.tile != 32
%error "vof.asm: g_recfg isn't in recfg's order"
%elif recfg.rmt != 36 || recfg.tbank != 40 || recfg.twords != 44 || recfg_size != 48
%error "vof.asm: g_recfg isn't in recfg's order"
%endif

; ── video formats ───────────────────────────────────────────────────────────────────────────────
; SGI's video format files (usr/gfx/ucode/RE/dg2/vof/<name>.u: docs/re-display.md "Video formats
; (VOF)") in IRIX 5.1.1's form and later: big-endian words, 0x45810003, then 44 and the length of
; the text there, the body's offset and its length, 0xE04.  The body (CONFIRMED 2026-12-07 against
; the GE8 EEPROM's backup VOF, which holds the same two sections: sys/mpg.asm mpg_init) is {0,
; 0x44}, the top section (0x44 bytes), {0, 0xDA8}, the body section (0xDA8 bytes, whose last 0x78
; are the file info, SGI's venice_vof_file_info_t), then {0xDA8, 0}.
VOF_BODY_LEN    equ 0xE04
VOF_INFO        equ 0x54 + 0xD30                ; the file info in the body
; In the body section (docs/re-display.md "The rest of the two sections"):
VS_LINES        equ 0                           ; 64 vertical states' lines, a byte each,
VS_TYPES        equ 0x40                        ; and their line types
VS_LENS         equ 0x80                        ; 16 line types' lengths, a halfword each, in units
                                                ; of 5 pixels less 2
VS_INFO         equ 0xD30                       ; the file info
VI_W            equ 0x00                        ; in that: vof_width, vof_height,
VI_H            equ 0x04
VI_HZ           equ 0x1c                        ; vof_framerate,
VI_TOTW         equ 0x24                        ; vof_total_width, vof_total_height
VI_TOTH         equ 0x28                        ; and lines_in_field's first
VI_FIELD        equ 0x58

; u8 *vof_body(u8 *file rcx, u32 size edx): the body of a format file of that form, and rdx = its
; file info (vof_fits, vof_set), else 0
vof_body:
  mov edx, edx
  xor eax, eax
  cmp rdx, 0x14
  jb .out
  cmp dword [rcx], 0x03008145                     ; 0x45810003
  jne .out
  mov r8d, [rcx + 0x10]                           ; the body's length
  bswap r8d
  cmp r8d, VOF_BODY_LEN
  jne .out
  mov r9d, [rcx + 0x0c]                           ; and offset
  bswap r9d
  add r8, r9
  cmp r8, rdx                                     ; (in the file)
  ja .out
  add r9, rcx
  cmp dword [r9], 0                               ; the sections' heads
  jne .out
  cmp dword [r9 + 4], 0x44000000
  jne .out
  cmp dword [r9 + 0x4c], 0
  jne .out
  cmp dword [r9 + 0x50], 0xa80d0000
  jne .out
  mov rax, r9
  lea rdx, [r9 + VOF_INFO]
.out:
  ret

; u32 vof_load(char *path rcx) -> eax = 1 when the display's format is the file's now (vof_set), 0
; when the file can't be read or isn't a format file the display takes (vof_body, vof_fits):
; gfxview's --vof and getest's GETEST_VOF, before screen_init.  (The emulators' --vof is the DG2
; EEPROM's format: host/b2r.asm, sys/mpg.asm mpg_init.)
FOR_TOOLS vof_load
vof_load:
  push rbx
  push rsi
  sub rsp, 40
  call os_read_file                               ; (rdx: its size)
  lea rcx, [rax + 1]
  cmp rcx, 1
  jbe .no                                         ; (0: no file, -1: unread)
  mov rbx, rax
  mov rcx, rax
  call vof_body
  xor esi, esi
  test rax, rax
  jz .free
  mov rsi, rdx                                    ; the file info
  mov rcx, rdx
  call vof_fits
  test eax, eax
  jz .none
  mov rcx, rsi
  call vof_set
  mov esi, 1
  jmp .free
.none:
  xor esi, esi
.free:
  mov rcx, rbx                                    ; (vof_set keeps no pointer into it)
  call os_vfree
  mov eax, esi
  jmp .out
.no:
  xor eax, eax
.out:
  BACK 40, rbx, rsi
__SECT__

; u32 recfg_rms(u32 rms ecx) -> eax = 1 when g_recfg is that many RM4 boards' now (1, 2 or 4), 0 for
; any other count (g_recfg as it was): before anything reads it (vof_fits, mpg_init, screen_init,
; the raster).  The x interleave's group stays 10 (the bus x is the GEF's own conversion, FX9p1p3,
; the same for every count: SGI's 1- and 2-RM Triangle Bus streams carry the same XY words, scissors
; and fill x, INFERRED 2026-12-09); a tile is 80 pixels an RM (venice.h's tiles_per_line = xpmax /
; (80 x #RMs); the 6.2 kernel's enoughRMs and venice_calcframebuffer), and so is a fill's block:
; ge.u's clear (sub_FFE85BC8) cuts a rectangle at multiples of RMs x 0x50 pixels and steps its block
; fills' x by RMs x 8 leaps (sub_FFE86420; 6.2's ge.u, CONFIRMED from its code 2026-12-09), and
; SGI's linesmooth stream clears its 640 columns with blocks 0-7 at one RM and 0-3 at two
; (INFERRED).  The XMAPs report the count (sys/mpg.asm .rm); the multisample store follows the
; display's format at the new count
; (mss_set; vof_set again for a format file).
%if RM1_BLK != RM1_TILE
%error "vof.asm: a fill's block is a tile's width (recfg_rms)"
%endif
%if recfg.rms != 0
%error "vof.asm: sys/mpg.asm reads the RM count as g_recfg's first dword"
%endif
%if recfg.rmt != 36
%error "vof.asm: sys/mpg.asm reads the RM type at g_recfg + 36 (RECFG_RMT)"
%endif
recfg_rms:
  xor eax, eax
  cmp ecx, 1
  je .ok
  cmp ecx, 2
  je .ok
  cmp ecx, 4
  jne .out
.ok:
  mov [g_recfg + recfg.rms], ecx
  imul ecx, ecx, RM1_TILE
  mov [g_recfg + recfg.tile], ecx
  mov [g_recfg + recfg.blk], ecx
  call mss_set                                    ; (the store's samples follow the tiles)
  mov eax, 1
.out:
  ret

; u32 recfg_rmt(u32 type ecx) -> eax = 1 when g_recfg's RM boards are that type now (4 an RM4, 5 an
; RM5), 0 for any other (g_recfg as it was): before anything reads it (mpg_init, the raster).  An
; RM5 is RealityEngine2's raster manager, which IRIX 5.3 and 6.2 take in a GE8 pipe too: gfxinit
; tells the two apart by two bits of the board's JTAG scan (sys/mpg.asm .jt_rm), and an RM5's texture
; memory is 4 times an RM4's (gfx.inc TEXM_BANK5).  The rest of the pipe sees the same board
; (docs/re-raster.md "Texture memory and the RM type").  Clobbers edx.
recfg_rmt:
  xor eax, eax
  mov edx, TEXM_BANK4
  cmp ecx, 4
  je .ok
  mov edx, TEXM_BANK5
  cmp ecx, 5
  jne .out
.ok:
  mov [g_recfg + recfg.rmt], ecx
  mov [g_recfg + recfg.tbank], edx
  add edx, edx
  mov [g_recfg + recfg.twords], edx
  mov eax, 1
.out:
  ret

; u32 vof_tiles(w eax, h edx, tile ecx) -> eax: the tiles a w x h active area takes, ecx pixels wide
; each: 80 on one RM (the 6.2 kernel's venice_calcframebuffer, 0x80177284, CONFIRMED from its code:
; on n RMs tiles_per_line = ceil(width / (80 n)), the frame buffer that times (height + 7) >> 3
; tiles).  Clobbers edx, r10d
vof_tiles:
  lea r10d, [rdx + 7]
  shr r10d, 3                                     ; the lines of tiles
  lea eax, [rax + rcx - 1]
  xor edx, edx
  div ecx                                         ; tiles_per_line
  imul eax, r10d
  ret

; u32 vof_rms(u32 w ecx, u32 h edx) -> eax: how many raster managers an active area of w x h takes, 1,
; 2 or 4, or 0: no pipe shows that.  At most FB_XW x FB_XH, which the raster board's scissor reaches,
; and at most 2048 tiles (vof_tiles: large pixels up to 512, medium up to 1024, small up to 2048, more
; fail, in venice_calcframebuffer).  Clobbers ecx, edx, r8d, r10d, r11d
vof_rms:
  xor eax, eax
  lea r8d, [rcx - 1]
  cmp r8d, FB_XW
  jae .out
  lea r11d, [rdx - 1]
  cmp r11d, FB_XH
  jae .out
  mov ecx, RM1_TILE
.more:
  lea eax, [r8 + 1]
  lea edx, [r11 + 1]
  call vof_tiles
  cmp eax, 2048
  jbe .enough
  add ecx, ecx
  cmp ecx, 4 * RM1_TILE
  jbe .more
  xor eax, eax
  ret
.enough:
  mov eax, ecx
  xor edx, edx
  mov ecx, RM1_TILE
  div ecx
.out:
  ret

; u32 vof_room(u32 w ecx, u32 h edx): 1 when the raster managers there are can show an active area of
; w x h (vof_rms).  Clobbers ecx, edx, r8d, r10d, r11d
vof_room:
  call vof_rms
  dec eax                                         ; (0, none, is above any count then)
  cmp eax, [g_recfg + recfg.rms]
  setb al
  movzx eax, al
  ret

; u32 vof_fits(u8 *info rcx): 1 when the file info (big-endian, as a format file or the DG2 EEPROM
; holds it) is a format the display scans out: an active area the raster managers show (vof_room);
; one field a frame and none of the flags that change what is scanned out (venice.h:
; VOF_F_INTERLACED 2, VOF_F_OLD_STEREO 4, VOF_F_STEREO 8, VOF_F_PIXREP_X_2 0x10, VOF_F_SEQ_RGB
; 0x200, VOF_F_SPLITSCREEN 0x800); a rate of 1 to 250 Hz.
; Medium and large pixels since 2026-12-07: the raster models put the fill programs in the small
; form (raster.asm imp_size) and don't hold the words past 15 (multisampling); two and four RMs
; since 2026-12-09, and later that day formats past 1280 x 1024 (docs/re-raster.md "Formats past
; 1280 x 1024")
vof_fits:
  mov r9, rcx
  mov ecx, [r9 + VI_W]
  bswap ecx
  mov edx, [r9 + VI_H]
  bswap edx
  call vof_room
  mov rcx, r9
  test eax, eax
  jz .out
  xor eax, eax
  mov edx, [rcx + 0x10]                           ; the flags
  bswap edx
  test edx, 0x2 | 0x4 | 0x8 | 0x10 | 0x200 | 0x800
  jnz .out
  cmp byte [rcx + 0x16], 1                        ; fields_per_frame
  jne .out
  mov edx, [rcx + 0x1c]                           ; vof_framerate
  bswap edx
  dec edx
  cmp edx, 250
  jae .out
  mov eax, 1
.out:
  ret

; void vof_make(u8 *sec rcx, u32 w edx, u32 h r8d, u32 hz r9d): a format of w x h (vof_room) at hz Hz,
; made of SGI's 1280x1024_60, whose body section is at sec (sys/mpg.asm: --size, and a size chosen
; from a window's menu).  Its file info says the size, the rate, and as much blanking as
; 1280x1024_60's, 400 pixels and 41 lines; the cursor's offsets, the flags and pix_density stay.  Of
; its tables, which the display doesn't read, the vertical states' lines add up to the height (the
; lines but the last of type 5, in as many states as they take: 9 at most of the 64, and 10 others)
; and the line types' lengths are the total width's, rounded up to 5 pixels: with them
; sys/mpg.asm vof_loaded tells this format from another that IRIX loads.  The edges in a line stay
; 1280x1024_60's (on the board the active video would be 1280 wide: a VOF's positions, 9 bits of 5
; pixels, don't reach past 2560 with the blanking)
vof_make:
  push rsi
  push rdi
  push rbx
  mov r10, rcx
  mov eax, edx                                    ; the file info
  bswap eax
  mov [r10 + VS_INFO + VI_W], eax
  lea eax, [rdx + 400]
  bswap eax
  mov [r10 + VS_INFO + VI_TOTW], eax
  mov eax, r8d
  bswap eax
  mov [r10 + VS_INFO + VI_H], eax
  mov [r10 + VS_INFO + VI_FIELD], eax
  lea eax, [r8 + 41]
  bswap eax
  mov [r10 + VS_INFO + VI_TOTH], eax
  mov eax, r9d
  bswap eax
  mov [r10 + VS_INFO + VI_HZ], eax
  lea eax, [rdx + 400 + 4]                        ; the lengths of the line types it has (the others
  xor edx, edx                                    ; are 0)
  mov ecx, 5
  div ecx
  sub eax, 2
  xchg al, ah                                     ; (big-endian)
  xor ecx, ecx
.len:
  cmp word [r10 + VS_LENS + rcx*2], 0
  je .len_next
  mov [r10 + VS_LENS + rcx*2], ax
.len_next:
  inc ecx
  cmp ecx, 16
  jb .len
  xor ecx, ecx                                    ; the states: the first of type 5, ecx,
.first:
  cmp byte [r10 + VS_TYPES + rcx], 5
  je .run
  inc ecx
  cmp ecx, 64
  jb .first
  jmp .out                                        ; (none: not 1280x1024_60's)
.run:
  mov edx, ecx                                    ; the first after them, edx,
.after:
  inc edx
  cmp edx, 64
  jae .out
  cmp byte [r10 + VS_TYPES + rdx], 5
  je .after
  movups xmm0, [r10 + VS_LINES + rdx]             ; and the four after them, kept (16 are read: the
  movups xmm1, [r10 + VS_TYPES + rdx]             ; tables go on past the 64)
  lea rdi, [r10 + VS_LINES + rcx]                 ; from there on: none,
  lea rsi, [r10 + VS_TYPES + rcx]
  mov ebx, 64
  sub ebx, ecx
.clear:
  mov byte [rdi + rbx - 1], 0
  mov byte [rsi + rbx - 1], 0
  dec ebx
  jnz .clear
  dec r8d                                         ; then h - 1 lines of type 5,
.lines:
  mov eax, 255
  cmp r8d, eax
  cmovb eax, r8d
  mov [rdi], al
  mov byte [rsi], 5
  inc rdi
  inc rsi
  sub r8d, eax
  jnz .lines
  movd [rdi], xmm0                                ; and the four
  movd [rsi], xmm1
.out:
  pop rbx
  pop rdi
  pop rsi
  ret

; void vof_set(u8 *info rcx): the display's format from a file info vof_fits takes, and the frame
; buffer's size (recfg_fb): before screen_init, pipe_init and the first raster word, which take it,
; or, while the machine runs, with the pipe held (vk.asm disp_format)
vof_set:
  mov eax, [rcx]
  bswap eax
  mov [g_vof_w], eax
  mov eax, [rcx + 4]
  bswap eax
  mov [g_vof_h], eax
  mov eax, [rcx + 8]                              ; cursor_fudge_x
  bswap eax
  mov [g_vof_fx], eax
  mov eax, [rcx + 0x0c]                           ; cursor_fudge_y
  bswap eax
  mov [g_vof_fy], eax
  mov eax, [rcx + 0x1c]                           ; vof_framerate
  bswap eax
  mov [g_vof_hz], eax
  sub rsp, 40
  call recfg_fb
  add rsp, 40
  ; fall through

; void mss_set(): the multisample store (g_mss_n, g_mss_w, g_mss_h) for the display's format and the
; configuration's RM count: the tiles, as vof_fits counts them, large pixels up to 512 (16
; samples), medium up to 1024 (8), small none (vof_set; recfg_rms, for a run without a format
; file: 1280x1024_60 takes 2048 tiles on one RM, 1024 on two, 512 on four)
mss_set:
  mov eax, [g_vof_w]
  mov edx, [g_vof_h]
  mov ecx, [g_recfg + recfg.tile]
  call vof_tiles
  xor ecx, ecx
  cmp eax, 1024
  ja .mss
  mov ecx, 8
  cmp eax, 512
  ja .mss
  mov ecx, 16
.mss:
  mov [g_mss_n], ecx
  xor eax, eax
  xor edx, edx
  test ecx, ecx
  jz .mss_wh
  mov eax, [g_vof_w]
  mov edx, [g_vof_h]
.mss_wh:
  mov [g_mss_w], eax
  mov [g_mss_h], edx
  ret

; void recfg_fb(): g_recfg's frame buffer for the display's format (vof_set): 1280 x 1024 (FB_W x
; FB_H), whose lowest rows and leftmost columns a smaller format shows, or, where the format is
; larger, 1600, 1920, 2240 or 2560 columns and 1280, 1536, 1792 or 2048 rows, the fewest that hold
; it (FB_STEPW, FB_STEPH; whole tiles, TILE, as it is); then the scissor's reset to it (raster.asm
; raster_screen).  The shaders are compiled for the frame buffer's size (vk.asm spec_set), and with
; the steps a display of any size (--size, or one that IRIX loads: sys/mpg.asm vof_loaded) takes one
; of few, so that the graphics driver has mostly compiled them before; until 2026-12-27 a larger
; format's frame buffer was its own size to whole tiles.  Clobbers eax, ecx, edx
FB_STEPW        equ 320
FB_STEPH        equ 256
recfg_fb:
  mov eax, [g_vof_w]
  add eax, FB_STEPW - 1
  xor edx, edx
  mov ecx, FB_STEPW
  div ecx
  imul eax, ecx
  mov edx, [g_vof_h]
  add edx, FB_STEPH - 1
  and edx, -FB_STEPH
  mov ecx, FB_W
  cmp eax, ecx
  cmovb eax, ecx
  mov ecx, FB_H
  cmp edx, ecx
  cmovb edx, ecx
  mov [g_recfg + recfg.w], eax
  mov [g_recfg + recfg.h], edx
  dec eax
  mov [g_recfg + recfg.xmax], eax
  mov eax, RM1_ROWM
  mov ecx, 2 * (RM1_ROWM + 1) - 1
  cmp edx, RM1_ROWM + 1
  cmova eax, ecx
  mov [g_recfg + recfg.rowm], eax
  dec edx
  mov [g_recfg + recfg.ymax], edx
  jmp raster_screen
%if FB_W % FB_STEPW || FB_H % FB_STEPH || FB_XW % FB_STEPW || FB_XH % FB_STEPH
%error "vof.asm: the least and the most frame buffer are whole steps (recfg_fb)"
%elif FB_STEPW % TILE || FB_STEPH % TILE || FB_STEPH & (FB_STEPH - 1)
%error "vof.asm: the frame buffer is whole tiles (recfg_fb)"
%endif

PIPE_STATE_FITS PS_VOF
