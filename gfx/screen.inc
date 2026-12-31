;
; screen.inc - the host's windows (gfx/screen.asm), as gfx/vk.asm presents them
;

%ifndef SCREEN_INC
%define SCREEN_INC 1

SWAP_MAX        equ 8                             ; a window's swapchain images at most

; a window.  g_windows has PIPES_MAX of them, g_nwindows used (gfx/screen.asm scr_place).
struc win_t
  .hwnd:        resq 1                            ; Windows' handle (0: not made, or g_vk_nowin)
  .w:           resd 1                            ; its picture, the guest's pixels: the displays in
  .h:           resd 1                            ;   it, at their places (each pipe's scr_x, scr_y)
  .displays:    resd 1                            ; how many pipes' displays it shows
  .covered:     resd 1                            ; 1: they leave none of it uncovered
  .surface:     resq 1                            ; Vulkan's (gfx/vk.asm): its surface, its
  .swapchain:   resq 1                            ;   swapchain, that one's images, and a semaphore
  .imgs:        resq SWAP_MAX                     ;   an image (make_swapchain)
  .done:        resq SWAP_MAX
  .n:           resd 1                            ; how many images
  .mode:        resd 1                            ; its present mode
  .last:        resq 1                            ; QPC: its last present, and its last at a guest's
  .last_swap:   resq 1                            ;   swap (scr_gate: a window of more displays)
  .fresh:       resd 1                            ; what its last present didn't show: SHOW_NEW and
                                                  ;   SHOW_SWAP << 2 n for pipe n's display
  .presents:    resd 1                            ; its presents, and those that showed a swap of
  .both:        resd 1                            ;   every pipe's (more displays)
  .stale:       resd 1                            ; its swapchain is to be looked at (gfx/vk.asm
                                                  ;   swap_again): STALE_*
  ; the picture is as large in the window as that lets it be (gfx/screen.asm scr_fit)
  .cw:          resd 1                            ; its client area, the host's pixels, as Windows
  .ch:          resd 1                            ;   last said (WM_SIZE)
  .big:         resd 1                            ; 1: it is maximised, or fills the screen,
  .full:        resd 1                            ; 1: and it fills the screen (win_full)
  .aw:          resd 1                            ; the client area B2R last gave it (win_auto):
  .ah:          resd 1                            ;   another is the person's choice
  .ow:          resd 1                            ; the picture's size that the window goes by: not
  .oh:          resd 1                            ;   .w and .h while a new one waits (win_newsize)
  .sw:          resd 1                            ; the swapchain's size (gfx/vk.asm sc_size)
  .sh:          resd 1
  .hidden:      resd 1                            ; 1: it is out of sight, where the interface has it
                                                  ;   (gfx/screen.asm win_host): no presents
endstruc
STALE_OLD       equ 1                             ; a present or an acquire has said out of date
STALE_SIZE      equ 2                             ; the client area has another size
STALE_LOST      equ 4                             ; .hwnd is another window: its surface is to be, too

; what a present has to show (vk_present's flags, win_t.fresh)
SHOW_NEW        equ 1                             ; the pipe's display has changed
SHOW_SWAP       equ 2                             ; ... as its guest has swapped buffers
SHOW_SWAPS      equ SHOW_SWAP * 0x15              ; every pipe's SHOW_SWAP in win_t.fresh (three:
                                                  ; gfx/screen.asm checks PIPES_MAX)

; a place on the pipes' displays, in one word: x | y << 12 | the pipe << 27 (the mouse's: where the
; host's cursor is, where the guest's is to go).  Bits 24-26 are a mouse event's buttons, and 31
; says that there is one (g_ms_warp, g_ms_found; an MS_REL event).
PLACE_Y         equ 12
PLACE_PIPE      equ 27

; a message that any thread of B2R's can post to a window: the Esc key is typed in the guest
WM_SCR_ESC      equ 0x8000 + 4000
; and one of tools/drive.py's: its input is over, a click takes the mouse and keyboard again
WM_SCR_GIVE     equ 0x8000 + 4001
; a display in the window has another size (scr_sized): IRIX has loaded another video format
WM_SCR_SIZE     equ 0x8000 + 4002
; and one more that any thread can post: IRIX's X server is to start again (host/sizeui.asm), which it
; does by keys of SGI's (gfx/screen.asm again_keys): they are typed in the guest
WM_SCR_AGAIN    equ 0x8000 + 4003

; the items of the title bar's menu that are the window's own (WM_SYSCOMMAND's words: the low four bits
; are Windows', host/control.asm has those from 0x1000 on)
MENU_FULL       equ 0x0100                        ; it fills the screen, or no longer (win_full)
MENU_ACTUAL     equ 0x0110                        ; a pixel of the guest's is one of the host's

; the smallest desktop IRIX is given (--size, a window's menu): SGI's smallest format's
DESK_MINW       equ 640
DESK_MINH       equ 480

; where the host's cursor is (scr_over)
OVER_NONE       equ 0                             ; over no window of ours
OVER_FRAME      equ 1                             ; over one's title bar or border
OVER_RIM        equ 2                             ; over its displays, near an edge
OVER_IN         equ 3                             ; well inside

%endif
