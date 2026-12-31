;
; mousetest.asm - sys/mouse.asm's host mode and sys/irixptr.asm (the guest's pointer put where the
; host's cursor is, through IRIX's own pointer) against a simulated IRIX
;
;  build/mousetest.exe (build.ps1 -Test runs it) prints each check and exits with the number that
;  failed.  The simulated guest, written apart from sys/mouse.asm and sys/irixptr.asm:
;    - guest RAM of 1 MiB, host-native words as the emulator's, holding decoys (structures that
;      look a little like an idevPtrInfo), a stale idevPtrInfo (an X server that exited) and the
;      live one;
;    - DUART0 channel B's receive FIFO, 3 bytes (duart_rx refuses a fourth), drained between polls
;      (guest_run; a lazy guest only every 4th poll);
;    - blocks as mouse(7): a sync byte 10000LMR (0 = pressed), X1, Y1, X2, Y2 (Y up); a byte
;      0x80..0x87 starts a block wherever it comes, as the IO4 PROM's and IRIX's drivers have it
;      (sys/mouse.asm's header), so a count of -128..-121 costs its block, motion and buttons;
;    - the kernel: the live structure's x, y moved by each block through its own transforms
;      (adjustDelta's rule, IDEV_INVERT), clamped to its bounds;
;    - the X server: each axis whose value changed in a block's pointer event becomes its
;      pointer's coordinate (as found on the Crimson: sys/irixptr.asm's header); its button
;      changes recorded where its pointer is; its warps (IDEVSETPTR) and grabs (bounds) written
;      into the live structure;
;    - with two displays or three (the last scenarios), an X server with a screen on each (apply,
;      xstep): a
;      pointer event clamped at a bound, where a screen lies on that side (xarr) and no grab
;      confines the pointer, takes its pointer there: to that screen's near edge, IRIX's pointer
;      (IDEVSETPTR) and its bounds d_ptr polls later, the cursor off and on d_chips polls later
;      (the retrace); the events between are dropped, as X drops them;
;    - the window: a warp asked for (g_ms_warp) made ui_delay polls later (g_ms_hpos, g_ms_wseq);
;      g_ms_noptr turns host mode off and the capture to raw motion while sys/mouse.asm looks for
;      the pointer (gfx/screen.asm cur_raw: g_ms_fb), and the pointer found then (g_ms_found) turns
;      host mode on again ui_delay polls later, the host's cursor put where it was found (cur_tick,
;      cur_start).
;  The scenarios: found among decoys and a stale copy; far moves in one block; the screen's edges;
;  clicks in place and elsewhere; a drag; one whose cursor is let out of the window, and that ends
;  out there or comes back; the guest warping its pointer; a grab's bounds; other transforms (one
;  count two pixels, y inverted, SGIQuake's 1/4 past 0: one count no pixel, with its warps to the
;  centre); its cursor hidden (relative: blocks of the raw motion from where the guest puts the
;  pointer, its warps not followed, clicks where the pointer is, a lazy guest, a warp while a block
;  is out, more than a block's worth, the cursor shown again); a lazy guest; X restarting (the
;  pointer lost, found again); drive.py's events; an unknown kernel's hot spot; none at all (host
;  mode falls back, drive.py's events home and step); a capture before X (on raw motion: the motion
;  goes through, searches without a pointer or with a stale copy alone that never moves, nothing
;  logged; then X opens the mouse while the mouse moves at every poll: found, host mode again with
;  no new capture, nothing jumping); X restarting under SGIQuake's 1/4 past 0 (told apart by two
;  counts, host mode never falling back); a window over a second late to turn the capture to raw
;  motion, the pointer found by host mode meanwhile (told again: host mode again).  A reset under
;  host mode and a capture while a boot PROM runs (raw motion at once, all of it, X's stale copies
;  left alone; X started later: found).  Then two
;  displays, the second one larger: the pointer sent to the other and back, its hot spot, a click
;  made there, a drag across, X slower to say where its pointer is than to show it, the guest moving
;  it there, a grab that confines it (the wall), X's screens the other way about and one over the
;  other, an X server with one screen, drive.py's events there.
;
%include "screen.inc"                             ; (gfx/: a place on the pipes' displays)
default rel
bits 64

extern ptrs_start
extern GetStdHandle, WriteFile, ExitProcess
extern mouse_poll, mouse_report
global g_node, g_trace, duart_rx, duart_rx_pending, log_str, log_dec, log_nl, log_char, log_hex32
global log_hex64
global log_hex8, log_flush
global g_ms_ring, g_ms_head, g_ms_tail, g_ms_rdx, g_ms_rdy
global g_ms_host, g_ms_hpos, g_ms_warp, g_ms_hot, g_ms_hot_ok
global g_ms_noptr, g_ms_wseq, g_ms_bx, g_ms_by, g_cur_blank
global g_ms_fb, g_ms_found, g_ms_pipe, g_ms_wall
global irixcur_ptr
global g_pipes, g_npipes, g_swaps, g_dg_cur_x, g_dg_cur_y, g_cur_cmd
global g_vof_w, g_vof_h, g_vof_fx, g_vof_fy
global g_ram, g_ram_size
global main

MS_RING  equ 64
HOTX     equ 7                                    ; the simulated glyph's hot spot
HOTY     equ 7
RAM_SZ   equ 0x400000                             ; (4 of irixptr_part's 1 MiB slices)
PA_LIVE  equ 0x81e48                              ; the live idevPtrInfo
PA_STALE equ 0x3a10c                              ; an exited X server's
PA_NEW   equ 0xd2a04                              ; a restarted X server's
PA_LATE  equ 0x3c5e44                             ; the X server started after the capture's
PA_Q     equ 0x2b0e18                             ; then restarted, under SGIQuake's 1/4
PA_PROM  equ 0x1c0040                             ; a boot PROM's pointer (no idevPtrInfo)

%macro CHECK 3                                    ; the check's name, what it got, what it wants
  lea rcx, [%%name]
  mov edx, %2
  mov r8d, %3
  call check
  jmp %%over
%%name: db %1, 0
%%over:
%endmacro
%define AT(x, y) ((x) | ((y) << PLACE_Y))         ; a place on pipe 0's display, and on pipe 1's
%define AT1(x, y) (AT(x, y) | 1 << PLACE_PIPE)
%define AT2(x, y) (AT(x, y) | 2 << PLACE_PIPE)    ; (and on pipe 2's)
%define WARP 0x80000000                           ; (g_ms_warp's: asked)
%macro TARGET 2                                   ; the host's cursor at x, y
  mov dword [g_ms_hpos], AT(%1, %2)
%endmacro
%macro TARGET1 2                                  ; the same on pipe 1's display
  mov dword [g_ms_hpos], AT1(%1, %2)
%endmacro
%macro EVENT 3                                    ; a button change in the ring: x, y, buttons
  mov eax, AT(%1, %2) | ((%3) << 24)
  call ring_push
%endmacro
%macro EVENT1 3
  mov eax, AT1(%1, %2) | ((%3) << 24)
  call ring_push
%endmacro
%macro RUN 1
  mov ecx, %1
  call run
%endmacro
%macro SWAY 2                                     ; polls with the mouse moving %2 counts on x at
  mov ecx, %1                                     ; each (raw motion), 512 polls right, 512 left
  mov edx, %2
  call sway
%endmacro

section .bss
alignb 16
ram:        resb RAM_SZ
alignb 8
g_ram:      resq 1
g_node:     resq 1
hout:       resq 1
g_trace:    resd 1
g_ms_ring:  resd MS_RING
g_ms_head:  resd 1
g_ms_tail:  resd 1
g_ms_rdx:   resd 1
g_ms_rdy:   resd 1
g_ms_host:  resd 1
g_ms_hpos:  resd 1
g_ms_warp:  resd 1
g_ms_hot:   resd 1
g_ms_hot_ok: resd 1
g_ms_noptr: resd 1
g_ms_fb:    resd 1                                ; 1: on raw motion, the pointer looked for
g_ms_found: resd 1                                ; found then: the place | 1 << 31
g_ms_wseq:  resd 1
g_ms_bx:    resd 1
g_ms_by:    resd 1
g_ms_pipe:  resd 1                                ; which pipe's display the pointer is on
g_ms_wall:  resd 1                                ; 1: X keeps it there
g_cur_blank: resd 1                               ; 1: the guest's cursor shows nothing (relative)
fifo:       resb 4                                ; the receive FIFO
fifo_n:     resd 1
blk:        resb 8                                ; the block the guest is reading
blk_n:      resd 1
live:       resd 1                                ; the pa the kernel moves
xx:         resd 1                                ; the X server's pointer
xy:         resd 1
pbtn:       resd 1                                ; its buttons
prom:       resd 1                                ; 1: a boot PROM runs
known:      resd 1                                ; 1: irixcur_ptr answers (the hot spot)
nblocks:    resd 1                                ; blocks the guest has taken
broken:     resd 1                                ; ... and thrown away: a count was a sync byte
lazy:       resd 1                                ; 1: the guest reads its FIFO every 4th poll only
npoll:      resd 1
sx:         resd 1                                ; (mkptr: where the pointer is)
sy:         resd 1
ui_delay:   resd 1                                ; polls before the window makes a warp
ui_wait:    resd 1
n_noptr:    resd 1                                ; host mode turned off for no pointer
n_back:     resd 1                                ; host mode on again, the pointer found then
noptr_late: resd 1                                ; polls the window takes over g_ms_noptr (0: none)
noptr_wait: resd 1
saved:      resd 1
fb_wait:    resd 1                                ; (polls since the window saw it found)
back_pos:   resd 1                                ; where it was found (a place),
back_tx:    resd 1                                ; its x and y
back_ty:    resd 1
back_xx:    resd 1                                ; X's pointer when host mode came on again
back_xy:    resd 1
n_lines:    resd 1                                ; lines logged
sway_n:     resd 1                                ; (sway: polls since it started)
sudden_at:  resd 1                                ; (sudden: where the pointer was)
last_warp:  resd 1                                ; the last warp the window made
t_click:    resd 1                                ; the poll a click was queued at
nrec:       resd 1                                ; button changes: buttons, x (and the screen <<
rec:        resd 4 * 16                           ; 16), y, the poll
screens:    resd 1                                ; the X server's screens (0: one)
xscr:       resd 1                                ; the one its pointer is on
confined:   resd 1                                ; 1: a grab keeps its pointer to its screen
x_going:    resd 1                                ; 1: its pointer on its way to the other: to
x_nscr:     resd 1                                ; this one,
x_nx:       resd 1                                ; here
x_ny:       resd 1
w_ptr:      resd 1                                ; polls until IRIX's pointer is there, and until
w_chips:    resd 1                                ; the cursor shows there
dropped:    resd 1                                ; button changes X dropped, its pointer on its way
pushes:     resd 1                                ; (push_on: how many it took)
fails:      resd 1
written:    resd 1
buf:        resb 32

section .data
align 8
g_ram_size: dq RAM_SZ
g_pipes:    dq pipe, pipe1, pipe2                 ; gfx/pipes.asm's, the pipes' state: as much of it
g_npipes:   dd 1                                  ; as sys/mouse.asm reads, whose names are offsets
pipe:                                             ; into it (gfx/pipe.inc)
p_vof_w:    dd 1280                               ; the screen, 1280x1024_60's,
p_vof_h:    dd 1024
p_vof_fx:   dd 330
p_vof_fy:   dd 0
p_cur_x:    dd 0                                  ; the DG2 cursor chips: where,
p_cur_y:    dd 0
p_cur_cmd:  dd 0x48                               ; and their command (0x48 shown, 0x08 not),
p_swaps:    dd 0                                  ; the guest's swaps (for --mouse-log: unused here)
pipe1:      dd 1600, 1200, 330, 0, 0, 0, 0x08, 0  ; (pipe 1's: a larger screen;
pipe2:      dd 1024, 768, 330, 0, 0, 0, 0x08, 0   ; pipe 2's a smaller one)
PIPE1       equ pipe1 - pipe
%if pipe2 - pipe1 != PIPE1
  %error "mousetest: the pipes' state one after another (xstep)"
%endif
scr_w:      dd 1280, 1600, 1024                   ; the X server's screens
scr_h:      dd 1024, 1200, 768
xarr:       dd 1, -1, -1, -1                      ; which is right of it, left, below, above: of the
            dd -1, 0, -1, -1                      ; first, of the second,
            dd -1, -1, -1, -1                     ; and of the third (none till there are three)
d_ptr:      dd 2                                  ; w_ptr's polls, and w_chips'
d_chips:    dd 8
g_cur_cmd   equ p_cur_cmd - pipe
g_vof_w     equ p_vof_w - pipe
g_vof_h     equ p_vof_h - pipe
g_vof_fx    equ p_vof_fx - pipe
g_vof_fy    equ p_vof_fy - pipe
g_dg_cur_x  equ p_cur_x - pipe
g_dg_cur_y  equ p_cur_y - pipe
g_swaps     equ p_swaps - pipe

section .rdata
hexd:       db "0123456789abcdef"
s_ok:       db "ok    ", 0
s_fail:     db "FAIL  ", 0
s_got:      db ": got ", 0
s_want:     db ", want ", 0
s_nl:       db 13, 10
s_sum:      db "mousetest: checks failed: ", 0

section .text

main:
  sub rsp, 40
  call ptrs_start                                 ; (sys/ptrs.asm: mouse.asm's table)
  mov ecx, -11                                    ; STD_OUTPUT_HANDLE
  call GetStdHandle
  mov [hout], rax
  lea rax, [ram]
  mov [g_ram], rax
  mov dword [blk_n], 5                            ; (waiting for a sync byte)
  mov dword [ui_delay], 4
  mov dword [known], 1
  call decoys
  mov dword [sx], 300                             ; an exited X server's pointer, and the live one
  mov dword [sy], 300
  mov ecx, PA_STALE
  call mkptr
  mov dword [sx], 640
  mov dword [sy], 512
  mov ecx, PA_LIVE
  call mkptr
  mov dword [live], PA_LIVE
  mov dword [xx], 640
  mov dword [xy], 512
  call chips

  ; ── found among the decoys and a stale copy, and used ──────────────────────────────────────
  mov dword [g_ms_host], 1
  TARGET 700, 500
  RUN 20
  CHECK "found among decoys and a stale copy: X's pointer at x", [xx], 700
  CHECK "  y", [xy], 500
  mov eax, [ram + PA_STALE + 12]
  CHECK "  the stale copy untouched", eax, (300 << 16) | 300
  CHECK "  the hot spot (the kernel's)", [g_ms_hot], HOTX | (HOTY << 16)
  CHECK "  the bounds published: x", [g_ms_bx], 0 | (1279 << 16)
  CHECK "  y", [g_ms_by], 0 | (1023 << 16)

  ; ── far moves: one block each, exact ───────────────────────────────────────────────────────
  mov dword [nblocks], 0
  TARGET 1200, 50
  RUN 6
  CHECK "a far move: x", [xx], 1200
  CHECK "  y", [xy], 50
  CHECK "  one block", [nblocks], 1
  mov dword [nblocks], 0
  TARGET 3, 1000
  RUN 6
  CHECK "another: x", [xx], 3
  CHECK "  y", [xy], 1000
  CHECK "  one block", [nblocks], 1
  TARGET 0, 0                                     ; the edges: written one past, -1 counts
  RUN 6
  CHECK "the top-left corner: x", [xx], 0
  CHECK "  y", [xy], 0
  TARGET 1279, 1023
  RUN 6
  CHECK "the bottom-right corner: x", [xx], 1279
  CHECK "  y", [xy], 1023
  TARGET 1279, 0
  RUN 6
  CHECK "the top-right corner: x", [xx], 1279
  CHECK "  y", [xy], 0

  ; ── clicks: in place, and elsewhere (queued where the host's cursor was) ───────────────────
  TARGET 640, 512
  RUN 6
  call click_here
  CHECK "a click in place: two changes", [nrec], 2
  CHECK "  down", [rec], 1
  CHECK "  at x", [rec + 4], 640
  CHECK "  at y", [rec + 8], 512
  CHECK "  up", [rec + 16], 0
  call click_soon
  CHECK "  the button down within 4 polls", eax, 1
  mov dword [nrec], 0
  mov eax, [npoll]
  mov [t_click], eax
  EVENT 200, 900, 1                               ; made at 200, 900; the host's cursor gone on
  EVENT 200, 900, 0
  TARGET 900, 100
  RUN 20
  CHECK "a click elsewhere: two changes", [nrec], 2
  CHECK "  down", [rec], 1
  CHECK "  at x", [rec + 4], 200
  CHECK "  at y", [rec + 8], 900
  CHECK "  up at x", [rec + 20], 200
  call click_soon
  CHECK "  the button down within 4 polls", eax, 1
  CHECK "  then the host's cursor: x", [xx], 900
  CHECK "  y", [xy], 100

  ; ── a drag: down at 100, 100; moved with the button held; up at 400, 380 ─────────────────────
  mov dword [nrec], 0
  TARGET 100, 100
  RUN 6
  EVENT 100, 100, 1
  RUN 6
  TARGET 250, 240
  RUN 4
  CHECK "a drag: the guest's button held", [pbtn], 1
  CHECK "  moved: x", [xx], 250
  TARGET 400, 380
  RUN 4
  EVENT 400, 380, 0
  RUN 6
  CHECK "  two changes", [nrec], 2
  CHECK "  down at x", [rec + 4], 100
  CHECK "  up at x", [rec + 20], 400
  CHECK "  up at y", [rec + 24], 380

  ; ── a drag whose cursor is let out of the window (gfx/screen.asm scr_leave: host mode over, the
  ;    button down), and the button going up where the guest's pointer is (scr_let_go) ──────────────
  mov dword [nrec], 0
  EVENT 600, 210, 1
  TARGET 600, 210
  RUN 6
  TARGET 1279, 220
  RUN 4
  mov dword [g_ms_host], 0
  mov dword [nblocks], 0
  RUN 300
  CHECK "a drag out of the window: X's pointer stays at the edge (x)", [xx], 1279
  CHECK "  y", [xy], 220
  CHECK "  the button held", [pbtn], 1
  CHECK "  nothing for the guest meanwhile", [nblocks], 0
  EVENT 1279, 220, 0
  RUN 6
  CHECK "  it ends out there: two changes", [nrec], 2
  CHECK "  up at x", [rec + 20], 1279
  CHECK "  up at y", [rec + 24], 220
  mov dword [g_ms_host], 1
  TARGET 640, 512
  RUN 6
  CHECK "  the mouse taken again: x", [xx], 640
  CHECK "  y", [xy], 512

  ; ── the same, host mode over before X's pointer was at the edge ───────────────────────────────
  mov dword [nrec], 0
  EVENT 640, 512, 1
  RUN 6
  TARGET 0, 300
  mov dword [g_ms_host], 0
  RUN 100
  CHECK "and before X's pointer is there: the button held", [pbtn], 1
  EVENT 0, 300, 0
  RUN 6
  CHECK "  two changes", [nrec], 2
  CHECK "  up at x", [rec + 20], 0
  CHECK "  up at y", [rec + 24], 300
  mov dword [g_ms_host], 1
  RUN 6

  ; ── and one that comes back into the window (scr_return) ──────────────────────────────────────
  mov dword [nrec], 0
  EVENT 30, 300, 1
  RUN 6
  TARGET 0, 310
  RUN 4
  mov dword [g_ms_host], 0
  RUN 100
  TARGET 500, 400
  mov dword [g_ms_host], 1
  RUN 4
  CHECK "a drag out of the window and back: x", [xx], 500
  CHECK "  y", [xy], 400
  CHECK "  the button held", [pbtn], 1
  TARGET 520, 420
  EVENT 520, 420, 0
  RUN 6
  CHECK "  two changes", [nrec], 2
  CHECK "  down at x", [rec + 4], 30
  CHECK "  up at x", [rec + 20], 520
  CHECK "  up at y", [rec + 24], 420

  ; ── the guest warps its pointer (IDEVSETPTR): the host's cursor follows, unundone ────────────
  mov ecx, 900
  mov edx, 600
  call setptr
  RUN 3
  CHECK "the guest warps: X's pointer kept there (x)", [xx], 900
  CHECK "  y", [xy], 600
  RUN 10
  CHECK "  the host's cursor sent there", [last_warp], AT(900, 600) | WARP
  CHECK "  X's pointer still there (x)", [xx], 900
  TARGET 950, 650
  RUN 6
  CHECK "  then the host's cursor again: x", [xx], 950
  CHECK "  y", [xy], 650

  ; ── a grab's bounds: the pointer clamped in, the host's cursor too ───────────────────────────
  mov ecx, (100 << 16) | 300
  mov edx, (100 << 16) | 200
  call setbounds
  RUN 12
  CHECK "a grab's bounds: the host's cursor sent in", [last_warp], AT(300, 200) | WARP
  TARGET 1000, 700
  RUN 6
  CHECK "  a target outside: X's pointer at the bound (x)", [xx], 300
  CHECK "  y", [xy], 200
  TARGET 150, 120
  RUN 6
  CHECK "  inside: x", [xx], 150
  CHECK "  y", [xy], 120
  CHECK "  the bounds published: x", [g_ms_bx], 100 | (300 << 16)
  CHECK "  y", [g_ms_by], 100 | (200 << 16)
  mov ecx, 1279                                   ; (the grab over)
  mov edx, 1023
  call setbounds
  TARGET 640, 512
  RUN 6
  CHECK "  the grab over: x", [xx], 640

  ; ── other transforms: one count two pixels (threshold 0), then y inverted ─────────────────────
  mov ecx, 0x01010000                             ; possible 1, which 1, flags 0
  mov edx, (2 << 16) | 1                          ; 2 / 1
  xor r8d, r8d                                    ; past 0
  call settrans
  TARGET 101, 77
  RUN 6
  CHECK "one count two pixels: x", [xx], 101
  CHECK "  y", [xy], 77
  TARGET 1279, 1023
  RUN 6
  CHECK "  at the far corner: x", [xx], 1279
  CHECK "  y", [xy], 1023
  mov ecx, 0x01010000
  mov edx, (2 << 16) | 1
  mov r8d, 4
  call settrans
  mov eax, [ram + PA_LIVE + 16]                   ; y inverted
  or eax, 1
  mov [ram + PA_LIVE + 16], eax
  TARGET 333, 444
  RUN 6
  CHECK "y inverted: x", [xx], 333
  CHECK "  y", [xy], 444
  and dword [ram + PA_LIVE + 16], ~1

  ; ── SGIQuake full screen: XChangePointerControl(1, 4, 0), x 1/4 past 0, so one count makes no
  ;    pixel and two make one (IRIX 6.2's adjustDelta); it warps to the centre after each motion ─
  mov ecx, 0x01010000                             ; possible 1, which 1, flags 0
  mov edx, (1 << 16) | 4                          ; 1 / 4
  xor r8d, r8d                                    ; past 0
  call settrans
  TARGET 700, 450
  RUN 6
  CHECK "SGIQuake's 1/4 past 0: x", [xx], 700
  CHECK "  y", [xy], 450
  mov ecx, 640                                    ; its warp to the centre (IN_CenterMouse)
  mov edx, 512
  call setptr
  RUN 3
  RUN 10
  CHECK "  its warp: the host's cursor sent there", [last_warp], AT(640, 512) | WARP
  TARGET 652, 505
  RUN 6
  CHECK "  then a small move: x", [xx], 652
  CHECK "  y", [xy], 505
  TARGET 0, 1023
  RUN 6
  CHECK "  a corner: x", [xx], 0
  CHECK "  y", [xy], 1023

  ; ── its cursor hidden (SGIQuake's): relative, the mouse's counts made pixels through the
  ;    pointer's ratio (1/4: four a pixel), as blocks from wherever the guest puts it; its warps
  ;    not followed, a click where the pointer is, a warp while a block is out, more than a
  ;    block's worth, a count at a time ─────────────────────────────────────────────────────────
  mov dword [g_cur_blank], 1
  mov ecx, 640                                    ; its warp to the centre
  mov edx, 512
  call setptr
  mov dword [last_warp], 0
  TARGET 1000, 900                                ; (the host's cursor: not where the pointer goes)
  RUN 6
  CHECK "the cursor hidden: X's pointer left where the guest put it (x)", [xx], 640
  CHECK "  its warp not followed", [last_warp], 0
  mov dword [g_ms_rdx], 120                       ; (30 pixels, -20)
  mov dword [g_ms_rdy], -80
  RUN 6
  CHECK "  moved by the raw motion: x", [xx], 670
  CHECK "  y", [xy], 492
  mov ecx, 640                                    ; it warps back
  mov edx, 512
  call setptr
  mov dword [g_ms_rdx], 20
  RUN 6
  CHECK "  on from its warp: x", [xx], 645
  CHECK "  y", [xy], 512
  CHECK "  still not followed", [last_warp], 0
  mov dword [nrec], 0
  EVENT 100, 100, 1                               ; a click (made where the host's cursor is), the
  EVENT 100, 100, 0                               ; mouse moving
  mov dword [g_ms_rdx], 28
  RUN 20
  CHECK "  a click: two changes", [nrec], 2
  CHECK "    where the pointer is (x)", [rec + 4], 645
  CHECK "    up there too (x)", [rec + 20], 645
  CHECK "  the motion after it: x", [xx], 652
  mov dword [lazy], 1                             ; motion while a block is out: kept
  mov dword [g_ms_rdx], 40
  RUN 1
  mov dword [g_ms_rdx], 40
  RUN 20
  CHECK "  a lazy guest: none of it lost (x)", [xx], 672
  mov dword [g_ms_rdx], 48                        ; the guest's move while a block of motion is out
  RUN 1                                           ; (Quake's warp, every frame): the block's motion
  mov ecx, 640                                    ; lands on top of it, none lost
  mov edx, 512
  call setptr
  RUN 20
  CHECK "  its warp while a block is out: the motion on top (x)", [xx], 652
  mov dword [lazy], 0
  mov dword [g_ms_rdx], 400                       ; a fast move, more than a block carries (30
  RUN 30                                          ; pixels, 120 counts at 1/4): all of it
  CHECK "  more than a block's worth: all of it (x)", [xx], 752
  CHECK "  y", [xy], 512
  mov dword [g_ms_rdx], -400                      ; the same left and down, whose counts are the
  mov dword [g_ms_rdy], 400                       ; negative ones: none a sync byte
  RUN 30
  CHECK "  the same left: all of it (x)", [xx], 652
  CHECK "  and down: y", [xy], 612
  mov dword [g_ms_rdx], 400                       ; (and back)
  mov dword [g_ms_rdy], -400
  RUN 30
  CHECK "  and back: x", [xx], 752
  CHECK "  y", [xy], 512
  mov dword [g_ms_rdx], 3                         ; a count at a time, none lost to the ratio:
  RUN 6                                           ; three are no pixel yet, a fourth makes one
  CHECK "  three counts: no pixel yet (x)", [xx], 752
  mov dword [g_ms_rdx], 1
  RUN 6
  CHECK "  a fourth: a pixel (x)", [xx], 753
  mov dword [g_cur_blank], 0                      ; the cursor shown again
  RUN 13
  CHECK "the cursor shown: the host's cursor sent to the pointer", [last_warp], AT(753, 512) | WARP
  TARGET 700, 600
  RUN 6
  CHECK "  then the host's cursor again: x", [xx], 700
  CHECK "  y", [xy], 600
  mov ecx, 0x01010000                             ; (X's default again: 2 / 1 past 4)
  mov edx, (2 << 16) | 1
  mov r8d, 4
  call settrans
  mov dword [g_cur_blank], 1                      ; hidden under X's default, which isn't a plain
  RUN 6                                           ; ratio: a count a pixel
  mov dword [g_ms_rdx], 30
  RUN 6
  CHECK "hidden under X's default: a count a pixel (x)", [xx], 730
  mov dword [g_ms_rdx], -500                      ; (fast left and down: 250 pixels a block at the
  mov dword [g_ms_rdy], 300                       ; most, less than all of it)
  RUN 30
  CHECK "  fast left: all of it (x)", [xx], 230
  CHECK "  and down: y", [xy], 900
  mov dword [g_ms_rdx], 500
  mov dword [g_ms_rdy], -300
  RUN 30
  CHECK "  and back: x", [xx], 730
  CHECK "  y", [xy], 600
  mov dword [g_cur_blank], 0
  RUN 13

  ; ── a lazy guest (its FIFO read every 4th poll) ───────────────────────────────────────────────
  mov dword [lazy], 1
  TARGET 20, 30
  RUN 20
  CHECK "a lazy guest: x", [xx], 20
  CHECK "  y", [xy], 30
  mov dword [nrec], 0
  call click_here
  CHECK "  a click in place: two changes", [nrec], 2
  CHECK "    at x", [rec + 4], 20
  mov dword [lazy], 0

  ; ── X restarts: a new pointer, the old one left as it was: lost, found again ────────────────
  mov dword [sx], 640
  mov dword [sy], 512
  mov ecx, PA_NEW
  call mkptr
  mov dword [live], PA_NEW
  mov dword [xx], 640
  mov dword [xy], 512
  TARGET 200, 300
  RUN 200
  CHECK "X restarted: found again, x", [xx], 200
  CHECK "  y", [xy], 300

  ; ── drive.py's events, host mode off: by the pointer too ───────────────────────────────────
  mov dword [g_ms_host], 0
  mov dword [nrec], 0
  mov dword [nblocks], 0
  EVENT 777, 555, 0
  EVENT 777, 555, 1
  EVENT 777, 555, 0
  RUN 20
  CHECK "drive.py's events: x", [xx], 777
  CHECK "  y", [xy], 555
  CHECK "  a click: two changes", [nrec], 2
  CHECK "    at x", [rec + 4], 777
  CHECK "  few blocks", [nblocks], 3

  ; ── an unknown kernel: the hot spot measured from the chips ─────────────────────────────────
  mov dword [known], 0
  mov dword [g_ms_hot], 0
  mov dword [g_ms_hot_ok], 0
  mov dword [g_ms_host], 1
  TARGET 640, 512
  RUN 40
  CHECK "an unknown kernel: the hot spot measured", [g_ms_hot], HOTX | (HOTY << 16)
  CHECK "  from the chips", [g_ms_hot_ok], 2
  mov dword [known], 1

  ; ── none at all: host mode falls back; drive.py's events home and step ─────────────────────
  mov dword [ram + PA_NEW + 16], 0x00000000       ; (the X server's pointer no longer recognisable)
  mov dword [ram + PA_NEW + 32], 0x00000000
  mov dword [ram + PA_STALE + 16], 0
  mov dword [ram + PA_LIVE + 16], 0
  TARGET 600, 400
  RUN 200
  CHECK "none: host mode turned off", [n_noptr], 1
  CHECK "  host mode off", [g_ms_host], 0
  EVENT 50, 60, 0
  RUN 400
  CHECK "  drive.py's event, homed and stepped: x", [xx], 50
  CHECK "  y", [xy], 60

  ; ── a capture before X has opened the mouse (the one above fell back so): on raw motion while
  ;    IRIX's pointer is looked for; searches with nothing to find, then with a stale copy alone,
  ;    which never moves (its blocks hold the raw motion: none of it lost, few of them) ─────────
  mov dword [n_lines], 0
  mov dword [g_ms_rdx], 40                        ; (20 counts: 20 pixels, the structure the guest
  RUN 3000                                        ; moves having no acceleration now)
  CHECK "a capture before X: still on raw motion", [g_ms_host], 0
  CHECK "  IRIX's pointer looked for", [g_ms_fb], 1
  CHECK "  the raw motion through (x)", [xx], 70
  CHECK "  y", [xy], 60
  CHECK "  nothing logged", [n_lines], 0
  mov ecx, 500                                    ; sudden motion each way, the counts that look
  mov edx, 0                                      ; like a sync byte (-128..-121: twice that in the
  call sudden                                     ; mouse's own) among them, then more than a block
  CHECK "  sudden motion, 1 to 500 counts right, then left: each step's all of it", eax, 0
  mov ecx, 500
  mov edx, 1
  call sudden
  CHECK "  down, then up", eax, 0
  mov dword [ram + PA_STALE + 16], 0x01010000     ; (the exited X server's copy recognisable again)
  mov dword [ram + PA_STALE + 32], 0x01010000
  mov ecx, 12000                                  ; 750 counts, one every 16 polls: 375 pixels
  call drip
  CHECK "  a stale copy alone: still on raw motion", [g_ms_host], 0
  mov eax, [xx]                                   ; (each block telling it apart moved the guest's
  sub eax, [xy]                                   ; pointer a count down-right, towards its middle)
  CHECK "  the raw motion through, none lost to the blocks that held it", eax, 70 + 375 - 60
  mov eax, [xy]
  sub eax, 60
  lea ecx, [rax - 1]                              ; (1 to 5 of them, not one a search: 10)
  cmp ecx, 4
  setbe al
  movzx eax, al
  CHECK "  few blocks telling none apart (twice as long a wait each time)", eax, 1
  CHECK "  nothing logged", [n_lines], 0

  ; ── X opens the mouse: its pointer appears (the stale copy still there), the mouse moving at
  ;    every poll; found, host mode again with no new capture, nothing jumping ──────────────────
  mov dword [sx], 640
  mov dword [sy], 512
  mov ecx, PA_LATE
  call mkptr
  mov dword [live], PA_LATE
  mov dword [xx], 640
  mov dword [xy], 512
  call chips
  SWAY 6000, 2
  CHECK "X opens the mouse: host mode again by itself", [n_back], 1
  CHECK "  host mode on", [g_ms_host], 1
  CHECK "  the search over", [g_ms_fb], 0
  CHECK "  no new fallback", [n_noptr], 1
  CHECK "  X's pointer where it was found when host mode came on (x)", [back_xx], [back_tx]
  CHECK "  y", [back_xy], [back_ty]
  CHECK "  the host's cursor put there", [g_ms_hpos], [back_pos]
  CHECK "  X's pointer kept there, the mouse's raw motion dropped (x)", [xx], [back_tx]
  CHECK "  logged: found, host mode again", [n_lines], 2
  TARGET 900, 300
  RUN 6
  CHECK "  then host mode as ever: x", [xx], 900
  CHECK "  y", [xy], 300

  ; ── X restarts under SGIQuake's 1/4 past 0, where one count moves nothing: told apart by two,
  ;    so host mode doesn't fall back ─────────────────────────────────────────────────────────
  mov dword [sx], 640
  mov dword [sy], 512
  mov ecx, PA_Q
  call mkptr
  mov dword [live], PA_Q
  mov ecx, 0x01010000                             ; possible 1, which 1, flags 0
  mov edx, (1 << 16) | 4                          ; 1 / 4
  xor r8d, r8d                                    ; past 0
  call settrans
  mov dword [xx], 640
  mov dword [xy], 512
  call chips
  TARGET 200, 700
  RUN 400
  CHECK "X restarted under SGIQuake's 1/4: found again, x", [xx], 200
  CHECK "  y", [xy], 700
  CHECK "  told apart by two counts, never falling back", [n_noptr], 1

  ; ── a window slow to turn the capture to raw motion (its tick over a second late), the pointer
  ;    found by host mode meanwhile: on raw motion the window is told where it is, host mode
  ;    again (the raw motion not held for ever) ──────────────────────────────────────────────────
  mov eax, [ram + PA_Q + 16]                      ; (no pointer recognisable: not found)
  mov [saved], eax
  mov dword [ram + PA_Q + 16], 0
  mov dword [ram + PA_LATE + 16], 0
  mov dword [ram + PA_STALE + 16], 0
  mov dword [noptr_late], 1500
  RUN 200
  mov eax, [saved]                                ; (recognisable again: host mode's next scan)
  mov [ram + PA_Q + 16], eax
  RUN 1500
  mov dword [noptr_late], 0
  CHECK "a window slow to fall back, the pointer found meanwhile: fell back", [n_noptr], 2
  CHECK "  host mode again", [n_back], 2
  CHECK "  host mode on", [g_ms_host], 1
  TARGET 500, 600
  RUN 10
  CHECK "  then host mode as ever: x", [xx], 500
  CHECK "  y", [xy], 600

  ; ── the machine reset under host mode: a boot PROM, its pointer its own (no idevPtrInfo: its
  ;    transforms 0, a count a pixel), X's copies still in RAM.  On raw motion at once with all of
  ;    the motion, no copy written to, no block of ours, whatever the time; then a capture there,
  ;    and drive.py's events ─────────────────────────────────────────────────────────────────────
  mov dword [sx], 800
  mov dword [sy], 384
  mov ecx, PA_PROM
  call mkptr
  mov dword [ram + PA_PROM + 16], 0
  mov dword [ram + PA_PROM + 32], 0
  mov dword [live], PA_PROM
  mov dword [xx], 800
  mov dword [xy], 384
  mov eax, [ram + PA_Q + 12]
  mov [saved], eax
  mov dword [prom], 1
  mov dword [nblocks], 0
  mov dword [n_lines], 0
  TARGET 900, 100                                 ; (the host's cursor elsewhere, and the mouse
  mov dword [g_ms_rdx], -300                      ; moved before the window has turned to raw)
  RUN 20
  CHECK "a reset under host mode, a PROM running: on raw motion at once", [g_ms_host], 0
  CHECK "  IRIX's pointer to be looked for", [g_ms_fb], 1
  CHECK "  the motion till then through (x)", [xx], 650
  CHECK "  y", [xy], 384
  CHECK "  in two blocks", [nblocks], 2
  mov dword [nblocks], 0
  RUN 20000
  CHECK "  no block of ours while it runs", [nblocks], 0
  mov dword [g_ms_rdy], 301
  RUN 20
  CHECK "  motion again: y", [xy], 534
  CHECK "  x", [xx], 650
  mov eax, [ram + PA_Q + 12]
  CHECK "  X's stale copy untouched", eax, [saved]
  mov dword [g_ms_fb], 0                          ; (let go of, and a new capture: cur_start)
  mov dword [g_ms_host], 1
  mov dword [g_ms_rdy], -201                      ; (and the count left over before)
  RUN 10
  CHECK "a capture in a PROM: on raw motion at once", [g_ms_host], 0
  CHECK "  its first motion through (y)", [xy], 434
  CHECK "  logged once", [n_lines], 1
  mov dword [g_ms_fb], 0                          ; (let go of again)
  mov dword [nrec], 0
  EVENT 333, 222, 0
  EVENT 333, 222, 1
  EVENT 333, 222, 0
  RUN 1000
  CHECK "  drive.py's events, homed and stepped: x", [xx], 333
  CHECK "  y", [xy], 222
  CHECK "  a click: two changes", [nrec], 2
  CHECK "    at x", [rec + 4], 333
  mov dword [g_ms_host], 1                        ; captured again, then the PROM hands over: the
  RUN 10                                          ; search starts, and finds X's pointer once X has
  mov eax, [n_back]                               ; started
  mov [saved], eax
  mov dword [prom], 0
  RUN 500
  CHECK "the PROM gone: still on raw motion", [g_ms_host], 0
  mov dword [sx], 640
  mov dword [sy], 512
  mov ecx, PA_LIVE
  call mkptr
  mov dword [live], PA_LIVE
  mov dword [xx], 640
  mov dword [xy], 512
  call chips
  SWAY 8000, 2
  mov eax, [n_back]
  sub eax, [saved]
  CHECK "  X started: host mode again by itself", eax, 1
  CHECK "  host mode on", [g_ms_host], 1
  TARGET 500, 600
  RUN 10
  CHECK "  then host mode as ever: x", [xx], 500
  CHECK "  y", [xy], 600

  ; ── two displays, an X server with a screen on each: 0 on the left, 1280x1024, 1 1600x1200 ────
  mov ecx, 0x01010000                             ; (X's default acceleration again)
  mov edx, (2 << 16) | 1
  mov r8d, 4
  call settrans
  mov dword [g_npipes], 2
  mov dword [screens], 2
  mov dword [last_warp], 0
  mov dword [nblocks], 0
  TARGET1 1500, 1100
  RUN 40
  CHECK "two displays: X's pointer sent to the other", [xscr], 1
  CHECK "  x", [xx], 1500
  CHECK "  y", [xy], 1100
  CHECK "  which one it is on", [g_ms_pipe], 1
  CHECK "  a block off the edge, one to the place", [nblocks], 2
  CHECK "  the host's cursor left alone", [last_warp], 0
  CHECK "  the bounds published: x", [g_ms_bx], 0 | (1599 << 16)
  CHECK "  y", [g_ms_by], 0 | (1199 << 16)
  CHECK "  the hot spot (that pipe's kernel's)", [g_ms_hot], HOTX + 1 | (HOTY << 16)
  TARGET1 20, 30
  RUN 6
  CHECK "  on there: x", [xx], 20
  CHECK "  y", [xy], 30
  mov dword [nblocks], 0
  TARGET 1270, 900
  RUN 40
  CHECK "  and back", [xscr], 0
  CHECK "  x", [xx], 1270
  CHECK "  y", [xy], 900
  CHECK "  in two blocks", [nblocks], 2
  CHECK "  the hot spot (the first's again)", [g_ms_hot], HOTX | (HOTY << 16)

  mov dword [nrec], 0                             ; a click made there; the host's cursor gone on
  EVENT1 300, 400, 1
  EVENT1 300, 400, 0
  TARGET1 320, 420
  RUN 60
  CHECK "a click on the other display: two changes", [nrec], 2
  CHECK "  down", [rec], 1
  CHECK "  there, at x", [rec + 4], 300 | (1 << 16)
  CHECK "  y", [rec + 8], 400
  CHECK "  up there too", [rec + 20], 300 | (1 << 16)
  CHECK "  none dropped by X", [dropped], 0
  CHECK "  then the host's cursor: x", [xx], 320

  mov dword [nrec], 0                             ; a drag, down there and up on the first
  EVENT1 320, 420, 1
  RUN 6
  TARGET 1000, 450
  RUN 40
  CHECK "a drag across: the button held", [pbtn], 1
  CHECK "  X's pointer across", [xscr], 0
  CHECK "  x", [xx], 1000
  EVENT 990, 460, 0
  RUN 20
  CHECK "  down there", [rec + 4], 320 | (1 << 16)
  CHECK "  up here", [rec + 20], 990
  CHECK "  none dropped by X", [dropped], 0

  mov dword [d_ptr], 12                           ; X slower to move IRIX's pointer than the retrace
  mov dword [d_chips], 4                          ; is to show the cursor there
  mov dword [nrec], 0
  mov dword [last_warp], 0
  EVENT1 700, 800, 4
  EVENT1 700, 800, 0
  TARGET1 700, 800
  RUN 60
  CHECK "the cursor there before the pointer is: the click", [nrec], 2
  CHECK "  there", [rec + 4], 700 | (1 << 16)
  CHECK "  none dropped by X", [dropped], 0
  CHECK "  nothing taken for the guest's own move", [last_warp], 0
  mov dword [d_ptr], 2
  mov dword [d_chips], 8

  mov ecx, 0                                      ; the guest warps its pointer to the other screen
  mov edx, 333
  mov r8d, 444
  call setscreen
  RUN 30
  CHECK "the guest moves its pointer across: the host's cursor", [last_warp], AT(333, 444) | WARP
  CHECK "  X's pointer kept there", [xx], 333
  CHECK "  on the first", [xscr], 0
  mov dword [last_warp], 0

  ; ── a grab that confines the pointer to its screen, a button held: the wall ─────────────────
  mov dword [nrec], 0
  EVENT 333, 444, 1
  RUN 6
  mov dword [confined], 1
  TARGET1 600, 500
  RUN 400
  CHECK "a grab confines it: at its screen's edge meanwhile (x)", [xx], 1279
  CHECK "  y the target's", [xy], 500
  CHECK "  no wall yet", [g_ms_wall], 0
  RUN 300
  CHECK "  a wall", [g_ms_wall], 1
  CHECK "  the host's cursor sent back", [last_warp], AT(1279, 500) | WARP
  CHECK "  X's pointer on its screen", [xscr], 0
  TARGET 1100, 700
  RUN 6
  CHECK "  the drag goes on there: x", [xx], 1100
  TARGET1 50, 50                                  ; (a host's cursor past the wall: nothing)
  RUN 1500
  CHECK "  the wall up while the button is held", [g_ms_wall], 1
  CHECK "  X's pointer left where it was", [xx], 1100
  EVENT1 50, 50, 0                                ; the button let go past it: where the pointer is
  RUN 3
  CHECK "  the button let go: where the pointer is", [rec + 20], 1100
  mov dword [confined], 0
  RUN 60
  CHECK "  the wall down", [g_ms_wall], 0
  CHECK "  across then", [xscr], 1
  CHECK "  x", [xx], 50

  ; ── X's screens the other way about, and one over the other: the edge found ─────────────────
  mov dword [xarr + 0], -1                        ; the second left of the first
  mov dword [xarr + 4], 1
  mov dword [xarr + 16], 0
  mov dword [xarr + 20], -1
  mov ecx, AT(400, 500)
  mov edx, 0
  call push_on
  CHECK "X's screens the other way about: back on the first", [xscr], 0
  CHECK "  at x", [xx], 400
  CHECK "  off that edge twice, then the bottom, the top, the right", [pushes], 5
  mov ecx, AT1(400, 500)
  mov edx, 1
  call push_on
  CHECK "  and across", [xscr], 1
  CHECK "  off that edge twice, then the left", [pushes], 3
  mov ecx, AT(410, 510)
  mov edx, 0
  call push_on
  CHECK "  from then on at once", [pushes], 1
  mov dword [xarr + 0], -1                        ; the second over the first (-stacked)
  mov dword [xarr + 4], -1
  mov dword [xarr + 12], 1
  mov dword [xarr + 16], -1
  mov dword [xarr + 24], 0
  mov ecx, AT1(1234, 1150)
  mov edx, 1
  call push_on
  CHECK "one over the other: across", [xscr], 1
  CHECK "  x", [xx], 1234
  CHECK "  y", [xy], 1150
  mov ecx, AT(600, 1000)
  mov edx, 0
  call push_on
  CHECK "  and back", [xscr], 0
  CHECK "  x", [xx], 600
  CHECK "  y", [xy], 1000
  mov ecx, AT1(5, 5)
  mov edx, 1
  call push_on
  CHECK "  from then on at once", [pushes], 1
  mov ecx, AT(6, 6)
  mov edx, 0
  call push_on
  CHECK "  from then on at once", [pushes], 1
  mov dword [d_ptr], 12                           ; (X slower again to move the pointer)
  mov dword [d_chips], 4
  mov dword [nrec], 0
  EVENT1 700, 800, 4
  EVENT1 700, 800, 0
  TARGET1 700, 800
  RUN 60
  CHECK "  the cursor there before the pointer is: the click there", [rec + 4], 700 | (1 << 16)
  CHECK "  none dropped by X", [dropped], 0
  mov dword [d_ptr], 2
  mov dword [d_chips], 8
  TARGET 6, 6
  RUN 60

  ; ── an X server with one screen: the wall, the pointer as ever; drive.py's events ─────────────
  mov dword [screens], 1
  TARGET1 700, 300
  RUN 600
  CHECK "one screen: a wall", [g_ms_wall], 1
  CHECK "  X's pointer on it", [xscr], 0
  TARGET 222, 333
  RUN 6
  CHECK "  the pointer goes on there", [xx], 222
  mov dword [g_ms_host], 0
  mov dword [nrec], 0
  EVENT 640, 630, 0
  EVENT1 100, 100, 1                              ; (the wall up: where the pointer is)
  EVENT1 100, 100, 0
  EVENT 650, 650, 1
  EVENT 650, 650, 0
  RUN 100
  CHECK "  drive.py's clicks: four changes", [nrec], 4
  CHECK "  one past the wall where the pointer is (x)", [rec + 4], 640
  CHECK "  y", [rec + 8], 630
  CHECK "  the next where it was sent (x)", [rec + 32 + 4], 650
  EVENT 650, 650, 0
  RUN 20000                                       ; (the wall down, once there is something to do)
  mov dword [nrec], 0
  EVENT1 100, 100, 1
  EVENT1 100, 100, 0
  RUN 600
  CHECK "  drive.py's click on a screen there isn't: two changes", [nrec], 2
  CHECK "  at the edge it was pushed off, the top (x)", [rec + 4], 100
  CHECK "  y", [rec + 8], 0
  mov dword [screens], 2
  mov dword [g_ms_host], 1
  TARGET 640, 512
  RUN 20
  mov ecx, AT1(111, 222)
  mov edx, 1
  call push_on
  CHECK "two screens again: across", [xscr], 1
  CHECK "  x", [xx], 111
  mov dword [g_ms_host], 0
  mov dword [nrec], 0
  EVENT 77, 88, 0
  EVENT1 333, 444, 1
  EVENT1 333, 444, 0
  RUN 100
  CHECK "  drive.py's click across: two changes", [nrec], 2
  CHECK "  there (x)", [rec + 4], 333 | (1 << 16)
  CHECK "  y", [rec + 8], 444

  ; ── three displays (the Onyx's three pipes), X's screens side by side in their order, then the
  ; other way about: the way through the middle one, and each way's edge found ─────────────────
  mov dword [g_npipes], 3
  mov dword [screens], 3
  mov dword [g_ms_host], 1
  mov dword [xarr + 0], 1                         ; 0 | 1 | 2
  mov dword [xarr + 4], -1
  mov dword [xarr + 8], -1
  mov dword [xarr + 12], -1
  mov dword [xarr + 16], 2
  mov dword [xarr + 20], 0
  mov dword [xarr + 24], -1
  mov dword [xarr + 28], -1
  mov dword [xarr + 32], -1
  mov dword [xarr + 36], 1
  mov dword [xarr + 40], -1
  mov dword [xarr + 44], -1
  TARGET1 640, 512
  RUN 20
  mov ecx, AT2(500, 400)
  mov edx, 2
  call push_on
  CHECK "three displays: from the middle one to the third", [xscr], 2
  CHECK "  x", [xx], 500
  CHECK "  y", [xy], 400
  CHECK "  off its right edge at once", [pushes], 1
  mov ecx, AT(300, 200)
  mov edx, 0
  call push_on
  CHECK "  to the first, through the middle one", [xscr], 0
  CHECK "  x", [xx], 300
  CHECK "  y", [xy], 200
  CHECK "  the middle one's bottom twice (-stacked's), its top, its right (to the third), on", [pushes], 4
  mov ecx, AT2(20, 700)
  mov edx, 2
  call push_on
  CHECK "  to the third, through the middle one", [xscr], 2
  CHECK "  x", [xx], 20
  CHECK "  y", [xy], 700
  CHECK "  the first's top twice, then its right", [pushes], 3
  mov ecx, AT(1000, 1000)
  mov edx, 0
  call push_on
  CHECK "  from then on at once: to the first", [pushes], 1
  CHECK "  x", [xx], 1000
  mov ecx, AT2(1000, 10)
  mov edx, 2
  call push_on
  CHECK "  and to the third", [pushes], 1
  CHECK "  x", [xx], 1000
  mov dword [xarr + 0], -1                        ; 2 | 1 | 0
  mov dword [xarr + 4], 1
  mov dword [xarr + 16], 0
  mov dword [xarr + 20], 2
  mov dword [xarr + 32], 1
  mov dword [xarr + 36], -1
  mov ecx, AT(640, 500)
  mov edx, 0
  call push_on
  CHECK "X's screens the other way about: on the first", [xscr], 0
  CHECK "  x", [xx], 640
  CHECK "  y", [xy], 500
  CHECK "  pushes", [pushes], 7
  mov ecx, AT2(512, 384)
  mov edx, 2
  call push_on
  CHECK "  and on the third", [xscr], 2
  CHECK "  x", [xx], 512
  CHECK "  pushes", [pushes], 3
  mov ecx, AT(5, 5)
  mov edx, 0
  call push_on
  CHECK "  from then on at once: to the first", [pushes], 1
  mov ecx, AT2(5, 5)
  mov edx, 2
  call push_on
  CHECK "  and to the third", [pushes], 1
  mov ecx, AT1(800, 600)
  mov edx, 1
  call push_on
  CHECK "  and to the middle one", [pushes], 1
  CHECK "  x", [xx], 800
  CHECK "all along: no count like a sync byte, which would have cost its block", [broken], 0

  call mouse_report
  lea rcx, [s_sum]
  call log_str
  mov ecx, [fails]
  call log_dec
  call log_nl
  mov ecx, [fails]
  call ExitProcess

; ── the guest RAM ───────────────────────────────────────────────────────────────────────────────

; decoys(): things a scan must not take: the screen's bounds with nothing after; transforms with
; which not in possible; the axes the same; the pointer outside its bounds; zero transforms
decoys:
  lea rax, [ram]
  mov dword [rax + 0x10000 + 4], 1279             ; bounds, then nothing
  mov dword [rax + 0x10000 + 8], 1023
  mov dword [rax + 0x20004 + 0], 1
  mov dword [rax + 0x20004 + 4], 1279
  mov dword [rax + 0x20004 + 8], 1023
  mov dword [rax + 0x20004 + 12], (10 << 16) | 10
  mov dword [rax + 0x20004 + 16], 0x01020000      ; which 2, possible 1
  mov dword [rax + 0x20004 + 20], 0x00020001
  mov dword [rax + 0x20004 + 32], 0x01020000
  mov dword [rax + 0x20004 + 36], 0x00020001
  mov dword [rax + 0x50008 + 0], 0                ; xAxis = yAxis
  mov dword [rax + 0x50008 + 4], 1279
  mov dword [rax + 0x50008 + 8], 1023
  mov dword [rax + 0x50008 + 16], 0x01010000
  mov dword [rax + 0x50008 + 20], 0x00020001
  mov dword [rax + 0x50008 + 32], 0x01010000
  mov dword [rax + 0x50008 + 36], 0x00020001
  mov dword [rax + 0x60000 + 0], 1                ; the pointer past its bounds
  mov dword [rax + 0x60000 + 4], 1279
  mov dword [rax + 0x60000 + 8], 1023
  mov dword [rax + 0x60000 + 12], (2000 << 16) | 10
  mov dword [rax + 0x60000 + 16], 0x01010000
  mov dword [rax + 0x60000 + 20], 0x00020001
  mov dword [rax + 0x60000 + 32], 0x01010000
  mov dword [rax + 0x60000 + 36], 0x00020001
  ret

; mkptr(ecx = pa): an idevPtrInfo at pa (host-native words, as irixptr.asm's header): axes 0, 1,
; the screen's bounds, the pointer at sx, sy, both transforms X's default (possible 1, which 1, 2/1
; past 4)
mkptr:
  lea rax, [ram]
  add rax, rcx
  mov dword [rax + 0], 1                          ; xAxis 0 << 16 | yAxis 1
  mov dword [rax + 4], 1279                       ; minX 0 << 16 | maxX 1279
  mov dword [rax + 8], 1023
  mov edx, [sx]
  shl edx, 16
  or edx, [sy]
  mov [rax + 12], edx
  mov ecx, 16
.t:
  mov dword [rax + rcx], 0x01010000               ; possible 1, which 1, flags 0
  mov dword [rax + rcx + 4], 0x00020001           ; numerator 2, denominator 1
  mov dword [rax + rcx + 8], 0x00100010           ; m1, cM
  mov dword [rax + rcx + 12], 0x00540004          ; inflection, threshold 4
  add ecx, 16
  cmp ecx, 48
  jb .t
  ret

; setptr(ecx = x, edx = y): the X server warps its pointer (IDEVSETPTR): the live structure's x, y
; and its own
setptr:
  mov [xx], ecx
  mov [xy], edx
  mov eax, [live]
  lea r8, [ram]
  shl ecx, 16
  or ecx, edx
  mov [r8 + rax + 12], ecx
  jmp chips

; setscreen(ecx = a screen, edx = x, r8d = y): the X server's pointer moved there: IRIX's pointer
; and its bounds, then the cursor, off here and on there (xstep)
setscreen:
  mov [x_nscr], ecx
  mov [x_nx], edx
  mov [x_ny], r8d
  mov eax, [d_ptr]
  mov [w_ptr], eax
  mov eax, [d_chips]
  mov [w_chips], eax
  mov dword [x_going], 1
  ret

; xstep(): a poll of the X server's pointer on its way to the other screen
xstep:
  cmp dword [x_going], 0
  je .ret
  sub rsp, 40
  cmp dword [w_ptr], 0
  je .chips
  dec dword [w_ptr]
  jnz .chips
  mov ecx, [x_nscr]                               ; IRIX's pointer: its bounds, the place
  mov [xscr], ecx
  mov eax, [live]
  lea r8, [ram]
  add r8, rax
  lea rax, [scr_w]
  mov eax, [rax + rcx*4]
  dec eax
  mov [r8 + 4], eax
  lea rax, [scr_h]
  mov eax, [rax + rcx*4]
  dec eax
  mov [r8 + 8], eax
  mov ecx, [x_nx]
  mov edx, [x_ny]
  call setptr
.chips:
  cmp dword [w_chips], 0
  je .done
  dec dword [w_chips]
  jnz .done
  mov dword [p_cur_cmd], 0x08                     ; the cursor
  mov dword [p_cur_cmd + PIPE1], 0x08
  mov dword [p_cur_cmd + 2 * PIPE1], 0x08
  mov ecx, [x_nscr]
  imul ecx, PIPE1
  lea rax, [p_cur_cmd]
  mov dword [rax + rcx], 0x48
.done:
  mov eax, [w_ptr]
  or eax, [w_chips]
  jnz .out
  mov dword [x_going], 0
.out:
  add rsp, 40
.ret:
  ret

; push_on(ecx = a place, edx = its pipe): the host's cursor held there (put back when it is sent
; away) until X's pointer has come to that screen and the place, or 40 pushes: pushes = how many
; it took, the first among them
push_on:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov esi, edx
  mov dword [pushes], 0
.try:
  inc dword [pushes]
  mov [g_ms_hpos], ebx
  mov ecx, 600                                    ; (a push, and the wait for X to make it)
  call run
  cmp [xscr], esi
  je .out
.wall:
  cmp dword [g_ms_wall], 0
  je .open
  mov ecx, 1
  call run
  jmp .wall
.open:
  cmp dword [pushes], 40
  jb .try
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; setbounds(ecx = minX << 16 | maxX, edx = minY << 16 | maxY): the X server's bounds (a grab, or
; the screen again), the pointer clamped into them (its own too)
setbounds:
  mov eax, [live]
  lea r8, [ram]
  add r8, rax
  mov [r8 + 4], ecx
  mov [r8 + 8], edx
  movzx eax, word [r8 + 14]                       ; x
  mov r9d, ecx
  shr r9d, 16
  cmp eax, r9d
  jge .x0
  mov eax, r9d
.x0:
  movzx r9d, cx
  cmp eax, r9d
  jle .x1
  mov eax, r9d
.x1:
  mov [r8 + 14], ax
  mov [xx], eax
  movzx eax, word [r8 + 12]                       ; y
  mov r9d, edx
  shr r9d, 16
  cmp eax, r9d
  jge .y0
  mov eax, r9d
.y0:
  movzx r9d, dx
  cmp eax, r9d
  jle .y1
  mov eax, r9d
.y1:
  mov [r8 + 12], ax
  mov [xy], eax
  jmp chips

; settrans(ecx = the first word, edx = numerator << 16 | denominator, r8d = threshold): both of the
; live structure's transforms
settrans:
  mov eax, [live]
  lea r9, [ram]
  add r9, rax
  mov [r9 + 16], ecx
  mov [r9 + 20], edx
  mov [r9 + 28 + 0], r8w
  mov [r9 + 32], ecx
  mov [r9 + 36], edx
  mov [r9 + 44 + 0], r8w
  ret

; ── the scenarios' helpers ──────────────────────────────────────────────────────────────────────

; click_here(): a left click queued where the X server's pointer is (and the host's cursor), then
; run
click_here:
  sub rsp, 40
  mov dword [nrec], 0
  mov eax, [xy]
  shl eax, PLACE_Y
  or eax, [xx]
  mov [g_ms_hpos], eax
  mov eax, [npoll]
  mov [t_click], eax
  mov eax, [xy]
  shl eax, 12
  or eax, [xx]
  push rax
  or eax, 1 << 24
  call ring_push
  pop rax
  call ring_push
  mov ecx, 30
  call run
  add rsp, 40
  ret

; click_soon() -> eax = 1 if the first button change came within 4 polls of being queued
click_soon:
  mov eax, [rec + 12]
  sub eax, [t_click]
  cmp eax, 4
  setbe al
  movzx eax, al
  ret

; run(ecx = polls): that many host sides, the guest draining its FIFO after each, then the window;
; a boot PROM running while [prom] is 1
run:
  push rbx
  sub rsp, 32
  mov ebx, ecx
.poll:
  mov ecx, [prom]
  call mouse_poll
  call guest_run
  call ui
  dec ebx
  jnz .poll
  add rsp, 32
  pop rbx
  ret

; sway(ecx = polls, edx = counts): that many polls, the mouse moving edx counts on x before each,
; right for 512 polls, then left for 512, and so on (raw motion, g_ms_rdx): never still, so a
; block of raw motion taken with the one telling candidates apart would spoil it
sway:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov esi, edx
.poll:
  mov eax, esi
  inc dword [sway_n]
  test dword [sway_n], 512
  jz .add
  neg eax
.add:
  add [g_ms_rdx], eax
  mov ecx, 1
  call run
  dec ebx
  jnz .poll
  add rsp, 40
  pop rsi
  pop rbx
  ret

; sudden(ecx = N, edx = the axis, 0 x or 1 y) -> eax = how many of 2N sudden motions weren't taken
; whole: 1, 2, ... N of the mouse's counts one way, all at once, then as many the other way, each
; given time to be taken (on raw motion, the guest's structure having no acceleration: a pixel for
; two counts, which a step's odd count is kept for)
sudden:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12d, ecx
  xor r13d, r13d
  mov ebx, 1
  lea rsi, [g_ms_rdx]
  lea rdi, [xx]
  test edx, edx
  jz .step
  lea rsi, [g_ms_rdy]
  lea rdi, [xy]
.step:
  mov eax, [rdi]
  mov [sudden_at], eax
  mov [rsi], ebx                                  ; one way
  RUN 24
  mov eax, ebx
  shr eax, 1
  add eax, [sudden_at]
  cmp [rdi], eax
  je .back
  inc r13d
.back:
  mov eax, ebx                                    ; and back
  neg eax
  mov [rsi], eax
  RUN 24
  mov eax, [sudden_at]
  cmp [rdi], eax
  je .next
  inc r13d
  mov [rdi], eax                                  ; (from here again: the next step's own)
.next:
  inc ebx
  cmp ebx, r12d
  jbe .step
  mov eax, r13d
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; drip(ecx = polls): that many polls, the mouse moving a count right before every 16th
drip:
  push rbx
  sub rsp, 32
  mov ebx, ecx
.poll:
  test ebx, 15
  jnz .run
  inc dword [g_ms_rdx]
.run:
  mov ecx, 1
  call run
  dec ebx
  jnz .poll
  add rsp, 32
  pop rbx
  ret

; ui(): the window (gfx/screen.asm cur_tick) - g_ms_noptr turns host mode off and the capture to raw
; motion while sys/mouse.asm looks for the pointer (cur_raw: g_ms_fb); the pointer found then
; (g_ms_found) turns host mode on again ui_delay polls later, the host's cursor put where it was
; found (SetCursorPos, cur_start); with host mode on, a warp asked for is made ui_delay polls
; later: the host's cursor there (g_ms_hpos), g_ms_wseq counted
ui:
  cmp dword [g_ms_noptr], 0
  je .fb
  inc dword [noptr_wait]                          ; (a slow window: noptr_late polls first)
  mov eax, [noptr_wait]
  cmp eax, [noptr_late]
  jb .fb
  mov dword [noptr_wait], 0
  mov dword [g_ms_noptr], 0
  mov dword [g_ms_fb], 1                          ; (first, as cur_raw)
  mov dword [g_ms_host], 0
  inc dword [n_noptr]
.fb:
  cmp dword [g_ms_fb], 0
  je .w
  mov eax, [g_ms_found]
  test eax, eax
  jns .fbn
  inc dword [fb_wait]
  mov ecx, [fb_wait]
  cmp ecx, [ui_delay]
  jb .out
  mov dword [fb_wait], 0
  mov dword [g_ms_found], 0
  and eax, 0x7fffffff
  mov [back_pos], eax
  mov [g_ms_hpos], eax
  mov ecx, eax
  and ecx, 0xfff
  mov [back_tx], ecx
  shr eax, PLACE_Y
  and eax, 0xfff
  mov [back_ty], eax
  mov dword [g_ms_warp], 0
  mov dword [g_ms_host], 1
  mov dword [g_ms_fb], 0                          ; (after, as cur_start)
  mov eax, [xx]
  mov [back_xx], eax
  mov eax, [xy]
  mov [back_xy], eax
  inc dword [n_back]
  ret
.fbn:
  mov dword [fb_wait], 0
  ret
.w:
  mov eax, [g_ms_warp]
  test eax, eax
  jns .none
  inc dword [ui_wait]
  mov ecx, [ui_wait]
  cmp ecx, [ui_delay]
  jb .out
  mov dword [ui_wait], 0
  mov dword [g_ms_warp], 0
  mov [last_warp], eax
  and eax, 0x7fffffff
  mov [g_ms_hpos], eax
  inc dword [g_ms_wseq]
  ret
.none:
  mov dword [ui_wait], 0
.out:
  ret

ring_push:                                        ; (eax = the event)
  mov ecx, [g_ms_tail]
  lea rdx, [g_ms_ring]
  mov [rdx + rcx*4], eax
  inc ecx
  and ecx, MS_RING - 1
  mov [g_ms_tail], ecx
  ret

; ── the simulated guest ─────────────────────────────────────────────────────────────────────────

; duart_rx(rcx = node, edx = DUART, r8d = channel, r9d = the byte) -> eax = 1 taken, 0 the FIFO full
duart_rx:
  xor eax, eax
  mov ecx, [fifo_n]
  cmp ecx, 3
  jae .out
  lea rdx, [fifo]
  mov [rdx + rcx], r9b
  inc dword [fifo_n]
  mov eax, 1
.out:
  ret

; duart_rx_pending(rcx, edx, r8d) -> eax = the bytes in the FIFO
duart_rx_pending:
  mov eax, [fifo_n]
  ret

; guest_run(): the FIFO's bytes into blocks, each block applied (a lazy guest: every 4th call)
guest_run:
  push rbx
  push rsi
  sub rsp, 40
  inc dword [npoll]
  cmp dword [lazy], 0
  je .now
  test dword [npoll], 3
  jnz .later
.now:
  xor ebx, ebx
.byte:
  cmp ebx, [fifo_n]
  jae .drained
  lea rax, [fifo]
  movzx eax, byte [rax + rbx]
  inc ebx
  mov ecx, eax
  and ecx, 0xf8
  cmp ecx, 0x80
  je .sync
  cmp dword [blk_n], 5                            ; in a block: its next byte (between blocks:
  jae .byte                                       ; only a sync byte starts one)
  jmp .data
.sync:                                            ; a sync byte starts one wherever it comes, as
  cmp dword [blk_n], 5                            ; the PROM's and IRIX's drivers have it: a count
  jae .first                                      ; that looks like one costs its whole block
  inc dword [broken]
.first:
  mov dword [blk_n], 0
.data:
  mov ecx, [blk_n]
  lea rdx, [blk]
  mov [rdx + rcx], al
  inc dword [blk_n]
  cmp dword [blk_n], 5
  jne .byte
  call apply
  jmp .byte
.drained:
  mov dword [fifo_n], 0
.later:
  call xstep
  add rsp, 40
  pop rsi
  pop rbx
  ret

; apply(): the block in blk, as the kernel and the X server take it: the live structure's x, y
; moved through its transforms and clamped; X takes each axis that changed, or was clamped; a
; button change recorded where X's pointer is; a pointer clamped where X has a screen on that side
; goes there
apply:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  inc dword [nblocks]
  xor r10d, r10d                                  ; clamped: bit 0 x, bit 1 y
  lea rsi, [ram]
  mov edi, [live]
  movzx eax, byte [blk]                           ; 10000LMR, 0 = pressed
  not eax
  xor ebx, ebx
  test eax, 4
  jz .nl
  or ebx, 1
.nl:
  test eax, 2
  jz .nm
  or ebx, 2
.nm:
  test eax, 1
  jz .nr
  or ebx, 4
.nr:
  movsx eax, byte [blk + 1]                       ; x: X1 + X2
  movsx ecx, byte [blk + 3]
  add eax, ecx
  lea r11d, [rdi + 32]
  call tmotion
  movzx ecx, word [rsi + rdi + 14]                ; x (guest +C: host +E)
  add eax, ecx
  movzx ecx, word [rsi + rdi + 6]                 ; minX
  cmp eax, ecx
  jge .x0
  mov eax, ecx
  or r10d, 1
.x0:
  movzx ecx, word [rsi + rdi + 4]                 ; maxX
  cmp eax, ecx
  jle .x1
  mov eax, ecx
  or r10d, 1
.x1:
  test r10d, 1
  jnz .xtake
  cmp ax, [rsi + rdi + 14]
  je .xsame
.xtake:
  mov [rsi + rdi + 14], ax
  cmp dword [w_ptr], 0                            ; (X, its pointer on its way to the other screen:
  jne .xsame                                      ; the event dropped)
  mov [xx], eax
.xsame:
  movsx eax, byte [blk + 2]                       ; y: Y1 + Y2, up: down is their negation
  movsx ecx, byte [blk + 4]
  add eax, ecx
  neg eax
  lea r11d, [rdi + 16]
  call tmotion
  movzx ecx, word [rsi + rdi + 12]                ; y (guest +E: host +C)
  add eax, ecx
  movzx ecx, word [rsi + rdi + 10]                ; minY
  cmp eax, ecx
  jge .y0
  mov eax, ecx
  or r10d, 2
.y0:
  movzx ecx, word [rsi + rdi + 8]                 ; maxY
  cmp eax, ecx
  jle .y1
  mov eax, ecx
  or r10d, 2
.y1:
  test r10d, 2
  jnz .ytake
  cmp ax, [rsi + rdi + 12]
  je .ysame
.ytake:
  mov [rsi + rdi + 12], ax
  cmp dword [w_ptr], 0
  jne .ysame
  mov [xy], eax
.ysame:
  test r10d, r10d                                 ; clamped: a screen on that side, and no grab in
  jz .buttons                                     ; the way?
  cmp dword [screens], 2
  jb .buttons
  mov eax, [confined]
  or eax, [x_going]
  jnz .buttons
  mov ecx, [xx]                                   ; (there: the near edge, the other axis kept)
  mov r8d, [xy]
  xor r9d, r9d                                    ; right of it, left, below, above
  test r10d, 1
  jz .updown
  movzx eax, word [rsi + rdi + 6]
  cmp ecx, eax
  seta al                                         ; (X's rule: past the lower bound, the right)
  xor al, 1
  mov r9b, al
  jmp .side
.updown:
  movzx eax, word [rsi + rdi + 10]
  cmp r8d, eax
  seta al
  xor al, 1
  mov r9b, al
  or r9d, 2
.side:
  mov eax, [xscr]
  shl eax, 2
  add eax, r9d
  lea rdx, [xarr]
  mov eax, [rdx + rax*4]
  test eax, eax
  js .buttons
  mov edx, ecx
  lea rcx, [scr_w]
  cmp r9d, 1
  ja .vert
  mov edx, 0
  jb .there
  mov edx, [rcx + rax*4]
  dec edx
  jmp .there
.vert:
  lea rcx, [scr_h]
  mov r8d, 0
  cmp r9d, 2
  je .there
  mov r8d, [rcx + rax*4]
  dec r8d
.there:
  mov ecx, eax
  call setscreen
.buttons:
  cmp ebx, [pbtn]                                 ; a button change: where X's pointer is
  je .chips
  cmp dword [w_ptr], 0
  je .taken
  inc dword [dropped]                             ; (its pointer on its way: dropped)
.taken:
  mov [pbtn], ebx
  mov eax, [nrec]
  cmp eax, 16
  jae .chips
  shl eax, 4
  lea rcx, [rec]
  mov [rcx + rax], ebx
  mov edx, [xscr]
  shl edx, 16
  or edx, [xx]
  mov [rcx + rax + 4], edx
  mov edx, [xy]
  mov [rcx + rax + 8], edx
  mov edx, [npoll]
  mov [rcx + rax + 12], edx
  inc dword [nrec]
.chips:
  call chips
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; tmotion(rsi = guest RAM, r11d = a transform's pa, eax = counts) -> eax = pixels: adjustDelta's
; rule when which has IDEV_ACCEL, IDEV_INVERT turning it round
tmotion:
  mov r8d, eax
  test eax, eax
  jns .p
  neg eax
.p:
  mov ecx, [rsi + r11]
  test ecx, 0x00010000
  jz .s
  movzx r9d, word [rsi + r11 + 12]                ; threshold
  cmp eax, r9d
  jbe .s
  sub eax, r9d
  shl eax, 8
  movzx ecx, word [rsi + r11 + 6]                 ; numerator
  imul eax, ecx
  movzx ecx, word [rsi + r11 + 4]                 ; denominator
  xor edx, edx
  div ecx
  shl r9d, 8
  add eax, r9d
  add eax, 0x80
  shr eax, 8
.s:
  test r8d, r8d
  jns .i
  neg eax
.i:
  test dword [rsi + r11], 1
  jz .o
  neg eax
.o:
  ret

chips:                                            ; the cursor chips (the pipe's that the pointer is
  mov eax, [live]                                 ; on): the glyph's corner, x + 330
  lea rcx, [ram]
  mov r8d, [xscr]
  imul r8d, PIPE1
  lea rdx, [pipe]
  add r8, rdx
  movzx edx, word [rcx + rax + 14]
  sub edx, HOTX - 330
  and edx, 0xfff
  mov [r8 + p_cur_x - pipe], edx
  movzx edx, word [rcx + rax + 12]
  sub edx, HOTY
  and edx, 0xfff
  mov [r8 + p_cur_y - pipe], edx
  ret

; irixcur_ptr(rbp = a pipe) -> eax = 1 (known), ecx, edx = the pointer, r8d, r9d = the hot spot
; (pipe 1's kernel's another, a pixel right)
irixcur_ptr:
  xor eax, eax
  cmp dword [known], 0
  je .out
  mov ecx, [xx]
  mov edx, [xy]
  lea rax, [pipe1]
  xor r8d, r8d
  cmp rbp, rax
  sete r8b
  add r8d, HOTX
  mov r9d, HOTY
  mov eax, 1
.out:
  ret

; ── checks and the log ──────────────────────────────────────────────────────────────────────────

; check(rcx = the check's name, edx = got, r8d = want): "ok" or "FAIL ...: got, want"
check:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  cmp esi, edi
  jne .fail
  lea rcx, [s_ok]
  call log_str
  mov rcx, rbx
  call log_str
  call nl
  jmp .out
.fail:
  inc dword [fails]
  lea rcx, [s_fail]
  call log_str
  mov rcx, rbx
  call log_str
  lea rcx, [s_got]
  call log_str
  mov ecx, esi
  call log_hex32
  lea rcx, [s_want]
  call log_str
  mov ecx, edi
  call log_hex32
  call nl
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

out:                                              ; (rcx = bytes, edx = count): to stdout
  sub rsp, 56
  mov r8d, edx
  mov rdx, rcx
  mov rcx, [hout]
  lea r9, [written]
  mov qword [rsp + 32], 0
  call WriteFile
  add rsp, 56
  ret

log_str:
  mov rdx, rcx
.len:
  cmp byte [rdx], 0
  je .go
  inc rdx
  jmp .len
.go:
  sub rdx, rcx
  jmp out

log_char:                                         ; (cl)
  mov [buf], cl
  lea rcx, [buf]
  mov edx, 1
  jmp out

log_hex8:                                         ; (cl)
  shl rcx, 56
  lea r8, [buf]
  lea r9, [hexd]
  mov edx, 2
  jmp log_hexn
log_hex64:                                        ; (rcx: all 16 digits, as sys/log.asm's)
  lea r8, [buf]
  lea r9, [hexd]
  mov edx, 16
  jmp log_hexn
log_hex32:                                        ; (ecx)
  shl rcx, 32
  lea r8, [buf]
  lea r9, [hexd]
  mov edx, 8
log_hexn:                                         ; (rcx: its top edx digits)
  push rdx
.d:
  rol rcx, 4
  mov eax, ecx
  and eax, 15
  mov al, [r9 + rax]
  mov [r8], al
  inc r8
  dec edx
  jnz .d
  pop rdx
  lea rcx, [buf]
  jmp out

log_dec:                                          ; (ecx, unsigned)
  lea r8, [buf + 24]
  mov eax, ecx
  mov ecx, 10
  xor r9d, r9d
.d:
  xor edx, edx
  div ecx
  add dl, '0'
  dec r8
  mov [r8], dl
  inc r9d
  test eax, eax
  jnz .d
  mov rcx, r8
  mov edx, r9d
  jmp out

log_nl:                                           ; (the modules' lines, counted: n_lines)
  inc dword [n_lines]
nl:                                               ; (the checks' own)
  lea rcx, [s_nl]
  mov edx, 2
  jmp out

log_flush:
  ret
