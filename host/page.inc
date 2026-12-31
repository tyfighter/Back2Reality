;
; page.inc - what a running machine and B2R's interface share: a piece of memory that the machine's process
; makes (host/page.asm) and the interface reads (ui/process.asm), and the messages between their windows
;
%ifndef PAGE_INC
%define PAGE_INC 1

; Its name: Local\b2r- and the process's number.  The machine writes it, but for the lines that say the interface does
PAGE_MAGIC   equ 'VDPG'
PAGE_VERSION equ 1
PAGE_KEYS    equ 4096                             ; (powers of two)
PAGE_CON     equ 256 << 10
PAGE_CDS     equ 4
PAGE_ASK     equ 2048
; A picture of the screen as it is now is in another piece, once one was asked for (.shot): the same name and
; "-screen", .shot_w x .shot_h pixels 0x00RRGGBB, the top row first
PAGE_SCREEN  equ 2560 * 2048 * 4                  ; bytes: the largest desktop there is

struc page_t
  .magic:    resd 1                               ; written last, once the rest is right
  .version:  resd 1
  .pid:      resd 1
  .up:       resd 1                               ; 1: IRIX is up
  .hwnd:     resq 1                               ; its window; 0: none, no RealityEngine
  .ctl:      resq 1                               ; its control thread's (host/control.asm)
  .m_size:   resq 1                               ; its menus (HMENU): the desktop's size,
  .m_copy:   resq 1                               ;   copying,
  .m_share:  resq 1                               ;   shared folders,
  .m_cd:     resq PAGE_CDS                        ;   its CD-ROM drives,
  .cds:      resd 1                               ;   so many
  .displays: resd 1
  .w:        resd 1                               ; IRIX's desktop
  .h:        resd 1
  .fps:      resd 1                               ; pictures a second
  .taken:    resd 1                               ; 1: IRIX has the mouse and the keyboard
  .full:     resd 1                               ; 1: its window fills the monitor
  .cpus:     resd 1
  .turns:    resd 1                               ; counts up as long as the machine's main thread turns
  .beat:     resd 1                               ; ... each time .fps, .load and .acts are written anew
  .stopping: resd 1                               ; what is being done to end it: PS_*
  .load:     resb 64                              ; how busy each processor's thread is, 0 to 100
  .acts:     resd 8                               ; how often each kind of device did something: PA_*
  .ui:       resd 1                               ; the interface's process; 0: it has let go of the machine (the interface's)
  .shot:     resd 1                               ; counted up: a picture of the screen is wanted (the interface's)
  .shot_n:   resd 1                               ; ... as far as they are there
  .shot_w:   resd 1
  .shot_h:   resd 1
  .keys_in:  resd 1                               ; what is typed on its console: written so far (the interface's),
  .keys_out: resd 1                               ;   and taken
  .disc_n:   resd 1                               ; counted up when .discs changes
             resd 1
  .con_n:    resq 1                               ; what its console said: bytes so far, the last PAGE_CON in .con
  .folder:   resw 260                             ; --home's
  .discs:    resw PAGE_CDS * 260                  ; what is in each CD-ROM drive: a path, or nothing
  .insert:   resw 260                             ; what is to go into one: a path (the interface's; WM_INSERT)
  .ask_n:    resd 1                               ; counted up when it has something to say, or to ask:
  .ask_kind: resd 1                               ;   which answers there are, Windows' MB_*,
  .ask_said: resd 1                               ;   which it was (the interface's): .ask_n << 8 | Windows' ID*,
  .ask:      resw PAGE_ASK                        ;   and the text
  .keys:     resb PAGE_KEYS                       ; (the interface's)
  .con:      resb PAGE_CON
endstruc
PA_DISK      equ 0                                ; .acts
PA_CD        equ 1
PA_NET       equ 2
PA_SOUND     equ 3
PA_SHARE     equ 4
PS_NONE      equ 0                                ; .stopping
PS_ASKED     equ 1                                ; IRIX was told to shut down
PS_CANT      equ 2                                ; it can't be told: its disk isn't set up for that

; to its window
WM_SCR_HOST  equ 0x8000 + 4004                    ; wParam: the window it is to lie in; lParam: where there: x, y, how
                                                  ;   wide, how high, 16 bits each; 0 wide: hidden.  Or wParam 0: in none:
                                                  ;   lParam HOST_HIDE or HOST_OWN
HOST_HIDE    equ 0                                ; out of sight
HOST_OWN     equ 1                                ; a window of its own, as without the interface
WM_SCR_FULL  equ 0x8000 + 4005                    ; wParam 1: over all of the monitor, 0: not any more
WM_SCR_FRONT equ 0x8000 + 4006                    ; wParam 1: the window it lies in is the active one, 0: it isn't
WM_SCR_UNDER equ 0x8000 + 4007                    ; wParam: a window that is to be seen: right behind that one
; to its control thread's
WM_STOPIT    equ 0x8004                           ; wParam: STOP_*
STOP_DOWN    equ 0                                ; IRIX shuts down, and the machine ends then
STOP_AGAIN   equ 1                                ; ... and starts again
STOP_NOW     equ 2                                ; the plug
WM_INSERT    equ 0x8006                           ; wParam: a CD-ROM drive's number: page_t.insert into it
; to the interface's window (WM_SCR_HOST's): from the machine
WM_HOSTED    equ 0x8000 + 5000                    ; wParam: HOSTED_*, lParam: the process's number
HOSTED_FREE  equ 0                                ; the mouse and the keyboard are Windows' again

%endif
