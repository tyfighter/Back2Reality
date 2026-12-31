;
; control.inc - what comes to B2R's control thread (host/control.asm)
;

%ifndef CONTROL_INC
%define CONTROL_INC 1

; another program's requests (tools/drive.py): WM_COPYDATA's dwData; the answer is SendMessage's
MC_INSERT     equ 1                               ; "C,ID,PATH": into the CD-ROM drive (host/media.asm)
MC_EJECT      equ 2                               ; "C,ID"
MC_FORCE      equ 3                               ; "C,ID": out, locked or not
MC_PUT        equ 4                               ; files into IRIX, files out of it (host/copyui.asm):
MC_GET        equ 5                               ;   the copy's number
MC_ANSWER     equ 6                               ; a copy's number: what came of it (CR_*)
MC_STOP       equ 7                               ; ... it is to be stopped
MC_SHARE      equ 8                               ; "ro" or "", and a folder: IRIX may use it
MC_UNSHARE    equ 9                               ; its name in IRIX: not any more (host/shareui.asm)
MC_OUT        equ 10                              ; a folder: what is dragged in IRIX now is copied there
                                                  ;   (host/dragout.asm): 1
MC_OUTED      equ 11                              ; what has come of that: 0: nothing yet; else
OUT_DONE      equ 1                               ;   1: it was copied; bits 8 to 15: the copies' worst
                                                  ;   CR_*, bits 16 up: how many files and folders;
OUT_NOTHING   equ 2                               ;   2: no files are dragged;
OUT_NOX       equ 3                               ;   3: IRIX's X server can't be asked;
OUT_STAYS     equ 4                               ;   4: as 1, but IRIX's drag didn't end
MC_SIZE       equ 12                              ; "WxH[,WxH[,WxH]]": the pipes' desktops from their X
                                                  ;   servers' next start on (host/sizeui.asm)

; the messages of its window
WM_CLOSED     equ 0x8001                          ; lParam = a CD's disc_t, done with
WM_CHOSEN     equ 0x8002                          ; wParam = an item of a window's menu, lParam = the
                                                  ;   window
WM_MENUS      equ 0x8005                          ; a window was made again: its menus are to say what is so
WM_DROPPED    equ 0x8003                          ; wParam = files dropped on it (an HDROP), lParam =
                                                  ;   the window

; the items of the window's menu: WM_SYSCOMMAND's low 4 bits are Windows' own, and so is what is
; from 0xf000 up
MENU_DRIVES   equ 0x1000                          ; the CD-ROM drives' (to 0x13ff)
MENU_COPY     equ 0x1400                          ; copying's
MENU_SHARE    equ 0x1800                          ; the shared folders' (to 0x1a1f)
MENU_SIZE     equ 0x1c00                          ; the desktop's size's (to 0x1cff)

WINS_MAX      equ 3                               ; the windows there can be, each with those items:
                                                  ;   one a pipe (gfx/pipe.inc PIPES_MAX)

; ctl_ask's answer when the main thread hasn't done what was asked, and won't
ASK_SILENT    equ -1

%endif
