;
; mouse.asm - the IRIS serial mouse on DUART0 channel B of CPU 0
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The device (IRIX mouse(7)): 4800 baud, one start bit, eight data bits, no parity.  On every
;  change it sends a five-byte block: a sync byte 10000LMR (a button bit is 0 while pressed),
;  then two position differences X1, Y1, X2, Y2 (signed bytes, positive = right / up).  The
;  kernel programs DUART0 channel B for it (MR1 0x13, CSR 0x99 = 4800 with ACR set 2) when the
;  X server opens /dev/input/mouse; channel A is the keyboard (600 baud).  Seen with -U.
;
;  A difference of -128..-121 is a byte 0x80..0x87, and the guest's drivers take any such byte for a
;  sync byte, wherever it comes: it starts a block, the one it was in is gone, motion and buttons,
;  and so is the new one, cut short by the next real sync byte.  CONFIRMED in the code: the IO4
;  PROM's (4.21, 0x818230A8), and IRIX's driver, ms_intr, in 5.3 (IP15's unix, 0x8012F2D4), 6.2
;  (IP17's, 0x8018E454) and 6.5.22 (IP19's, 0xA8000000002FD1D0).  So no count here goes past
;  MS_COUNT_MAX, 120, either way (sys.inc).  Until 2026-12-21 it was 127, and of sudden motion to
;  the left or down, blocks of -127, only what the last block had left over came through: in the
;  Onyx's PROM (Ty), and in a game that turns with the mouse (relative mode, below).
;
;  The host side (gfx/screen.asm) comes three ways:
;    - Captured, the host's cursor (the default since 2026-11-29: host mode, below): Windows
;      draws the cursor with the guest's glyph and moves it, and the guest's pointer is put
;      exactly where it is.
;    - Captured with --raw-mouse (or while host mode can't find IRIX's pointer): raw mouse motion,
;      relative like the IRIS mouse, so it goes straight through: the motion the window has added
;      up (g_ms_rdx / g_ms_rdy) is taken whenever the ring is empty, and a button change comes as
;      an MS_REL ring event carrying the motion before it.  The counts are divided by MS_REL_DIV
;      (the remainder carried, so slow motion isn't lost: a modern mouse has many more counts per
;      inch than the IRIS mouse, and the guest accelerates on top), then sent up to 120 per axis
;      per block (MS_COUNT_MAX).  The cursor's position is then unknown here.
;    - tools/drive.py's posted mouse messages: the place and the buttons in the ring, each
;      event's buttons changed once the pointer is at its place.  With IRIX's pointer found,
;      the pointer is put there as host mode puts it (exactly, one block).  Otherwise this keeps
;      its own idea of where the X server's cursor is and sends the differences:
;    - Before the first such event (and the first after relative motion) it homes: big up-left
;      moves until the cursor must be pinned in the top-left corner (the X server clamps it to
;      the screen), so the position is known: 0, 0.
;    - Then at most MS_STEP pixels per axis per block, under the kernel's acceleration
;      threshold (idevDfltAccel: x 8/3 past 8 counts an event; X's default x 2 past 4, CONFIRMED
;      as the Crimson's by sys/irixptr.asm's log), so the cursor goes exactly where it is
;      sent; with -U the cursor's DG2 position is logged at every button change, to check.
;  Places on a display are in the guest's pixels, whatever size the window shows them at
;  (gfx/screen.asm pic_in): the video format's active area, gfx/vof.asm g_vof_w x g_vof_h, 1280 x
;  1024 unless IRIX has loaded another format.
;
;  Bytes go to the DUART as it takes them (duart_rx refuses while the receiver is off or its
;  FIFO is full; the byte waits), several per poll: much faster than 4800 baud, which the
;  interrupt-driven driver doesn't mind.  Bytes queued before the X server opens the port wait
;  for it; a block cut by a receiver reset is skipped by the driver up to the next sync byte
;  (mouse(7)), and the homing block count covers a few lost blocks.
;
;  IRIX's acceleration (unix.IP15 5.3: idevTransformCoord 0x800A6FCC calls adjustDelta
;  0x800A6EC0 for each axis; CONFIRMED in the code): a block's count d becomes
;      d                                                   for |d| <= T
;      sign(d) * ((T << 8) + (((|d| - T) << 8) * num) / den + 0x80) >> 8   past T
;  (integer division; the "scale" curve that adjustDelta can add is off for the mouse).  The
;  kernel's default, idevDfltAccel (0x80164FF0 in the 4D/480's /unix): T 8, num 8, den 3.  The X
;  server sets its own (XChangePointerControl, the 4Dwm mouse panel), into the pointer's
;  transforms, where sys/irixptr.asm reads them.
;
;  Host mode (g_ms_host, set by gfx/screen.asm while the window has the mouse and Windows draws the
;  cursor: Ty's design, 2026-11-29).  The guest's pointer is put where the host's cursor is
;  through IRIX's own pointer, the mouse's idevPtrInfo (sys/irixptr.asm: found in guest RAM by
;  what it holds): its x, y written a step short of the place, then a block of a step on each
;  axis, so the kernel makes a pointer event there, which the X server takes (it takes each axis
;  that changed: CONFIRMED, irixptr.asm's header).  A step is the fewest counts that move the
;  pointer at all through its acceleration (irixptr.asm ip_step): one count under any threshold
;  above 0, two under SGIQuake's 1/4 past 0, where one count makes nothing and the X server saw
;  no motion (its view didn't turn, Ty 2026-11-30).  Any distance in one block.  (The
;  earlier way, which steered the
;  guest's cursor through its acceleration with relative blocks, is why: clicks waited for a
;  cursor that crawled whenever the acceleration model was in doubt.)  Each poll:
;    - IRIX's pointer found if it isn't known: a scan, then a block of a step each way to tell
;      the candidates apart (the one that moves as its transforms say; a step, not one count,
;      as under SGIQuake's transforms one count moves nothing: sys/irixptr.asm's header).  None:
;      the window falls back to the guest's own cursor and raw motion (g_ms_noptr), and the
;      pointer is looked for on ("Raw motion for want of IRIX's pointer", below).
;    - A block of ours out: until the pointer is where it should put it.  Still where it was
;      written: not taken yet (AB_WAIT polls of that: lost, found again).  Anywhere else: the
;      guest moved it meanwhile.  A button block: until its bytes are taken, then AB_SETTLE quiet
;      polls (nothing written while the kernel may still be reading it).
;    - The pointer where no block of ours put it: the guest moved it (a program's warp, the
;      kernel clamping it into a grab's new bounds): the host's cursor goes there (g_ms_warp),
;      and the host's position waits until the window has moved it (g_ms_wseq), HM_HOLD polls at
;      most, so the old position doesn't undo the move.
;    - The target: the ring's button change, at the place it was made (so a click lands where it
;      was made), else the host's cursor's (g_ms_hpos).  On the pointer's display ("Two
;      displays", below), clamped to the pointer's bounds, which the window clips the host's
;      cursor to as well (g_ms_bx, g_ms_by: a grab's confinement is felt on the host).
;    - At the target: the ring's button change is sent, a block with no motion.  Elsewhere: x, y
;      written a step short (a step past, at a bound), the block of a step each way sent.
;    - Relative while the guest's cursor shows nothing (g_cur_blank, gfx/screen.asm cur_build: no
;      glyph, or one of no pixels).  The mouse's raw motion (WM_INPUT) is taken as a mouse's counts:
;      made pixels through the pointer's own ratio, as IRIX makes them (irixptr_ratio: SGIQuake's
;      1/4, four counts a pixel; 1:1 when the acceleration isn't a plain ratio), what is left of a
;      pixel kept.  Those go to the guest as blocks of motion and nothing is written: each block's
;      counts are the most whose motion through the acceleration doesn't pass the pixels owed
;      (irixptr_counts, adjustDelta inverted), the rest kept for the next, so the kernel moves the
;      pointer exactly so, from wherever the guest has put it.  Blocks go as fast as the DUART takes
;      them, the polls every ms of the device clock (host/b2r.asm dev_due); a button change
;      goes at once.  (Until a --mouse-log recording, 2026-11-30, a count was a pixel: four times
;      what Quake's 1/4 expects, and the feed fell up to a second behind fast flicks; and the polls
;      came only with the host side, 6.7 ms apart.)  SGIQuake full screen hides its cursor
;      and warps the pointer back to the centre after each motion event (Ty, 2026-11-30, two ways
;      before this: following its moves lost what the mouse did until Windows' cursor had been
;      moved a cur_tick later, "very jumpy"; writing the pointer from where Quake put it lost each
;      block out when a warp came, "a little bit like a slideshow").  When the cursor shows again,
;      the host's cursor is sent to the guest's pointer, as after a move of the guest's.
;  Raw motion for want of IRIX's pointer (g_ms_fb: gfx/screen.asm cur_raw, while a capture made for
;  host mode is on raw motion because the pointer wasn't found; a capture made before X has opened
;  the mouse, during the boot: Ty's whole session ran so, 2026-11-30, as the next capture was the
;  only one to look again).  The raw motion goes as --raw-mouse's, and every IP_AGAIN polls the
;  pointer is looked for again:
;    - a scan a slice of RAM a poll (sys/irixptr.asm irixptr_part: a whole scan stops the guest
;      for 3.2 ms), the raw motion going on meanwhile: so a kernel where it is never found keeps
;      its raw motion as it was, with no stall and nothing logged after the first "not found";
;    - candidates: the raw motion held (the window goes on adding it up, its button changes wait
;      in the ring) until IP_QUIET polls have gone by with nothing for the DUART, so that every
;      block before has reached IRIX's pointer (IRIX's DUART driver passes what it has received
;      on every duart_rsrv_duration ticks: 20 ms by SGI's default); then the candidates looked at
;      once more (irixptr_again: the guest ran through the slices) and the block telling them
;      apart sent, the raw motion still held until the block has done its work: raw blocks taken
;      with it would move the live one by more than it says, and none would be found;
;    - found: the window is told where it is (g_ms_found), puts the host's cursor there, where
;      the guest drew its own (no jump), and starts host mode again (cur_start), the raw motion
;      held till then (whatever the mouse did meanwhile, under a tick of cur_tick's, is dropped
;      as in host mode); a pointer known already when the capture went to raw motion (the window
;      slow to turn it, host mode having found it after all) is told the same way;
;    - none moved: raw motion again, and the next look waits twice as long, up to IP_AGAIN <<
;      IP_BACKOFF polls (each held the raw motion for nothing, a tenth of a second or so).
;  A capture's host mode looks again at once (the whole scan), whatever this search was doing.
;  A boot PROM running (mouse_poll's argument, host/b2r.asm prom_runs).  The Onyx's draws panels
;  and a menu and takes the mouse for them, but there is no IRIX's pointer then, at most copies a
;  reset has left in RAM.  So none is looked for, and one known is forgotten: a capture goes to raw
;  motion at once (g_ms_noptr), what the mouse did till then kept, and drive.py's events home and
;  step.  The search starts once the PROM has handed over.  (Until 2026-12-21 a capture there read
;  all of RAM first, the guest stopped 0.4 s for the Onyx's 16 GiB, and after a reset a stale copy
;  was written to and moved by blocks of ours: the PROM's pointer went a step by itself, and the
;  motion was held up.)
;  Two displays or three (RealityEngine pipes).  The X server has a screen on each and one pointer,
;  on one of them at a time; its idevPtrInfo holds x and y on that screen, not which it is.  So a
;  place, here and in gfx/screen.asm, is a pipe's display and x, y on it (gfx/screen.inc):
;    - The display the pointer is on (g_ms_pipe) is the one whose cursor chips show a cursor: as
;      its pointer changes screens, X turns the cursor of the one off and of the other on
;      (CONFIRMED in IRIX 5.3's Xsgi and its re.so, venCursorOn; INFERRED the same in 6.2's).  Two
;      or none, between them: the one it was on.
;    - To another display it goes as a mouse takes it there, off its screen's edge (.ab_cross):
;      written at the bound on that side, a block whose counts push on past it.  The kernel clamps
;      it there and says so in its event (idevGenPtrEvent, unix.IP5.5.3 0x800E5838), and then X
;      looks for a screen on that side and puts the pointer at that one's near edge, as far down
;      (or across) as it was (Xsgi 0x100599FC, 0x10019CF4: CONFIRMED in 5.3's code).  So the other
;      axis goes to the target's, and the next block puts the pointer on the target.  Button
;      changes made on another display wait in the ring till then, as for any move.
;    - Off which edge: as X has its screens, whatever --layout has them on the host.  X's own
;      order is screen 0 on the left (-stacked: at the bottom), so towards a pipe after it a
;      display's right edge comes first, towards one before it its left (cr_edge: two a pipe, one
;      each way); an edge X doesn't cross, with no button held, gives way to the next, one that
;      has worked before at the second time.  X takes the pointer one screen on at a time: to the
;      display two away it arrives on the one between first, which counts as arriving (cr_way's
;      edge worked), and the next push goes on from there.  Arriving on a display the other way
;      (X's screens in another order than cr_edge has them) says which edge that way is, and the
;      next edge is tried this way, from wherever the pointer is then.  X's screens go in a line
;      in their order, side by side or -stacked (INFERRED for three from X's rule for two: the
;      header's first lines), so each display's two edges, one each way, are all it needs.
;    - X may not take it across: a grab that confines the pointer to a window (the window
;      manager's, moving one: INFERRED), or an X server with one screen.  After CROSS_WAIT polls
;      there is a wall (g_ms_wall): the host's cursor goes back to the pointer and is clipped to
;      its display, a button change made on the other is made where the pointer is, and the next
;      push waits until no button is held, or CROSS_WALL polls when none was (twice as long each
;      time while no edge has worked, up to CROSS_WALL << CROSS_BACKOFF).
;    - Relative mode and raw motion need none of it: X takes the pointer across by itself then, as
;      on the hardware.
;  The hot spot for the host's cursor: the kernel's (sys/irixcur.asm: IRIX 5.3, 6.2), else
;  measured from the chips once the pointer has been still HM_QUIET_HOT polls (the pointer less
;  the glyph's top-left, the chips' x - fx, y - fy: the video format's cursor offsets, gfx/vof.asm
;  g_vof_fx and g_vof_fy, 330 and 0 at 1280x1024_60; present.comp).  With two displays, those of
;  the one the pointer is on.
;  At the end of the run, mouse_report logs the moves, the button changes and their waits, the
;  guest's own moves followed and taken where it put them, IRIX's pointer lost and not found, and
;  the searches made on raw motion: how many, how many blocks told none apart, how many ended
;  in host mode.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "pipe.inc"                              ; (gfx/: a RealityEngine pipe's state)
%include "screen.inc"                            ; (gfx/: a place on the pipes' displays)
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global mouse_poll, mouse_report
global g_mlog, g_mlog_cap, g_mlog_n                ; --mouse-log (host/b2r.asm mlog_write)

extern g_ms_ring, g_ms_head, g_ms_tail          ; gfx/screen.asm
extern g_ms_rdx, g_ms_rdy
extern g_ms_host, g_ms_hpos, g_ms_warp, g_ms_hot, g_ms_hot_ok   ; (host mode)
extern g_ms_noptr, g_ms_wseq, g_ms_bx, g_ms_by
extern g_ms_pipe, g_ms_wall                     ; (more displays)
extern g_ms_fb, g_ms_found                      ; (raw motion for want of IRIX's pointer)
extern g_cur_blank                              ; gfx/screen.asm cur_build: the guest's cursor shows
                                                ; nothing
; the pipe's whose display the pointer is on, or pipe 0's (at [g_pipes + n * 8]: PIPE_OFS)
PIPE_EXTERN g_swaps                             ; gfx/raster.asm: the guest's swaps (--mouse-log)
PIPE_EXTERN g_dg_cur_x, g_dg_cur_y              ; gfx/raster.asm: the DG2 cursor chip's position
PIPE_EXTERN g_cur_cmd                           ; gfx/raster.asm: and its command
PIPE_EXTERN g_vof_w, g_vof_h, g_vof_fx, g_vof_fy ; gfx/vof.asm: the video format's screen, offsets
extern irixcur_ptr                              ; sys/irixcur.asm: the kernel's hot spot
extern irixptr_scan, irixptr_check, irixptr_get, irixptr_set, irixptr_forget   ; sys/irixptr.asm
extern irixptr_counts, irixptr_ratio, irixptr_part, irixptr_again

MS_RING      equ 64                             ; (as gfx/screen.asm)
MS_STEP      equ 4                              ; pixels per axis per block (drive.py's, homed)
MS_REL       equ 1 << 31                        ; (as gfx/screen.asm) a relative event
MS_REL_DIV   equ 2                              ; host counts per guest count (GUESS: Ty found 1
                                                ; a little fast)
MS_HOME_N    equ 40                             ; homing blocks of (-120, +120), MS_COUNT_MAX: 4800
                                                ; pixels
; The waits below are counted in polls, which come one every ms of the device clock in every mode
; (host/b2r.asm dev_due), so a count of polls is milliseconds of the guest's time.  (Until
; 2026-12-13 polls came at least every ms only on host time, and under -f with the host side, every
; IO_CYCLES of CPU 0: 3.4 ms on the IP17 to 10.2 ms on the IP7, these waits that many times longer.)
IP_CWAIT     equ 64                             ; polls the block telling candidates apart may take
IP_AGAIN     equ 1024                           ; polls before another scan once none was found
                                                ; (on raw motion: between searches, about 1 s)
IP_QUIET     equ 64                             ; on raw motion: polls with nothing for the DUART
                                                ; before that block (IRIX's driver: 20 ms)
IP_BACKOFF   equ 2                              ; on raw motion: a block that told none apart, and
                                                ; the next search waits twice as long, up to
                                                ; IP_AGAIN << IP_BACKOFF polls (about 4 s: stale
                                                ; copies a guest reboot may leave don't keep X's
                                                ; new pointer waiting longer)
AB_WAIT      equ 128                            ; polls a block of ours may wait to be taken
AB_SETTLE    equ 2                              ; quiet polls after a button block
CUR_ON       equ 0x60                           ; the cursor chips' command: the glyph (0x40) or the
                                                ; cross hairs (0x20) shown
CROSS_WAIT   equ 512                            ; polls X may take to move the pointer to the other
                                                ; display (half a second)
CROSS_WALL   equ 512                            ; polls after one it didn't make, before the next
CROSS_BACKOFF equ 5                             ; (doubled this often at most: 16 s)
HM_HOLD      equ 64                             ; polls the guest's own move holds the target
HM_QUIET_HOT equ 24                             ; quiet polls before the chips' hot spot is taken
                                                ; (a retrace since)

section .rdata
s_noptr:     db "mouse: IRIX's pointer not found (yet): captured, the guest draws its cursor from raw "
             db "motion; drive.py's events home and step", 0
s_prom:      db "mouse: captured while a boot PROM runs: the guest draws its cursor from raw motion; "
             db "IRIX's pointer is looked for later", 0
s_back:      db "mouse: IRIX's pointer found while the capture was on raw motion: host mode "
             db "again", 0
s_right:     db "right", 0
s_left:      db "left", 0
s_bottom:    db "bottom", 0
s_top:       db "top", 0
align 8
edges:       ADDRS s_right, s_left, s_bottom, s_top ; (cr_edge's numbers)

section .bss
ms_blk:      resb 8                             ; the block being sent
ms_i:        resd 1                             ; its next byte (5: none)
ms_x:        resd 1                             ; where the X server's cursor is (drive.py's way)
ms_y:        resd 1
ms_btn:      resd 1                             ; the buttons last sent (L 1, M 2, R 4)
ms_home:     resd 1                             ; homing blocks sent
ms_pdx:      resd 1                             ; relative motion still to send (y down)
ms_pdy:      resd 1
ms_pbtn:     resd 1                             ; buttons to send after it (-1: none)
ms_rx:       resd 1                             ; host counts left over by the division
ms_ry:       resd 1
ms_polls:    resd 1                             ; polls since the start
ms_prom:     resd 1                             ; 1: a boot PROM runs (mouse_poll's argument)
ms_psaid:    resd 1                             ; 1: a capture in one logged
hm_on:       resd 1                             ; host mode at the last poll
hm_quiet:    resd 1                             ; polls with no block going and the FIFO empty
hm_hold:     resd 1                             ; polls left holding the host's position
hm_hseq:     resd 1                             ;   g_ms_wseq when the hold began
hm_ehead:    resd 1                             ; the ring event whose wait is counted (-1: none)
hm_rel:      resd 1                             ; 1: relative (the guest's cursor shows nothing)
hm_rdx:      resd 1                             ;   pixels the mouse's counts made, not yet sent
hm_rdy:      resd 1
hm_cx:       resd 1                             ;   the mouse's raw counts taken (.h_ab), not yet
hm_cy:       resd 1                             ;   made pixels (.rm_move)
hm_ax:       resd 1                             ;   what is left of a pixel, in 1/denominator
hm_ay:       resd 1                             ;   pixels (irixptr_ratio)
ip_st:       resd 1                             ; IRIX's pointer: 0 not known, 1 telling the
                                                ; candidates apart, 2 known, 3 none found; on
                                                ; raw motion (the header) also 4 a scan a slice
                                                ; a poll, 5 candidates: waiting for quiet
ip_again:    resd 1                             ;   (3: ms_polls when a scan may be made again)
ip_pos:      resq 1                             ;   (4: where the next slice starts: a pa)
ip_fails:    resd 1                             ; on raw motion: blocks in a row that told none
                                                ; apart (the next search waits longer)
ip_cdx:      resd 1                             ; the block telling them apart: its counts
ip_cdy:      resd 1
ip_cwait:    resd 1                             ;   polls since it was sent
ip_said:     resd 1                             ; 1: "not found" logged
ab_pend:     resd 1                             ; a block of ours out: 1 a move, 2 buttons, 3 a
                                                ; push towards another display
ab_exp:      resd 1                             ;   where the move puts the pointer (a place)
ab_wr:       resd 1                             ;   where it was written
ab_wait:     resd 1                             ;   polls it has been out
ab_last:     resd 1                             ; where the pointer was last seen (-1: not yet)
ab_stall:    resd 1                             ; polls one of these blocks has waited to go in
cr_from:     resd 1                             ; the last push: from this pipe's display
cr_to:       resd 1                             ;   to this one's,
cr_way:      resd 1                             ;   off this edge of cr_edge's (cr_from's two)
cr_good:     resd PIPES_MAX * 2                 ; each display's edges (cr_edge): 1 worked the last
                                                ; time
cr_fails:    resd 1                             ; pushes no edge has worked for, in a row
cr_again:    resd 1                             ; ms_polls when the wall may come down (g_ms_wall)
cr_said:     resd 1                             ; 1: one that X didn't make has been logged
mr_moves:    resd 1                             ; mouse_report's counts: moves,
mr_clicks:   resd 1                             ;   button changes in host mode,
mr_wsum:     resd 1                             ;   the polls they waited,
mr_wmax:     resd 1                             ;   the longest wait,
mr_t0:       resd 1                             ;   (when the one counted came up)
mr_warp:     resd 1                             ;   the guest's own moves followed,
mr_rel:      resd 1                             ;   blocks of relative motion,
mr_lost:     resd 1                             ;   the pointer lost,
mr_noptr:    resd 1                             ;   not found,
mr_fbscan:   resd 1                             ;   searches on raw motion,
mr_fbfail:   resd 1                             ;   their blocks that told none apart,
mr_back:     resd 1                             ;   host mode again from them,
mr_cross:    resd 1                             ;   to the other display,
mr_nocross:  resd 1                             ;   and not taken there by X
alignb 8
g_mlog:      resq 1                             ; --mouse-log: the timeline's records (host/b2r.asm
g_mlog_cap:  resq 1                             ; allocates them; 0: off), how many fit, how many made
g_mlog_n:    resq 1
ml_ptr:      resd 1                             ; (IRIX's pointer as last recorded)
ml_swaps:    resd 1                             ; (g_swaps as last recorded)

section .data
ms_init:     dd 0
cr_edge:     times PIPES_MAX dd 0, 1            ; each pipe's display: the edge X crosses to the
                                                ; pipes after it, and to those before it (the
                                                ; header): 0 right, 1 left, 2 bottom, 3 top

section .text

; ── the timeline (--mouse-log, 2026-11-30) ──────────────────────────────────────────────────────
; With --mouse-log FILE, host mode records what goes in and what IRIX's pointer does, with the TSC,
; for tools/mouselog.py (to see, frame by frame, the motion SGIQuake reads and what its warps
; wipe).  A record is 32 bytes: the TSC, then kind, a, b, c, d (each 32 bits):
;   1  the mouse's raw motion taken this poll: dx, dy, g_cur_blank
;   2  a block of relative motion: x counts, y counts, x pixels, y pixels
;   3  IRIX's pointer, when it changed since the last record: x | y << 16, relative mode
;   4  a button change sent in relative mode: the buttons
;   5  the guest's swaps (g_swaps), when they changed since the last record: the count
;   6  a move of ours outside relative mode: its target x, y
; All on the emulator's thread (mouse_poll), so no locking.

; MLOG kind, a, b, c, d: one record if the timeline is on.  Operands as push takes them: a 64-bit
; register, `qword imm` or `qword [mem]` (the low 32 bits kept), not rsp-relative.  Preserves
; every register (r11 and the flags aside).
%macro MLOG 5
  cmp qword [g_mlog], 0
  je %%off
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push %5
  push %4
  push %3
  push %2
  push %1
  pop rcx
  pop rdx
  pop r8
  pop r9
  pop r10
  call mlog
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
%%off:
%endmacro

; hm_clear(): relative mode's motion forgotten (the counts, their pixels, what is left of a pixel)
hm_clear:
  mov dword [hm_rdx], 0
  mov dword [hm_rdy], 0
  mov dword [hm_cx], 0
  mov dword [hm_cy], 0
  mov dword [hm_ax], 0
  mov dword [hm_ay], 0
  ret

; mlog(ecx = kind, edx = a, r8d = b, r9d = c, r10d = d): the record, while there is room.
; Preserves everything but r11 and the flags.
mlog:
  mov r11, [g_mlog]
  test r11, r11
  jz .out
  push rax
  push rdx
  mov rax, [g_mlog_n]
  cmp rax, [g_mlog_cap]
  jae .full
  inc qword [g_mlog_n]
  shl rax, 5
  add r11, rax
  mov [r11 + 8], ecx
  mov [r11 + 12], edx
  mov [r11 + 16], r8d
  mov [r11 + 20], r9d
  mov [r11 + 24], r10d
  rdtsc
  shl rdx, 32
  or rax, rdx
  mov [r11], rax
.full:
  pop rdx
  pop rax
.out:
  ret

; block(ecx = dx, edx = dy, both screen-direction (y down)): ms_blk = a block with the current
; buttons, ms_i = 0
block:
  mov eax, [ms_btn]
  mov r8d, eax
  and r8d, 1
  shl r8d, 2                                      ; L -> bit 2
  mov r9d, eax
  and r9d, 2                                      ; M -> bit 1
  or r8d, r9d
  shr eax, 2
  and eax, 1                                      ; R -> bit 0
  or r8d, eax
  not r8d
  and r8d, 7
  or r8d, 0x80                                    ; 10000LMR, 0 = pressed
  mov [ms_blk], r8b
  mov [ms_blk + 1], cl                            ; X1
  neg edx
  mov [ms_blk + 2], dl                            ; Y1: positive is up
  mov word [ms_blk + 3], 0                        ; X2, Y2
  mov dword [ms_i], 0
  mov dword [hm_quiet], 0
  ret

; clampstep(eax = difference): eax limited to +-MS_STEP
clampstep:
  cmp eax, MS_STEP
  jle .lo
  mov eax, MS_STEP
.lo:
  cmp eax, -MS_STEP
  jge .ok
  mov eax, -MS_STEP
.ok:
  ret

; scale(eax = host counts, rcx = &left over) -> eax = guest counts: (eax + left over) /
; MS_REL_DIV, truncated, the remainder left over for next time.  Clobbers edx, r8d.
scale:
  add eax, [rcx]
  cdq
  mov r8d, MS_REL_DIV
  idiv r8d
  mov [rcx], edx
  ret

; clamprel(eax = counts): eax limited to +-MS_COUNT_MAX
clamprel:
  cmp eax, MS_COUNT_MAX
  jle .lo
  mov eax, MS_COUNT_MAX
.lo:
  cmp eax, -MS_COUNT_MAX
  jge .ok
  mov eax, -MS_COUNT_MAX
.ok:
  ret

; ab_axis(ecx = the target, r8d = the axis's step: n << 16 | p, the fewest counts that move the
; pointer and the pixels they make, signed (sys/irixptr.asm ip_step), r9d = the bound below, r10d
; = above) -> eax = where to write the pointer on this axis, edx = the counts to send: a step short
; of the target (+n), else a step past it (-n, at the bound below), else at it (0: bounds too
; narrow for a step either way).  Clobbers r11.
ab_axis:
  movsx r11d, r8w                                 ; p
  shr r8d, 16                                     ; n
  mov eax, ecx
  sub eax, r11d
  mov edx, r8d
  cmp eax, r9d
  jl .neg
  cmp eax, r10d
  jle .out
.neg:
  lea eax, [rcx + r11]
  mov edx, r8d
  neg edx
  cmp eax, r9d
  jl .none
  cmp eax, r10d
  jle .out
.none:
  mov eax, ecx
  xor edx, edx
.out:
  ret

; ab_out(ecx = 0 off the bound above, 1 the one below; r8d = the axis's step, r9d, r10d = the
; bounds below and above, as ab_axis's) -> eax = where to write the pointer on this axis, that
; bound, edx = the counts that push it on past it.
ab_out:
  mov edx, r8d
  shr edx, 16                                     ; n counts,
  movsx eax, r8w                                  ; p pixels: up, or down
  test eax, eax
  jns .up
  neg edx
.up:
  mov eax, r10d
  test ecx, ecx
  jz .out
  neg edx
  mov eax, r9d
.out:
  ret

; ms_where() -> ecx = g_ms_pipe, brought up to date: the pipe whose display the guest's pointer is
; on, the one whose cursor chips show a cursor (the header, "Two displays"); while both do, or
; neither, the one it was on.  Clobbers rax, rdx.
ms_where:
  lea rdx, [g_pipes]
  mov ecx, [g_ms_pipe]
  mov rax, [rdx + rcx*8]
  test dword [rax + PIPE_OFS(g_cur_cmd)], CUR_ON
  jnz .ret
  xor ecx, ecx
.pipe:
  mov rax, [rdx + rcx*8]
  test dword [rax + PIPE_OFS(g_cur_cmd)], CUR_ON
  jnz .this
  inc ecx
  cmp ecx, [g_npipes]
  jb .pipe
  mov ecx, [g_ms_pipe]
  ret
.this:
  mov [g_ms_pipe], ecx
.ret:
  ret

; ms_place(ecx = x, edx = y, on the display the pointer is on) -> eax = the place.  Clobbers rdx
ms_place:
  mov eax, [g_ms_pipe]
  shl eax, PLACE_PIPE
  shl edx, PLACE_Y
  or eax, edx
  or eax, ecx
  ret

; mr_click(): a button change sent in host mode: its wait counted (mr_t0 to now).  Clobbers rax.
mr_click:
  inc dword [mr_clicks]
  mov eax, [ms_polls]
  sub eax, [mr_t0]
  add [mr_wsum], eax
  cmp eax, [mr_wmax]
  jbe .out
  mov [mr_wmax], eax
.out:
  mov dword [hm_ehead], -1
  ret

; mouse_poll(ecx = 1 while a boot PROM runs, else 0): feed the mouse's bytes to DUART0 channel B
; while it takes them, making blocks from the window's events
mouse_poll:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 64                                     ; (the shadow space; then IRIX's pointer as read
                                                  ; this poll, rsp + 32 ..)
  mov [ms_prom], ecx
  inc dword [ms_polls]
  cmp dword [ms_init], 0
  jne .quiet
  mov dword [ms_init], 1
  mov dword [ms_i], 5
  or dword [ms_pbtn], -1
  or dword [ab_last], -1
  or dword [hm_ehead], -1
.quiet:                                           ; no block going and the guest has read the FIFO
  cmp dword [ms_i], 5
  jb .loud
  mov rcx, [g_node]
  xor edx, edx                                    ; (DUART0, channel B)
  mov r8d, 1
  call duart_rx_pending
  test eax, eax
  jnz .loud
  inc dword [hm_quiet]
  jmp .feed
.loud:
  and dword [hm_quiet], 0
.feed:
  mov eax, [ms_i]
  cmp eax, 5
  jae .next
  mov rcx, [g_node]                               ; CPU 0's node
  xor edx, edx                                    ; DUART0
  mov r8d, 1                                      ; channel B
  lea r9, [ms_blk]
  movzx r9d, byte [r9 + rax]
  call duart_rx
  test eax, eax
  jz .refused                                     ; not now: it waits
  and dword [ab_stall], 0
  inc dword [ms_i]
  jmp .feed
.refused:                                         ; (a block of IRIX's pointer's way waits AB_WAIT
  cmp dword [ip_st], 1                            ; polls at most: the receiver off, X gone; the
  je .stall                                       ; others wait for the X server as ever)
  cmp dword [ab_pend], 0
  je .done
.stall:
  inc dword [ab_stall]
  cmp dword [ab_stall], AB_WAIT
  jb .done
  mov dword [ab_stall], 0                         ; never taken: the block dropped, and IRIX's
  mov dword [ms_i], 5                             ; pointer not found (telling apart) or lost
  mov dword [ab_pend], 0
  mov dword [ms_home], 0
  call irixptr_forget
  cmp dword [ip_st], 1
  je .st_none
  and dword [ip_st], 0
  inc dword [mr_lost]
  jmp .done
.st_none:
  cmp dword [g_ms_fb], 0                          ; (on raw motion: the search's own block, .fb)
  jne .fb_fail
  mov dword [ip_st], 3
  mov eax, [ms_polls]
  add eax, IP_AGAIN
  mov [ip_again], eax
  inc dword [mr_noptr]
  jmp .done
.next:
  cmp dword [ms_prom], 0
  jne .prom
  cmp dword [g_ms_host], 0
  jne .host
  cmp dword [hm_on], 0
  je .rel
  and dword [hm_on], 0                            ; host mode over: drive.py's position is lost
  and dword [ms_home], 0
.rel:
  cmp dword [g_ms_fb], 0                          ; on raw motion for want of IRIX's pointer: it
  jne .fb                                         ; is looked for on (.fb, the header)
.raw:
  mov eax, [ms_pdx]                               ; relative motion pending: the next block of it
  or eax, [ms_pdy]
  jz .nomotion
  mov eax, [ms_pdx]
  call clamprel
  mov ecx, eax
  sub [ms_pdx], eax
  mov eax, [ms_pdy]
  call clamprel
  mov edx, eax
  sub [ms_pdy], eax
  call block
  jmp .feed
.nomotion:
  mov ebx, [ms_pbtn]                              ; then its buttons
  test ebx, ebx
  js .ring
  or dword [ms_pbtn], -1
  jmp .buttons
.ring:
  mov ecx, [g_ms_head]
  cmp ecx, [g_ms_tail]
  jne .event
  xor eax, eax                                    ; nothing queued: the raw motion added up
  xchg eax, [g_ms_rdx]
  lea rcx, [ms_rx]
  call scale
  mov ebx, eax
  xor eax, eax
  xchg eax, [g_ms_rdy]
  lea rcx, [ms_ry]
  call scale
  mov ecx, eax
  or ecx, ebx
  jz .done                                        ; nothing to do
  mov [ms_pdx], ebx
  mov [ms_pdy], eax
  and dword [ms_home], 0                          ; (the cursor is lost: re-home for drive.py)
  or dword [ab_last], -1                          ; (and IRIX's pointer moved by it, not followed)
  jmp .next
.event:
  lea rax, [g_ms_ring]
  mov ebx, [rax + rcx*4]
  test ebx, ebx
  jns .absolute
  inc ecx                                         ; MS_REL: dx 11:0, dy 23:12 (signed), buttons
  and ecx, MS_RING - 1
  mov [g_ms_head], ecx
  mov eax, ebx
  shl eax, 20
  sar eax, 20
  lea rcx, [ms_rx]
  call scale
  add [ms_pdx], eax
  mov eax, ebx
  shl eax, 8
  sar eax, 20
  lea rcx, [ms_ry]
  call scale
  add [ms_pdy], eax
  shr ebx, 24
  and ebx, 7
  mov [ms_pbtn], ebx
  and dword [ms_home], 0
  or dword [ab_last], -1
  jmp .next
.absolute:                                        ; drive.py's: by IRIX's pointer if it is there
  xor r13d, r13d                                  ; (r13d = 0: not host mode)
  cmp dword [ms_prom], 0                          ; (not in a PROM)
  jne .old
  cmp dword [ip_st], 3
  jne .ab
  mov eax, [ms_polls]                             ; (none found lately: the old way meanwhile)
  cmp eax, [ip_again]
  jae .ab
.old:                                             ; homing, then exact steps (the header)
  mov ecx, [g_ms_head]
  cmp dword [ms_home], MS_HOME_N
  jae .homed
  inc dword [ms_home]
  mov ecx, -MS_COUNT_MAX
  mov edx, -MS_COUNT_MAX
  call block
  and dword [ms_x], 0
  and dword [ms_y], 0
  jmp .feed
.homed:
  lea rax, [g_ms_ring]
  mov ebx, [rax + rcx*4]                          ; the event: x | y << 12 | buttons << 24 (and a
  mov esi, ebx                                    ; pipe: this way knows pipe 0's display alone)
  and esi, 0xfff                                  ; its x, on the screen
  mov rax, [g_pipes]
  mov eax, [rax + PIPE_OFS(g_vof_w)]
  dec eax
  cmp esi, eax
  cmova esi, eax
  mov edx, ebx
  shr edx, 12
  and edx, 0xfff
  mov rax, [g_pipes]
  mov eax, [rax + PIPE_OFS(g_vof_h)]
  dec eax
  cmp edx, eax
  cmova edx, eax
  mov eax, esi
  sub eax, [ms_x]
  call clampstep
  mov ecx, eax
  sub edx, [ms_y]
  mov eax, edx
  call clampstep
  mov edx, eax
  mov eax, ecx
  or eax, edx
  jz .there
  add [ms_x], ecx
  add [ms_y], edx
  call block
  jmp .feed
.there:
  shr ebx, 24
  and ebx, 7
  mov eax, [g_ms_head]
  inc eax
  and eax, MS_RING - 1
  mov [g_ms_head], eax
.buttons:                                         ; ebx = the buttons now
  cmp ebx, [ms_btn]
  je .next
  mov [ms_btn], ebx
  test dword [g_trace], TRACE_DUART
  jz .nolog
  call ms_log
.nolog:
  cmp dword [ip_st], 2                            ; (by IRIX's pointer: nothing is written until
  jne .bblock                                     ; the kernel has read this block, AB_SETTLE)
  mov dword [ab_pend], 2
.bblock:
  xor ecx, ecx
  xor edx, edx
  call block
  jmp .feed
.done:
  BACK 64, rbx, rsi, rdi, r12, r13

; ── a boot PROM runs (the header) ───────────────────────────────────────────────────────────────
.prom:
  cmp dword [hm_on], 0                            ; (host mode over, as at .next: drive.py's
  je .p_ptr                                       ; position is lost)
  and dword [hm_on], 0
  and dword [ms_home], 0
.p_ptr:
  cmp dword [ip_st], 3                            ; one known, or a search under way, from before
  je .p_none                                      ; the reset: forgotten
  call irixptr_forget
  mov dword [ip_st], 3
  mov dword [ab_pend], 0
  mov dword [ab_last], -1
  mov dword [ms_home], 0
  call hm_clear
.p_none:
  mov eax, [ms_polls]                             ; (looked for once the PROM has handed over, at
  mov [ip_again], eax                             ; once)
  and dword [ip_fails], 0
  cmp dword [g_ms_host], 0
  je .raw
  mov dword [g_ms_noptr], 1                       ; a capture for host mode: the window turns it to
  cmp dword [ms_psaid], 0                         ; raw motion, till when nothing is taken from it
  jne .done
  mov dword [ms_psaid], 1
  lea rcx, [s_prom]
  call log_str
  call log_nl
  jmp .done

; ── host mode (the header) ──────────────────────────────────────────────────────────────────────
.host:
  cmp dword [hm_on], 0
  jne .h_on
  mov dword [hm_on], 1                            ; coming into it: no hold, no wait counted; the
  and dword [hm_hold], 0                          ; pointer taken where it is (not followed)
  or dword [hm_ehead], -1
  or dword [ab_last], -1
  and dword [hm_rel], 0
  and dword [g_ms_wall], 0
  cmp dword [ab_pend], 3                          ; (a push before the last release: no matter now)
  jne .h_push
  mov dword [ab_pend], 0
.h_push:
  call hm_clear
  and dword [ms_pdx], 0                           ; (raw motion not sent yet: dropped, as host
  and dword [ms_pdy], 0                           ; mode drops it)
  and dword [ip_fails], 0
  cmp dword [ip_st], 3                            ; none found lately, or a search on raw motion
  jb .h_on                                        ; under way (.fb): look again now, all at once
  and dword [ip_st], 0                            ; (X may have started since)
.h_on:
  mov ebx, [ms_pbtn]                              ; (buttons an MS_REL event left: first)
  test ebx, ebx
  js .h_hot
  or dword [ms_pbtn], -1
  jmp .buttons
.h_hot:
  mov eax, [g_ms_pipe]                            ; the hot spot: the kernel's, where irixcur (the
  PIPE_ENTER rax                                  ; pointer's pipe's) knows it
  call irixcur_ptr
  PIPE_LEAVE
  test eax, eax
  jz .h_ab
  movzx r8d, r8w
  shl r9d, 16
  or r8d, r9d
  mov [g_ms_hot], r8d
  mov dword [g_ms_hot_ok], 1
.h_ab:
  mov r13d, 1                                     ; (r13d = 1: host mode)
  xor eax, eax                                    ; the mouse's raw motion (the window adds it up in
  xchg eax, [g_ms_rdx]                            ; host mode too): kept while the guest's cursor
  xor ecx, ecx                                    ; shows nothing, for relative mode (.ab_have),
  xchg ecx, [g_ms_rdy]                            ; else dropped
  mov edx, eax
  or edx, ecx
  jz .h_motion
  MLOG qword 1, rax, rcx, qword [g_cur_blank], qword 0
.h_motion:
  cmp dword [g_cur_blank], 0
  je .h_drop
  add [hm_cx], eax
  add [hm_cy], ecx
  jmp .ab
.h_drop:
  call hm_clear

; ── IRIX's pointer (the header's host mode; drive.py's events too, r13d = 0) ───────────────────
.ab:
  mov eax, [ip_st]
  cmp eax, 2
  je .ab_known
  cmp eax, 1
  je .ab_tell
  cmp eax, 3
  jne .ab_scan
  mov eax, [ms_polls]                             ; none found: again after IP_AGAIN polls
  cmp eax, [ip_again]
  jb .ab_none
.ab_scan:
  call irixptr_scan                               ; eax = candidates; ecx, edx = the counts that
  test eax, eax                                   ; tell them apart
  jz .ab_nofind
  mov [ip_cdx], ecx
  mov [ip_cdy], edx
  and dword [ip_cwait], 0
  mov dword [ip_st], 1
  call block                                      ; one count each way, the buttons as they are:
  jmp .feed                                       ; the candidate that moves is the pointer
.ab_tell:
  mov ecx, [ip_cdx]
  mov edx, [ip_cdy]
  call irixptr_check
  test eax, eax
  jnz .ab_found
  inc dword [ip_cwait]
  cmp dword [ip_cwait], IP_CWAIT
  jb .done
.ab_nofind:
  mov dword [ip_st], 3
  mov eax, [ms_polls]
  add eax, IP_AGAIN
  mov [ip_again], eax
  inc dword [mr_noptr]
  cmp dword [ip_said], 0
  jne .ab_none
  mov dword [ip_said], 1
  lea rcx, [s_noptr]
  call log_str
  call log_nl
.ab_none:                                         ; none: host mode gives the window back the
  test r13d, r13d                                 ; guest's cursor and raw motion; drive.py's
  jz .old                                         ; events home and step
  mov dword [g_ms_noptr], 1
  jmp .done
.ab_found:
  mov dword [ip_st], 2
  mov dword [ab_pend], 0
  mov dword [ab_last], -1
  call hm_clear                                   ; (motion while it was looked for: dropped)
.ab_known:
  call irixptr_get                                ; ecx, edx = x, y; r8d, r9d = the bounds;
  test eax, eax                                   ; r10d, r11d = each axis's step
  jnz .ab_have
  and dword [ip_st], 0                            ; no longer there: found again next poll
  and dword [ab_pend], 0
  and dword [ms_home], 0                          ; (drive.py's way homes again)
  inc dword [mr_lost]
  jmp .done
.ab_have:
  mov [rsp + 32], ecx                             ; x
  mov [rsp + 36], edx                             ; y
  mov [rsp + 40], r8d                             ; minX | maxX << 16
  mov [rsp + 44], r9d                             ; minY | maxY << 16
  mov [rsp + 48], r10d                            ; x's step (counts << 16 | pixels)
  mov [rsp + 52], r11d                            ;   and y's
  mov [ms_x], ecx                                 ; (drive.py's idea of it kept in step)
  mov [ms_y], edx
  mov dword [ms_home], MS_HOME_N
  shl edx, 16                                     ; (--mouse-log: the pointer when it changes,
  or ecx, edx                                     ; x | y << 16, and the guest's swaps)
  cmp ecx, [ml_ptr]
  je .ml_p
  mov [ml_ptr], ecx
  MLOG qword 3, rcx, qword [hm_rel], qword 0, qword 0
.ml_p:
  call ms_where                                   ; which display it is on
  lea rax, [g_pipes]
  mov rax, [rax + rcx*8]
  mov eax, [rax + PIPE_OFS(g_swaps)]
  cmp eax, [ml_swaps]
  je .ml_s
  mov [ml_swaps], eax
  MLOG qword 5, rax, qword 0, qword 0, qword 0
.ml_s:
  mov ecx, [rsp + 32]
  mov edx, [rsp + 36]
  call ms_place
  mov esi, eax                                    ; esi = the pointer's place
  cmp dword [g_ms_wall], 0                        ; a wall (.ab_xfail): down again when the pointer
  je .ab_open                                     ; is on another display, or when no button is
  mov eax, [g_ms_pipe]                            ; held and its time has come
  cmp eax, [cr_from]
  jne .ab_down
  cmp dword [ms_btn], 0
  jne .ab_open
  mov eax, [ms_polls]
  cmp eax, [cr_again]
  jb .ab_open
.ab_down:
  and dword [g_ms_wall], 0
.ab_open:
  test r13d, r13d
  jz .ab_pend
  mov [g_ms_bx], r8d                              ; host mode: the bounds, for the window to clip
  mov [g_ms_by], r9d                              ; the host's cursor to
  mov eax, [g_cur_blank]                          ; relative mode while the guest's cursor shows
  test eax, eax                                   ; nothing (the header)
  setnz al
  movzx eax, al
  cmp eax, [hm_rel]
  je .ab_mode
  mov [hm_rel], eax
  and dword [ab_pend], 0                          ; (the other way's block out: not waited for)
  test eax, eax
  jnz .ab_rmove
  inc dword [mr_warp]                             ; out of it, the cursor shown again: the host's
  mov eax, esi                                    ; cursor goes to the guest's pointer, as after
  or eax, 0x80000000                              ; a move of the guest's (.ab_moved)
  mov [g_ms_warp], eax
  mov eax, [g_ms_wseq]
  mov [hm_hseq], eax
  mov dword [hm_hold], HM_HOLD
  mov [ab_last], esi
  jmp .ab_pend
.ab_mode:
  cmp dword [hm_rel], 0
  jne .ab_rmove
.ab_pend:
  mov eax, [ab_pend]
  cmp eax, 3
  je .ab_xing
  cmp eax, 1
  jne .ab_bpend
  cmp esi, [ab_exp]                               ; a move out: there?
  je .ab_arrived
  cmp esi, [ab_wr]                                ; still as written: not taken yet
  jne .ab_moved                                   ; (anywhere else: the guest moved it meanwhile)
  inc dword [ab_wait]
  cmp dword [ab_wait], AB_WAIT
  jb .done
  call irixptr_forget                             ; never taken: lost, found again
  and dword [ip_st], 0
  and dword [ab_pend], 0
  and dword [ms_home], 0
  inc dword [mr_lost]
  jmp .done
.ab_arrived:
  and dword [ab_pend], 0
  mov [ab_last], esi
  jmp .ab_target
.ab_xing:                                         ; a push towards another display out: across once
  mov eax, esi                                    ; the pointer is on another (the one between, on
  shr eax, PLACE_PIPE                             ; the way to one two away: the header), and no
  cmp eax, [cr_from]                              ; longer where the push put it (X turns the
  je .ab_xwait                                    ; cursor on there, then says where on it)
  mov edx, esi
  xor edx, [ab_exp]
  test edx, (1 << 24) - 1
  jz .ab_xwait
  mov ecx, [cr_from]                              ; the way it went: cr_from's edge towards the
  add ecx, ecx                                    ; pipes after it, or (1) those before it
  cmp eax, [cr_from]
  adc ecx, 0
  lea r8, [cr_good]
  mov dword [r8 + rcx*4], 1
  mov edx, [cr_way]
  cmp ecx, edx
  je .ab_xgood
  lea r9, [cr_edge]                               ; the other way (the header): that edge is that
  mov eax, [r9 + rdx*4]                           ; way's, and this way the next one
  mov [r9 + rcx*4], eax
  inc eax
  and eax, 3
  mov [r9 + rdx*4], eax
  and dword [r8 + rdx*4], 0
.ab_xgood:
  and dword [cr_fails], 0
  inc dword [mr_cross]
  jmp .ab_arrived
.ab_xwait:
  inc dword [ab_wait]
  cmp dword [ab_wait], CROSS_WAIT
  jb .done
.ab_xfail:                                        ; X hasn't taken it there: a wall (the header).  A
  inc dword [mr_nocross]                          ; button held: until it's let go (cr_again, now)
  call cr_log
  mov edx, [ms_polls]
  cmp dword [ms_btn], 0
  jne .ab_xwall
  mov r8d, CROSS_WALL
  mov ecx, [cr_way]
  lea rax, [cr_good]
  xor r9d, r9d                                    ; none: for CROSS_WALL polls, and that edge again
  xchg r9d, [rax + rcx*4]                         ; if it worked the last time; else the next edge
  test r9d, r9d                                   ; then, and twice as long each time
  jnz .ab_xtime
  lea rax, [cr_edge]
  mov r9d, [rax + rcx*4]
  inc r9d
  and r9d, 3
  mov [rax + rcx*4], r9d
  mov ecx, [cr_fails]
  shl r8d, cl
  cmp ecx, CROSS_BACKOFF
  adc dword [cr_fails], 0
.ab_xtime:
  add edx, r8d
.ab_xwall:
  mov [cr_again], edx
  mov dword [g_ms_wall], 1
  jmp .ab_follow                                  ; the host's cursor back where the pointer is
.ab_bpend:
  cmp eax, 2                                      ; a button block out: read by the guest, then
  jne .ab_own                                     ; AB_SETTLE quiet polls
  cmp dword [hm_quiet], AB_SETTLE
  jb .done
  and dword [ab_pend], 0
.ab_own:
  cmp esi, [ab_last]                              ; where it was left?
  je .ab_target
  cmp dword [ab_last], -1
  je .ab_seen                                     ; (first sight: taken as it is)
.ab_moved:                                        ; no: the guest moved it
  add [mr_warp], r13d
.ab_follow:
  and dword [ab_pend], 0
  test r13d, r13d
  jz .ab_seen
  mov eax, esi                                    ; host mode: the host's cursor goes there, and
  or eax, 0x80000000                              ; its old position waits for that
  mov [g_ms_warp], eax
  mov eax, [g_ms_wseq]
  mov [hm_hseq], eax
  mov dword [hm_hold], HM_HOLD
.ab_seen:
  mov [ab_last], esi
.ab_target:                                       ; the target: edi = a place
  xor r12d, r12d                                  ; (r12d = 1: a ring event's, ebx)
  mov ecx, [g_ms_head]
  cmp ecx, [g_ms_tail]
  je .ab_free
  lea rax, [g_ms_ring]
  mov ebx, [rax + rcx*4]
  test ebx, ebx
  js .event                                       ; (MS_REL: as ever)
  mov r12d, 1
  test r13d, r13d                                 ; (host mode: its wait counted from now)
  jz .ab_ev
  cmp ecx, [hm_ehead]
  je .ab_ev
  mov [hm_ehead], ecx
  mov eax, [ms_polls]
  mov [mr_t0], eax
.ab_ev:
  mov edi, ebx                                    ; where it happened (a place, and the buttons in
  jmp .ab_clamp                                   ; bits a place leaves alone)
.ab_free:
  test r13d, r13d                                 ; (drive.py's: none queued, nothing to do)
  jz .done
  cmp dword [hm_hold], 0                          ; host mode: the host's cursor, unless a move of
  je .ab_hpos                                     ; the guest's is still on its way to it
  mov eax, [g_ms_wseq]
  cmp eax, [hm_hseq]
  jne .ab_unhold
  dec dword [hm_hold]
  jnz .ab_still
.ab_unhold:
  and dword [hm_hold], 0
.ab_hpos:
  mov edi, [g_ms_hpos]
.ab_clamp:                                        ; clamped to the bounds: eax = x, edx = y
  mov eax, edi
  and eax, 0xfff
  movzx ecx, word [rsp + 40]                      ; minX
  cmp eax, ecx
  jge .ab_c0
  mov eax, ecx
.ab_c0:
  movzx ecx, word [rsp + 42]                      ; maxX
  cmp eax, ecx
  jle .ab_c1
  mov eax, ecx
.ab_c1:
  mov edx, edi
  shr edx, PLACE_Y
  and edx, 0xfff
  movzx ecx, word [rsp + 44]                      ; minY
  cmp edx, ecx
  jge .ab_c2
  mov edx, ecx
.ab_c2:
  movzx ecx, word [rsp + 46]                      ; maxY
  cmp edx, ecx
  jle .ab_c3
  mov edx, ecx
.ab_c3:
  mov ecx, edi
  shr ecx, PLACE_PIPE                             ; on another display: the pointer is sent there
  cmp ecx, [g_ms_pipe]
  jne .ab_cross
  cmp eax, [rsp + 32]
  jne .ab_go
  cmp edx, [rsp + 36]
  jne .ab_go
.ab_there:
  test r12d, r12d                                 ; there: a ring event's buttons
  jz .ab_still
  mov eax, [g_ms_head]
  inc eax
  and eax, MS_RING - 1
  mov [g_ms_head], eax
  shr ebx, 24
  and ebx, 7
  test r13d, r13d
  jz .buttons
  call mr_click
  jmp .buttons
.ab_rmove:                                        ; relative (the header): no position written, so
  and dword [ab_pend], 0                          ; the guest's own moves neither lose nor double
  mov [ab_last], esi                              ; the motion; a button change first, at once
  mov ecx, [g_ms_head]                            ; (where the pointer is, not where the host's
  cmp ecx, [g_ms_tail]                            ; cursor was), else the next block of motion
  je .rm_move
  lea rax, [g_ms_ring]
  mov ebx, [rax + rcx*4]
  test ebx, ebx
  js .event                                       ; (MS_REL: as ever)
  inc ecx
  and ecx, MS_RING - 1
  mov [g_ms_head], ecx
  mov eax, [ms_polls]                             ; (no wait)
  mov [mr_t0], eax
  call mr_click
  shr ebx, 24
  and ebx, 7
  MLOG qword 4, rbx, qword 0, qword 0, qword 0
  jmp .buttons
.rm_move:
  xor ecx, ecx                                    ; the counts taken made pixels through the
  call irixptr_ratio                              ; pointer's own ratio, as IRIX makes a mouse's
  mov r8d, edx                                    ; (SGIQuake's 1/4: four counts a pixel), what
  xor ecx, ecx                                    ; is left of a pixel kept (hm_ax, in 1/den
  xchg ecx, [hm_cx]                               ; pixels)
  imul ecx, eax
  add ecx, [hm_ax]
  mov eax, ecx
  cdq
  idiv r8d
  mov [hm_ax], edx
  add [hm_rdx], eax
  mov ecx, 1                                      ; y
  call irixptr_ratio
  mov r8d, edx
  xor ecx, ecx
  xchg ecx, [hm_cy]
  imul ecx, eax
  add ecx, [hm_ay]
  mov eax, ecx
  cdq
  idiv r8d
  mov [hm_ay], edx
  add [hm_rdy], eax
  xor ecx, ecx                                    ; x: the most counts whose motion through the
  mov edx, [hm_rdx]                               ; pointer's acceleration doesn't pass those
  call irixptr_counts                             ; pixels; the rest waits for the next block
  sub [hm_rdx], edx
  mov edi, eax
  mov r12d, edx                                   ; (x's pixels, for --mouse-log)
  mov ecx, 1                                      ; y
  mov edx, [hm_rdy]
  call irixptr_counts
  sub [hm_rdy], edx
  mov ebx, eax
  mov eax, edi
  or eax, ebx
  jz .done                                        ; (none: under a pixel's worth)
  MLOG qword 2, rdi, rbx, r12, rdx
  inc dword [mr_rel]
  inc dword [mr_moves]
  mov ecx, edi
  mov edx, ebx
  call block
  jmp .feed
.ab_cross:                                        ; towards display ecx, off this one's edge (the
  cmp dword [g_ms_wall], 0                        ; header), x or y (eax, edx) as it is to be there;
  jne .ab_there                                   ; a wall up: it stays where it is
  mov [cr_to], ecx
  mov [rsp + 56], eax
  mov [rsp + 60], edx
  mov dword [ab_pend], 3
  mov ecx, [g_ms_pipe]
  mov [cr_from], ecx
  add ecx, ecx                                    ; (its edge towards the pipes after it, or with
  mov eax, [cr_to]                                ; 1 those before it)
  cmp eax, [cr_from]
  adc ecx, 0
  mov [cr_way], ecx
  lea rax, [cr_edge]
  mov ebx, [rax + rcx*4]                          ; bit 1: the top or the bottom, not the sides;
  mov r8d, [rsp + 48]                             ; bit 0: the top or the left
  movzx r9d, word [rsp + 40]
  movzx r10d, word [rsp + 42]
  test ebx, 2
  jnz .ab_updown
  mov ecx, ebx                                    ; off a side: x at its bound and on past it,
  call ab_out
  mov [rsp + 56], eax
  mov esi, eax
  mov edi, edx
  mov ecx, [rsp + 60]                             ; y the target's
  mov r8d, [rsp + 52]
  movzx r9d, word [rsp + 44]
  movzx r10d, word [rsp + 46]
  call ab_axis
  jmp .ab_write
.ab_updown:
  mov ecx, [rsp + 56]                             ; x the target's,
  call ab_axis
  mov esi, eax
  mov edi, edx
  mov ecx, ebx                                    ; y at its bound and on past it
  and ecx, 1
  mov r8d, [rsp + 52]
  movzx r9d, word [rsp + 44]
  movzx r10d, word [rsp + 46]
  call ab_out
  mov [rsp + 60], eax
  jmp .ab_write
.ab_go:                                           ; elsewhere: x, y written a step short (a step
  MLOG qword 6, rax, rdx, qword 0, qword 0        ; past, at a bound), a step each way
  mov dword [ab_pend], 1
  mov [rsp + 56], eax
  mov [rsp + 60], edx
  mov ecx, eax
  mov r8d, [rsp + 48]
  movzx r9d, word [rsp + 40]
  movzx r10d, word [rsp + 42]
  call ab_axis
  mov esi, eax                                    ; x written
  mov edi, edx                                    ;   and its count
  mov ecx, [rsp + 60]
  mov r8d, [rsp + 52]
  movzx r9d, word [rsp + 44]
  movzx r10d, word [rsp + 46]
  call ab_axis
.ab_write:
  mov r12d, eax                                   ; y written
  mov ebx, edx                                    ;   and its count
  mov ecx, esi
  mov edx, r12d
  call irixptr_set
  mov ecx, esi
  mov edx, r12d
  call ms_place
  mov [ab_wr], eax
  mov ecx, [rsp + 56]
  mov edx, [rsp + 60]
  call ms_place
  mov [ab_exp], eax
  and dword [ab_wait], 0
  inc dword [mr_moves]
  mov ecx, edi
  mov edx, ebx
  call block
  jmp .feed
.ab_still:                                        ; nothing to send: host mode measures the hot
  test r13d, r13d                                 ; spot from the chips, if the kernel's isn't
  jz .done                                        ; known, once the pointer has been still
  cmp dword [g_ms_hot_ok], 1
  je .done
  cmp dword [hm_quiet], HM_QUIET_HOT
  jb .done
  mov ecx, [g_ms_pipe]
  lea rdx, [g_pipes]
  mov rdx, [rdx + rcx*8]
  mov eax, [rdx + PIPE_OFS(g_dg_cur_x)]           ; the glyph's top-left: the chips' (x - fx,
  add eax, 512                                    ; y - fy), 12 bits, 0xE00 on negative
  and eax, 0xfff                                  ; (present.comp s12)
  sub eax, 512
  sub eax, [rdx + PIPE_OFS(g_vof_fx)]
  mov ecx, [rsp + 32]
  sub ecx, eax
  mov eax, [rdx + PIPE_OFS(g_dg_cur_y)]
  add eax, 512
  and eax, 0xfff
  sub eax, 512
  sub eax, [rdx + PIPE_OFS(g_vof_fy)]
  mov edx, [rsp + 36]
  sub edx, eax
  movzx ecx, cx
  shl edx, 16
  or ecx, edx
  mov [g_ms_hot], ecx
  mov dword [g_ms_hot_ok], 2
  jmp .done

; ── raw motion for want of IRIX's pointer (g_ms_fb: the header) ─────────────────────────────────
.fb:
  mov eax, [ip_st]
  cmp eax, 1
  je .fb_tell
  cmp eax, 2
  je .fb_held
  cmp eax, 4
  je .fb_part
  cmp eax, 5
  je .fb_quiet
  cmp eax, 3
  jne .fb_go                                      ; (0: lost, or never looked for)
  mov eax, [ms_polls]                             ; none found: the next search IP_AGAIN polls on
  cmp eax, [ip_again]                             ; (longer after blocks that told none apart)
  jb .raw
.fb_go:                                           ; a search: a slice of RAM a poll, the raw motion
  mov dword [ip_st], 4                            ; going on meanwhile
  and qword [ip_pos], 0
  inc dword [mr_fbscan]
.fb_part:
  mov rcx, [ip_pos]
  call irixptr_part                               ; eax = the candidates so far, rcx = the next
  mov [ip_pos], rcx                               ; slice (0: all of RAM looked at)
  test rcx, rcx
  jnz .raw
  test eax, eax
  jz .fb_none
  mov dword [ip_st], 5                            ; candidates: the raw motion held from now
  jmp .done
.fb_quiet:                                        ; until IP_QUIET polls with nothing for the
  cmp dword [hm_quiet], IP_QUIET                  ; DUART (every block before at IRIX's pointer)
  jb .done
  call irixptr_again                              ; the candidates as they are now (the guest ran
  test eax, eax                                   ; through the slices), and the block telling
  jz .fb_none                                     ; them apart: ecx, edx its counts
  mov [ip_cdx], ecx
  mov [ip_cdy], edx
  and dword [ip_cwait], 0
  mov dword [ip_st], 1
  call block                                      ; (the buttons as they are)
  jmp .feed
.fb_tell:                                         ; the raw motion held until one has moved by it
  mov ecx, [ip_cdx]
  mov edx, [ip_cdy]
  call irixptr_check
  test eax, eax
  jnz .fb_found
  inc dword [ip_cwait]
  cmp dword [ip_cwait], IP_CWAIT
  jb .done
.fb_fail:                                         ; none moved (or the DUART wouldn't take it:
  inc dword [mr_fbfail]                           ; .stall): raw motion again, and the next search
  mov ecx, [ip_fails]                             ; waits twice as long, up to IP_BACKOFF doublings
  cmp ecx, IP_BACKOFF                             ; (each such block held the raw motion for
  jae .fb_long                                    ; nothing)
  inc ecx
  mov [ip_fails], ecx
.fb_long:
  mov eax, IP_AGAIN
  shl eax, cl
  jmp .fb_again
.fb_none:                                         ; no candidates (none at all, or none left):
  and dword [ip_fails], 0                         ; the next search IP_AGAIN polls on
  mov eax, IP_AGAIN
.fb_again:
  add eax, [ms_polls]
  mov [ip_again], eax
  mov dword [ip_st], 3
  jmp .raw
.fb_found:                                        ; found: the window puts the host's cursor where
  mov dword [ip_st], 2                            ; the guest's pointer is and starts host mode
  and dword [ab_pend], 0                          ; (gfx/screen.asm cur_tick), the raw motion held
  or dword [ab_last], -1                          ; till then
  and dword [ip_fails], 0
  inc dword [mr_back]
  lea rcx, [s_back]
  call log_str
  call log_nl
.fb_tellui:
  call irixptr_get                                ; ecx, edx = x, y: g_ms_found, the place
  test eax, eax
  jz .fb_lost
  mov esi, ecx
  mov edi, edx
  call ms_where
  mov ecx, esi
  mov edx, edi
  call ms_place
  or eax, 0x80000000
  mov [g_ms_found], eax
  jmp .done
.fb_held:                                         ; known: the raw motion held till host mode,
  cmp dword [g_ms_found], 0                       ; the window told where the pointer is (bit 31)
  jl .done                                        ; unless it already has been: known before the
  jmp .fb_tellui                                  ; capture went to raw motion, if the window was
                                                  ; that slow to turn it (it takes g_ms_found
                                                  ; first: told twice at worst, and cur_raw drops
                                                  ; a stale one)
.fb_lost:                                         ; (gone at once: looked for again)
  and dword [ip_st], 0
  jmp .done

; void mouse_report(): (the end of the run, host/b2r.asm) what was done through IRIX's pointer
; (the header); nothing if it was never used or looked for
mouse_report:
  mov eax, [mr_moves]
  or eax, [mr_clicks]
  or eax, [mr_noptr]
  jz .ret
  sub rsp, 40
  LOG "mouse: IRIX's pointer: ", DEC dword [mr_moves], " moves, ", DEC dword [mr_clicks], \
      " button changes in host mode (waits of "
  xor eax, eax                                    ; (the average, rounded down)
  mov ecx, [mr_clicks]
  test ecx, ecx
  jz .avg
  mov eax, [mr_wsum]
  xor edx, edx
  div ecx
.avg:
  LOG DEC eax, " polls on average, ", DEC dword [mr_wmax], " at most), ", DEC dword [mr_warp], \
      " moves of the guest's own followed, ", DEC dword [mr_rel], \
      " blocks of relative motion (its cursor hidden); lost ", DEC dword [mr_lost], \
      " times, not found ", DEC dword [mr_noptr], " times; on raw motion for want of it: ", \
      DEC dword [mr_fbscan], " searches, ", DEC dword [mr_fbfail], \
      " blocks that told none apart, host mode again ", DEC dword [mr_back], " times"
  mov eax, [mr_cross]
  or eax, [mr_nocross]
  jz .nl
  LOG "; sent to another display ", DEC dword [mr_cross], " times, and ", DEC dword [mr_nocross], \
      " that the X server didn't take it there"
.nl:
  call log_nl
  add rsp, 40
.ret:
  ret

; cr_log(): once, the first push that X didn't make: "mouse: the X server didn't take the pointer
; from pipe A's display to pipe B's, past its E edge"
cr_log:
  cmp dword [cr_said], 0
  jne .ret
  mov dword [cr_said], 1
  sub rsp, 40
  mov ecx, [cr_way]
  lea rax, [cr_edge]
  mov ecx, [rax + rcx*4]
  lea rax, [edges]
  mov rcx, [rax + rcx*8]
  LOG "mouse: the X server didn't take the pointer from pipe ", DEC dword [cr_from], \
      "'s display to pipe ", DEC dword [cr_to], "'s, past its ", STR rcx, " edge", NL
  add rsp, 40
.ret:
  ret

; ms_log(): -U: "mouse: buttons B at X,Y (DG2 cursor X,Y)"
ms_log:
  sub rsp, 40
  mov eax, [g_ms_pipe]
  lea rcx, [g_pipes]
  mov rcx, [rcx + rax*8]
  mov ecx, [rcx + PIPE_OFS(g_dg_cur_x)]
  LOG "mouse: buttons ", DEC dword [ms_btn], " at ", DEC dword [ms_x], ",", DEC dword [ms_y], \
      " (DG2 cursor ", DEC rcx, ","
  mov eax, [g_ms_pipe]
  lea rcx, [g_pipes]
  mov rcx, [rcx + rax*8]
  mov ecx, [rcx + PIPE_OFS(g_dg_cur_y)]
  LOG DEC rcx, ")", NL
  add rsp, 40
  ret
