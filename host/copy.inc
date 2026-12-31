;
; copy.inc - files into IRIX and out of it, while it runs (host/copy.asm): what to ask, and the answers
;

%ifndef COPY_INC
%define COPY_INC 1

CJ_USER       equ 32                              ; room for a user's name,
CJ_DIR        equ 1024                            ;   and for a path in IRIX
COPY_NAME     equ 256                             ; ... for a name in Windows, UTF-16 (copy_name)

; a copy: what is asked (copy_new: its memory, zeros; copy_queue: go)
struc cj_t
  .next:    resq 1
  .hwnd:    resq 1                                ; the window of a person who sees how far it is, is
                                                  ;   asked and is told; 0: nobody is there
  .win:     resq 1                                ; CJ_IN: the Windows files and folders, UTF-16, each
                                                  ;   with its 0, and one 0 more; CJ_OUT: the Windows
                                                  ;   folder to copy to
  .names:   resq 1                                ; CJ_OUT: what to copy, names in .dir, bytes, each
  .globs:   resq 1                                ;   with its 0, and one 0 more; and patterns for
                                                  ;   names, as IRIX's shell knows them (0: none)
  .kind:    resd 1                                ; CJ_*
  .flags:   resd 1                                ; CJF_*
  .num:     resd 1                                ; copy_queue's number for it
            resd 1
  .user:    resb CJ_USER                          ; IRIX's user; '': whoever is logged in on its screen
  .dir:     resb CJ_DIR                           ; the folder in IRIX, from the user's home if it isn't
                                                  ;   a whole path; CJ_IN: '': the user's Desktop
endstruc
CJ_IN         equ 1                               ; Windows to IRIX
CJ_OUT        equ 2                               ; IRIX to Windows
CJ_LIST       equ 3                               ; what is in .dir, to .hwnd (WM_LISTED)
CJ_RUN        equ 4                               ; no copy: .dir is an order for .user's shell, which is to be
                                                  ;   done, and what it says doesn't matter (host/page.asm)

; CJ_LIST's answer, posted to .hwnd: wParam = CR_*; with CR_DONE lParam = the folder's whole path, then
; its names, bytes, each with its 0, and one 0 more, for .hwnd to free (os_vfree): the folders' names
; end in a /
WM_LISTED     equ 0x8010

; what has the name of something that is to be copied (neither: the person is asked, or nothing is
; copied: CR_THERE)
CJF_OVER      equ 1                               ; is written over
CJF_BOTH      equ 2                               ; stays, and the new one is another "~1"

; what came of it (copy_answer)
CR_WAIT       equ 0                               ; it is waiting, or being done
CR_DONE       equ 1
CR_PART       equ 2                               ; done, but something was left out, or IRIX complained
CR_STOPPED    equ 3                               ; the person has stopped it
CR_SILENT     equ 4                               ; IRIX doesn't answer on its Ethernet
CR_NOSHELL    equ 5                               ; it has no rshd
CR_LOGIN      equ 6                               ; its rshd doesn't let B2R in
CR_NOBODY     equ 7                               ; nobody is logged in on its screen
CR_DIR        equ 8                               ; the folder in IRIX can't be used
CR_ROOM       equ 9                               ; there isn't room for it
CR_THERE      equ 10                              ; something of that name is there
CR_OPEN       equ 11                              ; Windows can't read it
CR_WRITE      equ 12                              ; Windows can't write it
CR_NONE       equ 13                              ; there is nothing of that name in IRIX
CR_BROKEN     equ 14                              ; the connection to IRIX broke off
CR_FAULT      equ 15                              ; IRIX's answer makes no sense, or no memory
CR_DENIED     equ 16                              ; the user may not write in the folder in IRIX

%endif
