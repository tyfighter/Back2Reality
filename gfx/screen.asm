;
; screen.asm - the host's windows: where the pipes' displays are in them, when one is presented,
; and the host's mouse and keyboard
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Each RealityEngine pipe has a display: its frame buffer as its DG2 shows it, the video format's
;  active area (g_vof_w x g_vof_h; gfx/vk.asm's disp image).  This module puts the displays on the
;  host's screen.  Where each one goes is data: a window is a win_t (gfx/screen.inc), and a pipe's
;  scr_win, scr_x and scr_y say which window its display is in and where in its picture.  scr_place
;  works them out from the layout, and the rest goes by them alone: the windows that are made
;  (ui_thread), what a present draws where (gfx/vk.asm win_draw), and which display's pixel a
;  place in a window is (scr_hit, for the mouse; scr_spot, for files dropped on it).
;
;  The layout (scr_layout: B2R and gfxview --layout WORD,...; Ty, 2026-12-10: "implement dual
;  pipes, but work to keep the layout configurable"; three pipes on the Onyx since 2026-12-18).  The
;  displays lie in turn, pipe 0's first, each placed from the one before:
;    side      side by side, pipe 0's on the left, no pixels between them (the default)
;    stack     one above another, pipe 0's on top
;    +X+Y      each one's top left corner X pixels right of the one before's, and Y below it (-X:
;              left of it; -Y: above it); one over another: side by side instead
;    swap      the pipes' displays the other way about (the last pipe's first)
;    one       all in one window (the default): one swapchain, and each present draws them all
;    docked    a window a display, which move together, as one: dragging any moves them all, with
;              Shift it leaves the others, and dragged to another's edge it docks there again (the
;              edges as Windows draws them: win_rect).  The docked windows are one bunch (docked:
;              with three windows there can't be two)
;    apart     a window a display, not docked until one is dragged to another's edge
;  The displays can be of different sizes (--vof, each pipe's): side by side they line up at the
;  top, stacked at the left, and what they leave of a window is black.  One pipe's display is one
;  window's, whatever the layout.
;
;  A window's size.  Its displays together are its picture, win_t.w x .h of the guest's pixels, and
;  the window may be of any size (since 2026-12-27; until then a pixel of the guest's was always one
;  of the host's: Ty's rule of 2026-10-28).  The picture is as large as there is room for, its shape
;  kept, in the middle, with black beside it or above and below it (scr_fit):
;    - 1:1 or a whole number of times larger, if only a little black is left so: every pixel sharp.  A
;      little is a fiftieth of the picture more, or a fifth in a window that fills its screen;
;    - or else to any scale, and then a filter makes the pixels (gfx/vk.asm win_draw).
;  pic_in and pic_out say which of the guest's pixels is where.  A new window shows its picture 1:1,
;  or as large as its monitor has room for (win_auto).  At its border a person makes it as they like;
;  near a size that is sharp or leaves no black it goes there (win_sizing).  Its menu has two items for
;  this, "Full screen", which is Ctrl+Alt+Enter as well (win_full), and "Actual size (1:1)"
;  (win_actual); and one to give IRIX's desktop the window's size, so that it is 1:1 in that
;  (host/sizeui.asm; scr_want says which size).  When a display does get another size (gfx/vk.asm
;  disp_format), the layout is worked out anew, and a window that showed its picture 1:1, or as this
;  module had sized it, goes with the picture, and be it once it no longer fills the screen; one that
;  a person has sized stays as it is (scr_sized, win_newsize).
;
;  A window that shows one display is presented whenever its pipe presents it (host/b2r.asm
;  gfx_frame has the rules).  One that shows more can't be: the pipes present at times of their
;  own, up to as many presents each as the monitor can show, and the swapchain shows every one in
;  turn, a refresh each (gfx/vk.asm win_show): the rest would queue up, each a refresh later on the
;  screen.  So there a pipe's present brings its own display up to date, and scr_gate says whether
;  the window is presented then, with the others' as they last were: once a refresh, and while the
;  pipes' programs swap at every refresh, when all of those have (so that one present shows the
;  pipes' new frames, as displays on one retrace would: the pipes' retraces come together).  If
;  not then, the next look of any of its pipes' that finds it due presents it (scr_due).
;
;  The windows live on a thread of their own (ui_thread: it makes them and pumps their messages),
;  so the emulator never has to pump: a title-bar drag (DefWindowProc's modal loop) doesn't stop
;  the guest, and a long emulated stretch doesn't leave a window "not responding" or stall the
;  keyboard hook.  The two meet only at the input rings, the accumulated mouse motion and a few
;  flags.
;
;  Input, as a virtual machine takes it: a click in a window captures the mouse and keyboard (that
;  click isn't passed on); Ctrl+Alt, or the window losing the focus, releases them.  While captured
;  the host cursor is clipped to the picture and every key goes through a low-level keyboard
;  hook (so Win, Alt+Tab etc. reach the guest, not the host; only Ctrl+Alt+Del can't be had).  The
;  mouse, two ways:
;    - The host's cursor (the default, since 2026-11-29, Ty's design): Windows draws the cursor,
;      made from the guest's (the cursor chips' glyph and the DAC's colours: cur_build; the hot
;      spot sys/mouse.asm found, g_ms_hot), and moves it as it moves any; present.comp doesn't
;      draw the guest's (g_cur_hosted: gfx/vk.asm disp_update).  Its position is where sys/mouse.asm
;      puts the guest's pointer (g_ms_hpos, which display and where on it: through IRIX's own
;      pointer, sys/irixptr.asm), a button change a ring event at its position (the guest's buttons
;      change once its pointer is there), so clicks land where the host's cursor shows.  A timer
;      (CUR_TIMER, cur_tick) rebuilds the cursor when the guest's changes, moves the host's where
;      the guest moved its own (g_ms_warp, then g_ms_wseq), clips it to the guest's pointer's
;      bounds (g_ms_bx, g_ms_by: a grab's confinement; a pointer free on its whole display is free
;      in the whole window, the other displays too, unless X keeps it there for now, g_ms_wall),
;      and, if sys/mouse.asm can't find IRIX's pointer (g_ms_noptr), turns the capture into
;      --raw-mouse's (cur_raw) while sys/mouse.asm goes on looking for it (g_ms_fb); once it is
;      found (g_ms_found: where the guest's pointer is), the host's cursor is put there and host
;      mode starts again, with no new capture (a capture made during the boot, before X has opened
;      the mouse).  While the guest's cursor shows nothing (g_cur_blank, cur_build: SGIQuake full
;      screen) sys/mouse.asm moves the guest's pointer by the raw motion instead (WM_INPUT adds it
;      up in host mode too), from wherever the guest put it, and its moves aren't followed
;      (sys/mouse.asm "Relative").  Windows draws a cursor over everything, never clipped to a
;      window, so the glyph's pixels past the picture's edge are left out (cur_clip), as the
;      guest's chips show nothing past the screen's: X's cross, centred on its hot spot, half off
;      at the edge.  In a larger picture the glyph is larger too, by whole times (cur_build); in a
;      smaller one it stays as it is.
;    - --raw-mouse: the host cursor hidden, the mouse as raw input (relative counts,
;      unaccelerated: the IRIS mouse is relative too), the guest's cursor drawn by present.comp.
;  On release the guest gets key-ups for the keys it holds and button-ups for its buttons.
;
;  Out of the window with a button held (the host's cursor only: --raw-mouse has no place that could
;  be one of Windows').  Pushing on past an edge of the window, where no other display is, tells the
;  host (g_scr_out), which may know that the guest's user drags something there that Windows can take
;  (host/dragout.asm).  It can then let the host's cursor out (scr_leave): the capture is over, but
;  the guest's button stays down and its pointer stays at the edge, so that whatever it drags hangs
;  there.  That ends in one of three ways: the cursor is back in the window, and all goes on as if it
;  had never left (scr_return); the guest's button goes up, once nothing hangs from it any more
;  (scr_let_go); or it stays down (scr_keep), and goes up where the person clicks in the window next.
;  tools/drive.py's posted messages (marked: mouse wParam MS_SCRIPTED, keys lParam KB_SCRIPTED) take
;  their own path and need no capture; after the first, the windows refuse to capture, until drive.py
;  says that a person has them now (WM_SCR_GIVE).
;
;  A window is a plain Win32 window; the process is made per-monitor DPI aware so Windows doesn't
;  scale it, and on a monitor of another scale its picture stays as large (win_dpi).  With g_vk_nowin
;  (gfxview -q) there is none, and the layout is worked out all the same (gfxview -O).
;
;  In the interface (b2r --home: g_scr_home; host/page.inc).  B2R's own interface is another
;  process, and what it shows of this machine is this very window, made a part of one of its own, a tab
;  or a window with a frame of its making (win_host): so there is nothing to copy, and the mouse and the
;  keyboard come straight here, as ever.  The interface says where in its window the picture may be, and
;  the picture is fitted into that; from there the window can fill the screen (host_full).  Until it has
;  said so, and while another of its tabs is in front, the window is out of sight, and nothing is
;  presented (win_t.hidden).  Windows takes a window away together with the one that it lies in: should
;  the interface end without a word, another window is made here (win_own), for the machine goes on.
;  There is one window then, whatever --layout says.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "screen.inc"
%include "page.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

extern GetModuleHandleA
extern os_thread                                  ; (sys/osutil.asm)
extern log_str, log_nl
extern RegisterClassExA, CreateWindowExA, DefWindowProcA, ShowWindow, GetMessageA
extern TranslateMessage, DispatchMessageA, AdjustWindowRect, LoadCursorA
extern CreateEventA, SetEvent, WaitForSingleObject
extern RegisterRawInputDevices, GetRawInputData, SetWindowsHookExA, UnhookWindowsHookEx
extern CallNextHookEx, ClipCursor, GetClientRect, MapWindowPoints, SetCursor, SetWindowTextA
extern SetWindowPos, GetWindowRect, IsIconic, GetKeyState
extern GetAsyncKeyState, GetSystemMetrics, WindowFromPoint, GetForegroundWindow, SetForegroundWindow
extern DwmGetWindowAttribute
extern SetProcessDpiAwarenessContext, PostMessageA
extern SetTimer, KillTimer, SetCursorPos, GetCursorPos, ScreenToClient, ClientToScreen
extern CreateIconFromResourceEx, DestroyCursor, LoadIconA
extern MonitorFromWindow, GetMonitorInfoW, EnumDisplaySettingsW
extern GetWindowLongPtrA, SetWindowLongPtrA, GetWindowPlacement, SetWindowPlacement, IsZoomed
extern GetSystemMenu, AppendMenuA, GetTickCount
extern SetParent, SetFocus, IsWindow, PostThreadMessageA, GetCurrentThreadId, GetCurrentProcessId
extern QueryPerformanceCounter, QueryPerformanceFrequency
extern vk_init, vk_pipe, vk_show                  ; (gfx/vk.asm)
extern vof_room                                   ; (gfx/vof.asm)
extern g_vk_none, vt_none                         ; (gfx/vkthread.asm: --no-display)
extern g_vk_nowin
PIPE_EXTERN vk_lut, g_vk_dirty, g_vk_shot, g_vk_cap
PIPE_EXTERN g_cur_seq, g_cur_cmd                  ; (gfx/raster.asm: the cursor chips' changes)
PIPE_EXTERN g_vof_w, g_vof_h                      ; (gfx/vof.asm)
PIPE_EXTERN g_pipe_no                             ; (gfx/pipes.asm)

global g_windows, g_nwindows, scr_layout, screen_init, scr_pump, scr_refresh, scr_rate
global scr_gate, scr_due, scr_win, scr_x, scr_y, scr_asked, scr_fit
global g_vk_closed, g_vk_quiet, g_vk_hmove
global g_ms_ring, g_ms_head, g_ms_tail, g_kb_ring, g_kb_head, g_kb_tail, g_vk_input
global g_ms_host, g_ms_hpos, g_ms_warp, g_ms_hot, g_ms_hot_ok
global g_host_cursor, g_cur_hosted, g_cur_blank
global g_ms_noptr, g_ms_wseq, g_ms_bx, g_ms_by, g_ms_pipe, g_ms_wall, g_ms_fb, g_ms_found
global g_ms_rdx, g_ms_rdy
global g_scr_menu, g_scr_popup, g_scr_syscmd, g_scr_drop, scr_spot, scr_place, scr_sized, scr_want
global g_scr_out, g_scr_close, g_scr_press, scr_leave, scr_return, scr_let_go, scr_keep, scr_over
global scr_pressed, scr_own, g_scr_home, captured
global win_own                                  ; (for test/screentest.py)

; ── Win32 ────────────────────────────────────────────────────────────────────────────────────────
WS_STYLE                equ 0x00CF0000          ; WS_OVERLAPPEDWINDOW: a title, its menu and boxes,
                                                ; and a frame to size it by
WS_CHILD                equ 0x40000000
WS_POPUP                equ 0x80000000
WS_CLIPSIBLINGS         equ 0x04000000
WM_CLOSE                equ 0x0010
WM_NCDESTROY            equ 0x0082
WM_MOUSEFIRST           equ 0x0200              ; WM_MOUSEMOVE .. WM_MBUTTONDBLCLK
WM_MOUSELAST            equ 0x0209
MK_LBUTTON              equ 0x0001
MK_RBUTTON              equ 0x0002
MK_MBUTTON              equ 0x0010
MS_RING                 equ 64                  ; mouse events queued for the guest's mouse
MS_REL                  equ 1 << 31             ; a ring event that is a relative move (raw input)
WM_APP                  equ 0x8000              ; + n: a screenshot, number n (host/b2r.asm)
WM_KEYDOWN              equ 0x0100
WM_KEYUP                equ 0x0101
WM_SYSKEYDOWN           equ 0x0104
WM_SYSKEYUP             equ 0x0105
WM_SYSCOMMAND           equ 0x0112
WM_INITMENUPOPUP        equ 0x0117
WM_DROPFILES            equ 0x0233
KB_RING                 equ 64                  ; key codes queued for the guest's keyboard
MS_SCRIPTED             equ 0x1000              ; wParam bit: a mouse message tools/drive.py posted
KB_SCRIPTED             equ 1 << 25             ; lParam bit (reserved): a key message it posted
WM_ACTIVATE             equ 0x0006
WM_KILLFOCUS            equ 0x0008
WM_SETCURSOR            equ 0x0020
WM_INPUT                equ 0x00FF
WM_LBUTTONDOWN          equ 0x0201
WM_RBUTTONDOWN          equ 0x0204
WM_MBUTTONDOWN          equ 0x0207
HTCLIENT                equ 1
WM_TIMER                equ 0x0113
WM_MOUSEMOVE            equ 0x0200
CUR_TIMER               equ 7                   ; the host's cursor's timer (cur_tick), and its ms
CUR_TICK_MS             equ 16
CUR_MAX                 equ 64 * CUR_ZOOM       ; its bitmap's side at most, and its resource
CUR_RES                 equ 4 + 40 + CUR_MAX * CUR_MAX * 4 + CUR_MAX * CUR_MAX / 8   ; (cur_build)
RID_INPUT               equ 0x10000003
WH_KEYBOARD_LL          equ 13
LLKHF_EXTENDED          equ 0x01
LLKHF_UP                equ 0x80
CW_USEDEFAULT           equ 0x80000000
WM_MOVE                 equ 0x0003
WM_SIZE                 equ 0x0005
WM_GETMINMAXINFO        equ 0x0024
WM_SIZING               equ 0x0214
WM_MOVING               equ 0x0216
WM_ENTERSIZEMOVE        equ 0x0231
WM_EXITSIZEMOVE         equ 0x0232
WM_DPICHANGED           equ 0x02E0
SIZE_MINIMIZED          equ 1                   ; WM_SIZE's word
SIZE_MAXIMIZED          equ 2
VK_RETURN               equ 0x0D
VK_CONTROL              equ 0x11
VK_MENU                 equ 0x12                ; (Alt)
KEYS_CTRL               equ 1                   ; the keys of Ctrl+Alt+Enter (win_key)
KEYS_ALT                equ 2
KEYS_ENTER              equ 4
COMBO_MS                equ 4000                ; so long after the capture's end they may be held
GWL_STYLE               equ -16
GWLP_HWNDPARENT         equ -8                  ; (a window's owner)
SW_HIDE                 equ 0
SW_SHOWNORMAL           equ 1
SW_SHOWNOACTIVATE       equ 4
SW_SHOW                 equ 5
SW_SHOWMINNOACTIVE      equ 7
SW_RESTORE              equ 9
SWP_NOSIZE              equ 1
SWP_NOMOVE              equ 2
SWP_NOZORDER            equ 4
SWP_NOACTIVATE          equ 0x10
SWP_FRAMECHANGED        equ 0x20
SWP_SHOWWINDOW          equ 0x40
SWP_NOOWNERZORDER       equ 0x200
MF_SEPARATOR            equ 0x800
WIN_MINW                equ 320                 ; the least a window can be made
WIN_MINH                equ 240
SIZE_SNAP               equ 8                   ; sizing: a client area this near one that shows the
                                                ;   picture sharp, or with no black, goes to it
CUR_ZOOM                equ 4                   ; the host's cursor: the guest's this many times as
                                                ;   large at most (cur_build)
WANT_MINW               equ 1024                ; a desktop of so many pixels may be shown with each of
WANT_MINH               equ 720                 ;   them several times as large (scr_want)
DOCK_SNAP               equ 16                  ; docking: an edge this near another's goes to it
SIDE_LEFT               equ 1                   ; sizing: the sides that move (win_sizing),
SIDE_RIGHT              equ 2
SIDE_TOP                equ 4
SIDE_BOTTOM             equ 8
SIDE_FREE_W             equ 16                  ;   the width isn't settled yet,
SIDE_FREE_H             equ 32                  ;   and nor is the height
OUT_NEAR                equ 2                   ; out of the window: so many pixels are the edge,
OUT_PUSH                equ 64                  ;   the mouse pushes on past it so many counts (a
                                                ;   millimetre or two) before the host is told,
OUT_RIM                 equ 8                   ;   and back inside begins that far from an edge

; the layout (the header): how the displays lie, and in which windows
LAY_SIDE                equ 0                   ; lay_how: side by side
LAY_STACK               equ 1                   ;   one above the other
LAY_AT                  equ 2                   ;   at lay_x, lay_y
LAY_ONE                 equ 0                   ; lay_wins: one window
LAY_DOCKED              equ 1                   ;   a window a display, docked
LAY_APART               equ 2                   ;   a window a display

section .rdata
align 8
; a window's titles, free and with the mouse captured: one window's, then (two) pipe 0's and 1's
titles:      ADDRS s_title, s_title_cap, s_title0, s_title0_cap, s_title1, s_title1_cap
             ADDRS s_title2, s_title2_cap
%if PIPES_MAX != 3
  %error "screen.asm: a title for each pipe's window (win_title)"
%endif
%if PIPES_MAX > 3
  %error "screen.inc SHOW_SWAPS: a SHOW_SWAP for each pipe"
%endif
; --layout's words (scr_layout): the word, what it sets, to what
lay_words:   ADDRS s_side, lay_how
             NUMS LAY_SIDE
             ADDRS s_stack, lay_how
             NUMS LAY_STACK
             ADDRS s_swap, lay_swap
             NUMS 1
             ADDRS s_one, lay_wins
             NUMS LAY_ONE
             ADDRS s_docked, lay_wins
             NUMS LAY_DOCKED
             ADDRS s_apart, lay_wins
             NUMS LAY_APART
             ADDRS 0
sizing:      db 0                             ; WM_SIZING's word, WMSZ_*: the sides that move
             db SIDE_LEFT | SIDE_FREE_W, SIDE_RIGHT | SIDE_FREE_W, SIDE_TOP | SIDE_FREE_H
             db SIDE_TOP | SIDE_LEFT | SIDE_FREE_W | SIDE_FREE_H
             db SIDE_TOP | SIDE_RIGHT | SIDE_FREE_W | SIDE_FREE_H, SIDE_BOTTOM | SIDE_FREE_H
             db SIDE_BOTTOM | SIDE_LEFT | SIDE_FREE_W | SIDE_FREE_H
             db SIDE_BOTTOM | SIDE_RIGHT | SIDE_FREE_W | SIDE_FREE_H
s_side:      db "side", 0
s_stack:     db "stack", 0
s_swap:      db "swap", 0
s_one:       db "one", 0
s_docked:    db "docked", 0
s_apart:     db "apart", 0
s_overlap:   db "screen: --layout would put one display over another: side by side instead", 0
s_nowindow:  db "screen: a window couldn't be made", 0
s_title:     db "B2R: RealityEngine (click to capture the mouse and keyboard)", 0
s_title_cap: db "B2R: RealityEngine (Ctrl+Alt releases the mouse and keyboard)", 0
s_title0:    db "B2R: RealityEngine pipe 0 (click to capture the mouse and keyboard)", 0
s_title0_cap: db "B2R: RealityEngine pipe 0 (Ctrl+Alt releases the mouse and keyboard)", 0
s_title1:    db "B2R: RealityEngine pipe 1 (click to capture the mouse and keyboard)", 0
s_title1_cap: db "B2R: RealityEngine pipe 1 (Ctrl+Alt releases the mouse and keyboard)", 0
s_title2:    db "B2R: RealityEngine pipe 2 (click to capture the mouse and keyboard)", 0
s_title2_cap: db "B2R: RealityEngine pipe 2 (Ctrl+Alt releases the mouse and keyboard)", 0
s_noraw:     db "screen: RegisterRawInputDevices failed: a captured mouse won't reach the guest", 0
s_class:     db "b2r_re", 0
s_full:      db "&Full screen", 9, "Ctrl+Alt+Enter", 0
s_actual:    db "&Actual size (1:1)", 0
; Windows scan codes (set 1) -> IRIS keyboard codes (IRIX keyboard(7)); 0xFF: no such key.
; The 102nd key (0x56) is GERlessThan (111); Pause (0x45 plain) and Num Lock (0x45 extended)
; are swapped by Windows' scan codes, as here.
kb_plain:
             db 255,   6,   7,  13,  14,  21,  22,  29,  30,  37,  38,  45,  46,  53,  60,   8
             db   9,  15,  16,  23,  24,  31,  32,  39,  40,  47,  48,  55,  50,   2,  10,  11
             db  17,  18,  25,  26,  33,  34,  41,  42,  49,  54,   5,  56,  19,  20,  27,  28
             db  35,  36,  43,  44,  51,  52,   4, 108,  83,  82,   3,  86,  87,  88,  89,  90
             db  91,  92,  93,  94,  95, 100,  99,  66,  67,  74,  75,  62,  68,  69, 109,  57
             db  63,  64,  58,  65, 255, 255, 111,  96,  97, 255, 255, 255, 255, 255, 255, 255
             db 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255
             db 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255
kb_ext:                                         ; (E0-prefixed: lParam bit 24)
             db 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255
             db 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,  81,  85, 255, 255
             db 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255
             db 255, 255, 255, 255, 255, 107, 255,  98,  84, 255, 255, 255, 255, 255, 255, 255
             db 255, 255, 255, 255, 255, 106, 255, 102,  80, 103, 255,  72, 255,  79, 255, 104
             db  73, 105, 101,  61, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255
             db 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255
             db 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255

; The keys that end IRIX's X server when they are down together: left Ctrl, left Shift, F12 and the
; keypad's /, as IRIS codes.  Its programs end with it, and xdm starts it again, with the login screen
; (CONFIRMED 2026-12-27 on IRIX 5.3, 6.2 and 6.5.22: seven seconds)
again_keys:  db 2, 5, 97, 107

section .data
align 8
g_scr_menu:  dq 0                             ; the host's items in the title bar's menu (host/
g_scr_popup: dq 0                             ; control.asm), or 0: a function that adds them to a
g_scr_syscmd: dq 0                            ; window just made (rcx, and edx its number); one that
                                              ; is told of each menu about to open (rcx the window,
                                              ; rdx its HMENU);
                                              ; and one that is told of each item chosen (rcx the
                                              ; window, edx the item: eax = 1, it was one of its);
g_scr_drop:  dq 0                             ; and one that is given files dropped on a window
                                              ; (rcx the window, rdx WM_DROPFILES's HDROP, its to
                                              ; free), or 0: they can't be;
g_scr_out:   dq 0                             ; and one that is told when the mouse pushes on past
                                              ; an edge of the window with a button held (rcx the
                                              ; window), or 0;
g_scr_close: dq 0                             ; and one that is asked when a window is to close (rcx
                                              ; the window): eax = 1: not yet, and g_vk_closed is the
                                              ; host's to set; or 0: they always do.  All on this
                                              ; thread
g_vk_closed: dd 0                             ; 1: a window has closed, which ends the run (scr_pump)
g_ms_head:   dd 0                             ; the mouse event ring: the consumer's index
g_ms_tail:   dd 0                             ; and the window's (equal: empty)
g_vk_quiet:  dd 0                             ; 1: a test's live run (b2r -N): a window shows
                                              ; without taking the focus, under every other one
                                              ; (tools/drive.py's input reaches it there); set
                                              ; before screen_init
g_vk_hmove:  dd 0                             ; raw mouse input seen (WM_INPUT, which comes only
                                              ; while the window is in front: host/b2r.asm
                                              ; gfx_frame)
vk_script:   dd 0                             ; bit 0: scripted mouse seen, bit 1: scripted keys
g_vk_input:  dd 0                             ; set by any input for the guest (host/b2r.asm
                                              ; pace)
g_kb_head:   dd 0                             ; the key ring: the consumer's index
g_kb_tail:   dd 0                             ; and the window's (equal: empty)
g_ms_rdx:    dd 0                             ; raw mouse motion not yet taken (sys/mouse.asm
g_ms_rdy:    dd 0                             ; takes it with xchg; the window adds with lock add)
captured:    dd 0                             ; a window (cap_win) has the mouse and keyboard (UI
                                              ; thread)
ui_btn:      dd 0                             ; the mouse's buttons (L 1, M 2, R 4)
g_scr_press: dd 0                             ; those that the guest has down, also while the
                                              ; host's cursor is out of the window, and << 3 a
                                              ; count of presses: the same number, the same press
                                              ; of the same buttons (any thread reads it)
out_sum:     dd 0                             ; the mouse's counts past the edge so far (push_out)
left_btn:    dd 0                             ; the host's cursor was let out with these buttons
                                              ; held (scr_leave; 0: it wasn't),
kept_btn:    dd 0                             ; and the guest still has these down (scr_keep)
g_host_cursor: dd 1                           ; 0: --raw-mouse (host/b2r.asm)
g_ms_host:   dd 0                             ; 1: captured with the host's cursor (sys/mouse.asm)
g_ms_hpos:   dd 0                             ; the place the host's cursor is at (screen.inc)
g_ms_warp:   dd 0                             ; sys/mouse.asm: the place to put it (bit 31: asked)
g_ms_hot:    dd 0                             ; sys/mouse.asm: the guest's hot spot, x | y << 16
g_ms_hot_ok: dd 0                             ;   1 the kernel's, 2 measured, 0 none yet
g_ms_noptr:  dd 0                             ; sys/mouse.asm: IRIX's pointer not found (cur_tick)
g_ms_fb:     dd 0                             ; 1: the capture on raw motion for want of IRIX's
                                              ; pointer (cur_raw), sys/mouse.asm looking for it
g_ms_found:  dd 0                             ; sys/mouse.asm: the place it is at, found then (bit
                                              ; 31: found; cur_tick takes it)
g_ms_wseq:   dd 0                             ; g_ms_warp's moves made (cur_tick counts them)
g_ms_bx:     dd 0                             ; sys/mouse.asm: the guest's pointer's bounds, min |
g_ms_by:     dd 0                             ;   max << 16 (0: none yet), x and y, and the pipe
g_ms_pipe:   dd 0                             ;   whose display it is on
g_ms_wall:   dd 0                             ; sys/mouse.asm: 1: X keeps it to that display now
bc_x:        dd 0                             ; the bounds the host's cursor is clipped to now
bc_y:        dd 0                             ; (on bc_pipe's display)
bc_pipe:     dd 0
bc_wall:     dd 0                             ; (and g_ms_wall then)
g_cur_hosted: dd 0                            ; 1: Windows draws the cursor (disp_update)
g_cur_blank: dd 0                             ; 1: the guest's cursor shows nothing, no glyph or one
                                              ; of no pixels (cur_build): sys/mouse.asm's relative
                                              ; mode, by the raw motion (SGIQuake full screen)
hc_seq:      dd -1                            ; g_cur_seq, g_ms_hot and _ok the host's cursor was
hc_hot:      dd 0                             ; built from (cur_build)
hc_ok:       dd 0
hc_on:       dd 0                             ; 1: hcur is the guest's glyph
hc_hs:       dd 0                             ; its hot spot, x | y << 16,
hc_zoom:     dd 1                             ; how many of its pixels, a side, one of the glyph's is,
hc_clip:     dq 0                             ; and its pixels inside the picture (cur_clip)
kb_ctrl:     dd 0                             ; Ctrl / Alt held, another key pressed since both
kb_alt:      dd 0                             ; were up (Ctrl+Alt with nothing else releases)
kb_other:    dd 0
kb_combo:    dd 0                             ; 1: Ctrl+Alt have just released the capture and are
                                              ; still held, for all Windows knows of it (.key)
full_keys:   dd 0                             ; the keys of Ctrl+Alt+Enter still held (KEYS_*), after
                                              ; which the capture is to begin again
put_x:       dd 0                             ; where B2R last put the host's cursor in put_win's
put_y:       dd 0                             ; client area, and the place that was meant (cur_put)
put_at:      dd 0
lay_how:     dd LAY_SIDE                      ; the layout (scr_layout): how the displays lie,
lay_x:       dd 0                             ;   (LAY_AT) where each one's corner is from the one
lay_y:       dd 0                             ;   before's,
lay_swap:    dd 0                             ;   1: the other way about,
lay_wins:    dd LAY_ONE                       ;   and in which windows
docked:      dd 0                             ; the windows docked together, a bit each: none, or
                                              ;   two or more, each at its dock_x, dock_y from the
                                              ;   others (dock_mark)
dock_busy:   dd 0                             ; 1: one being moved, minimised or restored as the
                                              ; other one is
drag_x:      dd 0                             ; where the cursor holds a window being dragged
drag_y:      dd 0
init_bad:    dd 0                             ; screen_init: a pipe's vk_pipe failed
ui_made:     dd 0                             ; 1: ui_thread has made the windows
g_nwindows:  dd 0                             ; how many windows (scr_place)
g_scr_home:  dd 0                             ; 1: the machine is the interface's (b2r --home; the
                                              ; header): set before screen_init
host_front:  dd 0                             ; 1: that one's window is the active one (WM_SCR_FRONT)
free_keys:   dd 0                             ; Ctrl and Alt have ended the capture there, and are
                                              ; still held (KEYS_*): the interface is told after that
align 8
host_in:     dq 0                             ; the interface's window that the window lies in, also
host_at:     dq 0                             ; while it fills the screen; and where there, as
                                              ; WM_SCR_HOST says it.  0: in none

; What each pipe has of its own: where its display is, and (a window of two displays) how it swaps
PIPE_STATE screen
scr_win:     resq 1                             ; the window its display is in (0: none yet),
scr_x:       resd 1                             ; and where in its client area
scr_y:       resd 1
scr_lx:      resd 1                             ; where it is in the layout, whichever the windows
scr_ly:      resd 1
scr_busy:    resq 1                             ; QPC: until then, a pipe swapping at every refresh
scr_swapped: resq 1                             ; QPC: its last swap's present (scr_gate)
scr_asked:   resd 1                             ; 1: a present scr_due asked for, not made yet
PIPE_STATE_END

section .bss
alignb 16
g_windows:   resb PIPES_MAX * win_t_size        ; the windows (screen.inc)
pl_at:       resd PIPES_MAX * 2                 ; scr_place's: each pipe's display's x and y in the
pl_win:      resd PIPES_MAX * 4                 ; layout, and what each window has in it
g_ms_ring:   resd MS_RING                       ; mouse events: a place (screen.inc) and buttons
                                                ; << 24 (L 1, M 2, R 4)
g_kb_ring:   resb KB_RING                      ; keyboard codes, bit 7 = upstroke (sys/kbd.asm)
alignb 8                                        ; (RegisterRawInputDevices fails on a rawbuf
                                                ; that isn't)
hinst:       resq 1
kbhook:      resq 1                             ; the low-level keyboard hook while captured
rawbuf:      resb 64                            ; one RAWINPUT
crect:       resd 4                             ; the picture on the screen (ClipCursor)
hcur:        resq 1                             ; the host's cursor made from the guest's (or 0)
cur_pal:     resd 4                             ; its colours, BGRA (cur_build)
curres_ptr:  array CUR_RES                      ; its resource (cur_build)
kb_down:     resb 128                           ; IRIS key codes the hook sent down (UI thread)
alignb 8
ref_mi:      resb 104                           ; monitor: a MONITORINFOEXW
ref_dm:      resb 220                           ; scr_refresh: a DEVMODEW
alignb 16
r_this:      resd 4                             ; win_rects: RECTs, where a window is and where
r_other:     resd 4                             ; another one is (win_rect)
dock_x:      resd PIPES_MAX                     ; a docked window's corner and size (win_rect's) when
dock_y:      resd PIPES_MAX                     ; they docked: where it is from the others
dock_w:      resd PIPES_MAX                     ; (dock_follow)
dock_h:      resd PIPES_MAX
rect:        resd 4                             ; ui_thread's: a RECT, the class, a message
r_client:    resd 4                             ; win_frame's
r_frame:     resd 4
alignb 8
full_was:    resb PIPES_MAX * 48                ; win_full: each window's WINDOWPLACEMENT before it
put_win:     resq 1                             ; the window the host's cursor was put in (put_x)
wc:          resb 80
msg:         resb 64
ui_ready:    resq 1                             ; event: the windows have been made, or haven't
ui_tid:      resd 1                             ; their thread
             resd 1
cap_win:     resq 1                             ; the window with the mouse and keyboard (captured)
over_win:    resq 1                             ; the window the host's cursor was over (scr_over)
refresh:     resq 1                             ; a refresh, QPC ticks (scr_rate)

section .text

; ── the layout ──────────────────────────────────────────────────────────────────────────────────

; u32 scr_layout(char *words rcx) -> eax = 1, or 0 at a word that isn't one: --layout's words,
; commas between them, in any order (the header).  Before screen_init
scr_layout:
  push rbx
  push rsi
  push rdi
  mov rsi, rcx
.word:
  cmp byte [rsi], '+'                             ; a corner, +X+Y
  je .at
  cmp byte [rsi], '-'
  je .at
  lea rbx, [lay_words]
.try:
  mov rdi, [rbx]
  test rdi, rdi
  jz .no
  xor ecx, ecx
.char:
  mov al, [rdi + rcx]
  test al, al
  jz .whole
  cmp al, [rsi + rcx]
  jne .next
  inc ecx
  jmp .char
.next:
  add rbx, 24
  jmp .try
.whole:                                           ; the word's end, if the argument's is there too
  mov al, [rsi + rcx]
  test al, al
  jz .set
  cmp al, ','
  jne .next
.set:
  add rsi, rcx
  mov rdx, [rbx + 8]
  mov eax, [rbx + 16]
  mov [rdx], eax
.comma:
  cmp byte [rsi], 0
  je .yes
  cmp byte [rsi], ','
  jne .no
  inc rsi
  jmp .word
.at:
  mov dword [lay_how], LAY_AT
  call .number
  mov [lay_x], eax
  call .number
  mov [lay_y], eax
  jmp .comma
.yes:
  mov eax, 1
  jmp .out
.no:
  xor eax, eax
.out:
  pop rdi
  pop rsi
  pop rbx
  ret
.number:                                          ; a sign and digits at rsi -> eax; .no without
  xor eax, eax                                    ; them, or past 65535
  mov dl, [rsi]
  cmp dl, '+'
  je .sign
  cmp dl, '-'
  jne .bad
.sign:
  inc rsi
  movzx ecx, byte [rsi]
  sub ecx, '0'
  cmp ecx, 9
  ja .bad
.digit:
  imul eax, eax, 10
  add eax, ecx
  cmp eax, 65535
  ja .bad
  inc rsi
  movzx ecx, byte [rsi]
  sub ecx, '0'
  cmp ecx, 9
  jbe .digit
  mov ecx, eax
  neg ecx
  cmp dl, '-'
  cmove eax, ecx
  ret
.bad:
  add rsp, 8                                      ; (.number's return)
  jmp .no

; scr_place(): the layout carried out: each pipe's scr_win, scr_x and scr_y (and scr_lx, scr_ly,
; its place in the layout whichever the windows are), and each window's size.  The displays lie in
; turn, pipe 0's first (swap: the last one's), each beside the one before, below it, or at +X+Y
; from its corner.  At the start (screen_init), and again when a display's size changes
; (gfx/vk.asm disp_format, with show_lock held): the window's thread and the CPU side read all this
; meanwhile, so it is worked out apart (pl_at, pl_win) and then stored
scr_place:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov r14d, [lay_how]
  cmp dword [g_scr_home], 0                       ; (the interface has a place for one window)
  je .again
  mov dword [lay_wins], LAY_ONE
.again:                                           ; (r14d: how they lie)
  xor edi, edi                                    ; edi, r12d: where the next one goes, from the
  xor r12d, r12d                                  ; first one's corner
  xor r13d, r13d                                  ; (its turn)
.lay:
  mov eax, r13d
  cmp dword [lay_swap], 0
  je .turn
  mov eax, [g_npipes]                             ; (the other way about)
  sub eax, r13d
  dec eax
.turn:
  lea rcx, [pl_at]
  mov [rcx + rax*8], edi
  mov [rcx + rax*8 + 4], r12d
  lea rbx, [g_pipes]
  mov rbx, [rbx + rax*8]
  cmp r14d, LAY_STACK
  je .stack
  cmp r14d, LAY_AT
  je .at
  add edi, [rbx + PIPE_OFS(g_vof_w)]              ; side by side
  jmp .laid
.stack:
  add r12d, [rbx + PIPE_OFS(g_vof_h)]
  jmp .laid
.at:
  add edi, [lay_x]
  add r12d, [lay_y]
.laid:
  inc r13d
  cmp r13d, [g_npipes]
  jb .lay
  cmp r14d, LAY_AT                                ; one over another?
  jne .corner
  call lay_overlap
  test eax, eax
  jz .corner
  lea rcx, [s_overlap]
  call log_str
  call log_nl
  mov r14d, LAY_SIDE
  jmp .again
.corner:                                          ; their places from the layout's own corner: the
  xor esi, esi                                    ; least x and y of theirs (esi, edi; the first
  xor edi, edi                                    ; one's are 0) taken from each
  xor r13d, r13d
  lea rcx, [pl_at]
.least:
  mov eax, [rcx + r13*8]
  cmp eax, esi
  cmovl esi, eax
  mov eax, [rcx + r13*8 + 4]
  cmp eax, edi
  cmovl edi, eax
  inc r13d
  cmp r13d, [g_npipes]
  jb .least
  mov r12d, 1                                     ; r12d: the windows, one, or one a display
  cmp dword [lay_wins], LAY_ONE
  je .windows
  mov r12d, [g_npipes]
.windows:                                         ; (their sizes, from 0)
  lea rdx, [pl_win]
  xor eax, eax
.zero:
  and qword [rdx + rax*8], 0
  inc eax
  cmp eax, PIPES_MAX * 2
  jb .zero
  xor r13d, r13d
.pipe:                                            ; pipe n's display into window n, or into the one
  lea rax, [g_pipes]
  mov rbx, [rax + r13*8]
  lea rcx, [pl_at]
  mov r8d, [rcx + r13*8]
  sub r8d, esi
  mov r9d, [rcx + r13*8 + 4]
  sub r9d, edi
  mov [rbx + PIPE_OFS(scr_lx)], r8d
  mov [rbx + PIPE_OFS(scr_ly)], r9d
  xor eax, eax
  cmp r12d, 1
  je .put
  mov eax, r13d                                   ; (a window of its own: its corner)
  xor r8d, r8d
  xor r9d, r9d
.put:
  mov [rbx + PIPE_OFS(scr_x)], r8d
  mov [rbx + PIPE_OFS(scr_y)], r9d
  imul ecx, eax, win_t_size
  lea rdx, [g_windows]
  add rdx, rcx
  mov [rbx + PIPE_OFS(scr_win)], rdx
  shl eax, 4                                      ; that window's {width, height, displays, the
  lea rdx, [pl_win]                               ; displays' pixels}
  add rdx, rax
  mov ecx, [rbx + PIPE_OFS(g_vof_w)]
  mov eax, [rbx + PIPE_OFS(g_vof_h)]
  add r8d, ecx
  cmp r8d, [rdx]
  jbe .w
  mov [rdx], r8d
.w:
  add r9d, eax
  cmp r9d, [rdx + 4]
  jbe .h
  mov [rdx + 4], r9d
.h:
  inc dword [rdx + 8]
  imul eax, ecx
  add [rdx + 12], eax
  inc r13d
  cmp r13d, [g_npipes]
  jb .pipe
  mov [g_nwindows], r12d
  lea rdi, [g_windows]
  lea rdx, [pl_win]
.window:
  mov eax, [rdx]
  mov [rdi + win_t.w], eax
  mov ecx, [rdx + 4]
  mov [rdi + win_t.h], ecx
  mov r8d, [rdx + 8]
  mov [rdi + win_t.displays], r8d
  imul eax, ecx
  xor ecx, ecx
  cmp eax, [rdx + 12]
  sete cl
  mov [rdi + win_t.covered], ecx
  add rdi, win_t_size
  add rdx, 16
  dec r12d
  jnz .window
  BACK 40, rbx, rsi, rdi, r12, r13, r14

; u32 lay_overlap() -> eax = 1: a pipe's display is over another's where the layout has them
; (pl_at, their sizes).  Clobbers rcx, rdx, r8 to r11
lay_overlap:
  xor ecx, ecx                                    ; (the one)
  lea r10, [pl_at]
.one:
  lea r8, [g_pipes]
  mov r8, [r8 + rcx*8]
  lea edx, [rcx + 1]                              ; (one after it)
.other:
  cmp edx, [g_npipes]
  jae .next
  lea r9, [g_pipes]
  mov r9, [r9 + rdx*8]
  mov eax, [r10 + rdx*8]                          ; its left past the one's right, or the one's
  sub eax, [r10 + rcx*8]                          ; left past its right: apart
  cmp eax, [r8 + PIPE_OFS(g_vof_w)]
  jge .apart
  neg eax
  cmp eax, [r9 + PIPE_OFS(g_vof_w)]
  jge .apart
  mov eax, [r10 + rdx*8 + 4]                      ; and the same down
  sub eax, [r10 + rcx*8 + 4]
  cmp eax, [r8 + PIPE_OFS(g_vof_h)]
  jge .apart
  neg eax
  cmp eax, [r9 + PIPE_OFS(g_vof_h)]
  jge .apart
  mov eax, 1
  ret
.apart:
  inc edx
  jmp .other
.next:
  inc ecx
  cmp ecx, [g_npipes]
  jb .one
  xor eax, eax
  ret

; scr_sized(): the pipe's display has another size (gfx/vk.asm disp_format, after scr_place): its
; window's thread is told (WM_SCR_SIZE).  Any thread
scr_sized:
  mov rcx, [scr_win]
  test rcx, rcx
  jz .ret
  mov rcx, [rcx + win_t.hwnd]
  test rcx, rcx                                   ; (no window: a batch run)
  jz .ret
  sub rsp, 40
  mov edx, WM_SCR_SIZE
  xor r8d, r8d
  xor r9d, r9d
  call PostMessageA
  add rsp, 40
.ret:
  ret

; ── the picture in the window ───────────────────────────────────────────────────────────────────

; scr_fit(rbx = a window, ecx = width, edx = height: its client area's, or those of an image shown
; there) -> eax = x, edx = y, r8d = width, r9d = height: where in that the window's picture goes
; (its displays at their places, win_t.w x win_t.h): in the middle, its shape kept, and as large as
; there is room for.  But it is sharp only at a whole multiple of its own size (each pixel of the
; guest's as large as any other); so where the room is little more than one takes, it is that one,
; with black around it: up to a 50th more, and up to a 5th in a window that is maximised or fills the
; screen (win_t.big), whose size is the screen's and nobody's choice (1280 x 1024 on 1920 x 1080 is
; 1:1).  Any thread's; clobbers rcx, r10 and r11
scr_fit:
  mov r10d, [rbx + win_t.w]
  mov r11d, [rbx + win_t.h]
  cmp ecx, r10d
  jne .scale
  cmp edx, r11d
  jne .scale
  xor eax, eax                                    ; (1:1, the whole of it)
  xor edx, edx
  mov r8d, r10d
  mov r9d, r11d
  ret
.scale:
  push rsi
  push rdi
  mov esi, ecx                                    ; the room
  mov edi, edx
  mov eax, ecx                                    ; which of its sides is the tight one?
  imul rax, r11
  mov ecx, edx
  imul rcx, r10
  cmp rax, rcx
  ja .high
  mov r8d, esi                                    ; as wide as the room, and so high (rounded)
  mov ecx, r10d
  shr ecx, 1
  add rax, rcx
  xor edx, edx
  div r10
  mov r9d, eax
  jmp .whole
.high:
  mov r9d, edi                                    ; as high as the room, and so wide
  mov rax, rcx
  mov ecx, r11d
  shr ecx, 1
  add rax, rcx
  xor edx, edx
  div r11
  mov r8d, eax
.whole:
  mov eax, esi                                    ; the largest whole multiple there is room for
  xor edx, edx
  div r10d
  mov ecx, eax
  mov eax, edi
  xor edx, edx
  div r11d
  cmp eax, ecx
  cmova eax, ecx
  test eax, eax
  jz .place                                       ; (none: the picture is made smaller)
  imul r10d, eax
  imul r11d, eax
  mov ecx, 50
  mov eax, 5
  cmp dword [rbx + win_t.big], 0
  cmovne ecx, eax
  mov eax, r8d
  sub eax, r10d
  imul eax, ecx
  cmp eax, r10d
  jg .place
  mov r8d, r10d
  mov r9d, r11d
.place:
  mov eax, 1                                      ; (a client area of next to nothing)
  test r8d, r8d
  cmovz r8d, eax
  test r9d, r9d
  cmovz r9d, eax
  mov eax, esi
  sub eax, r8d
  sar eax, 1
  mov edx, edi
  sub edx, r9d
  sar edx, 1
  pop rdi
  pop rsi
  ret

; pic_in(rcx = a window, eax = x, edx = y in its client area, the host's pixels, signed) -> eax, edx:
; the pixel of its picture there, the guest's (win_t.w x win_t.h), or how far outside it that is.
; The one at the middle of the host's; but at the picture's edges the last ones, whatever the scale, so
; that the guest's pointer can be put on its display's own edges.  Any thread's; keeps every other
; register
pic_in:
  push rbx
  push rcx
  push rsi
  push rdi
  push r8
  push r9
  push r10
  push r11
  mov rbx, rcx
  mov esi, eax
  mov edi, edx
  mov ecx, [rbx + win_t.cw]
  mov edx, [rbx + win_t.ch]
  call scr_fit
  sub esi, eax                                    ; from the picture's corner
  sub edi, edx
  mov eax, esi
  mov r10d, [rbx + win_t.w]
  call .one
  mov esi, eax
  mov eax, edi
  mov r8d, r9d
  mov r10d, [rbx + win_t.h]
  call .one
  mov edx, eax
  mov eax, esi
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdi
  pop rsi
  pop rcx
  pop rbx
  ret
.one:                                             ; eax, of 0 .. r8d - 1, is which of 0 .. r10d - 1?
  test eax, eax
  jle .ret
  lea ecx, [r8 - 1]
  cmp eax, ecx
  jge .last
  lea eax, [rax*2 + 1]                            ; (eax + 1/2) * r10d / r8d
  imul rax, r10
  lea rcx, [r8*2]
  xor edx, edx
  div rcx
.ret:
  ret
.last:
  sub eax, ecx
  lea eax, [rax + r10 - 1]
  ret

; pic_out(rcx = a window, eax = x, edx = y in its picture, the guest's pixels) -> eax, edx: the
; host's pixel at the middle of that one, in its client area.  Keeps every other register
pic_out:
  push rbx
  push rcx
  push rsi
  push rdi
  push r8
  push r9
  push r10
  push r11
  sub rsp, 24
  mov rbx, rcx
  mov esi, eax
  mov edi, edx
  mov ecx, [rbx + win_t.cw]
  mov edx, [rbx + win_t.ch]
  call scr_fit
  mov [rsp], eax
  mov [rsp + 4], edx
  mov eax, esi
  mov r10d, [rbx + win_t.w]
  call to_host
  add eax, [rsp]
  mov esi, eax
  mov eax, edi
  mov r8d, r9d
  mov r10d, [rbx + win_t.h]
  call to_host
  add eax, [rsp + 4]
  mov edx, eax
  mov eax, esi
  add rsp, 24
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdi
  pop rsi
  pop rcx
  pop rbx
  ret

; to_host(eax = a pixel of the guest's, of 0 .. r10d - 1, r8d = how many of the host's they are) ->
; eax = the host's at its middle.  Clobbers rcx, rdx
to_host:
  lea eax, [rax*2 + 1]                            ; (eax + 1/2) * r8d / r10d
  imul rax, r8
  lea rcx, [r10*2]
  xor edx, edx
  div rcx
  ret

; scr_at(rcx = a window, eax = x, edx = y in its client area, the host's pixels, signed) -> eax = the
; place there (scr_hit).  A picture made smaller has fewer pixels than the guest's display, so two
; things go by the guest's: where B2R itself has put the host's cursor (cur_put) it is the place that
; was meant, which may have no pixel of its own; and where the cursor is kept to the bounds of the
; guest's pointer (cur_bounds), whose last pixel may show one past them too, it is a place inside.  The
; window's thread; clobbers what scr_hit does
scr_at:
  cmp rcx, [put_win]
  jne .look
  cmp eax, [put_x]
  jne .look
  cmp edx, [put_y]
  jne .look
  mov eax, [put_at]
  ret
.look:
  call pic_in
  call scr_hit
  cmp dword [bc_x], 0                             ; (none in force)
  je .ret
  mov edx, eax
  shr edx, PLACE_PIPE
  cmp edx, [bc_pipe]
  jne .ret
  push r8
  mov r8d, eax
  and r8d, 0xfff
  mov edx, [bc_x]
  call .between
  mov r10d, r8d
  mov r8d, eax
  shr r8d, PLACE_Y
  and r8d, 0xfff
  mov edx, [bc_y]
  call .between
  shl r8d, PLACE_Y
  or r10d, r8d
  and eax, ~0xffffff
  or eax, r10d
  pop r8
.ret:
  ret
.between:                                         ; r8d, no less than dx and no more than edx >> 16
  movzx r9d, dx
  cmp r8d, r9d
  cmovb r8d, r9d
  shr edx, 16
  cmp r8d, edx
  cmova r8d, edx
  ret

; scr_hit(rcx = a window, eax = x, edx = y in its picture, the guest's pixels, signed) -> eax = the
; place (screen.inc): of the display there, or the one nearest, the pixel nearest.  Clobbers rdx,
; r9, r10
scr_hit:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  mov esi, eax
  mov edi, edx
  or r9d, -1                                      ; the nearest's distance so far,
  xor r14d, r14d                                  ; and its place
  xor r10d, r10d
.pipe:
  lea rdx, [g_pipes]
  mov rdx, [rdx + r10*8]
  cmp [rdx + PIPE_OFS(scr_win)], rcx
  jne .next
  xor r13d, r13d                                  ; its distance
  mov ebx, edi
  sub ebx, [rdx + PIPE_OFS(scr_y)]
  mov r12d, [rdx + PIPE_OFS(g_vof_h)]
  call .inside
  mov eax, ebx
  shl eax, PLACE_Y
  mov ebx, esi
  sub ebx, [rdx + PIPE_OFS(scr_x)]
  mov r12d, [rdx + PIPE_OFS(g_vof_w)]
  call .inside
  or eax, ebx
  mov ebx, r10d
  shl ebx, PLACE_PIPE
  or eax, ebx
  cmp r13d, r9d
  jae .next
  mov r9d, r13d
  mov r14d, eax
.next:
  inc r10d
  cmp r10d, [g_npipes]
  jb .pipe
  mov eax, r14d
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.inside:                                          ; ebx to 0 .. r12d - 1, r13d + how far that was
  test ebx, ebx
  jns .below
  sub r13d, ebx
  xor ebx, ebx
  ret
.below:
  dec r12d
  cmp ebx, r12d
  jle .ret
  add r13d, ebx
  sub r13d, r12d
  mov ebx, r12d
.ret:
  ret

; eax = scr_spot(rcx = a window's handle, eax = x, edx = y in its client area, signed): the place there,
; as scr_hit's.  (Any thread)
scr_spot:
  push rax
  call win_of
  mov rcx, rax
  pop rax
  call pic_in
  jmp scr_hit

; scr_point(eax = a place) -> rax = the window it is in, ecx = x and edx = y in the client area, the
; host's pixels.  Clobbers r8
scr_point:
  mov edx, eax
  shr edx, PLACE_PIPE
  and edx, 15                                     ; (bit 31 says there is an event)
  cmp edx, PIPES_MAX
  jb .pipe
  xor edx, edx
.pipe:
  lea rcx, [g_pipes]
  mov r8, [rcx + rdx*8]
  test r8, r8
  cmovz r8, [rcx]
  mov ecx, eax
  and ecx, 0xfff
  add ecx, [r8 + PIPE_OFS(scr_x)]
  mov edx, eax
  shr edx, PLACE_Y
  and edx, 0xfff
  add edx, [r8 + PIPE_OFS(scr_y)]
  mov r8, [r8 + PIPE_OFS(scr_win)]
  mov eax, ecx
  mov rcx, r8
  call pic_out
  mov ecx, eax
  mov rax, r8
  ret

; u32 scr_want(rcx = a window's handle, rdx = u32 want[PIPES_MAX], r8d = 1: as if it filled the screen
; it is on, else as it is) -> eax: in want[pipe] the size, w | h << 16, that IRIX's desktop on that pipe
; would have to have to fill its part of the window; 0 for a pipe whose display isn't in it.  eax says
; how good that is:
;   1   a pixel of the guest's for each of the host's
;   K   (from 2 on) one for every K x K of them, as the pipe's raster managers have no room for more
;       (gfx/vof.asm vof_room): as sharp, and WANT_MINW x WANT_MINH or more is left
;   0   the largest one of the window's shape that there is room for: neither of those will do
; None is smaller than DESK_MINW x DESK_MINH.  Any thread
scr_want:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  push rbp
  sub rsp, 88
  mov rdi, rdx
  mov esi, r8d
  call win_of
  mov rbx, rax
  xor eax, eax
  mov r12d, PIPES_MAX
.zero:
  mov [rdi + r12*4 - 4], eax
  dec r12d
  jnz .zero
  test rbx, rbx
  jz .out
  mov eax, [rbx + win_t.cw]                       ; [rsp + 72] and [rsp + 76]: the room
  mov [rsp + 72], eax
  mov eax, [rbx + win_t.ch]
  mov [rsp + 76], eax
  test esi, esi
  jz .room
  mov rcx, [rbx + win_t.hwnd]                     ; (not monitor: the window's thread has ref_mi)
  mov edx, 2                                      ; MONITOR_DEFAULTTONEAREST
  call MonitorFromWindow
  test rax, rax
  jz .room
  mov rcx, rax
  lea rdx, [rsp + 32]
  mov dword [rdx], 40                             ; a MONITORINFO: the screen at 4
  call GetMonitorInfoW
  test eax, eax
  jz .room
  mov eax, [rsp + 32 + 12]
  sub eax, [rsp + 32 + 4]
  mov [rsp + 72], eax
  mov eax, [rsp + 32 + 16]
  sub eax, [rsp + 32 + 8]
  mov [rsp + 76], eax
.room:
  mov r15d, -1                                    ; r15d: the answer so far
  xor r12d, r12d
.pipe:
  lea rax, [g_pipes]
  mov rbp, [rax + r12*8]
  cmp [scr_win], rbx
  jne .next
  mov eax, [g_vof_w]                              ; esi, r13d: its display's part of the room
  mov ecx, [rsp + 72]
  mov r8d, [rbx + win_t.w]
  call .share
  mov esi, eax
  mov eax, [g_vof_h]
  mov ecx, [rsp + 76]
  mov r8d, [rbx + win_t.h]
  call .share
  mov r13d, eax
  xor r14d, r14d
.part:                                            ; that, a half of it, a third ...
  inc r14d
  mov eax, esi
  xor edx, edx
  div r14d
  mov ecx, eax
  mov eax, r13d
  xor edx, edx
  div r14d
  mov edx, eax
  cmp r14d, 1
  je .whole
  cmp ecx, WANT_MINW
  jb .shape
  cmp edx, WANT_MINH
  jb .shape
.whole:
  call .fits
  jz .part
  mov eax, r13d                                   ; (made larger, a small window's: not that)
  shl eax, 16
  or eax, esi
  cmp r14d, 1
  jne .found
  cmp eax, [rdi + r12*4]
  je .found
  xor r14d, r14d
  jmp .found
.shape:                                           ; as wide as there is room for, so high
  xor r14d, r14d
  mov [rsp + 80], esi
.try:
  mov eax, [rsp + 80]
  mov ecx, eax
  imul rax, r13
  mov edx, esi
  shr edx, 1
  add rax, rdx
  xor edx, edx
  div rsi
  mov edx, eax
  call .fits
  jnz .found
  dec dword [rsp + 80]
  cmp dword [rsp + 80], DESK_MINW
  jae .try
  mov dword [rdi + r12*4], DESK_MINW | DESK_MINH << 16
.found:
  cmp r15d, -1
  je .first
  cmp r15d, r14d
  je .next
  xor r14d, r14d                                  ; (displays that differ)
.first:
  mov r15d, r14d
.next:
  inc r12d
  cmp r12d, [g_npipes]
  jb .pipe
  mov eax, r15d
.out:
  add rsp, 88
  pop rbp
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.share:                                           ; eax * ecx / r8d, rounded
  imul rax, rcx
  mov ecx, r8d
  shr ecx, 1
  add rax, rcx
  xor edx, edx
  div r8
  ret
.fits:                                            ; ecx x edx, or the smallest desktop there is, in
  mov eax, DESK_MINW                              ; want; ZF: there is no room for it
  cmp ecx, eax
  cmovb ecx, eax
  mov eax, DESK_MINH
  cmp edx, eax
  cmovb edx, eax
  mov eax, edx
  shl eax, 16
  or eax, ecx
  mov [rdi + r12*4], eax
  sub rsp, 40
  call vof_room
  add rsp, 40
  test eax, eax
  ret

; u32 screen_init() -> eax = 0, or 1 (the log says why): the displays on the host's screen: the
; layout, the windows, Vulkan, and what each pipe draws with.  Once, when the pipes' video formats
; and RM counts are settled (sys/mpg.asm mpg_init; gfxview --vof, --rms)
screen_init:
  push rbx
  sub rsp, 32
  call scr_place
  cmp dword [g_vk_nowin], 0
  jne .vulkan
  mov rcx, -4                                     ; DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
  call SetProcessDpiAwarenessContext
  xor ecx, ecx
  call GetModuleHandleA
  mov [hinst], rax
  xor ecx, ecx                                    ; the windows, on a thread of their own
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [ui_ready], rax
  lea rcx, [ui_thread]
  xor edx, edx
  xor r8d, r8d                                    ; (the default stack)
  call os_thread
  test rax, rax
  jz .no_window
  mov rcx, [ui_ready]
  mov edx, -1                                     ; INFINITE
  call WaitForSingleObject
  cmp dword [ui_made], 0
  je .no_window
.vulkan:
  cmp dword [g_vk_none], 0                        ; --no-display: what is drawn goes nowhere
  je .device
  EACH_PIPE vt_none
  xor eax, eax
  jmp .out
.device:
  call vk_init
  test eax, eax
  jnz .out
  mov [init_bad], eax
  EACH_PIPE .pipe
  mov eax, [init_bad]
  jmp .out
.no_window:
  lea rcx, [s_nowindow]
  call log_str
  call log_nl
  mov eax, 1
.out:
  BACK 32, rbx
.pipe:
  sub rsp, 40
  call vk_pipe
  or [init_bad], eax
  add rsp, 40
  ret

; u32 scr_pump(): 1 = a window was closed (their messages are the UI thread's)
scr_pump:
  mov eax, [g_vk_closed]
  ret

; ── when a window of two displays is presented (the header) ─────────────────────────────────────

; scr_rate(ecx = Hz): the refresh rate presents are paced by (host/b2r.asm gfx_rates)
scr_rate:
  push rbx
  sub rsp, 48
  mov ebx, ecx
  lea rcx, [rsp + 32]
  call QueryPerformanceFrequency
  mov rax, [rsp + 32]
  xor edx, edx
  div rbx
  mov [refresh], rax
  BACK 48, rbx

; scr_ready(rbx = a window of more displays, esi = what is new in it, win_t.fresh's bits) -> eax =
; 1: it is time to present it, r9 = QPC now.  Time is, when anything at all is new:
;   - no guest has swapped: a refresh after its last present (X's drawing, the cursor);
;   - one has: 3/4 of a refresh after the last present that showed a swap (a little under one, so
;     that a present a little early doesn't put the next off: host/b2r.asm gfx_tick), but 5/4
;     while another pipe swaps at every refresh (scr_busy) and hasn't yet: its swap is about to
;     come, and then one present shows them both.
; Clobbers the volatile registers.
scr_ready:
  sub rsp, 40
  xor eax, eax
  test esi, esi
  jz .out
  lea rcx, [rsp + 32]
  call QueryPerformanceCounter
  mov r9, [rsp + 32]
  mov r10, [refresh]
  mov rdx, r9
  test esi, SHOW_SWAPS
  jnz .swapped
  sub rdx, [rbx + win_t.last]
  cmp rdx, r10
  jmp .say
.swapped:
  mov r8, r10
  shr r8, 2
  lea r11, [r8 + r8*2]                            ; 3/4 of a refresh
  xor ecx, ecx
.pipe:
  lea rax, [g_pipes]
  mov rax, [rax + rcx*8]
  cmp [rax + PIPE_OFS(scr_win)], rbx
  jne .next
  cmp [rax + PIPE_OFS(scr_busy)], r9
  jbe .next
  lea eax, [rcx*2 + 1]                            ; (its SHOW_SWAP)
  bt esi, eax
  jc .next
  lea r11, [r8 + r10]                             ; 5/4
.next:
  inc ecx
  cmp ecx, [g_npipes]
  jb .pipe
  sub rdx, [rbx + win_t.last_swap]
  cmp rdx, r11
.say:
  setae al
  movzx eax, al
.out:
  add rsp, 40
  ret

; u32 scr_gate(u32 flags ecx) -> eax = 1: the window the pipe's display is in is to be presented
; now; 0: later.  flags: the pipe's own display's part, SHOW_NEW and SHOW_SWAP, or 0 (scr_due).
; The caller (gfx/vk.asm win_show, which has the windows to itself then) presents it if so; if not,
; it leaves the flags in win_t.fresh once the display is up to date
scr_gate:
  mov rax, [scr_win]
  cmp dword [rax + win_t.displays], 1
  ja .shared
  mov eax, 1                                      ; (its own window: always)
  ret
.shared:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rax
  mov esi, ecx
  test esi, SHOW_SWAP
  jz .flags
  lea rcx, [rsp + 32]                             ; a swap: two within 3/2 of a refresh, and the
  call QueryPerformanceCounter                    ; pipe swaps at every refresh, until none has
  mov rax, [rsp + 32]                             ; come for that long
  mov rdx, rax
  sub rdx, [scr_swapped]
  mov [scr_swapped], rax
  mov rcx, [refresh]
  shr rcx, 1
  add rcx, [refresh]
  xor r8d, r8d
  add rax, rcx
  cmp rdx, rcx
  cmova rax, r8
  mov [scr_busy], rax
.flags:
  mov ecx, [g_pipe_no]
  add ecx, ecx
  shl esi, cl
  or esi, [rbx + win_t.fresh]
  call scr_ready
  test eax, eax
  jz .out
  mov [rbx + win_t.last], r9
  test esi, SHOW_SWAPS
  jz .out
  mov [rbx + win_t.last_swap], r9
.out:
  BACK 40, rbx, rsi

; scr_due(): (each of the pipe's looks: host/b2r.asm gfx_frame) the window the pipe's display is
; in presented, if a display in it, this pipe's or another's, has been brought up to date with
; no present yet to show it, and it is time.  (Nothing while one asked for here hasn't been made:
; gfx/vk.asm vk_show, on the Vulkan thread.)
scr_due:
  mov rax, [scr_win]
  test rax, rax
  jz .ret                                         ; (no window yet)
  cmp dword [rax + win_t.fresh], 0
  je .ret
  cmp dword [scr_asked], 0
  jne .ret
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rax
  mov esi, [rax + win_t.fresh]
  call scr_ready
  test eax, eax
  jz .out
  mov dword [scr_asked], 1
  call vk_show
.out:
  add rsp, 40
  pop rsi
  pop rbx
.ret:
  ret

; ── the windows ─────────────────────────────────────────────────────────────────────────────────

; win_of(rcx = a window's handle, not 0) -> rax = its win_t, or 0.  Keeps the rest
win_of:
  lea rax, [g_windows]
%rep PIPES_MAX                                    ; (those not made have 0)
  cmp [rax + win_t.hwnd], rcx
  je .ret
  add rax, win_t_size
%endrep
  xor eax, eax
.ret:
  ret

; win_title(rbx = a window, edx = 1: it has the mouse and keyboard): its title
win_title:
  sub rsp, 40
  cmp dword [g_nwindows], 1
  je .set
  lea rax, [g_windows]                            ; (a window a display: its pipe's)
.which:
  add edx, 2
  cmp rbx, rax
  je .set
  add rax, win_t_size
  jmp .which
.set:
  lea rax, [titles]
  mov rdx, [rax + rdx*8]
  mov rcx, [rbx + win_t.hwnd]
  call SetWindowTextA
  add rsp, 40
  ret

; u32 scr_refresh() -> eax: the refresh rate, in Hz, of the monitor the window is on (the first
; window, most of it: MONITOR_DEFAULTTONEAREST), as the Windows desktop runs it:
; EnumDisplaySettingsW's current mode, dmDisplayFrequency.  Whole Hz (Windows rounds a 59.94 Hz
; mode down to 59).  0 without a window or when Windows doesn't say (it reads 0 or 1 for "the
; hardware's default").  Asked once, after screen_init (host/b2r.asm caps it); the window moved
; to another monitor later isn't noticed.
scr_refresh:
  sub rsp, 40
  mov rcx, [g_windows + win_t.hwnd]
  test rcx, rcx
  jz .none
  call monitor
  test eax, eax
  jz .none
  lea rcx, [ref_mi + 40]                          ; the monitor's device, \\.\DISPLAYn
  mov edx, -1                                     ; ENUM_CURRENT_SETTINGS
  lea r8, [ref_dm]
  mov word [r8 + 68], 220                         ; dmSize: DEVMODEW
  mov word [r8 + 70], 0                           ; dmDriverExtra
  call EnumDisplaySettingsW
  test eax, eax
  jz .none
  mov eax, [ref_dm + 184]                         ; dmDisplayFrequency
  jmp .out
.none:
  xor eax, eax
.out:
  add rsp, 40
  ret

; monitor(rcx = a window's handle) -> eax = 1: the monitor it is on in ref_mi (a MONITORINFOEXW:
; the work area at 20, the device at 40); 0: Windows doesn't say
monitor:
  sub rsp, 40
  mov edx, 2                                      ; MONITOR_DEFAULTTONEAREST
  call MonitorFromWindow
  test rax, rax
  jz .out
  mov rcx, rax
  lea rdx, [ref_mi]
  mov dword [rdx], 104                            ; cbSize: MONITORINFOEXW (szDevice at 40)
  call GetMonitorInfoW
.out:
  add rsp, 40
  ret

; win_make(rbx = a window, esi = its number) -> rax = its handle, or 0: it is made, with its menu, and not
; shown yet (the windows' thread)
win_make:
  sub rsp, 104
  and dword [rect], 0                             ; the client area: the displays in it
  and dword [rect + 4], 0
  mov eax, [rbx + win_t.w]
  mov [rect + 8], eax
  mov eax, [rbx + win_t.h]
  mov [rect + 12], eax
  lea rcx, [rect]
  mov edx, WS_STYLE
  xor r8d, r8d
  call AdjustWindowRect
  xor ecx, ecx                                    ; exstyle
  cmp qword [g_scr_drop], 0
  je .quiet
  mov ecx, 0x10                                   ; WS_EX_ACCEPTFILES: files can be dropped on it
.quiet:
  cmp dword [g_vk_quiet], 0
  je .home
  or ecx, 0x08000000                              ; WS_EX_NOACTIVATE (g_vk_quiet)
.home:
  cmp dword [g_scr_home], 0
  je .exstyle
  or ecx, 4                                       ; WS_EX_NOPARENTNOTIFY: a click in it isn't told to
.exstyle:                                         ; the window that it lies in
  lea rdx, [s_class]
  lea r8, [s_title]
  mov r9d, WS_STYLE
  mov dword [rsp + 32], CW_USEDEFAULT
  mov dword [rsp + 40], CW_USEDEFAULT
  mov eax, [rect + 8]
  sub eax, [rect]
  mov [rsp + 48], rax
  mov eax, [rect + 12]
  sub eax, [rect + 4]
  mov [rsp + 56], rax
  mov qword [rsp + 64], 0
  mov qword [rsp + 72], 0
  mov rax, [hinst]
  mov [rsp + 80], rax
  mov qword [rsp + 88], 0
  call CreateWindowExA
  mov [rbx + win_t.hwnd], rax
  test rax, rax
  jz .out
  call win_frame                                  ; its client area, as Windows made it, and its
  mov eax, [r_client + 8]                         ; picture (from here on: WM_SIZE, WM_SCR_SIZE)
  mov [rbx + win_t.cw], eax
  mov eax, [r_client + 12]
  mov [rbx + win_t.ch], eax
  call pic_known
  xor edx, edx
  call win_title
  call win_menu
  mov rax, [g_scr_menu]
  test rax, rax
  jz .made
  mov rcx, [rbx + win_t.hwnd]
  mov edx, esi
  call rax
.made:
  mov rax, [rbx + win_t.hwnd]
.out:
  add rsp, 104
  ret

; win_appear(rbx = a window, made and placed): it is shown (the windows' thread)
win_appear:
  sub rsp, 72
  mov rcx, [rbx + win_t.hwnd]
  mov edx, SW_SHOW
  cmp dword [g_vk_quiet], 0
  je .shown
  mov edx, SW_SHOWNOACTIVATE
.shown:
  call ShowWindow
  cmp dword [g_vk_quiet], 0
  je .out
  mov rcx, [rbx + win_t.hwnd]                     ; ... and under every other window
  mov edx, 1                                      ; HWND_BOTTOM
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 0
  mov dword [rsp + 40], 0
  mov dword [rsp + 48], SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE
  call SetWindowPos
.out:
  add rsp, 72
  ret

; raw_mouse() -> eax = 0: Windows won't: the mouse's motion comes to the window (WM_INPUT), or with
; several to the one that has the focus, while it is in front; and in the interface's window, while that
; is (WM_SCR_FRONT): Windows would say that we aren't
raw_mouse:
  sub rsp, 40
  lea rcx, [rawbuf]                               ; RAWINPUTDEVICE: the mouse (page 1, usage 2)
  mov word [rcx], 1
  mov word [rcx + 2], 2
  xor eax, eax
  cmp qword [host_in], 0
  je .flags
  cmp dword [host_front], 0
  je .flags
  mov eax, 0x100                                  ; RIDEV_INPUTSINK
.flags:
  mov [rcx + 4], eax
  mov rax, [g_windows + win_t.hwnd]
  cmp dword [g_nwindows], 1
  je .target
  xor eax, eax
.target:
  mov [rcx + 8], rax
  mov edx, 1
  mov r8d, 16
  call RegisterRawInputDevices
  add rsp, 40
  ret

; DWORD ui_thread(): make the windows, register the raw mouse, signal ui_ready (ui_made: 1 if they
; all were), then pump their messages for the rest of the run
ui_thread:
  push rbx
  push rsi
  sub rsp, 40
  mov rbp, [g_pipes]                              ; (a pipe's block, pipe 0's)
  call GetCurrentThreadId
  mov [ui_tid], eax
  lea rbx, [wc]
  mov dword [rbx], 80                             ; cbSize
  and dword [rbx + 4], 0
  lea rax, [wndproc]
  mov [rbx + 8], rax
  mov rax, [hinst]
  mov [rbx + 24], rax
  xor ecx, ecx
  mov edx, 32512                                  ; IDC_ARROW
  call LoadCursorA
  mov [rbx + 40], rax
  mov rcx, [hinst]
  mov edx, 1                                      ; the program's icon (host/b2r.rc)
  call LoadIconA
  mov [rbx + 32], rax
  lea rax, [s_class]
  mov [rbx + 64], rax
  mov rcx, rbx
  call RegisterClassExA
  lea rbx, [g_windows]
  xor esi, esi
.window:
  call win_make
  test rax, rax
  jz .ready
  add rbx, win_t_size
  inc esi
  cmp esi, [g_nwindows]
  jb .window
  call wins_place
.show:                                            ; (the first one last: the focus is its)
  sub rbx, win_t_size
  cmp dword [g_vk_none], 0                        ; (--no-display: made, for drive.py's mouse and
  jne .next                                       ; keys, and never shown)
  cmp dword [g_scr_home], 0
  jne .unseen
  call win_appear
.next:
  dec esi
  jnz .show
  mov dword [ui_made], 1
  call raw_mouse
  test eax, eax
  jnz .ready
  lea rcx, [s_noraw]                              ; (the log is ours: screen_init waits for
  call log_str                                    ; ui_ready)
  call log_nl
.ready:
  mov rcx, [ui_ready]
  call SetEvent
  cmp dword [ui_made], 0
  jne .loop
  jmp .out
.unseen:                                          ; (until the interface says where it is to lie)
  call win_away
  jmp .next
.loop:
  lea rcx, [msg]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call GetMessageA
  test eax, eax
  jz .out
  cmp eax, -1
  je .out
  cmp qword [msg], 0                              ; (to no window: scr_own's)
  jne .window_msg
  cmp dword [msg + 8], WM_SCR_HOST
  jne .window_msg
  call win_own
  jmp .loop
.window_msg:
  lea rcx, [msg]
  call TranslateMessage
  lea rcx, [msg]
  call DispatchMessageA
  jmp .loop
.out:
  xor eax, eax
  BACK 40, rbx, rsi

; ── in the interface (the header; host/page.inc) ──────────────────────────────────────────────────

; win_away(rbx = the window): it is out of sight, and nothing is presented in it until it is back
; (gfx/vk.asm swap_again)
win_away:
  sub rsp, 40
  call release
  mov dword [rbx + win_t.hidden], 1
  lock or dword [rbx + win_t.stale], STALE_SIZE
  mov rcx, [rbx + win_t.hwnd]
  mov edx, SW_HIDE
  call ShowWindow
  add rsp, 40
  ret

; win_kind(rbx = the window, out of sight, ecx = WS_STYLE, a window of its own; WS_POPUP, one without a
; frame; or WS_CHILD, a part of another; rdx = the window that owns the second kind, or that the third one
; is a part of): it is of that kind
win_kind:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  mov esi, ecx
  mov rdi, rdx
  mov rcx, [rbx + win_t.hwnd]
  mov edx, GWL_STYLE
  call GetWindowLongPtrA
  mov r12d, eax
  mov rcx, [rbx + win_t.hwnd]
  test r12d, WS_CHILD
  jz .nobodys
  xor edx, edx                                    ; (out of the other window first, and then another
  call SetParent                                  ; style: so Windows wants it)
  jmp .style
.nobodys:
  mov edx, GWLP_HWNDPARENT
  xor r8d, r8d
  call SetWindowLongPtrA
.style:
  and r12d, ~(WS_STYLE | WS_POPUP | WS_CHILD)
  or r12d, esi
  mov rcx, [rbx + win_t.hwnd]
  mov edx, GWL_STYLE
  mov r8d, r12d
  call SetWindowLongPtrA
  mov rcx, [rbx + win_t.hwnd]
  mov rdx, rdi
  test esi, WS_CHILD
  jnz .part
  test esi, WS_POPUP
  jz .out
  mov edx, GWLP_HWNDPARENT
  mov r8, rdi
  call SetWindowLongPtrA
  jmp .out
.part:
  call SetParent
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret

; win_put(rbx = the window, a part of another): at its place there (host_at), or out of sight
win_put:
  sub rsp, 72
  mov rax, [host_at]
  movzx r8d, ax                                   ; x, y, width, height, 16 bits each
  shr rax, 16
  movzx r9d, ax
  shr rax, 16
  movzx ecx, ax
  shr eax, 16
  jz .away
  jecxz .away
  mov [rsp + 32], rcx
  mov [rsp + 40], rax
  mov dword [rsp + 48], SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED | SWP_SHOWWINDOW
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx
  call SetWindowPos                               ; (WM_SIZE comes meanwhile: win_sized)
  mov dword [rbx + win_t.hidden], 0
  call redraw
  jmp .out
.away:
  call win_away
.out:
  add rsp, 72
  ret

; win_host(rbx = the window, rcx = the interface's window that it is to lie in, rdx = where there; or
; rcx = 0: in none, rdx = HOST_HIDE: out of sight, HOST_OWN: a window of its own): (WM_SCR_HOST)
win_host:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rcx
  mov rdi, rdx
  cmp rsi, [host_in]
  jne .other
  test rsi, rsi
  jz .none
  mov [host_at], rdi
  cmp dword [rbx + win_t.full], 0                 ; (it fills the screen: that is for later)
  jne .out
  call win_put
  jmp .out
.other:
  call win_away
  and dword [rbx + win_t.full], 0
  mov [host_in], rsi
  mov [host_at], rdi
  mov ecx, WS_STYLE
  xor edx, edx
  test rsi, rsi
  jz .kind
  mov ecx, WS_CHILD | WS_CLIPSIBLINGS
  mov rdx, rsi
.kind:
  call win_kind
  call raw_mouse
  test rsi, rsi
  jz .none
  call win_put
  jmp .out
.none:
  cmp edi, HOST_OWN
  je .own
  call win_away
  jmp .out
.own:
  cmp dword [rbx + win_t.hidden], 0               ; (it is one already)
  je .out
  and dword [rbx + win_t.big], 0
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  sub rsp, 32
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  mov dword [rsp + 48], SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED
  call SetWindowPos
  add rsp, 32
  call pic_known
  call win_auto
  call win_fit
  and dword [rbx + win_t.hidden], 0
  call win_appear
  call redraw
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; host_full(rbx = the window, which lies in the interface's, edx = 1: it fills the screen that one is on;
; 0: it lies there again)
host_full:
  cmp [rbx + win_t.full], edx
  je .ret
  sub rsp, 72
  mov dword [rsp + 64], edx
  mov eax, [full_keys]                            ; (by Ctrl+Alt+Enter in the capture)
  mov [rsp + 68], eax
  test edx, edx
  jnz .hide
  mov rcx, [host_in]                              ; (while this is the active one, it may say which
  call SetForegroundWindow                        ; one is next)
.hide:
  call win_away
  mov eax, [rsp + 64]
  mov [rbx + win_t.full], eax                     ; (before WM_SIZE comes: win_sized)
  mov rdx, [host_in]
  mov ecx, WS_CHILD | WS_CLIPSIBLINGS
  test eax, eax
  jz .back
  mov ecx, WS_POPUP
  call win_kind
  mov rcx, [host_in]
  call monitor
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx                                    ; HWND_TOP
  mov r8d, [ref_mi + 4]                           ; the whole screen
  mov r9d, [ref_mi + 8]
  mov eax, [ref_mi + 12]
  sub eax, r8d
  mov [rsp + 32], rax
  mov eax, [ref_mi + 16]
  sub eax, r9d
  mov [rsp + 40], rax
  mov dword [rsp + 48], SWP_FRAMECHANGED | SWP_SHOWWINDOW
  call SetWindowPos
  mov dword [rbx + win_t.hidden], 0
  mov rcx, [rbx + win_t.hwnd]
  call SetForegroundWindow
  call redraw
  jmp .out
.back:
  call win_kind
  call win_put
  cmp dword [rsp + 68], 0
  je .out
  mov rcx, [rbx + win_t.hwnd]                     ; (that will begin again as those keys are let go: a
  call SetFocus                                   ; window that isn't the active one any more has
  mov eax, [rsp + 68]                             ; forgotten it, and wouldn't hear of them)
  mov [full_keys], eax
.out:
  add rsp, 72
.ret:
  ret

; scr_own(): the interface has gone: the window is one of its own, and in sight (any thread)
scr_own:
  mov ecx, [ui_tid]
  mov edx, WM_SCR_HOST
  xor r8d, r8d
  xor r9d, r9d
  jmp PostThreadMessageA

; win_own(): ... and if the interface's took it along, another one is made in its place (the windows'
; thread)
win_own:
  push rbx
  push rsi
  sub rsp, 40
  lea rbx, [g_windows]
  mov rcx, [rbx + win_t.hwnd]
  call IsWindow
  test eax, eax
  jnz .there
  and dword [rbx + win_t.full], 0
  and qword [host_in], 0
  xor esi, esi
  call win_make
  test rax, rax                                   ; (there is none to be had: host/page.asm asks again)
  jz .out
  call win_away
  lock or dword [rbx + win_t.stale], STALE_LOST
  call raw_mouse
.there:
  xor ecx, ecx
  mov edx, HOST_OWN
  call win_host
.out:
  BACK 40, rbx, rsi

; ── docked windows: those that move as one (the header) ────────────────────────────────────────

; win_index(rbx = a window) -> eax = its number in g_windows (its pipe's, when each display has a
; window of its own).  Keeps the rest
win_index:
  push rcx
  lea rcx, [g_windows]
  xor eax, eax
.find:
  cmp rcx, rbx
  je .found
  add rcx, win_t_size
  inc eax
  jmp .find
.found:
  pop rcx
  ret

; win_rect(rcx = a window, rdx = a RECT): where on the host's screen it is: what is drawn of it.
; That is less than its frame, the rectangle that Windows' own calls have (GetWindowRect,
; SetWindowPos, WM_MOVING): a frame's sides and bottom are invisible but for a line, there for the
; mouse to take hold of (9 pixels each on Ty's host, at 150%: two windows docked by their frames
; were 18 pixels apart, live run dp3)
win_rect:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [rcx + win_t.hwnd]
  mov rsi, rdx
  mov rcx, rbx
  mov edx, 9                                      ; DWMWA_EXTENDED_FRAME_BOUNDS
  mov r8, rsi
  mov r9d, 16
  call DwmGetWindowAttribute
  test eax, eax
  jz .out
  mov rcx, rbx                                    ; (Windows doesn't say: its frame)
  mov rdx, rsi
  call GetWindowRect
.out:
  BACK 40, rbx, rsi

; win_rects(rbx = a window): where it is, in r_this (win_rect)
win_rects:
  sub rsp, 40
  mov rcx, rbx
  lea rdx, [r_this]
  call win_rect
  add rsp, 40
  ret

; win_inset(rcx = a window) -> xmm0: how far inside its frame each edge is, the four numbers to add
; to the frame's RECT for win_rect's
win_inset:
  push rbx
  sub rsp, 64
  mov rbx, rcx
  lea rdx, [rsp + 32]
  call win_rect
  mov rcx, [rbx + win_t.hwnd]
  lea rdx, [rsp + 48]
  call GetWindowRect
  vmovdqu xmm0, [rsp + 32]
  vpsubd xmm0, xmm0, [rsp + 48]
  BACK 64, rbx

; win_move(rcx = a window, r8d = x, r9d = y): its top left corner there (win_rect's)
win_move:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rbx, rcx
  mov esi, r8d
  mov edi, r9d
  call win_inset                                  ; (its frame's, for Windows)
  vmovd eax, xmm0
  sub esi, eax
  vpextrd eax, xmm0, 1
  sub edi, eax
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx
  mov r8d, esi
  mov r9d, edi
  mov dword [rsp + 32], 0
  mov dword [rsp + 40], 0
  mov dword [rsp + 48], SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
  call SetWindowPos
  BACK 64, rbx, rsi, rdi

; wins_place(): (the windows made, none shown yet) each as large as its picture, or as its monitor has
; room for (win_auto); docked ones put edge to edge, as the layout has their displays: each one from
; the one before; and what hangs over the edge of its monitor moved onto it
wins_place:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  lea rbx, [g_windows]
  xor esi, esi
.size:
  call win_auto
  add rbx, win_t_size
  inc esi
  cmp esi, [g_nwindows]
  jb .size
  cmp dword [g_nwindows], 1
  je .fit
  cmp dword [lay_wins], LAY_DOCKED
  jne .fit
  lea rbx, [g_windows]                            ; rbx: the one before, esi: the next one's number
  mov esi, 1
.next:
  call win_rects
  lea rcx, [rbx + win_t_size]
  lea rdx, [r_other]
  call win_rect
  lea rax, [g_pipes]                              ; from the one's display to the next one's, in
  mov r10, [rax + rsi*8 - 8]                      ; the layout
  mov r11, [rax + rsi*8]
  mov r8d, [r11 + PIPE_OFS(scr_lx)]
  sub r8d, [r10 + PIPE_OFS(scr_lx)]
  mov r9d, [r11 + PIPE_OFS(scr_ly)]
  sub r9d, [r10 + PIPE_OFS(scr_ly)]
  cmp r8d, [r10 + PIPE_OFS(g_vof_w)]
  jge .right
  mov eax, [r11 + PIPE_OFS(g_vof_w)]
  neg eax
  cmp r8d, eax
  jle .left
  test r9d, r9d
  js .above
  mov r9d, [r_this + 12]                          ; below it
  sub r9d, [r_this + 4]
  jmp .dock
.above:
  mov r9d, [r_other + 4]
  sub r9d, [r_other + 12]
  jmp .dock
.right:
  mov r8d, [r_this + 8]
  sub r8d, [r_this]
  jmp .dock
.left:
  mov r8d, [r_other]
  sub r8d, [r_other + 8]
.dock:
  add r8d, [r_this]
  add r9d, [r_this + 4]
  add rbx, win_t_size
  mov rcx, rbx
  call win_move
  inc esi
  cmp esi, [g_nwindows]
  jb .next
  mov ecx, [g_nwindows]                           ; all of them docked
  mov eax, 1
  shl eax, cl
  dec eax
  mov [docked], eax
  call dock_mark
.fit:                                             ; each, docked ones together (the first of them)
  lea rbx, [g_windows]
  xor esi, esi
  xor edi, edi                                    ; (bit 0: a docked one has been)
.each:
  bt [docked], esi
  jnc .own
  bts edi, 0
  jc .skip
.own:
  call win_fit
.skip:
  add rbx, win_t_size
  inc esi
  cmp esi, [g_nwindows]
  jb .each
  BACK 32, rbx, rsi, rdi

; win_fit(rbx = a window): it (and those docked with it) moved onto its monitor's work area, where
; it hangs over an edge of that; one too wide for it goes in the middle, its sides over the edges,
; and one too tall at the top
win_fit:
  push rsi
  push rdi
  sub rsp, 40
  call win_rects
  call win_index
  bt [docked], eax
  jnc .one
  xor esi, esi                                    ; (docked: all of them, the corners' least and
.all:                                             ; most)
  bt [docked], esi
  jnc .all_next
  imul ecx, esi, win_t_size
  lea rdx, [g_windows]
  add rcx, rdx
  lea rdx, [r_other]
  call win_rect
  vmovdqu xmm0, [r_this]
  vpminsd xmm1, xmm0, [r_other]
  vpmaxsd xmm0, xmm0, [r_other]
  vpblendw xmm0, xmm1, xmm0, 0xf0
  vmovdqu [r_this], xmm0
.all_next:
  inc esi
  cmp esi, [g_nwindows]
  jb .all
.one:
  mov rcx, [rbx + win_t.hwnd]
  call monitor
  test eax, eax
  jz .out
  mov eax, [r_this]
  mov ecx, [r_this + 8]
  mov r8d, [ref_mi + 20]
  mov r9d, [ref_mi + 28]
  mov edx, 1
  call .span
  mov esi, eax
  mov eax, [r_this + 4]
  mov ecx, [r_this + 12]
  mov r8d, [ref_mi + 24]
  mov r9d, [ref_mi + 32]
  xor edx, edx
  call .span
  mov edi, eax
  or eax, esi
  jz .out
  call win_rects                                  ; (its own corner)
  mov rcx, rbx
  mov r8d, [r_this]
  add r8d, esi
  mov r9d, [r_this + 4]
  add r9d, edi
  call win_move                                   ; (the other one follows: dock_follow)
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret
.span:                                            ; (it: eax to ecx; the room: r8d to r9d) -> eax:
  mov r10d, ecx                                   ; how far to move it
  sub r10d, eax
  mov r11d, r9d
  sub r11d, r8d
  sub r10d, r11d                                  ; longer than the room?
  jle .short
  test edx, edx
  jz .start
  shr r10d, 1                                     ; in the middle
  sub r8d, r10d
.start:
  sub r8d, eax
  mov eax, r8d
  ret
.short:
  sub r8d, eax                                    ; before the room's start, or past its end
  xor eax, eax
  test r8d, r8d
  cmovg eax, r8d
  sub r9d, ecx
  cmovs eax, r9d
  ret

; ── a window's size ─────────────────────────────────────────────────────────────────────────────

; win_frame(rbx = a window) -> eax, edx: how much wider and higher its frame (win_rect) is than its
; client area; r_client and r_frame: what Windows says of the two
win_frame:
  sub rsp, 40
  mov rcx, [rbx + win_t.hwnd]
  lea rdx, [r_client]
  call GetClientRect
  mov rcx, [rbx + win_t.hwnd]
  lea rdx, [r_frame]
  call GetWindowRect
  mov eax, [r_frame + 8]
  sub eax, [r_frame]
  sub eax, [r_client + 8]
  mov edx, [r_frame + 12]
  sub edx, [r_frame + 4]
  sub edx, [r_client + 12]
  add rsp, 40
  ret

; win_size(rbx = a window, ecx = width, edx = height): its client area is made so large, in the host's
; pixels, its top left corner where it was.  By what its frame measures (AdjustWindowRect knows
; nothing of a monitor's own scale), and once more if Windows has given it another frame with that
win_size:
  push rsi
  push rdi
  push r12
  sub rsp, 64
  mov esi, ecx
  mov edi, edx
  mov r12d, 2
.try:
  call win_frame
  cmp esi, [r_client + 8]
  jne .set
  cmp edi, [r_client + 12]
  je .out
.set:
  add eax, esi
  add edx, edi
  mov [rsp + 32], rax
  mov [rsp + 40], rdx
  mov dword [rsp + 48], SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call SetWindowPos
  dec r12d
  jnz .try
.out:
  add rsp, 64
  pop r12
  pop rdi
  pop rsi
  ret

; win_auto(rbx = a window): its client area is made as large as its picture (1:1), or, where its
; monitor's work area has no room for that, the largest of the picture's shape that it has room for.
; win_t.aw and .ah keep the size, to tell it from one that a person has given it (win_newsize)
win_auto:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, [rbx + win_t.w]
  mov edi, [rbx + win_t.h]
  mov rcx, [rbx + win_t.hwnd]
  call monitor
  test eax, eax
  jz .size
  call win_frame                                  ; (r_client)
  call win_rects
  mov eax, [ref_mi + 28]                          ; the room: the work area without what is seen
  sub eax, [ref_mi + 20]                          ; of the frame
  mov r8d, [ref_mi + 32]
  sub r8d, [ref_mi + 24]
  mov ecx, [r_this + 12]
  sub ecx, [r_this + 4]
  sub ecx, [r_client + 12]
  sub r8d, ecx
  cmp edi, r8d
  ja .small
  cmp esi, eax                                    ; (as wide as the work area itself is still 1:1:
  jbe .size                                       ; three displays of 1280 on 3840; win_fit)
.small:
  mov ecx, [r_this + 8]
  sub ecx, [r_this]
  sub ecx, [r_client + 8]
  sub eax, ecx
  mov r9d, eax                                    ; as wide as the room, and so high,
  imul rax, rdi
  xor edx, edx
  div rsi
  cmp eax, r8d
  ja .high
  mov esi, r9d
  mov edi, eax
  jmp .size
.high:                                            ; or as high as it, and so wide
  mov eax, r8d
  imul rax, rsi
  xor edx, edx
  div rdi
  mov esi, eax
  mov edi, r8d
.size:
  mov ecx, esi                                    ; (without the line of black that its rounding may
  mov edx, edi                                    ; leave at a side)
  call scr_fit
  mov esi, r8d
  mov edi, r9d
  mov [rbx + win_t.aw], esi
  mov [rbx + win_t.ah], edi
  mov ecx, esi
  mov edx, edi
  call win_size
  add rsp, 40
  pop rdi
  pop rsi
  ret

; win_sized(rbx = a window, r8d = WM_SIZE's word, SIZE_MAXIMIZED or 0, r9d = its client area, width |
; height << 16): the picture gets its place in it: the swapchain (gfx/vk.asm swap_again), and with the
; capture on, the host's cursor's bounds and size.  And if the picture got another size while the window
; was none to go with it (win_newsize: .ow and .oh are still the old one), it is asked again now
win_sized:
  sub rsp, 40
  xor eax, eax
  cmp r8d, SIZE_MAXIMIZED
  sete al
  cmp qword [host_in], 0                          ; (nobody chose its size to the pixel there either)
  setne cl
  or al, cl
  or eax, [rbx + win_t.full]
  mov [rbx + win_t.big], eax
  movzx eax, r9w
  shr r9d, 16
  jz .same                                        ; (nothing: it keeps what it had)
  test eax, eax
  jz .same
  cmp eax, [rbx + win_t.cw]
  jne .other
  cmp r9d, [rbx + win_t.ch]
  je .same
.other:
  mov [rbx + win_t.cw], eax
  mov [rbx + win_t.ch], r9d
  lock or dword [rbx + win_t.stale], STALE_SIZE
  call pic_moved
.same:
  call redraw                                     ; (and one that was minimised shows nothing until
  cmp dword [rbx + win_t.big], 0                  ; a present, gfx/vk.asm win_show)
  jne .ret
  call pic_new
  je .ret
  mov rcx, [rbx + win_t.hwnd]                     ; (once Windows is through with this one)
  mov edx, WM_SCR_SIZE
  xor r8d, r8d
  xor r9d, r9d
  call PostMessageA
.ret:
  add rsp, 40
  ret

; pic_moved(rbx = a window): its picture is at another place in it, or of another size: with the capture
; on there, the host's cursor's bounds and its glyph go by the new one
pic_moved:
  sub rsp, 40
  and qword [put_win], 0                          ; (cur_put's place was the old one's)
  cmp dword [captured], 0
  je .out
  cmp rbx, [cap_win]
  jne .out
  call cap_clip
  cmp dword [g_ms_host], 0
  je .out
  call cur_build
.out:
  add rsp, 40
  ret

; pic_known(rbx = a window): it goes by the size that its picture has now (.ow, .oh).  Clobbers eax
pic_known:
  mov eax, [rbx + win_t.w]
  mov [rbx + win_t.ow], eax
  mov eax, [rbx + win_t.h]
  mov [rbx + win_t.oh], eax
  ret

; pic_new(rbx = a window) -> ZF: 0: its picture has another size than it goes by.  Clobbers eax
pic_new:
  mov eax, [rbx + win_t.w]
  cmp eax, [rbx + win_t.ow]
  jne .ret
  mov eax, [rbx + win_t.h]
  cmp eax, [rbx + win_t.oh]
.ret:
  ret

; win_newsize(rbx = a window): (WM_SCR_SIZE) its displays, and so its picture, have another size: the
; guest has loaded another video format.  A window that showed the old one 1:1, or that has the size
; B2R gave it, is made for the new one.  One that a person has sized stays as it is, and the picture
; is fitted into it.  So it is with one that is maximised, minimised or fills the screen, but only until
; it no longer is: then this comes again (win_sized)
win_newsize:
  push rsi
  sub rsp, 32
  xor esi, esi                                    ; (1: it goes with its picture)
  cmp qword [host_in], 0                          ; (in the interface: as large as that lets it be)
  jne .placed
  mov rcx, [rbx + win_t.hwnd]
  call IsIconic
  or eax, [rbx + win_t.big]
  jnz .placed                                     ; (.ow and .oh stay)
  call pic_new
  je .placed
  mov eax, [rbx + win_t.cw]
  mov ecx, [rbx + win_t.ch]
  cmp eax, [rbx + win_t.ow]
  jne .auto
  cmp ecx, [rbx + win_t.oh]
  je .goes
.auto:
  cmp eax, [rbx + win_t.aw]
  jne .known
  cmp ecx, [rbx + win_t.ah]
  jne .known
.goes:
  inc esi
.known:
  call pic_known
.placed:
  call pic_moved
  test esi, esi
  jz .out
  call win_auto                                   ; (WM_SIZE comes meanwhile)
  call win_fit
.out:
  call redraw
  add rsp, 32
  pop rsi
  ret

; win_sizing(rbx = a window, r8d = the side or corner of it that is being dragged (WMSZ_*), rsi = the
; RECT its frame is to get, to change): a client area within SIZE_SNAP pixels of a whole multiple of
; its picture's width, or height, gets that: the picture is sharp there.  And else one as near to the
; picture's own shape gets that: no black beside it
win_sizing:
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  lea rax, [sizing]
  movzx r14d, byte [rax + r8]                     ; which of its sides move
  call win_frame
  mov r12d, eax
  mov r13d, edx
  mov edi, [rsi + 8]                              ; edi, r15d: the client area
  sub edi, [rsi]
  sub edi, r12d
  mov r15d, [rsi + 12]
  sub r15d, [rsi + 4]
  sub r15d, r13d
  test r14d, SIDE_LEFT | SIDE_RIGHT
  jz .height
  mov eax, edi
  mov ecx, [rbx + win_t.w]
  call .whole
  jne .height
  mov edi, eax
  and r14d, ~SIDE_FREE_W                          ; (its width is settled)
.height:
  test r14d, SIDE_TOP | SIDE_BOTTOM
  jz .shape
  mov eax, r15d
  mov ecx, [rbx + win_t.h]
  call .whole
  jne .shape
  mov r15d, eax
  and r14d, ~SIDE_FREE_H
.shape:
  test r14d, SIDE_FREE_W                          ; its width by its height
  jz .by_width
  mov eax, r15d
  mov ecx, [rbx + win_t.w]
  mov r8d, [rbx + win_t.h]
  mov r9d, edi
  call .other
  jne .by_width
  mov edi, eax
  jmp .set
.by_width:                                        ; or its height by its width
  test r14d, SIDE_FREE_H
  jz .set
  mov eax, edi
  mov ecx, [rbx + win_t.h]
  mov r8d, [rbx + win_t.w]
  mov r9d, r15d
  call .other
  jne .set
  mov r15d, eax
.set:                                             ; the frame round it: the sides that move, moved
  add edi, r12d
  add r15d, r13d
  test r14d, SIDE_LEFT
  jnz .left
  add edi, [rsi]
  mov [rsi + 8], edi
  jmp .down
.left:
  mov eax, [rsi + 8]
  sub eax, edi
  mov [rsi], eax
.down:
  test r14d, SIDE_TOP
  jnz .top
  add r15d, [rsi + 4]
  mov [rsi + 12], r15d
  jmp .out
.top:
  mov eax, [rsi + 12]
  sub eax, r15d
  mov [rsi + 4], eax
.out:
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  ret
.whole:                                           ; ZF: eax is near a multiple of ecx, and then it is
  mov r9d, eax                                    ; that
  mov r8d, ecx
  shr r8d, 1
  add eax, r8d
  xor edx, edx
  div ecx
  imul eax, ecx
  test eax, eax
  jz .far
  jmp .near
.other:                                           ; ZF: r9d is near eax * ecx / r8d, and eax that
  imul rax, rcx
  mov ecx, r8d
  shr ecx, 1
  add rax, rcx
  xor edx, edx
  div r8
.near:
  mov ecx, eax
  sub ecx, r9d
  add ecx, SIZE_SNAP
  cmp ecx, 2 * SIZE_SNAP + 1
  jae .far
  cmp eax, eax
  ret
.far:
  or r8d, 1                                       ; (not ZF)
  ret

; win_full(rbx = a window): it fills the screen it is on, without a frame, or, if it does already, is
; again as it was before.  (Windows puts its taskbar under a window that covers a whole screen.)  A
; test's (g_vk_quiet) stays where it is among the others, and isn't made the active one
win_full:
  cmp qword [host_in], 0
  je .alone
  mov edx, [rbx + win_t.full]
  xor edx, 1
  jmp host_full
.alone:
  push rsi
  push rdi
  sub rsp, 72
  call win_index
  imul esi, eax, 48
  lea rax, [full_was]
  add rsi, rax
  mov rcx, [rbx + win_t.hwnd]
  mov edx, GWL_STYLE
  call GetWindowLongPtrA
  mov edi, eax
  cmp dword [rbx + win_t.full], 0
  jne .back
  mov rcx, [rbx + win_t.hwnd]
  call monitor
  test eax, eax
  jz .out
  mov dword [rsi], 44                             ; (WINDOWPLACEMENT's length)
  mov rcx, [rbx + win_t.hwnd]
  mov rdx, rsi
  call GetWindowPlacement
  test eax, eax
  jz .out
  mov dword [rbx + win_t.full], 1                 ; (before WM_SIZE comes: win_sized)
  mov rcx, [rbx + win_t.hwnd]
  mov edx, GWL_STYLE
  and edi, ~WS_STYLE
  mov r8d, edi
  call SetWindowLongPtrA
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx                                    ; HWND_TOP
  mov r8d, [ref_mi + 4]                           ; the whole screen
  mov r9d, [ref_mi + 8]
  mov eax, [ref_mi + 12]
  sub eax, r8d
  mov [rsp + 32], rax
  mov eax, [ref_mi + 16]
  sub eax, r9d
  mov [rsp + 40], rax
  mov dword [rsp + 48], SWP_NOOWNERZORDER | SWP_FRAMECHANGED
  cmp dword [g_vk_quiet], 0
  je .fill
  or dword [rsp + 48], SWP_NOZORDER | SWP_NOACTIVATE
.fill:
  call SetWindowPos
  jmp .out
.back:
  and dword [rbx + win_t.full], 0
  mov rcx, [rbx + win_t.hwnd]
  mov edx, GWL_STYLE
  or edi, WS_STYLE
  mov r8d, edi
  call SetWindowLongPtrA
  cmp dword [g_vk_quiet], 0
  je .place
  cmp dword [rsi + 8], SW_SHOWNORMAL              ; (showCmd)
  jne .place
  mov dword [rsi + 8], SW_SHOWNOACTIVATE
.place:
  mov rcx, [rbx + win_t.hwnd]
  mov rdx, rsi
  call SetWindowPlacement
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  mov dword [rsp + 48], SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED
  call SetWindowPos
.out:
  add rsp, 72
  pop rdi
  pop rsi
  ret

; win_dpi(rbx = a window that is on a monitor of another scale now): Windows gives it another frame
; there, and its client area keeps its size
win_dpi:
  push rsi
  push rdi
  sub rsp, 72
  mov esi, [rbx + win_t.cw]                       ; (WM_SIZE comes with the new frame)
  mov edi, [rbx + win_t.ch]
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  mov dword [rsp + 48], SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED
  call SetWindowPos
  mov ecx, esi
  mov edx, edi
  call win_size
  add rsp, 72
  pop rdi
  pop rsi
  ret

; win_actual(rbx = a window): a pixel of the guest's is one of the host's again, whatever the window's
; size was, and however little of it the screen has room for
win_actual:
  sub rsp, 40
  cmp dword [rbx + win_t.full], 0
  je .zoomed
  call win_full
.zoomed:
  mov rcx, [rbx + win_t.hwnd]
  call IsZoomed
  test eax, eax
  jz .size
  mov rcx, [rbx + win_t.hwnd]
  mov edx, SW_RESTORE
  mov eax, SW_SHOWNOACTIVATE
  cmp dword [g_vk_quiet], 0
  cmovne edx, eax                                 ; (the same, for a test's window)
  call ShowWindow
.size:
  mov ecx, [rbx + win_t.w]
  mov edx, [rbx + win_t.h]
  call win_size
  call win_fit
  add rsp, 40
  ret

; win_menu(rbx = a window just made): its own items in the title bar's menu
win_menu:
  push rsi
  sub rsp, 32
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx
  call GetSystemMenu
  mov rsi, rax
  mov rcx, rax
  mov edx, MF_SEPARATOR
  xor r8d, r8d
  xor r9d, r9d
  call AppendMenuA
  mov rcx, rsi
  xor edx, edx                                    ; MF_STRING
  mov r8d, MENU_FULL
  lea r9, [s_full]
  call AppendMenuA
  mov rcx, rsi
  xor edx, edx
  mov r8d, MENU_ACTUAL
  lea r9, [s_actual]
  call AppendMenuA
  add rsp, 32
  pop rsi
  ret

; win_key(rbx = a window, r8d = a key, r9d = its message's lParam): a person's, with the capture off:
; Ctrl+Alt+Enter, and the window fills the screen, or no longer.  Ctrl+Alt are what releases the
; capture, too, and so Enter comes after that; and as the hook ate them (kb_hook), Windows doesn't know
; them to be held: kb_combo does.  The capture then begins again, once all three keys are up: the guest
; would get what is left of them
win_key:
  sub rsp, 40
  mov ecx, KEYS_CTRL
  cmp r8d, VK_CONTROL
  je .which
  mov ecx, KEYS_ALT
  cmp r8d, VK_MENU
  je .which
  mov ecx, KEYS_ENTER
  cmp r8d, VK_RETURN
  je .which
  and dword [kb_combo], 0                         ; (another key: they are for something else)
  jmp .out
.which:
  test r9d, r9d
  js .up
  cmp ecx, KEYS_ENTER
  jne .out
  bt r9d, 30                                      ; (Enter held, and repeated)
  jc .out
  xor eax, eax                                    ; Ctrl and Alt: just now, in the capture?
  xchg eax, [kb_combo]
  test eax, eax
  jz .asked
  mov [rsp + 32], eax
  call GetTickCount
  sub eax, [rsp + 32]
  cmp eax, COMBO_MS                               ; (they have been let go, and nobody has said so)
  ja .asked
  mov dword [full_keys], KEYS_CTRL | KEYS_ALT | KEYS_ENTER
  jmp .full
.asked:
  mov ecx, VK_CONTROL                             ; or as Windows has them
  call GetKeyState
  test ax, ax
  jns .out
  mov ecx, VK_MENU
  call GetKeyState
  test ax, ax
  jns .out
.full:
  call win_full
  jmp .out
.up:
  test ecx, KEYS_CTRL | KEYS_ALT
  jz .last
  and dword [kb_combo], 0
  mov eax, [free_keys]
  test eax, eax
  jz .last
  mov edx, ecx
  not edx
  and eax, edx
  mov [free_keys], eax
  or eax, [full_keys]                             ; (or the capture is about to begin again)
  jnz .last
  mov [rsp + 32], ecx
  call GetCurrentProcessId                        ; the interface can have the keyboard
  mov r9d, eax
  mov r8d, HOSTED_FREE
  mov edx, WM_HOSTED
  mov rcx, [host_in]
  call PostMessageA
  mov ecx, [rsp + 32]
.last:
  mov eax, [full_keys]
  test eax, eax
  jz .out
  not ecx
  and eax, ecx
  mov [full_keys], eax
  jnz .out
  call capture
.out:
  add rsp, 40
  ret

; dock_mark(): each docked window's corner and size as they are now, in dock_x .. dock_h: from here on
; they keep those places from one another (dock_follow).  Clobbers r_this
dock_mark:
  push rbx
  push rsi
  sub rsp, 40
  lea rbx, [g_windows]
  xor esi, esi
.each:
  bt [docked], esi
  jnc .next
  call win_rects
  mov eax, [r_this]
  lea rcx, [dock_x]
  mov [rcx + rsi*4], eax
  sub eax, [r_this + 8]
  neg eax
  lea rcx, [dock_w]
  mov [rcx + rsi*4], eax
  mov eax, [r_this + 4]
  lea rcx, [dock_y]
  mov [rcx + rsi*4], eax
  sub eax, [r_this + 12]
  neg eax
  lea rcx, [dock_h]
  mov [rcx + rsi*4], eax
.next:
  add rbx, win_t_size
  inc esi
  cmp esi, [g_nwindows]
  jb .each
  BACK 40, rbx, rsi

; dock_follow(rbx = a window that has moved, or has another size): those docked with it go with it,
; each to its place from it (dock_x, dock_y); and those past its right side, or below it, as much
; farther as it has become wider, or higher.  Not while it is maximised or fills the screen: it will
; be back
dock_follow:
  cmp dword [dock_busy], 0                        ; (one of them, moved here)
  jne .ret
  call win_index
  bt [docked], eax
  jnc .ret
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov r12d, eax                                   ; (its number)
  call .large
  jnz .out
  xor esi, esi                                    ; (minimised, any of them: nowhere)
.iconic:
  bt [docked], esi
  jnc .i_next
  imul eax, esi, win_t_size
  lea rcx, [g_windows]
  mov rcx, [rcx + rax + win_t.hwnd]
  call IsIconic
  test eax, eax
  jnz .out
.i_next:
  inc esi
  cmp esi, [g_nwindows]
  jb .iconic
  call win_rects
  mov esi, [r_this]                               ; esi, edi: how far it has gone from its place
  lea rax, [dock_x]                               ; when they docked
  sub esi, [rax + r12*4]
  mov edi, [r_this + 4]
  lea rax, [dock_y]
  sub edi, [rax + r12*4]
  mov eax, [r_this + 8]                           ; ... and how much wider and higher it is than
  sub eax, [r_this]                               ; then
  lea rcx, [dock_w]
  sub eax, [rcx + r12*4]
  mov [rsp + 32], eax
  mov eax, [r_this + 12]
  sub eax, [r_this + 4]
  lea rcx, [dock_h]
  sub eax, [rcx + r12*4]
  mov [rsp + 36], eax
  mov dword [dock_busy], 1
  xor r13d, r13d
.each:
  cmp r13d, r12d
  je .next
  bt [docked], r13d
  jnc .next
  push rbx
  imul ebx, r13d, win_t_size
  lea rax, [g_windows]
  add rbx, rax
  sub rsp, 40
  call .large
  lea rsp, [rsp + 40]
  mov rcx, rbx
  pop rbx
  jnz .next
  lea rax, [dock_x]                               ; ... and each of the others as far from its own
  mov r8d, [rax + r13*4]
  mov r10d, [rax + r12*4]
  lea rax, [dock_w]
  add r10d, [rax + r12*4]
  cmp r8d, r10d
  jl .x
  add r8d, [rsp + 32]
.x:
  add r8d, esi
  lea rax, [dock_y]
  mov r9d, [rax + r13*4]
  mov r10d, [rax + r12*4]
  lea rax, [dock_h]
  add r10d, [rax + r12*4]
  cmp r9d, r10d
  jl .y
  add r9d, [rsp + 36]
.y:
  add r9d, edi
  call win_move
.next:
  inc r13d
  cmp r13d, [g_nwindows]
  jb .each
  and dword [dock_busy], 0
  mov eax, [rsp + 32]                             ; (of another size: their places from here on)
  or eax, [rsp + 36]
  jz .out
  call dock_mark
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
.ret:
  ret
.large:                                           ; not ZF: rbx's window is maximised, or fills the
  sub rsp, 40                                     ; screen
  mov rcx, [rbx + win_t.hwnd]
  call IsZoomed
  or eax, [rbx + win_t.full]
  add rsp, 40
  test eax, eax
  ret

; dock_show(rbx = a window, ecx = 1: it is minimised, 0: it isn't): those docked with it too
dock_show:
  cmp dword [dock_busy], 0
  jne .ret
  call win_index
  bt [docked], eax
  jnc .ret
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov edi, ecx
  mov r12d, eax
  xor r13d, r13d
.each:
  cmp r13d, r12d
  je .next
  bt [docked], r13d
  jnc .next
  imul eax, r13d, win_t_size
  lea rsi, [g_windows]
  add rsi, rax
  mov rcx, [rsi + win_t.hwnd]
  call IsIconic
  cmp eax, edi                                    ; (already)
  je .next
  mov edx, SW_SHOWNOACTIVATE
  mov eax, SW_SHOWMINNOACTIVE
  test edi, edi
  cmovnz edx, eax
  mov rcx, [rsi + win_t.hwnd]
  mov dword [dock_busy], 1
  call ShowWindow
  and dword [dock_busy], 0
.next:
  inc r13d
  cmp r13d, [g_nwindows]
  jb .each
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
.ret:
  ret

; dock_raise(rbx = a window that is the active one now): those docked with it right behind it
dock_raise:
  call win_index
  bt [docked], eax
  jnc .ret
  push rsi
  push r12
  sub rsp, 56
  mov r12d, eax
  xor esi, esi
.each:
  cmp esi, r12d
  je .next
  bt [docked], esi
  jnc .next
  imul eax, esi, win_t_size
  lea rcx, [g_windows]
  mov rcx, [rcx + rax + win_t.hwnd]
  mov rdx, [rbx + win_t.hwnd]
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 0
  mov dword [rsp + 40], 0
  mov dword [rsp + 48], SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE
  call SetWindowPos
.next:
  inc esi
  cmp esi, [g_nwindows]
  jb .each
  add rsp, 56
  pop r12
  pop rsi
.ret:
  ret

; dock_start(rbx = a window, its drag starting): where in it the cursor holds it
dock_start:
  sub rsp, 56
  call win_rects
  lea rcx, [rsp + 40]                             ; a POINT
  call GetCursorPos
  mov eax, [rsp + 40]
  sub eax, [r_this]
  mov [drag_x], eax
  mov eax, [rsp + 44]
  sub eax, [r_this + 4]
  mov [drag_y], eax
  add rsp, 56
  ret

; dock_leave(rbx = a window): docked with the others no longer (and with one left, none are)
dock_leave:
  call win_index
  btr [docked], eax
  mov eax, [docked]
  lea ecx, [rax - 1]
  test eax, ecx
  jnz .ret
  mov dword [docked], 0
.ret:
  ret

; dock_drag(rbx = a window being dragged, rsi = the RECT its frame goes to next): docked, with Shift
; it comes away from the others; not docked, and without Shift, an edge within DOCK_SNAP pixels of
; another's goes to it.  (Where it would be without that is the cursor's place less dock_start's:
; Windows moves the rectangle on from where this has put it, and the window could never leave.)
dock_drag:
  push rdi
  push r12
  sub rsp, 56
  mov ecx, 0x10                                   ; VK_SHIFT
  call GetKeyState
  test ax, ax
  jns .no_shift
  call dock_leave
  jmp .out
.no_shift:
  call win_index
  bt [docked], eax
  jc .out                                         ; (docked: the others follow it, dock_follow)
  call win_rects
  mov rcx, rbx                                    ; the rectangle from here on, the window's as
  call win_inset                                  ; r_this is
  vmovdqu [rsp + 32], xmm0
  vpaddd xmm0, xmm0, [rsi]
  vmovdqu [rsi], xmm0
  lea rcx, [rsp + 48]                             ; a POINT
  call GetCursorPos
  mov eax, [rsi + 8]                              ; (it was maximised as the drag began, and is
  sub eax, [rsi]                                  ; narrower now: held at its middle)
  cmp [drag_x], eax
  jb .held
  shr eax, 1
  mov [drag_x], eax
.held:
  mov eax, [rsp + 48]                             ; the rectangle, where the cursor has it
  sub eax, [drag_x]
  sub eax, [rsi]
  add [rsi], eax
  add [rsi + 8], eax
  mov eax, [rsp + 52]
  sub eax, [drag_y]
  sub eax, [rsi + 4]
  add [rsi + 4], eax
  add [rsi + 12], eax
  xor r12d, r12d                                  ; to each other window's edges
.other:
  imul ecx, r12d, win_t_size
  lea rax, [g_windows]
  add rcx, rax
  cmp rcx, rbx
  je .next
  lea rdx, [r_other]
  call win_rect
  lea rdi, [r_other]
  call .snap
.next:
  inc r12d
  cmp r12d, [g_nwindows]
  jb .other
  vmovdqu xmm0, [rsi]                             ; (its frame's again)
  vpsubd xmm0, xmm0, [rsp + 32]
  vmovdqu [rsi], xmm0
.out:
  add rsp, 56
  pop r12
  pop rdi
  ret
.snap:                                            ; the rectangle at rsi to the one at rdi
  call dock_overlap
  test ecx, ecx                                   ; beside it: their sides together, and the tops
  jz .below                                       ; level if they nearly are
  mov eax, [rdi + 8]
  sub eax, [rsi]
  call .near
  jz .beside
  mov eax, [rdi]
  sub eax, [rsi + 8]
  call .near
  jnz .below
.beside:
  add [rsi], eax
  add [rsi + 8], eax
  mov eax, [rdi + 4]
  sub eax, [rsi + 4]
  call .near
  jnz .snapped
  add [rsi + 4], eax
  add [rsi + 12], eax
  ret
.below:                                           ; above or below it, the same
  test edx, edx
  jz .snapped
  mov eax, [rdi + 12]
  sub eax, [rsi + 4]
  call .near
  jz .under
  mov eax, [rdi + 4]
  sub eax, [rsi + 12]
  call .near
  jnz .snapped
.under:
  add [rsi + 4], eax
  add [rsi + 12], eax
  mov eax, [rdi]
  sub eax, [rsi]
  call .near
  jnz .snapped
  add [rsi], eax
  add [rsi + 8], eax
.snapped:
  ret
.near:                                            ; ZF: eax is within DOCK_SNAP of 0.  Keeps eax
  mov r8d, eax
  neg r8d
  cmovs r8d, eax
  cmp r8d, DOCK_SNAP + 1
  sbb r8d, r8d
  inc r8d
  ret

; dock_overlap(rsi, rdi = two RECTs) -> ecx = 1: they have rows in common, edx = 1: columns.
; Clobbers eax
dock_overlap:
  xor ecx, ecx
  xor edx, edx
  mov eax, [rsi + 4]
  cmp eax, [rdi + 12]
  jge .columns
  mov eax, [rdi + 4]
  cmp eax, [rsi + 12]
  setl cl
.columns:
  mov eax, [rsi]
  cmp eax, [rdi + 8]
  jge .ret
  mov eax, [rdi]
  cmp eax, [rsi + 8]
  setl dl
.ret:
  ret

; dock_end(rbx = a window, its drag over): docked with another if its edge is on that one's and
; Shift isn't held, and so with those docked with that one (with three windows, one bunch at most)
dock_end:
  call win_index
  bt [docked], eax
  jc .ret
  push rsi
  push rdi
  push r12
  sub rsp, 32
  mov ecx, 0x10                                   ; VK_SHIFT
  call GetKeyState
  test ax, ax
  js .out
  call win_rects
  xor r12d, r12d
.other:
  imul ecx, r12d, win_t_size
  lea rax, [g_windows]
  add rcx, rax
  cmp rcx, rbx
  je .next
  lea rdx, [r_other]
  call win_rect
  lea rsi, [r_this]
  lea rdi, [r_other]
  call dock_overlap
  test ecx, ecx                                   ; side by side?
  jz .below
  mov eax, [rsi]
  cmp eax, [rdi + 8]
  je .dock
  mov eax, [rsi + 8]
  cmp eax, [rdi]
  je .dock
.below:
  test edx, edx
  jz .next
  mov eax, [rsi + 4]
  cmp eax, [rdi + 12]
  je .dock
  mov eax, [rsi + 12]
  cmp eax, [rdi + 4]
  je .dock
.next:
  inc r12d
  cmp r12d, [g_nwindows]
  jb .other
  jmp .out
.dock:
  call win_index
  bts [docked], eax
  bts [docked], r12d
  call dock_mark
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
.ret:
  ret

; ── the messages ────────────────────────────────────────────────────────────────────────────────

; LRESULT wndproc(hwnd, msg, wparam, lparam) (the UI thread)
; tools/drive.py's mouse messages queue (a place, buttons) for the guest's mouse (sys/mouse.asm
; turns them into the serial mouse's packets; gfxview has no consumer and the ring just fills);
; the host's own mouse messages capture.  While captured with the host's cursor, they give its
; place (g_ms_hpos) and queue each button change at its place; with --raw-mouse, WM_INPUT's raw
; motion adds up in g_ms_rdx / g_ms_rdy instead, and a button change queues an MS_REL event
; carrying the motion before it, so a press lands where it was made.  Keys: drive.py's queue their
; codes; the host's are the hook's (kb_hook) while captured, and are eaten otherwise (Alt and F10
; don't open the menu).
wndproc:
  PIPE_ENTER                                      ; (Windows' call, from inside its own code: rbp
  push rbx                                        ; isn't a pipe's here)
  sub rsp, 40
  call .msg
  add rsp, 40
  pop rbx
  PIPE_LEAVE
  ret
.msg:
  mov [rsp + 8], rcx                              ; (kept for DefWindowProc)
  mov [rsp + 16], rdx
  mov [rsp + 24], r8
  mov [rsp + 32], r9
  cmp edx, WM_GETMINMAXINFO                       ; (one of a window's first, its handle not known
  je .minmax                                      ; yet)
  call win_of                                     ; rbx: which window
  mov rbx, rax
  test rax, rax                                   ; (it is still being made)
  jz DefWindowProcA
  cmp edx, WM_CLOSE
  je .close
  lea eax, [rdx - WM_APP]
  cmp eax, 1000
  jb .shot
  cmp eax, 4000
  jb .cap
  je .escape
  cmp eax, WM_SCR_GIVE - WM_APP
  je .give
  cmp eax, WM_SCR_SIZE - WM_APP
  je .newsize
  cmp eax, WM_SCR_AGAIN - WM_APP
  je .again
  cmp eax, WM_SCR_HOST - WM_APP
  je .host
  cmp eax, WM_SCR_FULL - WM_APP
  je .whole
  cmp eax, WM_SCR_FRONT - WM_APP
  je .front
  cmp eax, WM_SCR_UNDER - WM_APP
  je .under
  cmp edx, WM_INPUT
  je .input
  cmp edx, WM_SETCURSOR
  je .setcursor
  cmp edx, WM_TIMER
  je .timer
  cmp edx, WM_ACTIVATE
  je .activate
  cmp edx, WM_KILLFOCUS
  je .killfocus
  cmp edx, WM_MOVE
  je .moved
  cmp edx, WM_SIZE
  je .sized
  cmp edx, WM_MOVING
  je .drag
  cmp edx, WM_SIZING
  je .sizing
  cmp edx, WM_DPICHANGED
  je .dpi
  cmp edx, WM_ENTERSIZEMOVE
  je .drag_start
  cmp edx, WM_EXITSIZEMOVE
  je .drag_end
  cmp edx, WM_KEYDOWN
  je .key
  cmp edx, WM_KEYUP
  je .key
  cmp edx, WM_SYSKEYDOWN
  je .key
  cmp edx, WM_SYSKEYUP
  je .key
  cmp edx, WM_SYSCOMMAND
  je .syscommand
  cmp edx, WM_INITMENUPOPUP
  je .popup
  cmp edx, WM_DROPFILES
  je .drop
  cmp edx, WM_NCDESTROY
  je .gone
  lea eax, [rdx - WM_MOUSEFIRST]
  cmp eax, WM_MOUSELAST - WM_MOUSEFIRST
  ja DefWindowProcA
  test r8d, MS_SCRIPTED
  jnz .mscript
  cmp dword [captured], 0                         ; the host's: captured, its cursor's position
  jne .captured                                   ; (or raw input has it); else a press captures
                                                  ; (unless a script runs)
  cmp edx, WM_LBUTTONDOWN
  je .grab
  cmp edx, WM_RBUTTONDOWN
  je .grab
  cmp edx, WM_MBUTTONDOWN
  jne .eat
.grab:
  cmp dword [vk_script], 0
  jne .eat
  cmp dword [left_btn], 0                         ; (the host's cursor has been let out)
  jne .eat
  sub rsp, 40
  call capture
  add rsp, 40
  jmp .eat
.captured:                                        ; the host's cursor: the target, its buttons
  cmp dword [g_ms_host], 0                        ; at their places
  je .eat
  cmp rbx, [cap_win]                              ; (the window the capture has left: an old one)
  jne .eat
  mov dword [g_vk_input], 1
  mov r11d, edx
  movsx eax, r9w                                  ; x, y in the client area -> the place
  mov edx, r9d
  sar edx, 16
  mov rcx, rbx
  call scr_at
  mov [g_ms_hpos], eax
  cmp r11d, WM_MOUSEMOVE
  je .eat
  xor ecx, ecx                                    ; a button: L 1, M 2, R 4
  test r8d, MK_LBUTTON
  jz .hl
  or ecx, 1
.hl:
  test r8d, MK_MBUTTON
  jz .hm
  or ecx, 2
.hm:
  test r8d, MK_RBUTTON
  jz .hr
  or ecx, 4
.hr:
  cmp ecx, [ui_btn]
  je .eat
  call press
  shl ecx, 24
  or eax, ecx
  call ms_push
  jmp .eat
.mscript:
  or dword [vk_script], 1
  mov dword [g_vk_input], 1
  xor r11d, r11d                                  ; buttons: L 1, M 2, R 4
  test r8d, MK_LBUTTON
  jz .nl
  or r11d, 1
.nl:
  test r8d, MK_MBUTTON
  jz .nm
  or r11d, 2
.nm:
  test r8d, MK_RBUTTON
  jz .nr
  or r11d, 4
.nr:
  shl r11d, 24
  movsx eax, r9w                                  ; their place: the picture's pixels, as large or
  mov edx, r9d                                    ; as small as the window shows it
  sar edx, 16
  mov rcx, rbx
  call scr_hit
  or eax, r11d
  call ms_push
  jmp .eat
.minmax:                                          ; a window as large as it is made: Windows' own
  mov dword [r9 + 32], 16384                      ; limit (ptMaxTrackSize) is the host's screen;
  mov dword [r9 + 36], 16384                      ; and not so small that nothing is left of it
  xor eax, eax                                    ; (but in the interface: as that says)
  cmp [host_in], rax
  jne .ret
  mov dword [r9 + 24], WIN_MINW                   ; (ptMinTrackSize)
  mov dword [r9 + 28], WIN_MINH
.ret:
  ret
.moved:                                           ; docked windows: the others too
  sub rsp, 40
  call dock_follow
  cmp dword [captured], 0                         ; (and the host's cursor's bounds)
  je .moved_all
  call cap_clip
.moved_all:
  add rsp, 40
  jmp .def
.sized:                                           ; restored (0), minimised or maximised (others are
  cmp r8d, SIZE_MAXIMIZED                         ; about other windows)
  ja DefWindowProcA
  mov ecx, 1
  cmp r8d, SIZE_MINIMIZED
  je .dock_size
  sub rsp, 40
  call win_sized
  call dock_follow
  add rsp, 40
  xor ecx, ecx
.dock_size:
  sub rsp, 40
  call dock_show
  add rsp, 40
  jmp .def
.newsize:                                         ; WM_SCR_SIZE: its displays have another size
  sub rsp, 40
  call win_newsize
  add rsp, 40
  xor eax, eax
  ret
.sizing:
  push rsi
  sub rsp, 32
  mov rsi, r9                                     ; (the RECT it gets next, to change)
  mov r8d, r8d
  call win_sizing
  add rsp, 32
  pop rsi
  mov eax, 1
  ret
.dpi:                                             ; on a monitor of another scale: Windows gives it
  cmp dword [rbx + win_t.big], 0                  ; another frame, the client area keeps its size
  jne DefWindowProcA
  sub rsp, 40
  call win_dpi
  add rsp, 40
  xor eax, eax
  ret
.drag_start:
  sub rsp, 40
  call dock_start
  add rsp, 40
  jmp .def
.drag:
  cmp dword [g_nwindows], 1
  je DefWindowProcA
  push rsi
  sub rsp, 32
  mov rsi, r9                                     ; (the RECT it goes to next, to change)
  call dock_drag
  add rsp, 32
  pop rsi
  mov eax, 1
  ret
.drag_end:
  cmp dword [g_nwindows], 1
  je DefWindowProcA
  sub rsp, 40
  call dock_end
  add rsp, 40
  jmp .def
.host:                                            ; the interface: where the window is to lie,
  sub rsp, 40
  mov rcx, r8
  mov rdx, r9
  call win_host
.hosted:
  add rsp, 40
  xor eax, eax
  ret
.whole:                                           ; that it is to fill the screen, or no longer,
  sub rsp, 40
  cmp r8d, [rbx + win_t.full]
  je .hosted
  call win_full
  jmp .hosted
.front:                                           ; and that the window it lies in is the active one,
  sub rsp, 40                                     ; or isn't
  mov [host_front], r8d
  call raw_mouse
  jmp .hosted
.under:                                           ; it fills the monitor, and a question of the interface's
  sub rsp, 40                                     ; is to be seen: right behind that
  mov rdx, r8
  call win_after
  jmp .hosted
.gone:                                            ; it went together with the interface's window: the
  cmp dword [g_scr_home], 0                       ; machine goes on in another one (win_own)
  je DefWindowProcA
  sub rsp, 40
  mov dword [rbx + win_t.hidden], 1
  lock or dword [rbx + win_t.stale], STALE_SIZE
  call release
  call scr_own
  add rsp, 40
  jmp .def
.close:                                           ; the title bar's x, its menu's Close, Alt+F4, the
  xor eax, eax                                    ; taskbar's
  cmp [host_in], rax                              ; (in the interface: that has the word)
  jne .stays
  mov rax, [g_scr_close]
  test rax, rax
  jz .closed
  sub rsp, 40
  call rax
  add rsp, 40
  test eax, eax
  jnz .stays
.closed:
  mov dword [g_vk_closed], 1
.stays:
  xor eax, eax
  ret
.shot:
  inc eax                                         ; each pipe's
  EACH_PIPE .shot1
  xor eax, eax
  ret
.shot1:
  mov [g_vk_shot], eax
  ret
.cap:                                             ; WM_APP + 1000 + code: a capture request, each's
  sub eax, 999
  EACH_PIPE .cap1
  xor eax, eax
  ret
.cap1:
  mov [g_vk_cap], eax
  ret
.escape:                                          ; WM_SCR_ESC: the key down, and up
  mov dword [g_vk_input], 1
  mov al, [kb_plain + 1]
  call kb_push
  mov al, [kb_plain + 1]
  or al, 0x80
  call kb_push
  xor eax, eax
  ret
.again:                                           ; WM_SCR_AGAIN: the four keys down, and up
  mov dword [g_vk_input], 1
  xor r10d, r10d
.again_key:
  lea r8, [again_keys]
  mov eax, r10d
  and eax, 3
  mov al, [r8 + rax]
  cmp r10d, 4
  jb .again_down
  or al, 0x80
.again_down:
  call kb_push
  inc r10d
  cmp r10d, 8
  jb .again_key
  xor eax, eax
  ret
.give:                                            ; WM_SCR_GIVE: a script's input is over, a click
  and dword [vk_script], 0                        ; captures again
  xor eax, eax
  ret
.setcursor:                                       ; captured: the host's cursor made from the
  cmp dword [captured], 0                         ; guest's, or (--raw-mouse, the guest's off)
  je .arrow                                       ; none over the client area
  cmp r9w, HTCLIENT
  jne DefWindowProcA
  sub rsp, 40
  xor ecx, ecx
  cmp dword [g_ms_host], 0
  je .setc
  cmp dword [hc_on], 0
  je .setc
  call cur_clip                                   ; (sent for every move: built anew where its
  cmp rax, [hc_clip]                              ; pixels inside the picture have changed,
  je .seth                                        ; near an edge; cur_build sets it)
  call cur_build
  jmp .setd
.seth:
  mov rcx, [hcur]
.setc:
  call SetCursor
.setd:
  add rsp, 40
  mov eax, 1
  ret
.arrow:                                           ; free: Windows' arrow.  (In the interface's window
  cmp qword [host_in], 0                          ; Windows would ask that one first, at every move)
  je DefWindowProcA
  cmp r9w, HTCLIENT
  jne DefWindowProcA
  sub rsp, 40
  mov rcx, [wc + 40]
  call SetCursor
  jmp .setd
.timer:                                           ; the host's cursor's
  cmp r8d, CUR_TIMER
  jne DefWindowProcA
  sub rsp, 40
  call cur_tick
  add rsp, 40
  xor eax, eax
  ret
.activate:
  test r8w, r8w                                   ; WA_INACTIVE
  jz .inactive
  sub rsp, 40
  call dock_raise
  add rsp, 40
  jmp .def
.inactive:
  mov rcx, r9                                     ; the window that is active, or has the focus,
  jmp .lose                                       ; now: our other one keeps the capture going
.killfocus:
  mov rcx, r8
.lose:
  test rcx, rcx
  jz .release
  call win_of
  test rax, rax
  jnz .def
.release:
  and dword [kb_combo], 0
  and dword [full_keys], 0
  and dword [free_keys], 0
  sub rsp, 40
  call release
  add rsp, 40
  jmp .def
.input:                                          ; (counted: the host's mouse moving, the window in
  inc dword [g_vk_hmove]                          ; front, wherever the cursor is: gfx_frame keeps
  cmp dword [captured], 0                         ; presenting then)
  je DefWindowProcA
  sub rsp, 56
  mov dword [rsp + 48], 64                        ; GetRawInputData(lParam, RID_INPUT, rawbuf,
  mov rcx, r9                                     ; &size, sizeof RAWINPUTHEADER)
  mov edx, RID_INPUT
  lea r8, [rawbuf]
  lea r9, [rsp + 48]
  mov qword [rsp + 32], 24
  call GetRawInputData
  add rsp, 56
  cmp eax, -1
  je .def
  cmp dword [rawbuf], 0                           ; RIM_TYPEMOUSE
  jne .def
  test word [rawbuf + 24], 1                      ; MOUSE_MOVE_ABSOLUTE (a tablet, RDP): ignored
  jnz .def
  mov dword [g_vk_input], 1
  mov eax, [rawbuf + 36]                          ; lLastX, lLastY (with the host's cursor too:
  lock add [g_ms_rdx], eax                        ; sys/mouse.asm's relative mode, the guest's
  mov eax, [rawbuf + 40]                          ; cursor hidden, takes them)
  lock add [g_ms_rdy], eax
  cmp dword [g_ms_host], 0                        ; (the host's cursor: its button messages instead)
  jne .push
  movzx ecx, word [rawbuf + 28]                   ; usButtonFlags: L down 1 / up 2, R 4 / 8,
  mov eax, [ui_btn]                               ; M 0x10 / 0x20
  test ecx, 1
  jz .b1
  or eax, 1
.b1:
  test ecx, 2
  jz .b2
  and eax, ~1
.b2:
  test ecx, 4
  jz .b3
  or eax, 4
.b3:
  test ecx, 8
  jz .b4
  and eax, ~4
.b4:
  test ecx, 0x10
  jz .b5
  or eax, 2
.b5:
  test ecx, 0x20
  jz .b6
  and eax, ~2
.b6:
  cmp eax, [ui_btn]
  je .def
  mov ecx, eax
  call press
  call ms_buttons
  jmp .def
.push:
  sub rsp, 40
  call cross
  call push_out
  add rsp, 40
.def:
  mov rcx, [rsp + 8]
  mov rdx, [rsp + 16]
  mov r8, [rsp + 24]
  mov r9, [rsp + 32]
  jmp DefWindowProcA
.popup:                                           ; a menu is about to open: the host's items in it
  mov rax, [g_scr_popup]
  test rax, rax
  jz DefWindowProcA
  sub rsp, 40
  mov rdx, r8
  call rax
  add rsp, 40
  jmp .def
.syscommand:                                      ; the title bar's menu: one of the window's items,
  mov eax, r8d
  and eax, 0xfff0                                 ; (the low four bits are Windows')
  cmp eax, MENU_FULL
  je .full
  cmp eax, MENU_ACTUAL
  je .actual
  mov rax, [g_scr_syscmd]                         ; or one that the host put there?
  test rax, rax
  jz DefWindowProcA
  sub rsp, 40
  mov edx, r8d
  call rax
  add rsp, 40
  test eax, eax
  jz .def
  xor eax, eax
  ret
.full:
  sub rsp, 40
  call win_full
  jmp .window_item
.actual:
  sub rsp, 40
  call win_actual
.window_item:
  add rsp, 40
  xor eax, eax
  ret
.drop:                                            ; files dropped on it: the host's
  mov rax, [g_scr_drop]
  test rax, rax
  jz DefWindowProcA
  sub rsp, 40
  mov rdx, r8
  call rax
  add rsp, 40
  xor eax, eax
  ret
; A key: lParam bits 23:16 the scan code, 24 extended, 31 released.  Only drive.py's are passed
; on (the host's come through the hook while captured); every key message is eaten.
.key:
  test r9d, KB_SCRIPTED
  jnz .scripted
  sub rsp, 40
  call win_key                                    ; (Ctrl+Alt+Enter)
  add rsp, 40
  jmp .eat
.scripted:
  or dword [vk_script], 2
  mov dword [g_vk_input], 1
  FIELD eax, r9d, 16, 0x7f
  lea r10, [kb_plain]
  test r9d, 1 << 24
  jz .kplain
  lea r10, [kb_ext]
.kplain:
  movzx eax, byte [r10 + rax]
  cmp eax, 0xff
  je .eat
  test r9d, 1 << 31
  jz .kdown
  or eax, 0x80
.kdown:
  call kb_push
.eat:
  xor eax, eax
  ret

; ms_push(eax = event): queue it for the guest's mouse (dropped when the ring is full)
ms_push:
  mov ecx, [g_ms_tail]
  lea edx, [rcx + 1]
  and edx, MS_RING - 1
  cmp edx, [g_ms_head]
  je .full
  lea r8, [g_ms_ring]
  mov [r8 + rcx*4], eax
  mov [g_ms_tail], edx                            ; (after the event: the consumer reads tail first)
.full:
  ret

; ms_buttons(eax = buttons): an MS_REL event with them and the raw motion until now
ms_buttons:
  shl eax, 24
  or eax, MS_REL
  xor ecx, ecx
  xchg ecx, [g_ms_rdx]
  call .clamp
  and ecx, 0xfff
  or eax, ecx
  xor ecx, ecx
  xchg ecx, [g_ms_rdy]
  call .clamp
  and ecx, 0xfff
  shl ecx, 12
  or eax, ecx
  jmp ms_push
.clamp:                                           ; ecx to +-2047 (12 bits, signed)
  cmp ecx, 2047
  jle .c1
  mov ecx, 2047
.c1:
  cmp ecx, -2047
  jge .c2
  mov ecx, -2047
.c2:
  ret

; kb_push(al = IRIS key code, bit 7 = up): queue it for the guest's keyboard (dropped when full)
kb_push:
  mov ecx, [g_kb_tail]
  lea edx, [rcx + 1]
  and edx, KB_RING - 1
  cmp edx, [g_kb_head]
  je .full
  lea r8, [g_kb_ring]
  mov [r8 + rcx], al
  mov [g_kb_tail], edx
.full:
  ret

; capture(rbx = the window clicked in): take the mouse and keyboard (UI thread)
capture:
  cmp dword [captured], 0
  jne .out
  sub rsp, 40
  mov dword [captured], 1
  mov [cap_win], rbx
  and dword [free_keys], 0
  cmp qword [host_in], 0
  je .top
  mov rcx, [rbx + win_t.hwnd]                     ; (a part of the interface's window: the keyboard's
  call SetFocus                                   ; focus is that one's until now)
.top:
  call cap_top
  and dword [ui_btn], 0                           ; (the capturing click's release is ignored,
  mov ecx, [kept_btn]                             ; unless the guest has a button down: that goes
  test ecx, ecx                                   ; up then)
  jz .up
  and dword [kept_btn], 0
  call press
.up:
  and dword [kb_ctrl], 0
  and dword [kb_alt], 0
  and dword [kb_other], 0
  xor eax, eax
  xchg eax, [g_ms_rdx]
  xor eax, eax
  xchg eax, [g_ms_rdy]
  mov ecx, WH_KEYBOARD_LL
  lea rdx, [kb_hook]
  mov r8, [hinst]
  xor r9d, r9d
  call SetWindowsHookExA
  mov [kbhook], rax
  call cap_clip
  cmp dword [g_host_cursor], 0
  jne .host
  xor ecx, ecx                                    ; --raw-mouse: no host cursor over the window
  call SetCursor
  jmp .title
.host:
  call cur_start
.title:
  mov edx, 1
  call win_title
  add rsp, 40
.out:
  ret

; pic_from(rcx = a window, rdx = a POINT in its client area): the POINT is from the picture's corner
; now, and r8d and r9d are the picture's width and height there, all of it in the host's pixels.
; Keeps rcx; clobbers rax, rdx, r10, r11
pic_from:
  push rbx
  push rdx
  mov rbx, rcx
  mov ecx, [rbx + win_t.cw]
  mov edx, [rbx + win_t.ch]
  call scr_fit
  pop rcx
  sub [rcx], eax
  sub [rcx + 4], edx
  mov rcx, rbx
  pop rbx
  ret

; cap_clip(): (UI thread) the host's cursor kept to the picture in the window with the capture
cap_clip:
  push rbx
  sub rsp, 32
  mov rbx, [cap_win]
  mov ecx, [rbx + win_t.cw]
  mov edx, [rbx + win_t.ch]
  call scr_fit
  mov [crect], eax
  mov [crect + 4], edx
  add r8d, eax
  add r9d, edx
  mov [crect + 8], r8d
  mov [crect + 12], r9d
  mov rcx, [rbx + win_t.hwnd]
  xor edx, edx
  lea r8, [crect]
  mov r9d, 2
  call MapWindowPoints
  lea rcx, [crect]
  call ClipCursor
  and dword [bc_x], 0                             ; (to a grab's bounds again: cur_tick)
  and dword [bc_y], 0
  BACK 32, rbx

; cap_top(rbx = a window): (UI thread) on top of every other one, without being the active one: the
; capture can go to one of ours that another of ours is over, even one that fills the screen (cross,
; scr_return), and the mouse's messages go to what is on top under the cursor
cap_top:
  xor edx, edx                                    ; HWND_TOP
win_after:                                        ; (or right behind the window rdx)
  sub rsp, 72
  mov rcx, [rbx + win_t.hwnd]
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  mov dword [rsp + 48], SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE
  call SetWindowPos
  add rsp, 72
  ret

; cap_move(rbx = a window): (UI thread) the capture is that one's now, and the one's that had it no
; longer
cap_move:
  push rsi
  sub rsp, 32
  call cap_top
  mov rsi, rbx
  mov rbx, [cap_win]
  xor edx, edx
  call win_title
  mov rbx, rsi
  mov [cap_win], rbx
  mov edx, 1
  call win_title
  call cap_clip
  add rsp, 32
  pop rsi
  ret

; cross(): (UI thread, WM_INPUT in rawbuf, the mouse captured with the host's cursor) a window a
; display, and the mouse pushes on past the edge of the one it is in, where the layout has another's
; display: the host's cursor goes on there
cross:
  cmp dword [g_nwindows], 1
  je .ret
  cmp dword [g_ms_wall], 0
  jne .ret
  cmp dword [g_cur_blank], 0                      ; (relative motion: the host's cursor isn't the
  jne .ret                                        ; guest's pointer)
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  lea rcx, [rsp + 40]                             ; a POINT
  call GetCursorPos
  mov rcx, [cap_win]
  mov rcx, [rcx + win_t.hwnd]
  lea rdx, [rsp + 40]
  call ScreenToClient
  mov rcx, [cap_win]                              ; (the guest's pixels, from here on)
  mov eax, [rsp + 40]
  mov edx, [rsp + 44]
  call pic_in
  mov [rsp + 40], eax
  mov [rsp + 44], edx
  xor eax, eax                                    ; rbx: its window's pipe
.mine:
  lea rbx, [g_pipes]
  mov rbx, [rbx + rax*8]
  cmp rcx, [rbx + PIPE_OFS(scr_win)]
  je .sides
  inc eax
  cmp eax, [g_npipes]
  jb .mine
  jmp .out
.sides:
  mov eax, [rsp + 40]                             ; off the left or the right
  mov edx, [rawbuf + 36]                          ; (lLastX)
  mov r8d, [rcx + win_t.w]
  call .edge
  je .ends
  mov edx, [rsp + 44]
  call .there
  jc .go
.ends:
  mov eax, [rsp + 44]                             ; off the top or the bottom
  mov edx, [rawbuf + 40]                          ; (lLastY)
  mov r8d, [rcx + win_t.h]
  call .edge
  je .out
  mov edx, eax
  mov eax, [rsp + 40]
  call .there
  jnc .out
.go:                                              ; eax: the place
  mov esi, eax
  call cur_put
  mov [g_ms_hpos], esi
.out:
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret
.edge:                                            ; eax, of 0 .. r8d - 1, the mouse's motion edx: at
  dec r8d                                         ; an end and moving out of it, eax one past it,
  test edx, edx                                   ; and not equal (ZF)
  jg .last
  je .edge_no
  test eax, eax
  jg .edge_no
  or eax, -1
  jmp .edge_yes
.last:
  cmp eax, r8d
  jl .edge_no
  lea eax, [r8 + 1]
.edge_yes:
  or r8d, 1
  ret
.edge_no:
  cmp eax, eax
  ret
.there:                                           ; x eax, y edx from rbx's display's corner: CF,
  mov r8d, eax                                    ; and eax its place, if they are on another
  mov r9d, edx                                    ; pipe's display (rdi's: .there_one)
  xor r10d, r10d
.there_pipe:
  lea rdi, [g_pipes]
  mov rdi, [rdi + r10*8]
  cmp rdi, rbx
  je .there_next
  mov eax, r8d
  mov edx, r9d
  call .there_one
  jc .there_ret
.there_next:
  inc r10d
  cmp r10d, [g_npipes]
  jb .there_pipe
  clc
.there_ret:
  ret
.there_one:
  add eax, [rbx + PIPE_OFS(scr_lx)]
  sub eax, [rdi + PIPE_OFS(scr_lx)]
  add edx, [rbx + PIPE_OFS(scr_ly)]
  sub edx, [rdi + PIPE_OFS(scr_ly)]
  cmp edx, [rdi + PIPE_OFS(g_vof_h)]
  jae .there_no
  shl edx, PLACE_Y
  cmp eax, [rdi + PIPE_OFS(g_vof_w)]
  jae .there_no
  or eax, edx
  mov edx, [rdi + PIPE_OFS(g_pipe_no)]
  shl edx, PLACE_PIPE
  or eax, edx
  stc
  ret
.there_no:
  clc
  ret

; release(): give the mouse and keyboard back; the guest's held keys and buttons go up (UI thread)
release:
  cmp dword [captured], 0
  je .out
  push rbx
  sub rsp, 32
  and dword [captured], 0
  mov rcx, [kbhook]
  test rcx, rcx
  jz .nohook
  call UnhookWindowsHookEx
  and qword [kbhook], 0
.nohook:
  xor ecx, ecx
  call ClipCursor
  cmp dword [g_ms_host], 0                        ; host mode, or the capture on raw motion while
  jne .stop                                       ; IRIX's pointer is looked for: over
  cmp dword [g_ms_fb], 0
  je .nohost
.stop:
  call cur_stop
.nohost:
  mov rbx, [cap_win]
  xor edx, edx
  call win_title
  xor ebx, ebx                                    ; key-ups for every key down in the guest
.keys:
  lea rax, [kb_down]
  cmp byte [rax + rbx], 0
  je .knext
  mov byte [rax + rbx], 0
  lea eax, [rbx + 0x80]
  call kb_push
.knext:
  inc ebx
  cmp ebx, 128
  jb .keys
  cmp dword [ui_btn], 0                           ; and its buttons up
  je .done
  xor ecx, ecx
  call press
  xor eax, eax
  call ms_buttons
.done:
  mov dword [g_vk_input], 1
  add rsp, 32
  pop rbx
.out:
  ret

; ── out of the window with a button held (the header) ───────────────────────────────────────────

; press(ecx = the mouse's buttons now, others than ui_btn): they are ui_btn, and g_scr_press goes with
; them.  Clobbers rdx
press:
  mov edx, [g_scr_press]
  and edx, ~7
  cmp dword [ui_btn], 0
  jne .same
  add edx, 8                                      ; (from none to some: a press)
.same:
  or edx, ecx
  mov [g_scr_press], edx
  mov [ui_btn], ecx
  ret

; r11d = out_way(): 1: the host's cursor is at an edge of the picture in the window that has the
; capture; 0: it isn't.  eax = how far the mouse moved on past that edge, in its counts (WM_INPUT's,
; in rawbuf)
out_way:
  sub rsp, 56
  lea rcx, [rsp + 40]                             ; a POINT
  call GetCursorPos
  mov rcx, [cap_win]
  mov rcx, [rcx + win_t.hwnd]
  lea rdx, [rsp + 40]
  call ScreenToClient
  mov rcx, [cap_win]
  lea rdx, [rsp + 40]
  call pic_from
  mov [rsp + 32], r9d
  xor eax, eax
  xor r11d, r11d
  mov edx, [rawbuf + 36]                          ; (lLastX)
  mov r9d, r8d
  mov r8d, [rsp + 40]
  call .side
  mov edx, [rawbuf + 40]                          ; (lLastY)
  mov r8d, [rsp + 44]
  mov r9d, [rsp + 32]
  call .side
  add rsp, 56
  ret
.side:                                            ; the place r8d of 0 .. r9d - 1, the motion edx
  cmp r8d, OUT_NEAR
  jl .low
  sub r9d, OUT_NEAR
  cmp r8d, r9d
  jl .in
  neg edx
.low:
  mov r11d, 1
  neg edx
  js .in
  add eax, edx
.in:
  ret

; push_out(): (UI thread, WM_INPUT in rawbuf, the mouse captured with the host's cursor, after cross)
; the host is told when the mouse has pushed on past an edge with a button held, OUT_PUSH counts, and
; again after as many
push_out:
  cmp qword [g_scr_out], 0
  je .ret
  cmp dword [ui_btn], 0
  je .not
  cmp dword [g_cur_blank], 0                      ; (relative motion: the host's cursor isn't the
  jne .not                                        ; guest's pointer)
  sub rsp, 40
  call out_way
  add rsp, 40
  test r11d, r11d
  jz .not
  add eax, [out_sum]
  mov [out_sum], eax
  cmp eax, OUT_PUSH
  jb .ret
  mov dword [out_sum], 0
  mov rcx, [cap_win]
  mov rcx, [rcx + win_t.hwnd]
  jmp [g_scr_out]
.not:
  mov dword [out_sum], 0
.ret:
  ret

; eax = scr_leave(): (UI thread) 1: the host's cursor is let out of the window: the capture is over, the
; guest's pointer stays at the edge and its button down.  0: nothing has changed, as no button is held
; any more, or the cursor has gone from the edge
scr_leave:
  PIPE_ENTER                                      ; (the caller's rbp isn't a pipe's)
  sub rsp, 32
  xor eax, eax
  cmp [captured], eax
  je .out
  cmp [g_ms_host], eax
  je .out
  cmp [ui_btn], eax
  je .out
  call out_way
  mov eax, r11d
  test eax, eax
  jz .out
  mov eax, [ui_btn]
  mov [left_btn], eax
  and dword [ui_btn], 0                           ; (so release leaves it down, and g_scr_press)
  call release
  xor eax, eax                                    ; (what the mouse did last isn't the guest's)
  xchg eax, [g_ms_rdx]
  xor eax, eax
  xchg eax, [g_ms_rdy]
  mov eax, 1
.out:
  add rsp, 32
  PIPE_LEAVE
  ret

; eax = scr_return(): (UI thread, after scr_leave) 1: the host's cursor, now in one of our windows
; (scr_over), is captured again, the guest's pointer follows it, and its button is as the person
; holds it.  0: Windows doesn't let that window be the active one, and nothing has changed
scr_return:
  PIPE_ENTER
  push rbx
  sub rsp, 40
  mov rbx, [over_win]
  xor eax, eax
  cmp [left_btn], eax
  je .out
  call GetForegroundWindow
  mov rcx, rax
  test rax, rax
  jz .raise
  call win_of
  test rax, rax
  jnz .front
.raise:
  mov rcx, [rbx + win_t.hwnd]
  call SetForegroundWindow
  test eax, eax
  jz .out
.front:
  call capture
  mov eax, [left_btn]                             ; (the same press goes on)
  mov [ui_btn], eax
  and dword [left_btn], 0
  call scr_pressed
  cmp eax, [ui_btn]
  je .held
  mov ecx, eax
  call press
  shl ecx, 24
  mov eax, [g_ms_hpos]                            ; (where the cursor is: capture, cur_start)
  or eax, ecx
  call ms_push
.held:
  mov eax, 1
.out:
  add rsp, 40
  pop rbx
  PIPE_LEAVE
  ret

; scr_let_go(): (UI thread, after scr_leave) the guest's button goes up, at the edge
scr_let_go:
  cmp dword [left_btn], 0
  je scr_keep.ret
  mov dword [g_vk_input], 1
  mov eax, [g_ms_hpos]                            ; (its last place in the window)
  call ms_push
  and dword [left_btn], 0

; scr_keep(): (UI thread, after scr_leave) the host's cursor is out of it, and the guest's button stays
; down.  It goes up when the person lets go the next click in the window, the one that captures
scr_keep:
  mov eax, [left_btn]
  mov [kept_btn], eax
  and dword [left_btn], 0
  and dword [g_scr_press], ~7
.ret:
  ret

; eax = scr_over(): where the host's cursor is: OVER_*
scr_over:
  sub rsp, 56
  lea rcx, [rsp + 40]                             ; a POINT
  call GetCursorPos
  mov rcx, [rsp + 40]                             ; (by value)
  call WindowFromPoint
  mov rcx, rax
  test rax, rax
  jz .out
  call win_of
  test rax, rax
  jz .out
  mov [over_win], rax
  mov rcx, [rax + win_t.hwnd]
  lea rdx, [rsp + 40]
  call ScreenToClient
  mov rcx, [over_win]
  lea rdx, [rsp + 40]
  call pic_from
  mov r10d, r8d
  mov edx, [rsp + 40]
  mov r8d, [rsp + 44]
  mov eax, OVER_FRAME
  cmp edx, r10d                                   ; (below 0 as well; and the black beside a picture
  jae .out                                        ; is as good as the frame)
  cmp r8d, r9d
  jae .out
  mov eax, OVER_RIM
  sub edx, OUT_RIM
  sub r8d, OUT_RIM
  sub r10d, 2 * OUT_RIM
  cmp edx, r10d
  jae .out
  sub r9d, 2 * OUT_RIM
  cmp r8d, r9d
  jae .out
  mov eax, OVER_IN
.out:
  add rsp, 56
  ret

; eax = scr_pressed(): the mouse's buttons that are held now, L 1, M 2, R 4, as Windows' messages name
; them: the two outer ones can be changed about (SM_SWAPBUTTON), and GetAsyncKeyState doesn't know
scr_pressed:
  push rbx
  push rsi
  sub rsp, 40
  mov ecx, 1                                      ; VK_LBUTTON
  call GetAsyncKeyState
  movzx ebx, ax
  shr ebx, 15
  mov ecx, 2                                      ; VK_RBUTTON
  call GetAsyncKeyState
  movzx esi, ax
  shr esi, 15
  mov ecx, 23                                     ; SM_SWAPBUTTON
  call GetSystemMetrics
  test eax, eax
  jz .named
  xchg ebx, esi
.named:
  lea ebx, [rbx + rsi*4]
  mov ecx, 4                                      ; VK_MBUTTON
  call GetAsyncKeyState
  movzx eax, ax
  shr eax, 15
  lea eax, [rbx + rax*2]
  BACK 40, rbx, rsi

; cur_start(): (UI thread, capture; cur_tick once IRIX's pointer is found while the capture is on
; raw motion) the host's cursor: the target where it is now, then host mode (sys/mouse.asm puts
; the guest's pointer there), the timer, and the cursor built
cur_start:
  sub rsp, 56
  lea rcx, [rsp + 40]                             ; a POINT
  call GetCursorPos
  mov rcx, [cap_win]
  mov rcx, [rcx + win_t.hwnd]
  lea rdx, [rsp + 40]
  call ScreenToClient
  mov rcx, [cap_win]
  mov eax, [rsp + 40]
  mov edx, [rsp + 44]
  call scr_at
  mov [g_ms_hpos], eax                            ; (the target before host mode)
  and dword [g_ms_warp], 0
  xor eax, eax
  mov [g_ms_noptr], eax
  mov [g_ms_found], eax                           ; (a search's from before a release: stale)
  mov [g_ms_bx], eax
  mov [g_ms_by], eax
  mov [bc_x], eax
  mov [bc_y], eax
  mov [g_cur_blank], eax                          ; (until cur_build has looked)
  mov dword [g_ms_host], 1
  mov [g_ms_fb], eax                              ; (after: sys/mouse.asm never sees the plain raw
                                                  ; way between, which would send what it holds)
  mov rcx, [g_windows + win_t.hwnd]               ; (whichever window has the capture)
  mov edx, CUR_TIMER
  mov r8d, CUR_TICK_MS
  xor r9d, r9d
  call SetTimer
  or dword [hc_seq], -1
  call cur_build
  add rsp, 56
  ret

; cur_put(eax = a place): (UI thread) the host's cursor there, and the capture with it if that is
; in the other window
cur_put:
  push rbx
  sub rsp, 48
  mov [rsp + 32], eax
  call scr_point
  mov [rsp + 40], ecx                             ; a POINT, client -> screen
  mov [rsp + 44], edx
  mov rbx, rax
  mov [put_win], rax                              ; (scr_at)
  mov [put_x], ecx
  mov [put_y], edx
  mov eax, [rsp + 32]
  and eax, 0x7fffffff
  mov [put_at], eax
  cmp rbx, [cap_win]
  je .there
  call cap_move
.there:
  mov rcx, [rbx + win_t.hwnd]
  lea rdx, [rsp + 40]
  call ClientToScreen
  mov ecx, [rsp + 40]
  mov edx, [rsp + 44]
  call SetCursorPos
  BACK 48, rbx

; redraw(): every pipe's display drawn anew: the guest's cursor is drawn in it, or no longer is.
; Keeps every register (rbp: pipe 0's)
redraw:
  EACH_PIPE .one
  ret
.one:
  mov dword [g_vk_dirty], 1
  ret

; cur_look() -> rdx = the pipe whose cursor the guest shows (the chips' command bit 6: the glyph
; on), the one its pointer is on if both or neither do; eax = the chips' changes, every pipe's
; (g_cur_seq).  Clobbers rcx, r8, r9
cur_look:
  lea r8, [g_pipes]
  mov ecx, [g_ms_pipe]
  mov rdx, [r8 + rcx*8]
  xor eax, eax
  xor ecx, ecx
.pipe:
  mov r9, [r8 + rcx*8]
  add eax, [r9 + PIPE_OFS(g_cur_seq)]
  test dword [rdx + PIPE_OFS(g_cur_cmd)], 0x40
  jnz .next
  test dword [r9 + PIPE_OFS(g_cur_cmd)], 0x40
  cmovnz rdx, r9
.next:
  inc ecx
  cmp ecx, [g_npipes]
  jb .pipe
  ret

; cur_stop(): (UI thread, release) host mode over, or the capture's raw motion while IRIX's pointer
; was looked for: the timer gone, the guest's cursor drawn by present.comp again, the arrow back
cur_stop:
  sub rsp, 40
  mov dword [g_ms_fb], 0
  mov rcx, [g_windows + win_t.hwnd]
  mov edx, CUR_TIMER
  call KillTimer
  xor ecx, ecx
  mov edx, 32512                                  ; IDC_ARROW
  call LoadCursorA
  add rsp, 40
  mov rcx, rax
  jmp cur_off

; cur_raw(): (UI thread, cur_tick) sys/mouse.asm can't find IRIX's pointer: the capture goes on as
; --raw-mouse's (no host cursor over the window, the guest's drawn by present.comp, the raw motion
; to the guest) while sys/mouse.asm looks for it (g_ms_fb); the timer kept, for cur_tick to see it
; found (g_ms_found)
cur_raw:
  and dword [g_ms_found], 0                       ; (one sys/mouse.asm told twice, as cur_start ran)
  mov dword [g_ms_fb], 1                          ; (before host mode's end: sys/mouse.asm never
  xor ecx, ecx                                    ; sees the raw way without the search)
  jmp cur_off

; cur_off(rcx = the cursor over the window now, 0 none): (UI thread) host mode off: the guest's
; cursor drawn by present.comp again, the host's made from it gone
cur_off:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov dword [g_ms_host], 0
  mov dword [g_cur_blank], 0
  mov dword [g_cur_hosted], 0
  call redraw
  mov rcx, rbx
  call SetCursor
  mov rcx, [hcur]
  and qword [hcur], 0
  and dword [hc_on], 0
  test rcx, rcx
  jz .out
  call DestroyCursor
.out:
  BACK 32, rbx

; cur_tick(): (UI thread, CUR_TIMER while captured with the host's cursor, or on raw motion while
; sys/mouse.asm looks for IRIX's pointer)
;   - sys/mouse.asm can't find IRIX's pointer (g_ms_noptr): the capture goes on as --raw-mouse's
;     while it looks (cur_raw: no host cursor, the guest's drawn, raw motion); once it has found
;     it (g_ms_found: the place the guest's pointer and so its cursor are at), the host's
;     cursor is put there, so nothing jumps, and host mode starts again (cur_start), as at a
;     capture, with no new one (if only a new capture looked again, a session
;     captured during the boot would run on raw motion to its end);
;   - where sys/mouse.asm found the guest moving its own pointer (g_ms_warp), the host's cursor
;     goes too, and the target with it (g_ms_hpos: WM_MOUSEMOVE adds what the mouse does after);
;     g_ms_wseq counts it, for sys/mouse.asm;
;   - the host's cursor is clipped to the guest's pointer's bounds (g_ms_bx, g_ms_by: a grab's
;     window) on its display (g_ms_pipe's), within the picture; a pointer free on the whole
;     display is free in the whole picture, unless X keeps it there for now (g_ms_wall);
;   - the cursor is rebuilt when the guest's glyph, colours or state (g_cur_seq) or the hot spot
;     have changed, or which of its pixels are inside the picture (cur_clip: after a warp;
;     WM_SETCURSOR sees the host's moves)
cur_tick:
  sub rsp, 56
  cmp dword [captured], 0                         ; (a tick KillTimer left queued, after a release)
  je .out
  cmp dword [g_ms_fb], 0
  je .noptr
  xor eax, eax                                    ; on raw motion: IRIX's pointer found?
  xchg eax, [g_ms_found]
  test eax, eax
  jns .out
  call cur_put                                    ; the host's cursor where the guest drew its own,
  call cur_start                                  ; host mode from there
  jmp .out
.noptr:
  cmp dword [g_ms_noptr], 0
  je .warp
  and dword [g_ms_noptr], 0
  call cur_raw
  jmp .out
.warp:
  xor eax, eax
  xchg eax, [g_ms_warp]
  test eax, eax
  jns .bounds
  and eax, 0x7fffffff
  mov [rsp + 48], eax                             ; (the place, for g_ms_hpos)
  call cur_put
  mov eax, [rsp + 48]
  mov [g_ms_hpos], eax
  inc dword [g_ms_wseq]
.bounds:
  mov eax, [g_ms_bx]
  mov edx, [g_ms_by]
  mov ecx, [g_ms_pipe]
  mov r11d, [g_ms_wall]
  test eax, eax                                   ; (none yet)
  jz .glyph
  cmp eax, [bc_x]
  jne .clip
  cmp edx, [bc_y]
  jne .clip
  cmp r11d, [bc_wall]
  jne .clip
  cmp ecx, [bc_pipe]
  je .glyph
.clip:
  mov [bc_x], eax
  mov [bc_y], edx
  mov [bc_pipe], ecx
  mov [bc_wall], r11d
  lea r8, [g_pipes]
  mov r8, [r8 + rcx*8]
  mov r9, [r8 + PIPE_OFS(scr_win)]                ; (a display in the other window: its pointer is
  cmp r9, [cap_win]                               ; on its way to this one)
  jne .free
  test r11d, r11d
  jnz .part
  mov r9d, [r8 + PIPE_OFS(g_vof_w)]               ; the whole display: the whole picture
  dec r9d
  shl r9d, 16
  mov r10d, [r8 + PIPE_OFS(g_vof_h)]
  dec r10d
  shl r10d, 16
  cmp eax, r9d
  jne .part
  cmp edx, r10d
  jne .part
.free:
  lea rcx, [crect]
  call ClipCursor
  jmp .glyph
.part:
  call cur_bounds
.glyph:
  call cur_look
  cmp eax, [hc_seq]
  jne .build
  mov eax, [g_ms_hot]
  cmp eax, [hc_hot]
  jne .build
  mov eax, [g_ms_hot_ok]
  cmp eax, [hc_ok]
  jne .build
  cmp dword [hc_on], 0
  je .out
  call cur_clip
  cmp rax, [hc_clip]
  je .out
.build:
  call cur_build
.out:
  add rsp, 56
  ret

; cur_bounds(eax, edx = the guest's pointer's bounds, x and y, min | max << 16, r8 = the pipe on whose
; display they are): (UI thread) the host's cursor is clipped to the pixels that show them, from the
; middle of the first to that of the last, within the picture (crect)
cur_bounds:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov esi, eax
  mov edi, edx
  mov r11, r8
  mov rbx, [cap_win]
  mov r8d, [crect + 8]                            ; across: the picture's pixels, and the guest's
  sub r8d, [crect]
  mov r10d, [rbx + win_t.w]
  movzx eax, si
  add eax, [r11 + PIPE_OFS(scr_x)]
  call to_host
  add eax, [crect]
  mov [rsp + 32], eax
  shr esi, 16
  mov eax, esi
  add eax, [r11 + PIPE_OFS(scr_x)]
  call to_host
  add eax, [crect]
  inc eax                                         ; (a RECT's right side is past its last pixel)
  mov ecx, [crect + 8]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsp + 40], eax
  mov r8d, [crect + 12]                           ; and down
  sub r8d, [crect + 4]
  mov r10d, [rbx + win_t.h]
  movzx eax, di
  add eax, [r11 + PIPE_OFS(scr_y)]
  call to_host
  add eax, [crect + 4]
  mov [rsp + 36], eax
  shr edi, 16
  mov eax, edi
  add eax, [r11 + PIPE_OFS(scr_y)]
  call to_host
  add eax, [crect + 4]
  inc eax
  mov ecx, [crect + 12]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsp + 44], eax
  lea rcx, [rsp + 32]
  call ClipCursor
  BACK 48, rbx, rsi, rdi

; cur_clip(): (UI thread) which of the host's cursor's pixels are inside the picture, the cursor
; where Windows has it now (GetCursorPos: newer than any message's position) with the hot spot and
; the size it was built with (hc_hs, hc_zoom) -> rax = L | R << 16 | T << 32 | B << 48: its columns
; L..R-1 and rows T..B-1 (each 0..64 * hc_zoom) are inside.  Column c is at x - hot x + c from the
; picture's corner, inside while 0 <= that < W: from hot x - x to W - x + hot x (rows the same with y
; and H; W x H the picture's size in the window).  The cursor can't leave the picture (ClipCursor),
; so the hot spot's own pixel is always inside.
cur_clip:
  sub rsp, 56
  lea rcx, [rsp + 40]                             ; a POINT
  call GetCursorPos
  mov rcx, [cap_win]
  mov rcx, [rcx + win_t.hwnd]
  lea rdx, [rsp + 40]
  call ScreenToClient
  mov rcx, [cap_win]
  lea rdx, [rsp + 40]
  call pic_from
  mov [rsp + 32], r9d
  mov r10d, [hc_zoom]
  shl r10d, 6
  movzx ecx, word [hc_hs]                         ; x
  mov edx, [rsp + 40]
  call .range
  mov r9d, eax
  movzx ecx, word [hc_hs + 2]                     ; y
  mov edx, [rsp + 44]
  mov r8d, [rsp + 32]
  call .range
  shl rax, 32
  or rax, r9
  add rsp, 56
  ret
; (ecx = the hot spot's, edx = the cursor's, r8d = the picture's size, r10d = the cursor's) -> eax =
; first | end << 16
.range:
  mov eax, ecx                                    ; the first inside: hot - position
  sub eax, edx
  cmp eax, 0
  jge .f0
  xor eax, eax
.f0:
  cmp eax, r10d
  jle .f1
  mov eax, r10d
.f1:
  add ecx, r8d                                    ; the end: size - position + hot
  sub ecx, edx
  cmp ecx, 0
  jge .e0
  xor ecx, ecx
.e0:
  cmp ecx, r10d
  jle .e1
  mov ecx, r10d
.e1:
  shl ecx, 16
  or eax, ecx
  ret

; cur_build(): (UI thread) the host's cursor from the guest's: the cursor chips' 64 x 64 glyph of
; 2-bit pixels (CUR_RAM: bit 1's chip, then bit 0's; 8 bytes a row, MSB the leftmost) in the
; DAC's colours 1-3 (CUR_COL, 0x00BBGGRR), 0 transparent, as present.comp draws it; the hot spot
; sys/mouse.asm found (g_ms_hot; 0, 0 while none is).  Where the window shows the picture larger, each
; pixel is hc_zoom x hc_zoom of the host's, the whole number nearest to the picture's scale (1 to
; CUR_ZOOM; never smaller than the guest's).  Built as a cursor resource for
; CreateIconFromResourceEx: the hot spot (two words), a BITMAPINFOHEADER of N x 2 N, N = 64 *
; hc_zoom (the colour rows and the AND mask's), 32-bit colour rows bottom first, then the mask's,
; 1 = transparent.  Only the pixels inside the picture (cur_clip, the cursor where Windows has it):
; the rest are left transparent, and it's built again when that changes (WM_SETCURSOR, cur_tick).
; None while the guest's cursor is off (or a crosshair, which present.comp doesn't draw either);
; if Windows won't make it, present.comp draws the guest's.  The tables can change under it (the
; pipe thread loading a glyph): the next tick sees g_cur_seq moved and builds again.  Of two
; pipes, the one whose cursor the guest shows (cur_look).
cur_build:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  push rbp
  sub rsp, 72
  call cur_look
  mov rbp, rdx
  mov [hc_seq], eax
  mov eax, [g_ms_hot]
  mov [hc_hot], eax
  mov eax, [g_ms_hot_ok]
  mov [hc_ok], eax
  xor r12d, r12d                                  ; the new cursor: none
  mov dword [g_cur_blank], 1                      ; (none shown: sys/mouse.asm's relative mode)
  test dword [g_cur_cmd], 0x40                    ; (the chips' command: 0x48 the glyph on)
  jz .set
  mov rsi, [vk_lut]                               ; (its display tables)
  lea rax, [rsi + (CUR_RAM)*4]                    ; a glyph of no pixels shows nothing too: both
  xor ecx, ecx                                    ; chips' 512 bytes all 0 (SGIQuake's cursor)
  xor edx, edx
.blank:
  or rdx, [rax + rcx*8]
  inc ecx
  cmp ecx, 128
  jb .blank
  test rdx, rdx
  setz dl
  movzx edx, dl
  mov [g_cur_blank], edx
  mov rbx, [cap_win]                              ; the scale: the picture's width over the
  mov ecx, [rbx + win_t.cw]                       ; displays', rounded
  mov edx, [rbx + win_t.ch]
  call scr_fit
  mov r10d, [rbx + win_t.w]
  lea eax, [r8*2 + r10]
  lea ecx, [r10*2]
  xor edx, edx
  div ecx
  mov ecx, 1
  test eax, eax
  cmovz eax, ecx
  mov ecx, CUR_ZOOM
  cmp eax, ecx
  cmova eax, ecx
  mov [hc_zoom], eax
  mov r14d, eax
  mov rdi, [curres_ptr]
  xor eax, eax                                    ; the hot spot, in the glyph
  xor edx, edx
  cmp dword [hc_ok], 0
  je .hs
  movsx eax, word [hc_hot]
  movsx edx, word [hc_hot + 2]
.hs:
  cmp eax, 0
  jge .hx
  xor eax, eax
.hx:
  cmp eax, 63
  jle .hx2
  mov eax, 63
.hx2:
  cmp edx, 0
  jge .hy
  xor edx, edx
.hy:
  cmp edx, 63
  jle .hy2
  mov edx, 63
.hy2:
  imul eax, r14d                                  ; and in the cursor: the middle of that pixel
  imul edx, r14d
  mov ecx, r14d
  shr ecx, 1
  add eax, ecx
  add edx, ecx
  mov [rdi], ax
  mov [rdi + 2], dx
  shl edx, 16
  or eax, edx
  mov [hc_hs], eax
  call cur_clip                                   ; the pixels inside the picture
  mov [hc_clip], rax
  mov r15d, r14d                                  ; r15d: its side, N
  shl r15d, 6
  mov dword [rdi + 4], 40                         ; BITMAPINFOHEADER: N x 2 N (colour + mask), one
  mov [rdi + 8], r15d                             ; plane, 32 bits, BI_RGB
  lea eax, [r15*2]
  mov [rdi + 12], eax
  mov word [rdi + 16], 1
  mov word [rdi + 18], 32
  xor eax, eax
  mov [rdi + 20], eax
  mov [rdi + 24], eax
  mov [rdi + 28], eax
  mov [rdi + 32], eax
  mov [rdi + 36], eax
  mov [rdi + 40], eax
  lea r8, [cur_pal]                               ; the colours: 0 transparent, 1-3 opaque BGRA
  and dword [r8], 0
  mov ecx, 1
.pal:
  mov eax, [rsi + (CUR_COL)*4 + rcx*4]
  mov edx, eax
  movzx edx, dl                                   ; R
  shl edx, 16
  mov r9d, eax
  and r9d, 0xff00                                 ; G
  or edx, r9d
  shr eax, 16
  movzx eax, al                                   ; B
  or edx, eax
  or edx, 0xff000000
  mov [r8 + rcx*4], edx
  inc ecx
  cmp ecx, 4
  jb .pal
  mov rdx, rdi                                    ; all of it transparent: the colours 0, and the
  add rdi, 44                                     ; mask's bits 1
  mov ecx, r15d
  imul ecx, r15d
  mov r11d, ecx
  xor eax, eax
  rep stosd
  mov ecx, r11d
  mov r11, rdi                                    ; r11: the mask
  shr ecx, 5
  dec eax
  rep stosd
  mov rdi, rdx
  movzx r13d, word [hc_clip + 4]                  ; its rows T .. B-1
.row:
  movzx eax, word [hc_clip + 6]
  cmp r13d, eax
  jae .rows
  mov eax, r13d                                   ; r8, r9: the glyph's row there, 64 pixels, bit 1
  xor edx, edx                                    ; and bit 0 of each, the leftmost in bit 63
  div r14d
  mov r8, [rsi + (CUR_RAM)*4 + rax*8]
  mov r9, [rsi + (CUR_RAM + 128)*4 + rax*8]
  bswap r8
  bswap r9
  lea eax, [r15 - 1]                              ; r10, rbx: its colours and its mask, the bitmap's
  sub eax, r13d                                   ; last row first
  imul eax, r15d
  lea r10, [rdi + rax*4 + 44]
  shr eax, 3
  lea rbx, [r11 + rax]
  movzx ecx, word [hc_clip]                       ; its columns L .. R-1
.column:
  movzx eax, word [hc_clip + 2]
  cmp ecx, eax
  jae .column_end
  mov eax, ecx                                    ; the glyph's pixel there
  xor edx, edx
  div r14d
  mov edx, 63
  sub edx, eax
  xor eax, eax
  bt r8, rdx
  adc eax, eax
  bt r9, rdx
  adc eax, eax
  jz .clear
  lea rdx, [cur_pal]
  mov eax, [rdx + rax*4]
  mov [r10 + rcx*4], eax
  mov eax, ecx                                    ; (the mask's bytes have their leftmost pixel in
  xor eax, 7                                      ; bit 7)
  btr [rbx], eax
.clear:
  inc ecx
  jmp .column
.column_end:
  inc r13d
  jmp .row
.rows:
  mov eax, r15d                                   ; CreateIconFromResourceEx(res, size, FALSE
  imul eax, eax                                   ; (a cursor), 0x00030000, N, N,
  lea edx, [rax*4 + 44]                           ; LR_DEFAULTCOLOR)
  shr eax, 3
  add edx, eax
  mov rcx, rdi
  xor r8d, r8d
  mov r9d, 0x00030000
  mov [rsp + 32], r15
  mov [rsp + 40], r15
  mov dword [rsp + 48], 0
  call CreateIconFromResourceEx
  mov r12, rax
.set:
  mov rcx, r12
  call SetCursor
  mov rcx, [hcur]
  mov [hcur], r12
  xor eax, eax
  test r12, r12
  setnz al
  mov [hc_on], eax
  mov eax, 1                                      ; present.comp's cursor off, unless Windows
  test dword [g_cur_cmd], 0x40                    ; wouldn't make the guest's glyph a cursor
  jz .hosted
  mov eax, [hc_on]
.hosted:
  cmp eax, [g_cur_hosted]                         ; (a redraw when that changes)
  je .same
  mov [g_cur_hosted], eax
  mov rbp, [g_pipes]
  call redraw
.same:
  test rcx, rcx
  jz .out
  call DestroyCursor
.out:
  add rsp, 72
  pop rbp
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; LRESULT kb_hook(nCode, wParam, lParam = KBDLLHOOKSTRUCT *): while captured, every key goes to
; the guest (vkCode +0, scanCode +4, flags +8) and is eaten; Ctrl+Alt with no other key since
; both were up releases (after the guest has seen them go down: release sends the ups).
; Autorepeat isn't passed on (the X server repeats keys itself).
kb_hook:
  test ecx, ecx
  js .next
  cmp dword [captured], 0
  je .next
  push rbx
  push rsi
  PIPE_ENTER                                      ; (Windows' call: release's rbp)
  sub rsp, 32
  mov ebx, [r8]                                   ; vkCode
  mov esi, [r8 + 8]                               ; flags
  mov eax, [r8 + 4]                               ; the scan code -> the IRIS code
  and eax, 0x7f
  lea r10, [kb_plain]
  test esi, LLKHF_EXTENDED
  jz .plain
  lea r10, [kb_ext]
.plain:
  movzx eax, byte [r10 + rax]
  cmp eax, 0xff
  je .track
  lea r10, [kb_down]
  test esi, LLKHF_UP
  jnz .up
  cmp byte [r10 + rax], 0
  jne .track                                      ; (a repeat)
  mov byte [r10 + rax], 1
  jmp .send
.up:
  cmp byte [r10 + rax], 0
  je .track                                       ; (never sent down)
  mov byte [r10 + rax], 0
  or eax, 0x80
.send:
  call kb_push
  mov dword [g_vk_input], 1
.track:                                           ; Ctrl / Alt / another key
  xor ecx, ecx                                    ; ecx: 1 Ctrl, 2 Alt, 0 other
  cmp ebx, 0x11                                   ; VK_CONTROL, VK_LCONTROL, VK_RCONTROL
  je .ctrl
  cmp ebx, 0xa2
  je .ctrl
  cmp ebx, 0xa3
  je .ctrl
  cmp ebx, 0x12                                   ; VK_MENU, VK_LMENU, VK_RMENU
  je .alt
  cmp ebx, 0xa4
  je .alt
  cmp ebx, 0xa5
  je .alt
  jmp .which
.ctrl:
  mov ecx, 1
  jmp .which
.alt:
  mov ecx, 2
.which:
  test esi, LLKHF_UP
  jnz .released
  test ecx, ecx
  jnz .mod
  mov dword [kb_other], 1
  jmp .eat
.mod:
  cmp ecx, 1
  jne .modalt
  mov dword [kb_ctrl], 1
  jmp .combo
.modalt:
  mov dword [kb_alt], 1
.combo:
  cmp dword [kb_ctrl], 0
  je .eat
  cmp dword [kb_alt], 0
  je .eat
  cmp dword [kb_other], 0
  jne .eat
  call release                                    ; Ctrl+Alt
  call GetTickCount                               ; (still held: win_key)
  and eax, ~1
  mov [kb_combo], eax
  cmp qword [host_in], 0
  je .eat
  mov dword [free_keys], KEYS_CTRL | KEYS_ALT
  jmp .eat
.released:
  cmp ecx, 1
  jne .relalt
  and dword [kb_ctrl], 0
.relalt:
  cmp ecx, 2
  jne .relboth
  and dword [kb_alt], 0
.relboth:
  mov eax, [kb_ctrl]
  or eax, [kb_alt]
  jnz .eat
  and dword [kb_other], 0
.eat:
  add rsp, 32
  PIPE_LEAVE
  pop rsi
  pop rbx
  mov eax, 1
  ret
.next:
  mov r9, r8                                      ; CallNextHookEx(0, nCode, wParam, lParam)
  mov r8, rdx
  mov edx, ecx
  xor ecx, ecx
  jmp CallNextHookEx

PIPE_STATE_FITS PS_SCREEN
