;
; drop.asm - files dropped on B2R's window go to the place in IRIX that they were dropped on: into
; the folder whose window or icon is there, or to the program whose icon it is.  docs/files.md "Drops"
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  IRIX's desktop takes what other programs drag there, also one that runs on another machine.  B2R
;  is such a program: a client of IRIX's X server (host/xclient.asm) that makes a drag at the place
;  where the pointer is, and drops at once.  So the files go where the window says, with the desktop's
;  own code, as the user who is logged in, and with IRIX's own questions and complaints: that one
;  may not write there, or that there is a file of that name.
;
;  The files.  A drop says only what the files are called, so they have to be in IRIX.  They are, in
;  /host/.dropN, a folder that only the file server knows (host/share.asm, "What was dropped"), and
;  nothing was copied for that: their bytes are read from Windows when the desktop copies them.
;  With each name goes where its icon is to stand: in rows, from the pointer on (shape, record).  If
;  that isn't said, the desktop puts all on one spot and then looks for a free one for each, 25 pixels
;  to the right and down at a time, with a look at every icon there is for every step: 6.2 was at it
;  for five minutes with 1,200 of 3,000 files, and 5.3 took 20 s for all of them.
;
;  The drag is Motif's, version 1.2's, of its dynamic kind: the window under the pointer says itself
;  whether it takes something at that place.  A program with such windows has a property on each,
;  _MOTIF_DRAG_RECEIVER_INFO.  The messages are ClientMessages of 20 bytes (message):
;    to it    TOP_LEVEL_ENTER  there is a drag; it comes from this window, which says what it has
;    to it    DRAG_MOTION      the pointer is here; the drag can move, copy
;    from it  DRAG_MOTION or DROP_SITE_ENTER   here it can be dropped, or not (site)
;    to it    TOP_LEVEL_LEAVE  the drag has left: Motif says so before a drop too, and a folder under
;                              the pointer stays blue without it (away)
;    to it    DROP_START       dropped
;  Then it asks for the files as for any selection of X's (answer): SelectionRequests for _SGI_ICON,
;  and at last for XmTRANSFER_SUCCESS or XmTRANSFER_FAILURE, which is how it says that it is done.
;  What the drag has to offer is a number: that of a list of atoms in a table that all programs on the
;  display share (targets).  _SGI_ICON is SGI's own: for each file "Category:File Name:" and its path,
;  with a 0 after it (record).
;  CONFIRMED: read out of IRIX 5.3's libXm, and of libdesktopIcon and desktopManager of 5.3 and 6.2,
;  with IDA, and tried on both, 2026-12-15.  6.5's desktop is another program; what is different with that
;  one is below.
;
;  Move or copy.  The desktop, its background and a folder's window (FmBackground, FileManager), is
;  offered to move the files.  They are on a file system of their own (host/share.inc, DISK_DROP), so IRIX
;  copies them, into /host too, and removes those in /host/.dropN, of which Windows hears nothing.  With a
;  copy it would do the same but for one thing: a program's icon would start the program without the file.
;  Everything else is offered a copy.  The Icon Catalog is offered nothing: it would only remember where
;  the files were.
;
;  The desktop's background takes files only on an icon that has a use for them: a folder's, the
;  dumpster's, a program's.  Dropped anywhere else they would become icons that stand for what is in
;  /host/.dropN, and that is gone soon.  It doesn't say so when it is asked.  But it paints an icon blue
;  that takes what is dragged over it.  So a drag passes over the place first, and B2R looks whether
;  that changes the picture there (probe).
;
;  6.5's desktop (fm).  Its background shows what is in ~/Desktop, so files can be dropped anywhere on it.
;  But what it may move there it doesn't move: it makes symbolic links, to /host/.dropN.  So it is
;  offered a copy, and then it copies, and asks about names that are there already.  That goes for one
;  portion (MOST): what is only copied stays in /host/.dropN, so nothing would say when the next one can
;  go (taken).  With more of them B2R looks for an icon there, as above, and if there is none, all go
;  to ~/Desktop by way of host/copy.asm.
;  That window has neither a name nor a class.  Another one of its program's has (beside).
;  Whether an icon takes the files goes by their types, which it asks the drag for when that comes in.
;  After that it looks at the icons only when the pointer moves.  So it gets a second DRAG_MOTION at the
;  same place (.typed).  With one alone, the icon that took the last drag gets this one, too, wherever it
;  is: that one stays lit.
;  The Icon Catalog is a program of its own there, with a class of its own.
;  CONFIRMED: read out of 6.5.22's libimdIconPanel with IDA, and live, 2026-12-17.
;
;  How many at a time (.most).  Before it does anything with the files, the desktop has fam watch each
;  of them, and fam says the path of each three times.  The desktop reads none of that until it is done.
;  When the sockets between the two are full of it, fam reads nothing either; and when those in the
;  other direction are full, too, each waits for the other, for good.  3,000 files did that to 6.2's
;  background, and 10,000 to a folder's window.  CONFIRMED on 6.2 with icrash and the stacks of both,
;  2026-12-15, and in 6.5.5.  So a drag has only as many files as the desktop can tell fam of
;  without having to wait: some 600 with short names.
;  In a folder's window it has fewer, some 200 to 300, since the new icons stay selected there.  The
;  next click on any icon has the desktop write the paths of all that are selected into 10,000 bytes of
;  its stack, without a look at how long they are: if they are longer, it crashes, and with it go all
;  folders' windows and the icons of the background.  That needs no B2R: "Select All" in a folder that
;  IRIX's own cp has filled, and a click.  CONFIRMED on 6.2, 2026-12-16, with the core file and IDA
;  (SelectionList::setEnvVariables, 0d527dc4 in its libdesktopIcon); 5.3's has the same code (0d58eeb0).
;  6.5's desktop has neither fault: 7,000 files went into a folder's window at once, and were selected
;  when an icon was clicked (live, 6.5.22, 2026-12-17).  So there they all go in one drag, up to that many
;  (MOST; .new).  That is better anyway: its window scrolls down to the last of them when it shows them, and
;  the places of more icons would be counted from there.
;  The next files go in another drag, when IRIX has gone on with the last ones: a folder's window takes
;  them out of /host/.dropN when it has copied them.  As long as it has taken none, it has a question
;  for the person, or they have stopped it, and then they want no more of them (taken).
;
;  Where the next ones go.  All of them belong where the first ones went, but by then something else
;  may be under the pointer: a folder that was among the first has its icon there, and would get the
;  others.  So B2R looks in the same way at a folder's window that is to get several portions: if
;  there is an icon that takes files, they all go there; if not, all go to the window's top left corner,
;  where no icon can be.  And a window that has been closed, or shows another folder by now, gets no more
;  of them (still).
;
;  One drag at a time.  There is one pointer, and Motif counts on that.  What has come of drags a program
;  takes together, for all of its windows, and doesn't ask who sent it; it knows a drag by its time alone;
;  and as long as it has one of its own, it throws away what comes of others.  So of two drops on two
;  folders the first went into the second's, and 3,000 files stopped coming in when an icon was dragged
;  with the mouse in IRIX.  CONFIRMED: live on 6.2, 2026-12-16, and with IDA in both (5.3's libXm:
;  0e3ae5b8, 0e3ae428, 0e3ae864; 6.2's: 0e262a50).  So ours take turns, from TOP_LEVEL_ENTER to
;  DROP_START, each with a time of its own, and wait while a button of IRIX's mouse is down (turn, pass);
;  and one that isn't answered begins again.  After that, the desktop copies for as many drops at once as
;  there are.
;
;  Who doesn't take them.  Most programs, a login screen, the background where no icon takes them, and
;  5.3's background in most sessions: then the files are copied to the user's Desktop, as they are if
;  there is no X server, no /host, or no answer (host/copyui.asm copy_files).  If a window that had begun
;  with them says that it failed, they aren't: a person has stopped it, or was told.
;  5.3's Motif gives its windows the property, and the routine that the messages go to, from a timer
;  (libXm's _XmIEndUpdate, 0e2891fc).  It passes over a window that isn't there yet, and forgets it.  When
;  somebody logs in, that happens to the background as a rule: in all but 4 of some 20 sessions.  Drags
;  from its own folders' windows reach it without.  CONFIRMED: live, 2026-12-16, and with IDA.
;
;  Who runs what.  A drop is a thread of its own, which lasts as long as the desktop takes with the
;  files: it asks for XmTRANSFER_SUCCESS when all are there, or as soon as it has a question for the
;  person.  Everything of the drop is in its dr_t, and rbx is that everywhere here.  The log is the main
;  thread's: lines for it wait (drop_tick).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "xclient.inc"
%include "share.inc"
%include "dialog.inc"
%include "screen.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)

default rel
bits 64

global drop_files, drop_tick, drop_say

extern xc_open, xc_close, xc_limit, xc_req, xc_send, xc_reply, xc_event ; (host/xclient.asm)
extern xc_atoms, xc_prop, xc_set, xc_mail, xc_why
extern stage_new, stage_add, stage_seen, g_mounted ; (host/share.asm)
extern copy_files                                 ; (host/copyui.asm)
extern dlg_tell, dlg_error                        ; (host/dialog.asm)
extern os_valloc, os_vfree, os_thread             ; (sys/osutil.asm)
extern log_str, log_nl                            ; (sys/log.asm)
extern GetTickCount64, Sleep, CloseHandle, WideCharToMultiByte
extern CreateMutexA, WaitForSingleObject, ReleaseMutex

OPEN_MS       equ 5000                            ; ms until it is known which window gets the files,
SITE_MS       equ 3000                            ;   until that says whether it takes them,
TRIES         equ 3                               ;     which it is asked so often,
TRIES_NEXT    equ 10                              ;     and the next portion's, since it may be busy,
ASK_MS        equ 5000                            ;   until it asks for them,
SERVE_MS      equ 30000                           ;   until the server has taken an answer,
SEEN_MS       equ 1000                            ;   and until IRIX has looked for them in /host
ALIVE_MS      equ 10000                           ; how often we look whether the window is still there
AHEAD_MS      equ 100                             ; a drag's time can be ahead of the clock, up to this
HELD_MS       equ 60000                           ; a person's time for a drag with the mouse in IRIX,
WAIT_MS       equ 600000                          ;   and for a question, before the next portion;
LOOK_MS       equ 250                             ;   how often we look whether that is over
FAM_ROOM      equ 57344                           ; bytes that the desktop may write to fam for a
                                                  ;   portion: half of what the sockets hold;
FAM_FILE      equ 80                              ;   for each file it writes its name and these
SELECTED      equ 9000                            ; bytes of a portion's paths in a folder, with a blank
                                                  ;   after each: the desktop has room for 10,000
PATH_MAX      equ 1024                            ; bytes of a path in IRIX, at most
MOST          equ 7000                            ; so many files go at a time on 6.5's desktop, at
                                                  ;   most: that many were tried there
%if FAM_ROOM / (FAM_FILE + 1) > MOST
%error "an older desktop's portion has no room in dr_t.value"
%endif
BESIDE        equ 640                             ; pixels: the middle of an icon, and its picture, are at
ABOVE         equ 30                              ;   most that far from any place on it: names can be long
%if (2*BESIDE) * (2*ABOVE) * 4 + 32 > XPKT
%error "a picture has no room in xc_t.pkt"
%endif
PARTS         equ 64                              ; a picture's parts, side by side: at least one of them
                                                  ;   has nothing but the icon's picture,
LOOKS         equ 5                               ;   and so many pictures show whether that changes
LAST          equ LOOKS - 1                       ; a drag's last time is so much after its first
TABLE_MAX     equ 64 << 10                        ; bytes of the table of targets
RECORD        equ 1024                            ; ... of a file in _SGI_ICON's value, at most
TITLE         equ 200                             ; ... of a window's title
BESIDES       equ 16                              ; windows of one program looked at (a multiple of 4)
TEXT_MAX      equ 1500                            ; a line's or a message's characters,
SHOWN_MAX     equ 600                             ;   and those of a path in it
LINE          equ 8 << 10                         ; a line that waits for the log: its bytes

; how icons stand in a folder's window, in pixels: as the desktop puts them itself
ICON_X        equ 37                              ; an icon's middle, from its place
ICON_Y        equ 15
ROW           equ 84                              ; from one row to the next
HALF          equ 52                              ; half of a column: the desktop moves every icon to a
                                                  ;   multiple of it, and 8 letters of a name are as
                                                  ;   wide as that.  From one icon to the next it's
HALVES        equ 2                               ;   at least this many,
HALVES_MAX    equ 6                               ;   and at most this many, however long the names are
MARGIN        equ 25                              ; from the icons to the window's right side
LEFT          equ 80                              ; from its left side and from its top to the first
TOP           equ 128                             ;   icon's middle: the desktop puts none further out
ROWS          equ 300                             ; no more rows than this: X has 16 bits for a place

; Motif's messages, and what is in them
DM_ENTER      equ 0                               ; TOP_LEVEL_ENTER
DM_LEAVE      equ 1                               ; TOP_LEVEL_LEAVE
DM_MOTION     equ 2                               ; DRAG_MOTION
DM_SITE       equ 3                               ; DROP_SITE_ENTER
DM_DROP       equ 5                               ; DROP_START
DM_ANSWER     equ 0x80                            ; (with the message that it answers)
; their flags: the operation, bits 3:0; what the window takes there, 7:4; every operation that can be,
; 11:8
DO_MOVE       equ 1
DO_COPY       equ 2
SITE_SHIFT    equ 4
SITE_OK       equ 3                               ; it takes them (1: nothing there does, 2: not these)
MOVING        equ DO_MOVE | DO_MOVE << 8 | SITE_OK << SITE_SHIFT
COPYING       equ DO_COPY | DO_COPY << 8 | SITE_OK << SITE_SHIFT

; requests of X's
XR_WINDOW     equ 1                               ; CreateWindow
XR_SIZE       equ 14                              ; GetGeometry
XR_TREE       equ 15                              ; QueryTree: a window's parent, and what is in it
XR_OWNER      equ 22                              ; SetSelectionOwner
XR_GRAB       equ 36                              ; GrabServer: nobody else is served until XR_UNGRAB
XR_UNGRAB     equ 37
XR_POINTER    equ 38                              ; QueryPointer
XR_WHERE      equ 40                              ; TranslateCoordinates
XR_IMAGE      equ 73                              ; GetImage

; the atoms: their places in dr_t.atoms, by names
A_MESSAGE     equ 0
A_RECEIVER    equ 1
A_SOURCE      equ 2
A_WINDOW      equ 3
A_TARGETS     equ 4
A_ICON        equ 5
A_SUCCESS     equ 6
A_FAILURE     equ 7
A_SEVERAL     equ 8
A_DRAG        equ 9                               ; the selection that has only the files' types,
A_TYPE        equ 10                              ;   and what it is asked for
A_STATE       equ 11                              ; what the window manager does with a window
A_OURS        equ 12                              ; the selection: every drag has another
ATOMS         equ 13
%define ATOM(n) [rbx + dr_t.atoms + (n)*4]

; a word of a request, at rdi: what is at an address.  Clobbers eax
%macro PUTM 1
  mov eax, %1
  PUT eax
%endmacro

; a drop
struc dr_t
  .x:         resb xc_t_size                      ; (first: rbx is both)
  alignb 8
  .hwnd:      resq 1                              ; B2R's window that it was made on
  .paths:     resq 1                              ; what was dropped: UTF-16, each with its 0, and one
                                                  ;   0 more
  .from:      resq 1                              ; where in .paths this portion begins,
  .rest:      resq 1                              ;   and the next one
  .first:     resq 1                              ; the first file's name in IRIX
  .left_path: resq 1                              ; the first that was left out, on Windows,
  .left_err:  resd 1                              ;   and why (stage_add)
  .place:     resd 1                              ; where it was made (screen.inc)
  .things:    resd 1                              ; how many files and folders IRIX got, with this one,
  .left:      resd 1                              ;   and how many were left out;
  .before:    resq 1                              ;   both without this portion
  .at:        resd 1                              ; .place for X: x, y, 16 bits each
  .count:     resd 1                              ; the files and folders that were dropped,
  .most:      resd 1                              ;   and how many the window gets at a time
  .stage:     resd 1                              ; their folder's number (stage_new), this portion's
  .wide:      resd 1                              ; their icons: pixels from one to the next,
  .cols:      resd 1                              ;   how many stand in a row,
  .right:     resd 1                              ;   and how far from the pointer the first one is
  .down:      resd 1
  .root:      resd 1                              ; windows: the one behind all others,
  .ours:      resd 1                              ;   ours, where the drag comes from,
  .to:        resd 1                              ;   the one that takes the drop,
  .mail:      resd 1                              ;   and the one that gets its messages
  .back:      resd 1                              ; 1: .to is the background of IRIX's desktop,
  .desk:      resd 1                              ;   and 1 here too: 6.5's, which shows ~/Desktop
  .new:       resd 1                              ; 1: .to is 6.5's desktop's, that or a folder's window
  .panel:     resd 1                              ; the innermost one there (0: not looked for),
  .spot:      resd 1                              ;   and where in it they are dropped: as .at
  .size:      resd 1                              ; its width and height, 16 bits each
  .managed:   resd 1                              ; 1: .to had a window manager when it was dropped
  .title_n:   resd 1                              ; bytes of .to's name, PATH_MAX at most
  .time:      resd 1                              ; the drag's: what the server's clock said
  .flags:     resd 1                              ; what the messages say of the operation
  .turn:      resd 1                              ; 1: it is our turn to drag
  .asked:     resd 1                              ; 1: something has been asked for
  .typed:     resd 1                              ; 1: the kinds of files have been, by way of .name,
                                                  ;   as 6.5's desktop does; 2: and it was told again
  .ended:     resd 1                              ; the atom that says how it went (0: not yet)
  .begun:     resd 1                              ; 1: the desktop has begun with this portion
  .text_n:    resd 1                              ; characters in .text
  .value_n:   resd 1                              ; bytes in .value
  .atoms:     resd ATOMS
  .looks:     resd 2 * LOOKS * PARTS              ; the pictures (picture): of the place, and of the corner
  .name:      resb 32                             ; room for a few bytes of a request
  .title:     resb TITLE + 1                      ; what the window is called, NUL-terminated: a
                                                  ;   folder's has the folder's path there
  alignb 2
  .text:      resw TEXT_MAX + 1                   ; a line for the log, or a message
  .why:       resw DLG_WORDS                      ; (dlg_error's)
  .value:     resb MOST * RECORD                  ; _SGI_ICON's value
  alignb 8
endstruc                                          ; (then .x's packet, and what .paths is the place of)

section .rdata
names:        db "_MOTIF_DRAG_AND_DROP_MESSAGE", 0, "_MOTIF_DRAG_RECEIVER_INFO", 0
              db "_MOTIF_DRAG_INITIATOR_INFO", 0, "_MOTIF_DRAG_WINDOW", 0, "_MOTIF_DRAG_TARGETS", 0
              db "_SGI_ICON", 0, "XmTRANSFER_SUCCESS", 0, "XmTRANSFER_FAILURE", 0, "MULTIPLE", 0
              db "_SGI_ICON_DRAG", 0, "_SGI_ICON_TYPE", 0, "WM_STATE", 0, 0
s_ours:       db "_B2R_DROP_"
S_OURS        equ $ - s_ours
s_folder:     db "FileManager", 0                 ; windows' classes
S_FOLDER      equ $ - s_folder
              db "FileManager", 0                 ; (6.5's; the others have "DesktopManager" there)
S_FOLDER65    equ $ - s_folder
s_catalog:    db "iconbook", 0
S_CATALOG     equ $ - s_catalog
s_catalog65:  db "IconCatalog", 0
S_CATALOG65   equ $ - s_catalog65
s_back:       db "FmBackground", 0
S_BACK        equ $ - s_back
s_type:       db "File:File", 0                   ; (no type of IRIX's: a program that takes only some
S_TYPE        equ $ - s_type                      ; won't have them all)
s_record:     db "Category:File Name:"
S_RECORD      equ $ - s_record

; the log's
WSTR w_into,    "b2r: dropped into IRIX, on "
WSTR w_colon,   ": "
WSTR w_more,    " and "
WSTR w_more2,   " more"
WSTR w_lout,    ", left out: "
WSTR w_desktop, "b2r: what was dropped goes to the Desktop"
WSTR w_after,   ", after the first "
WSTR w_half,    "b2r: not all of what was dropped may be in IRIX: "
WSTR w_q,       '"'
; the person's, as a copy says them (host/copy.asm)
WSTR w_left,    "Left out: "
WSTR w_left2,   ". The first: "
WSTR w_lq,      " ("
WSTR w_rq,      ")"
WSTR w_big,     "2 GB or more: too big for IRIX"
WSTR w_nomem,   "there is no memory for it"
; why not.  With a space in front it goes after the window's title
WSTR w_screen,  "IRIX shows no windows on that display"
WSTR w_nobody,  "nothing there takes files"
WSTR w_silent,  " doesn't answer"
WSTR w_nosite,  " takes no files there"
WSTR w_many,    " takes so many only on a folder"
WSTR w_nottook, " didn't take them"
WSTR w_stopped, " stopped before the end"
WSTR w_gone,    " is gone"
WSTR w_shut,    " isn't open any more"
WSTR w_held,    "a button of IRIX's mouse is down all the time"
WSTR w_notable, "IRIX has no table of what can be dragged"
WSTR w_unread,  "Windows can't read any of it"
WSTR w_nohost,  "IRIX doesn't find it in /host"

section .bss
alignb 8
g_turn:       resq 1                              ; a mutex: who has it may drag,
last:         resd 1                              ;   and changes this, the last drag's time
alignb 8
lines:        resq 1                              ; lines for the log, the last first: each has the
                                                  ;   next, then its text, UTF-8, with its 0

section .text

; drop_files(rcx = a window, rdx = the Windows paths of what was dropped on it, UTF-16, each with its
; 0, and one 0 more, r8 = their bytes, r9d = the place (screen.inc); -1: not on the display): into
; IRIX with them, to that place, or else to the Desktop
drop_files:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rdi, rcx
  mov rsi, rdx
  mov r12d, r9d
  cmp r9d, -1
  je .copy
  cmp dword [g_mounted], 0                        ; (a disk that isn't set up, or was before there
  je .copy                                        ; were shared folders)
  mov [rsp + 32], r8
  cmp qword [g_turn], 0                           ; (all drops come on one thread: host/control.asm)
  jne .turn
  xor ecx, ecx
  xor edx, edx
  xor r8d, r8d
  call CreateMutexA
  mov [g_turn], rax
.turn:
  mov r8, [rsp + 32]
  mov ecx, dr_t_size + XPKT
  add rcx, r8
  call os_valloc                                  ; (zeros)
  test rax, rax
  jz .copy
  mov rbx, rax
  add rax, dr_t_size
  mov [rbx + xc_t.pkt], rax
  add rax, XPKT
  mov [rbx + dr_t.paths], rax
  mov [rbx + dr_t.hwnd], rdi
  mov [rbx + dr_t.place], r12d
  mov rdx, rsi
  mov rcx, [rsp + 32]
  mov rdi, [rbx + dr_t.paths]
  rep movsb
  mov rsi, rdx
  lea rcx, [drop]
  mov rdx, rbx
  xor r8d, r8d
  call os_thread
  test rax, rax
  jz .thread
  mov rcx, rax
  call CloseHandle                                ; (it runs all the same)
  jmp .out
.thread:
  mov rdi, [rbx + dr_t.hwnd]
  mov rcx, rbx
  call os_vfree
.copy:
  mov rcx, rdi
  mov rdx, rsi
  call copy_files
.out:
  BACK 40, rbx, rsi, rdi, r12

; DWORD drop(rcx = its dr_t): a drop's thread
drop:
  push rbx
  push rsi
  sub rsp, 40                                     ; + 32: a number
  mov rbx, rcx
  call drag
  mov rsi, rax
  call pass
  call xc_close                                   ; (with us goes our selection: nobody can ask for the
                                                  ; files any more)
  lea rcx, [w_into]
  test rsi, rsi
  jz .there
  lea rcx, [w_half]
  cmp dword [rbx + dr_t.begun], 0
  jne .half
  lea rcx, [w_desktop]                            ; this portion and the ones after it
  call t_w
  mov rax, [rbx + dr_t.before]
  mov [rbx + dr_t.things], rax
  mov [rsp + 32], eax
  test eax, eax
  jz .reason
  lea rcx, [w_after]
  call t_w
  mov ecx, [rsp + 32]
  call t_n
.reason:
  lea rcx, [w_colon]
  call t_w
  mov rcx, rsi
  call t_reason
  call log_line
  mov rcx, [rbx + dr_t.hwnd]
  mov rdx, [rbx + dr_t.from]
  call copy_files                                 ; (which says itself what it leaves out)
  jmp .tell
.half:
  call t_w
  mov rcx, rsi
  call t_reason
  mov eax, [rbx + dr_t.count]
  mov [rbx + dr_t.things], eax
  jmp .which
.there:
  call t_w
  call t_title
.which:
  lea rcx, [w_colon]
  call t_w
  mov rcx, [rbx + dr_t.first]
  call t_b
  mov eax, [rbx + dr_t.things]
  dec eax
  jz .left
  mov [rsp + 32], eax
  lea rcx, [w_more]
  call t_w
  mov ecx, [rsp + 32]
  call t_n
  lea rcx, [w_more2]
  call t_w
.left:
  cmp dword [rbx + dr_t.left], 0
  je .log
  lea rcx, [w_lout]
  call t_w
  mov ecx, [rbx + dr_t.left]
  call t_n
.log:
  call log_line
.tell:
  cmp dword [rbx + dr_t.left], 0
  je .done
  lea rcx, [w_left]
  call t_w
  mov ecx, [rbx + dr_t.left]
  call t_n
  lea rcx, [w_left2]
  call t_w
  mov rcx, [rbx + dr_t.left_path]
  call t_w
  lea rcx, [w_lq]
  call t_w
  lea rcx, [w_big]
  mov eax, [rbx + dr_t.left_err]
  cmp eax, SE_BIG
  je .why
  lea rcx, [w_nomem]
  cmp eax, SE_NOMEM
  je .why
  mov ecx, eax
  lea rdx, [rbx + dr_t.why]
  call dlg_error
  mov rcx, rax
.why:
  call t_w
  lea rcx, [w_rq]
  call t_w
  mov rcx, [rbx + dr_t.hwnd]
  lea rdx, [rbx + dr_t.text]
  mov r8d, MB_ICONWARNING
  call dlg_tell
.done:
  mov rcx, rbx
  call os_vfree
  xor eax, eax
  BACK 40, rbx, rsi

; ── the drag ────────────────────────────────────────────────────────────────────────────────────

; rax = drag(): the files are dragged to the place, and dropped there: 0: IRIX has them; else why not
; (w_*), and .begun: whether it has begun with them
drag:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  mov rax, [rbx + dr_t.paths]
  mov [rbx + dr_t.from], rax
  mov ecx, OPEN_MS
  call xc_limit
  call xc_open
  test eax, eax
  jnz .server
  mov ecx, [rbx + dr_t.place]                     ; (a pipe's display is a screen of X's)
  mov eax, ecx
  shr eax, PLACE_PIPE
  lea r12, [w_screen]
  cmp eax, [rbx + xc_t.screens]
  jae .no
  mov eax, [rbx + rax*4 + xc_t.roots]
  mov [rbx + dr_t.root], eax
  mov eax, ecx
  shr eax, PLACE_Y
  and eax, 0xfff
  and ecx, 0xfff
  shl ecx, 16
  or eax, ecx
  mov [rbx + dr_t.at], eax
  call atoms
  call under
  lea r12, [w_nobody]
  test eax, eax
  jz .no
  call offer
  lea r12, [w_nosite]
  test eax, eax
  jz .no
  call source
  call shape
  call targets
  lea r12, [w_notable]
  test eax, eax
  js .no

  ; whoever is told of the drag finds on our window what it has: the number of the list, and the
  ; selection
  lea r9, [rbx + dr_t.name]
  mov word [r9], 'B'                              ; (the high byte first; version 0)
  movbe [r9 + 2], ax
  mov edx, ATOM(A_OURS)
  movbe [r9 + 4], edx
  mov ecx, [rbx + dr_t.ours]
  mov r8d, ATOM(A_SOURCE)
  mov r10d, 8
  mov eax, 8
  call xc_set
  mov eax, XR_OWNER
  mov ecx, 4
  call xc_req
  PUTM [rbx + dr_t.ours]
  PUTM ATOM(A_OURS)
  PUTN 0                                          ; (from now on)

  ; on the background: is there an icon that takes them?  And several portions for a folder's window:
  ; where do all of them go?  (6.5's background finds its icon itself, and takes one portion anywhere)
  cmp dword [rbx + dr_t.desk], 0
  je .back
  mov eax, [rbx + dr_t.count]
  cmp eax, [rbx + dr_t.most]
  ja .first
  mov dword [rbx + dr_t.flags], COPYING
  jmp .portion
.back:
  cmp dword [rbx + dr_t.back], 0
  jne .first
  cmp dword [rbx + dr_t.flags], MOVING
  jne .portion
  mov eax, [rbx + dr_t.count]
  cmp eax, [rbx + dr_t.most]
  jbe .portion
.first:
  mov esi, TRIES
.look:
  lea r12, [w_held]
  call turn
  test eax, eax
  jz .no
  call probe
  call pass
  lea r12, [w_nosite]
  lea rcx, [w_many]
  cmp dword [rbx + dr_t.desk], 0
  cmovne r12, rcx
  cmp eax, 1
  ja .portion
  je .no
  dec esi
  jnz .look
  lea r12, [w_silent]
  cmp dword [rbx + dr_t.back], 0
  jne .no

.portion:
  call stage
  test eax, eax
  jz .nothing
  mov esi, TRIES
  cmp dword [rbx + dr_t.before], 0
  je .again
  mov esi, TRIES_NEXT
.again:
  lea r12, [w_held]
  call turn
  test eax, eax
  jz .no
  cmp dword [rbx + dr_t.panel], 0
  je .enter
  lea r12, [w_shut]
  call still
  test eax, eax
  jz .no
  mov ecx, [rbx + dr_t.spot]
  call spot
  test rax, rax
  js .no
  mov [rbx + dr_t.at], eax

  ; there, and does it take them?
.enter:
  and dword [rbx + dr_t.typed], 0
  mov eax, DM_ENTER
  xor ecx, ecx
  xor edx, edx
  call message
  PUTM [rbx + dr_t.ours]
  PUTM ATOM(A_OURS)
  mov eax, DM_MOTION
  mov ecx, [rbx + dr_t.flags]
  xor edx, edx
  call message
  PUTM [rbx + dr_t.at]
  xor ecx, ecx
  call site
  lea r12, [w_nosite]
  test eax, eax
  jz .leave
  js .silent
  cmp dword [rbx + dr_t.typed], 0                 ; only now 6.5's desktop knows what kind of files they
  je .there                                       ; are, and so which icon takes them: once more
  mov eax, DM_MOTION
  mov ecx, [rbx + dr_t.flags]
  mov edx, 1
  call message
  PUTM [rbx + dr_t.at]
  mov ecx, [rbx + dr_t.time]
  inc ecx
  call site
  test eax, eax
  jz .leave
  js .silent
.there:
  call button                                     ; (that may have taken a while)
  test eax, eax
  jnz .silent

  ; dropped
  call away
  mov eax, DM_DROP
  mov ecx, [rbx + dr_t.flags]
  mov edx, LAST
  call message
  PUTM [rbx + dr_t.at]
  PUTM ATOM(A_OURS)
  PUTM [rbx + dr_t.ours]
  call pass
  call serve
  mov r12, rax
  test rax, rax
  jnz .no
  mov rcx, [rbx + dr_t.rest]
  cmp word [rcx], 0
  je .out
  call taken
  mov r12, rax
  test rax, rax
  jnz .no
  mov rcx, [rbx + dr_t.rest]
  mov [rbx + dr_t.from], rcx                      ; the next portion: another drag
  mov rcx, [rbx + dr_t.things]
  mov [rbx + dr_t.before], rcx
  mov [rbx + dr_t.asked], eax
  mov [rbx + dr_t.ended], eax
  jmp .portion
.nothing:                                         ; all that is left was left out: IRIX has the others,
  lea r12, [w_unread]                             ; if there are any
  cmp dword [rbx + dr_t.things], 0
  je .no
  mov rcx, [rbx + dr_t.rest]
  cmp word [rcx], 0
  jne .no                                         ; (there was no memory)
  jmp .out                                        ; (eax: 0, from stage)
.silent:                                          ; it is busy, or somebody drags something in IRIX
  lea r12, [w_silent]
  cmp dword [rbx + xc_t.err], 0
  jne .no
  dec esi
  jz .leave
  call away
  call pass
  jmp .again
.leave:
  call away
.no:
  mov rax, r12
  cmp dword [rbx + xc_t.err], 0
  je .out
.server:                                          ; (so the reason is that there was no answer)
  mov eax, [rbx + xc_t.err]
  lea rcx, [xc_why]
  mov rax, [rcx + rax*8 - 8]
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret

; eax = turn(): 1: it is our turn to drag: no other drop is at it, and no button of IRIX's mouse is
; down, as it is while somebody drags something there.  When that is let go, it is dropped first: so
; the button has to be up for two looks then.  0: it stays down.  .time is later than any that a drag of
; ours has had (they go up to LAST after its .time).  Everything has SERVE_MS from now on
turn:
  push rsi
  push rdi
  sub rsp, 40
  mov rcx, [g_turn]
  mov edx, -1                                     ; INFINITE
  call WaitForSingleObject
  mov dword [rbx + dr_t.turn], 1
  call GetTickCount64
  lea rsi, [rax + HELD_MS]
  xor edi, edi                                    ; edi = it was down at the last look
.look:
  call button
  mov ecx, edi
  mov edi, eax
  or ecx, eax
  jz .free
  mov ecx, LOOK_MS
  call Sleep
  call GetTickCount64
  cmp rax, rsi
  jb .look
  xor eax, eax
  jmp .out
.free:
  mov eax, [rbx + xc_t.time]
  mov ecx, [last]
  add ecx, LAST + 1
  mov edx, ecx
  sub edx, eax
  cmp edx, AHEAD_MS                               ; (more than that: another server, with another clock)
  cmovb eax, ecx
  mov [last], eax
  mov [rbx + dr_t.time], eax
  mov eax, 1
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; pass(): another drop may drag now, if it was our turn.  The server has had all that we have sent by
; then, since it has answered something that came after it.  rax stays
pass:
  push rax
  sub rsp, 32
  cmp dword [rbx + dr_t.turn], 0
  je .out
  call button
  mov dword [rbx + dr_t.turn], 0
  mov rcx, [g_turn]
  call ReleaseMutex
.out:
  add rsp, 32
  pop rax
  ret

; eax = button(): 1: a button of IRIX's mouse is down; 0: none is, or .err.  And xc_t.time is what the
; server's clock says: that comes with the word that a property of ours has changed
button:
  push rdi
  sub rsp, 32
  mov ecx, SERVE_MS
  call xc_limit
  mov ecx, [rbx + dr_t.ours]
  mov edx, XA_WM_NAME
  mov r8d, XA_STRING
  xor r10d, r10d
  mov eax, 8
  call xc_set
  mov eax, XR_POINTER
  mov ecx, 2
  call xc_req
  PUTM [rbx + dr_t.root]
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .out
  test byte [rax + 24], 0x1f                      ; (the first of two bytes: bits 12:8)
  setnz al
  movzx eax, al
.out:
  add rsp, 32
  pop rdi
  ret

; atoms(): .atoms.  Our own has the number in its name, in letters, that the server gives to one client
; at a time
atoms:
  push rsi
  push rdi
  sub rsp, 40
  lea rcx, [names]
  lea rdx, [rbx + dr_t.atoms]
  call xc_atoms
  lea rdi, [rbx + dr_t.name]
  lea rsi, [s_ours]
  mov ecx, S_OURS
  rep movsb
  mov edx, [rbx + xc_t.ids]
  mov ecx, 8
.digit:
  rol edx, 4
  mov eax, edx
  and eax, 15
  add eax, 'a'
  stosb
  dec ecx
  jnz .digit
  lea rcx, [rbx + dr_t.name]                      ; (after it, there are still zeros)
  lea rdx, [rbx + dr_t.atoms + A_OURS*4]
  call xc_atoms
  add rsp, 40
  pop rdi
  pop rsi
  ret

; eax = under(): 1: there is a window at the place that takes drags (.to, .mail); 0: there isn't
under:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, [rbx + dr_t.root]
.window:
  mov ecx, esi
  mov edx, ATOM(A_RECEIVER)
  mov r8d, 4
  call xc_prop
  test rax, rax
  jz .inside
  cmp r8d, 8
  jne .inside
  cmp ecx, 16
  jb .inside
  cmp byte [rax + 2], 0                           ; (the kind of drag that it takes: none)
  je .inside
  mov ecx, [rax + 4]                              ; another window takes its messages? (0: no)
  cmp byte [rax], 'B'
  jne .takes
  bswap ecx
.takes:
  mov [rbx + dr_t.to], esi
  test ecx, ecx
  cmovz ecx, esi
  mov [rbx + dr_t.mail], ecx
  mov eax, 1
  jmp .out
.inside:                                          ; which of the windows in it is there?
  mov eax, XR_WHERE
  mov ecx, 4
  call xc_req
  PUTM [rbx + dr_t.root]
  PUT esi
  PUTM [rbx + dr_t.at]
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .out
  movbe esi, [rax + 8]
  xor eax, eax
  test esi, esi
  jnz .window
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; eax = class(ecx = a window, rdx = a program's name with its 0, r8d = their bytes): 1: the window is
; that program's, by its WM_CLASS; 0: it isn't
class:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rdx
  mov [rsp + 32], r8d
  mov edx, XA_WM_CLASS
  mov r8d, TITLE / 4
  call xc_prop
  test rax, rax
  jz .out
  mov rdi, rax
  xor eax, eax
  mov edx, ecx
  mov ecx, [rsp + 32]
  cmp edx, ecx
  jb .out
  repe cmpsb
  sete al
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; eax = beside(): 1: .to is the background of 6.5's desktop.  That window has neither a name nor a class,
; but its program has another one on the same screen, which nobody sees, and that has the class
beside:
  push rsi
  push rdi
  sub rsp, 40 + BESIDES*4                         ; + 32: the windows of the program
  mov ecx, [rbx + dr_t.to]
  mov edx, XA_WM_CLASS
  mov r8d, 1
  call xc_prop
  test rax, rax
  jnz .not
  mov eax, XR_TREE
  mov ecx, 2
  call xc_req
  PUTM [rbx + dr_t.root]
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .not
  movbe r8d, [rax + 4]                            ; r8d = the windows: as many words as came, at most
  movbe cx, [rax + 16]
  movzx ecx, cx
  cmp r8d, ecx
  cmova r8d, ecx
  xor esi, esi                                    ; esi = those of the program
  mov r9d, [rbx + xc_t.own]
  not r9d
.window:
  dec r8d
  js .ask
  movbe edx, [rax + 32]
  add rax, 4
  cmp edx, [rbx + dr_t.to]
  je .window
  mov ecx, edx
  xor ecx, [rbx + dr_t.to]
  test ecx, r9d
  jnz .window
  mov [rsp + rsi*4 + 32], edx
  inc esi
  cmp esi, BESIDES
  jb .window
.ask:
  dec esi
  js .not
  mov ecx, [rsp + rsi*4 + 32]
  lea rdx, [s_back]
  mov r8d, S_BACK
  call class
  test eax, eax
  jz .ask
  jmp .out
.not:
  xor eax, eax
.out:
  add rsp, 40 + BESIDES*4
  pop rdi
  pop rsi
  ret

; eax = offer(): what .to is offered: .flags; 0: nothing.  Also .back, .desk, .new and .title
offer:
  push rsi
  sub rsp, 32
  xor esi, esi
  mov ecx, [rbx + dr_t.to]
  lea rdx, [s_catalog]
  mov r8d, S_CATALOG
  call class
  test eax, eax
  jnz .title
  mov ecx, [rbx + dr_t.to]
  lea rdx, [s_catalog65]
  mov r8d, S_CATALOG65
  call class
  test eax, eax
  jnz .title
  mov esi, MOVING
  mov ecx, [rbx + dr_t.to]
  lea rdx, [s_back]
  mov r8d, S_BACK
  call class
  mov [rbx + dr_t.back], eax
  test eax, eax
  jnz .title
  mov ecx, [rbx + dr_t.to]
  lea rdx, [s_folder]
  mov r8d, S_FOLDER
  call class
  test eax, eax
  jnz .folder
  call beside
  mov [rbx + dr_t.new], eax
  mov [rbx + dr_t.desk], eax
  mov [rbx + dr_t.back], eax
  test eax, eax
  jnz .desk
  mov esi, COPYING
.title:
  mov [rbx + dr_t.flags], esi
  mov edx, XA_WM_NAME
  call title
  cmp byte [rbx + dr_t.title], 0                  ; (the background has none: its class will do)
  jne .out
  mov edx, XA_WM_CLASS
  call title
.out:
  mov eax, esi
  add rsp, 32
  pop rsi
  ret
.folder:
  mov ecx, [rbx + dr_t.to]
  lea rdx, [s_folder]
  mov r8d, S_FOLDER65
  call class
  mov [rbx + dr_t.new], eax
  jmp .title
.desk:
  mov [rbx + dr_t.flags], esi
  lea rdx, [s_back]
  lea rcx, [rbx + dr_t.title]
.letter:
  mov al, [rdx]
  inc rdx
  mov [rcx], al
  inc rcx
  test al, al
  jnz .letter
  jmp .out

; title(edx = a property of .to's): its words are .title, if there are any, and .title_n
title:
  push rsi
  push rdi
  sub rsp, 40
  mov ecx, [rbx + dr_t.to]
  mov r8d, PATH_MAX / 4
  call xc_prop
  test rax, rax
  jz .out
  mov rsi, rax
  mov eax, PATH_MAX
  cmp ecx, eax
  cmova ecx, eax
  mov [rbx + dr_t.title_n], ecx
  lea rdi, [rbx + dr_t.title]
  mov eax, TITLE
  cmp ecx, eax
  cmova ecx, eax
  rep movsb
  mov byte [rdi], 0
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; source(): .ours, a window that the drags come from
source:
  push rdi
  sub rsp, 32
  mov eax, [rbx + xc_t.ids]
  mov [rbx + dr_t.ours], eax
  mov eax, XR_WINDOW
  mov ecx, 10
  call xc_req
  PUTM [rbx + dr_t.ours]
  PUTM [rbx + dr_t.root]
  PUTN 0xff9cff9c                                 ; at -100, -100, and it is never shown
  PUTN 0x00010001                                 ; 1 x 1
  PUTN 0x00000002                                 ; no border; InputOnly
  PUTN 0
  PUTN 0x00000a00                                 ; two more things said of it: no window manager is
  PUTN 1                                          ; to care for it, and we hear of its properties
  PUTN 0x00400000                                 ; (button)
  add rsp, 32
  pop rdi
  ret

; rdi = message(eax = DM_*, ecx = its flags, edx = its time, ms after .time): one to who takes the drop:
; where the rest of it goes, 12 bytes, zeros so far
message:
  push rsi
  push rcx
  push rdx
  sub rsp, 32
  mov esi, eax
  mov ecx, [rbx + dr_t.mail]
  call xc_mail
  add rsp, 32
  pop rdx
  pop rcx
  mov word [rdi], XV_MESSAGE | 8 << 8             ; (of bytes)
  mov eax, [rbx + dr_t.to]
  movbe [rdi + 4], eax
  mov eax, ATOM(A_MESSAGE)
  movbe [rdi + 8], eax
  mov eax, esi
  mov ah, 'B'
  mov [rdi + 12], ax
  movbe [rdi + 14], cx
  add edx, [rbx + dr_t.time]
  movbe [rdi + 16], edx
  add rdi, 20
  pop rsi
  ret

; away(): the drag has left the window
away:
  sub rsp, 40
  mov eax, DM_LEAVE
  xor ecx, ecx
  mov edx, LAST
  call message
  PUTM [rbx + dr_t.ours]
  add rsp, 40
  ret

; eax = site(ecx = the time that its answer to a DRAG_MOTION has to have, which is that one's; 0: any):
; 1: the window takes the files at that place; 0: it doesn't; -1: it doesn't answer
site:
  push rsi
  push rdi
  sub rsp, 40
  mov edi, ecx
  call GetTickCount64
  lea rsi, [rax + SITE_MS]
.event:
  call GetTickCount64
  mov rcx, rsi
  sub rcx, rax
  jle .silent
  call xc_event
  test rax, rax
  jz .silent
  cmp byte [rax], XV_ASKED                        ; (it wants to know what kind of files they are)
  je .asked
  movbe ecx, [rax + 8]
  cmp ecx, ATOM(A_MESSAGE)
  jne .event
  mov cl, [rax + 12]
  cmp cl, DM_ANSWER | DM_MOTION
  je .said
  cmp cl, DM_ANSWER | DM_SITE
  jne .event
.said:
  movzx ecx, word [rax + 14]
  mov edx, [rax + 16]
  cmp byte [rax + 13], 'B'
  jne .order
  xchg cl, ch
  bswap edx
.order:
  test edi, edi
  jz .time
  cmp edx, edi
  jne .event
.time:
  shr ecx, SITE_SHIFT
  and ecx, 15
  jz .event                                       ; (it doesn't know yet)
  xor eax, eax
  cmp ecx, SITE_OK
  sete al
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret
.asked:
  call answer
  jmp .event
.silent:
  or eax, -1
  jmp .out

; ── is there an icon that takes them? ───────────────────────────────────────────────────────────

; eax = probe(): 2: they can be dropped, at .spot in .panel; 1: they can't: nothing there takes them; 0:
; the window doesn't answer, so it has to be asked again.
; The background says of every place that it takes files, and makes references to them if there is no icon
; that does (AdvPanel::defaultDropCommand).  A folder's window takes them everywhere; but if it is to get
; several portions, all have to go where the first one goes, and the place under the pointer changes: the
; first folder that arrives gets its icon there, and a window that shows a list sorts it every time.
; So: is there an icon now that takes files?  The desktop paints the picture of such an icon blue while
; there is a drag on it (IconPanel::dropHighlightView, with the types that it has asked us for), whatever
; colour it had, being selected or under the pointer.  There are five looks at the place: with the drag
; somewhere else, on it, somewhere else, on it, and somewhere else again.  What looks one way whenever it
; is there, and another way whenever it isn't, is that icon.  What else changes beside it, a clock or a
; demo that runs there, doesn't go along with the drag.
; If there is none, all portions for a folder go to the corner of the panel, where no icon can be:
; IconPanel::findView wants one to begin left of the place and above it.  (Only in a panel that is
; scrolled both ways there may be one, so the same is done with the corner.)
; All pictures are taken while the drag is in the panel: Motif draws a frame round the whole of it as long
; as a drag is in there, and that changes every picture.  They are the panel's, the innermost window: 6.2's
; background has windows of two depths, one in the other, and X's picture of the outer one, with 2 bits,
; has nothing of the inner one, with 8 and the icons.
; CONFIRMED with IDA, in 5.3's and 6.2's libdesktopIcon and libdesktopFileicon (fiMayDrop; the colours
; before fiDrawIcon); the frame, and the background's windows, live on 6.2
probe:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  call managed
  mov [rbx + dr_t.managed], eax
  mov esi, [rbx + dr_t.to]
.window:
  mov eax, XR_WHERE
  mov ecx, 4
  call xc_req
  PUTM [rbx + dr_t.root]
  PUT esi
  PUTM [rbx + dr_t.at]
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .out
  mov [rbx + dr_t.panel], esi
  movbe ecx, [rax + 12]
  mov [rbx + dr_t.spot], ecx
  movbe esi, [rax + 8]
  test esi, esi
  jnz .window
  mov eax, XR_SIZE
  mov ecx, 2
  call xc_req
  PUTM [rbx + dr_t.panel]
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .out
  movbe eax, [rax + 16]
  mov [rbx + dr_t.size], eax
  mov eax, XR_OWNER
  mov ecx, 4
  call xc_req
  PUTM [rbx + dr_t.ours]
  PUTM ATOM(A_DRAG)
  PUTN 0

  ; somewhere else: the corner.  On the background that is no better than others, but it has to be far
  ; from the place: the lower one, for a place in the upper half
  xor ecx, ecx
  cmp [rbx + dr_t.back], ecx
  je .corner
  movzx eax, word [rbx + dr_t.spot]
  add eax, eax
  movzx edx, word [rbx + dr_t.size]
  cmp eax, edx
  lea edx, [rdx - 1]
  cmovb ecx, edx
.corner:
  call spot
  mov esi, eax
  mov eax, DM_ENTER
  xor ecx, ecx
  xor edx, edx
  call message
  PUTM [rbx + dr_t.ours]
  PUTM ATOM(A_OURS)
  xor r12d, r12d                                  ; r12d = the look
  mov [rbx + dr_t.typed], r12d
.look:
  mov eax, DM_MOTION
  mov ecx, [rbx + dr_t.flags]
  mov edx, r12d
  call message
  mov eax, esi
  test r12d, 1
  cmovnz eax, [rbx + dr_t.at]
  PUT eax
  mov ecx, [rbx + dr_t.time]
  add ecx, r12d
  call site
  test eax, eax
  js .silent
  jz .none
  cmp dword [rbx + dr_t.typed], 1                 ; (6.5's desktop: the icon of the last drag is lit until it
  jne .picture                                    ; gets a second motion)
  mov dword [rbx + dr_t.typed], 2
  inc dword [rbx + dr_t.time]                     ; (no two have the same, and no two drags: it is our turn)
  inc dword [last]
  jmp .look
.picture:
  mov ecx, [rbx + dr_t.spot]
  mov edx, r12d
  call picture
  test eax, eax
  jz .none
  cmp dword [rbx + dr_t.back], 0
  jne .next
  xor ecx, ecx
  lea edx, [r12 + LOOKS]
  call picture
.next:
  inc r12d
  cmp r12d, LOOKS
  jb .look
  xor ecx, ecx
  call lit
  test eax, eax
  jnz .there
  cmp [rbx + dr_t.back], eax
  jne .none
  mov ecx, LOOKS
  call lit
  test eax, eax
  jnz .there
  xchg eax, [rbx + dr_t.spot]
  movsx ecx, ax                                   ; (their icons stay where they would have been)
  add [rbx + dr_t.down], ecx
  sar eax, 16
  add [rbx + dr_t.right], eax
.there:
  mov r12d, 2
  jmp .leave
.silent:
  xor r12d, r12d
  jmp .leave
.none:                                            ; (or it can't be seen.  In a folder's window they go
  mov r12d, 2                                     ; to the place then)
  sub r12d, [rbx + dr_t.back]
.leave:
  call away
  mov eax, r12d
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret

; eax = lit(ecx = the first of LOOKS pictures): 1: a part of them is one thing in the second and the
; fourth, and another in the first, the third and the fifth
lit:
  imul ecx, ecx, PARTS
  lea rdx, [rbx + rcx*4 + dr_t.looks]
  mov ecx, PARTS
.part:
  mov eax, [rdx]
  mov r8d, [rdx + PARTS*4]
  cmp eax, r8d
  je .not
  cmp eax, [rdx + 2*PARTS*4]
  jne .not
  cmp r8d, [rdx + 3*PARTS*4]
  jne .not
  cmp eax, [rdx + 4*PARTS*4]
  je .yes
.not:
  add rdx, 4
  dec ecx
  jnz .part
  xor eax, eax
  ret
.yes:
  mov eax, 1
  ret

; rax = spot(ecx = a place in .panel, as .at): where that is on the screen now, as .at; negative: the
; window isn't there any more
spot:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, ecx
  mov eax, XR_WHERE
  mov ecx, 4
  call xc_req
  PUTM [rbx + dr_t.panel]
  PUTM [rbx + dr_t.root]
  PUT esi
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  or rcx, -1
  test rax, rax
  jz .none
  movbe ecx, [rax + 12]
.none:
  mov rax, rcx
  add rsp, 40
  pop rdi
  pop rsi
  ret

; eax = picture(ecx = a place in .panel, as .at; edx = which picture it is): .looks has a number for each
; part of what is to be seen there, BESIDE it, ABOVE it and below: if that changes, so does the number.
; 0: that can't be had
picture:
  push rsi
  push rdi
  push r12
  sub rsp, 48                                     ; + 32: its width, height: 16 bits each
  imul edx, edx, PARTS
  lea r12, [rbx + rdx*4 + dr_t.looks]
  movzx eax, word [rbx + dr_t.size + 2]
  mov edx, BESIDE
  mov edi, ecx
  sar ecx, 16
  call .clip
  mov esi, ecx                                    ; esi = the corner: x, y
  mov ecx, edi
  mov [rsp + 34], ax
  shl esi, 16
  movsx ecx, cx
  movzx eax, word [rbx + dr_t.size]
  mov edx, ABOVE
  call .clip
  or esi, ecx
  mov [rsp + 32], ax
  mov ecx, eax
  xor eax, eax
  test ecx, ecx
  jle .out
  mov eax, XR_IMAGE | 2 << 8                      ; ("ZPixmap")
  mov ecx, 5
  call xc_req
  PUTM [rbx + dr_t.panel]
  PUT esi
  PUTM [rsp + 32]
  PUTN 0xffffffff                                 ; all planes
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .out
  lea rsi, [rax + 32]
  movbe eax, [rax + 4]
  movzx edi, word [rsp + 32]                      ; edi = rows, of
  xor edx, edx
  div edi                                         ; eax = so many words
  mov ecx, PARTS
.clear:
  and dword [r12 + rcx*4 - 4], 0
  dec ecx
  jnz .clear
  xor edx, edx
.row:
  xor ecx, ecx                                    ; ecx = the part that a word is in: word * PARTS / eax,
  mov r8d, eax                                    ; edx = what is left of that
.word:
  dec r8d
  js .end
  mov r9d, [r12 + rcx*4]
  crc32 r9d, dword [rsi]
  mov [r12 + rcx*4], r9d
  add rsi, 4
  add edx, PARTS
  cmp edx, eax
  jb .word
  sub edx, eax
  inc ecx
  jmp .word
.end:
  dec edi
  jnz .row
.out:
  add rsp, 48
  pop r12
  pop rdi
  pop rsi
  ret
.clip:                                            ; ecx = a place, eax = the window's size that way,
  lea r8d, [rcx + rdx]                            ; edx = how far from it: ecx = the first pixel,
  cmp r8d, eax
  cmovl eax, r8d
  xor r8d, r8d
  sub ecx, edx
  cmovs ecx, r8d
  sub eax, ecx                                    ; eax = how many
  ret

; eax = still(): the window that they were dropped on still shows that folder; 0: it doesn't, or .err.
; The desktop keeps the windows of folders that are closed, and has the next one in it: a portion for
; the first would go there.  (The background is that as long as it is there)
still:
  push rsi
  push rdi
  sub rsp, 40
  cmp dword [rbx + dr_t.back], 0
  je .folder
  call alive
  jmp .out
.folder:
  mov ecx, SERVE_MS
  call xc_limit
  call managed
  cmp eax, [rbx + dr_t.managed]
  jb .no
  mov ecx, [rbx + dr_t.to]
  mov edx, XA_WM_NAME
  mov r8d, TITLE / 4
  call xc_prop
  test rax, rax
  jz .no
  mov rsi, rax
  lea rdi, [rbx + dr_t.title]
  repe cmpsb
  jne .no
  cmp byte [rdi], 0
  jne .no
  mov eax, 1
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret
.no:
  xor eax, eax
  jmp .out

; eax = managed(): 1: the window manager has .to on the screen, or an icon for it; 0: it has put it
; away, or there is no window manager
managed:
  sub rsp, 40
  mov ecx, [rbx + dr_t.to]
  mov edx, ATOM(A_STATE)
  mov r8d, 1
  call xc_prop
  test rax, rax
  jz .out
  cmp dword [rax], 1                              ; ("Withdrawn" is 0)
  sbb eax, eax
  inc eax
.out:
  add rsp, 40
  ret

; ── the table of targets ────────────────────────────────────────────────────────────────────────

; eax = targets(): the number of the list that has _SGI_ICON, and nothing else, in the display's
; table.  The desktop has put one there; if not, we do.  -1: there is no table
targets:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  xor r12d, r12d                                  ; a window has it, which a screen's root knows: the
.screen:                                          ; default screen's, so the first's as a rule
  cmp r12d, [rbx + xc_t.screens]
  jae .none
  mov ecx, [rbx + r12*4 + xc_t.roots]
  inc r12d
  mov edx, ATOM(A_WINDOW)
  mov r8d, 1
  call xc_prop
  test rax, rax
  jz .screen
  cmp r8d, 32
  jne .screen
  cmp ecx, 4
  jb .screen
  movbe r12d, [rax]
  mov ecx, r12d
  call list
  cmp eax, -2
  jne .out
  mov eax, XR_GRAB                                ; ours has to go into the table as it is now, so
  mov ecx, 1                                      ; nobody else may change it in between
  call xc_req
  mov ecx, r12d
  call list
  mov esi, eax
  cmp eax, -2
  jne .ungrab
  mov r9, rdx                                     ; (there is room after it in .pkt)
  movbe cx, [r9 + 2]
  movzx esi, cx
  inc ecx
  movbe [r9 + 2], cx
  mov word [r9 + r8], BE(1) >> 16                 ; a list: how many atoms, 16 bits, and those
  mov eax, ATOM(A_ICON)
  movbe [r9 + r8 + 2], eax
  lea r10d, [r8 + 6]
  movbe [r9 + 4], r10d
  mov ecx, r12d
  mov edx, ATOM(A_TARGETS)
  mov r8d, edx
  mov eax, 8
  call xc_set
.ungrab:
  mov eax, XR_UNGRAB
  mov ecx, 1
  call xc_req
  mov eax, esi
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret
.none:
  or eax, -1
  jmp .out

; eax = list(ecx = the window that has the table): the number of our list in it; -2: it isn't in it, and
; rdx = the table, r8 = its bytes; -1: there is no table, or none that makes sense
list:
  push rsi
  sub rsp, 32
  mov edx, ATOM(A_TARGETS)
  mov r8d, TABLE_MAX / 4
  call xc_prop
  test rax, rax
  jz .no
  cmp r8d, 8
  jne .no
  cmp ecx, 8
  jb .no
  cmp byte [rax], 'B'
  jne .no
  mov rdx, rax
  movbe ax, [rdx + 2]                             ; how many lists there are, 16 bits; after 8 bytes
  movzx r10d, ax                                  ; they come, as above
  mov r8d, 8
  xor eax, eax
.list:
  cmp eax, r10d
  jae .missing
  movbe r11w, [rdx + r8]
  movzx r11d, r11w
  lea r9d, [r8 + r11*4 + 2]                       ; r9d = where the next one is
  cmp r9d, ecx
  ja .no                                          ; (it isn't all there)
  cmp r11d, 1
  jne .next
  movbe esi, [rdx + r8 + 2]
  cmp esi, ATOM(A_ICON)
  je .out
.next:
  mov r8d, r9d
  inc eax
  jmp .list
.missing:
  mov eax, -2
  jmp .out
.no:
  or eax, -1
.out:
  add rsp, 32
  pop rsi
  ret

; ── the files ───────────────────────────────────────────────────────────────────────────────────

; shape(): .count files and folders were dropped, and .most of them can go at a time.  And how their
; icons stand in a folder's window: the first one .right and .down from the pointer, .wide pixels from
; one to the next, .cols in a row: as many as there is room for from there to the window's right side,
; or more, if there were too many rows
shape:
  push rsi
  sub rsp, 32
  mov rcx, [rbx + dr_t.paths]
  xor r8d, r8d
  xor r9d, r9d                                    ; the longest name
.path:
  cmp word [rcx], 0
  je .all
  inc r8d
.name:
  xor edx, edx
.letter:
  movzx eax, word [rcx]
  add rcx, 2
  cmp eax, '\'
  je .name
  inc edx
  cmp eax, 0x80                                   ; (in IRIX any other can take 3 bytes)
  jb .ascii
  add edx, 2
.ascii:
  test eax, eax
  jnz .letter
  cmp edx, r9d
  cmova r9d, edx
  jmp .path
.all:                                             ; (the 0 after the name counted as a letter)
  mov [rbx + dr_t.count], r8d
  mov eax, FAM_ROOM
  xor edx, edx
  lea ecx, [r9 + FAM_FILE]
  div ecx
  mov ecx, MOST
  cmp dword [rbx + dr_t.new], 0
  cmovne eax, ecx
  mov [rbx + dr_t.most], eax
  jne .wide
  cmp dword [rbx + dr_t.flags], MOVING
  jne .wide
  cmp dword [rbx + dr_t.back], 0                  ; (there they only go into an icon)
  jne .wide
  mov eax, SELECTED
  xor edx, edx
  mov ecx, [rbx + dr_t.title_n]
  lea ecx, [rcx + r9 + 1]                         ; (the 0 is the blank after it)
  div ecx
  cmp eax, [rbx + dr_t.most]
  ja .wide
  mov [rbx + dr_t.most], eax
.wide:
  lea eax, [r9 + 7]                               ; (so there is a gap)
  shr eax, 3
  mov ecx, HALVES
  cmp eax, ecx
  cmovb eax, ecx
  mov ecx, HALVES_MAX
  cmp eax, ecx
  cmova eax, ecx
  imul eax, eax, HALF
  mov [rbx + dr_t.wide], eax
  lea eax, [r8 + ROWS - 1]
  xor edx, edx
  mov ecx, ROWS
  div ecx
  mov [rbx + dr_t.cols], eax

  mov eax, XR_SIZE
  mov ecx, 2
  call xc_req
  PUTM [rbx + dr_t.to]
  mov esi, [rbx + xc_t.seq]
  mov eax, XR_WHERE
  mov ecx, 4
  call xc_req
  PUTM [rbx + dr_t.root]
  PUTM [rbx + dr_t.to]
  PUTM [rbx + dr_t.at]
  mov ecx, esi
  call xc_reply
  test rax, rax
  jz .out
  movbe si, [rax + 16]                            ; its width, without its frame
  movzx esi, si
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .out
  movbe cx, [rax + 12]                            ; where it is dropped in it.  Too far out, the desktop
  movsx ecx, cx                                   ; would move only those that are, and on others
  movbe dx, [rax + 14]
  movsx edx, dx
  xor r8d, r8d
  mov eax, TOP
  sub eax, edx
  cmovs eax, r8d
  mov [rbx + dr_t.down], eax
  mov eax, LEFT
  sub eax, ecx
  cmovs eax, r8d
  mov [rbx + dr_t.right], eax
  add ecx, eax
  mov eax, esi
  sub eax, ecx
  mov ecx, [rbx + dr_t.wide]
  mov edx, ecx
  shr edx, 1
  add edx, MARGIN
  sub eax, edx                                    ; so much room is there right of the first icon's name
  jle .out
  xor edx, edx
  div ecx
  inc eax
  mov ecx, [rbx + dr_t.cols]
  cmp eax, ecx
  cmovb eax, ecx
  mov [rbx + dr_t.cols], eax
.out:
  add rsp, 32
  pop rsi
  ret

; eax = stage(): the next portion of what was dropped, .most at most, is in a folder of its own in
; /host, and .value tells IRIX's desktop of it: how many files and folders
stage:
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  xor edi, edi                                    ; edi = how many
  mov [rbx + dr_t.value_n], edi
  mov rsi, [rbx + dr_t.from]
  call stage_new
  mov [rbx + dr_t.stage], eax
  mov r12, rdx
  test eax, eax
  jz .all
.path:
  cmp word [rsi], 0
  je .all
  cmp edi, [rbx + dr_t.most]
  je .all
  mov ecx, [rbx + dr_t.stage]
  mov rdx, rsi
  call stage_add
  test eax, eax
  jnz .left
  lea r8, [rdx + sh_t.name]
  cmp dword [rbx + dr_t.things], 0
  jne .record
  mov [rbx + dr_t.first], r8
.record:
  lea r13, [rbx + dr_t.value]
  mov ecx, [rbx + dr_t.value_n]
  add rcx, r13
  mov rdx, r12
  call record
  sub eax, r13d
  mov [rbx + dr_t.value_n], eax
  inc dword [rbx + dr_t.things]
  inc edi
.next:
  add rsi, 2
  cmp word [rsi - 2], 0
  jne .next
  jmp .path
.left:
  inc dword [rbx + dr_t.left]
  cmp dword [rbx + dr_t.left], 1
  jne .next
  mov [rbx + dr_t.left_err], eax
  mov [rbx + dr_t.left_path], rsi
  jmp .next
.all:
  mov [rbx + dr_t.rest], rsi
  mov eax, edi
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; rax = record(rcx = room, rdx = the folder's name in /host, r8 = a file's name in it): the file in
; _SGI_ICON's way, with a 0, and after that.  The desktop's reader (libdesktopIcon's extractField) ends
; a value at white space, or if it starts with a ", at the next one; "" is a " in it.  ViewX and ViewY
; are where its icon goes, from the pointer (DropInfo::createViews, 0d52b7c0 in 6.2's): in rows
record:
  push rsi
  push rdi
  mov rdi, rcx
  lea rsi, [s_record]
  mov ecx, S_RECORD
  rep movsb
  mov rcx, r8
.look:                                            ; only what needs it is put in quotes
  mov al, [rcx]
  inc rcx
  cmp al, '"'
  je .quote
  cmp al, 0x7e
  ja .quote
  cmp al, ' '
  ja .look
  test al, al
  jnz .quote
  xor ecx, ecx
  jmp .path
.quote:
  mov al, '"'
  stosb
  mov ecx, 1
.path:
  mov rax, "/host/"
  mov [rdi], rax
  add rdi, 6
  mov rsi, rdx
  call .string
  mov al, '/'
  stosb
  mov rsi, r8
  call .string
  test ecx, ecx
  jz .end
  mov al, '"'
  stosb
.end:
  mov eax, [rbx + dr_t.things]
  xor edx, edx
  div dword [rbx + dr_t.cols]
  imul r8d, eax, ROW
  add r8d, [rbx + dr_t.down]
  mov eax, [rbx + dr_t.wide]
  imul eax, edx
  add eax, [rbx + dr_t.right]
  sub eax, ICON_X
  mov rcx, " ViewX:"
  call .number
  lea eax, [r8 - ICON_Y]
  mov rcx, " ViewY:"
  call .number
  mov byte [rdi], 0
  lea rax, [rdi + 1]
  pop rdi
  pop rsi
  ret
.number:                                          ; rcx = 7 characters, eax = the number after them
  mov [rdi], rcx
  add rdi, 7
  test eax, eax
  jns .digits
  mov byte [rdi], '-'
  inc rdi
  neg eax
.digits:
  mov r9d, 10
  xor ecx, ecx
.digit:
  xor edx, edx
  div r9d
  push rdx
  inc ecx
  test eax, eax
  jnz .digit
.write:
  pop rax
  add eax, '0'
  stosb
  dec ecx
  jnz .write
  ret
.twice:
  stosb
.put:
  stosb
.string:
  lodsb
  cmp al, '"'
  je .twice
  test al, al
  jnz .put
  ret

; ── the questions ───────────────────────────────────────────────────────────────────────────────

; rax = serve(): what the window asks is answered, until it says that it is done: 0: IRIX has the files;
; else why not (w_*), and .begun; or .err
serve:
  push rsi
  push rdi
  sub rsp, 40
.event:
  mov ecx, ALIVE_MS
  cmp dword [rbx + dr_t.asked], 0
  jne .wait
  mov ecx, ASK_MS
.wait:
  call xc_event
  test rax, rax
  jnz .have
  lea rax, [w_silent]                             ; (or .err)
  cmp dword [rbx + dr_t.asked], 0
  je .out
  call alive                                      ; a big file: that takes as long as it takes, if the
  test eax, eax                                   ; window is still there
  jnz .event
  lea rsi, [w_gone]                               ; it isn't, or (.err) the connection isn't.  Has it
  call looked                                     ; got the names already?
  test eax, eax
  mov rax, rsi
  jz .out
  mov dword [rbx + dr_t.begun], 1
  jmp .out
.have:
  cmp byte [rax], XV_ASKED
  jne .event
  movbe eax, [rax + 16]
  cmp eax, ATOM(A_DRAG)
  je .answer
  mov dword [rbx + dr_t.asked], 1
.answer:
  mov ecx, SERVE_MS
  call xc_limit
  call answer
  mov esi, [rbx + dr_t.ended]
  test esi, esi
  jz .event
  cmp esi, ATOM(A_SUCCESS)
  jne .failed

  ; done.  But the desktop says so too if it has found nothing under those names
  call looked
  mov ecx, eax
  xor eax, eax
  test ecx, ecx
  jnz .out
  lea rax, [w_nohost]
  jmp .out

  ; not done: it doesn't want them; or it had begun, so a person has stopped it
.failed:
  mov ecx, [rbx + dr_t.stage]
  call stage_seen
  lea rax, [w_nottook]
  test edx, edx
  jz .out
  mov dword [rbx + dr_t.begun], 1
  lea rax, [w_stopped]
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; eax = alive(): the window that they were dropped on is still there; 0: it isn't, or .err
alive:
  sub rsp, 40
  mov ecx, SERVE_MS
  call xc_limit
  mov eax, XR_SIZE
  mov ecx, 2
  call xc_req
  PUTM [rbx + dr_t.to]
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  setnz al
  movzx eax, al
  add rsp, 40
  ret

; rax = taken(): 0: IRIX has gone on with what it got, so the next ones can follow; else why not (w_*),
; and .begun.  What it only copies says nothing of that
taken:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  xor eax, eax
  cmp dword [rbx + dr_t.flags], MOVING
  jne .out
  mov r12d, -1                                    ; r12d = how many files it has begun with
.news:
  call GetTickCount64
  lea rsi, [rax + WAIT_MS]                        ; rsi = how long we wait, from the last one on,
.alive:
  lea rdi, [rax + ALIVE_MS]                       ; rdi = and when we look at the window
.look:
  mov ecx, [rbx + dr_t.stage]
  call stage_seen
  xor eax, eax
  test r8d, r8d
  jnz .out
  cmp edx, r12d
  mov r12d, edx
  jne .news
  mov ecx, LOOK_MS
  call Sleep
  call GetTickCount64
  lea rcx, [w_stopped]
  cmp rax, rsi
  jae .no
  cmp rax, rdi
  jb .look
  call still
  lea rcx, [w_shut]
  test eax, eax
  jz .no
  call GetTickCount64
  jmp .alive
.no:
  mov rax, rcx
  mov dword [rbx + dr_t.begun], 1
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret

; eax = looked(): IRIX has looked for what was dropped, or does so within SEEN_MS; 0: it doesn't
looked:
  push rsi
  sub rsp, 32
  call GetTickCount64
  lea rsi, [rax + SEEN_MS]
.again:
  mov ecx, [rbx + dr_t.stage]
  call stage_seen
  test eax, eax
  jnz .out
  mov ecx, 50
  call Sleep
  call GetTickCount64
  cmp rax, rsi
  jb .again
  xor eax, eax
.out:
  add rsp, 32
  pop rsi
  ret

; answer(): .event, a SelectionRequest, is answered: what is wanted goes into a property of the window
; that asks, and that is told
answer:
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 40                                     ; + 32: bytes
  movbe r12d, [rbx + xc_t.event + 12]             ; who asks,
  movbe r13d, [rbx + xc_t.event + 20]             ; for what,
  movbe r14d, [rbx + xc_t.event + 24]             ; and the property
  test r14d, r14d
  cmovz r14d, r13d                                ; (old programs give none, and mean that)
  xor r15d, r15d                                  ; 0: there is no such thing
  movbe eax, [rbx + xc_t.event + 16]
  cmp eax, ATOM(A_OURS)
  je .known
  cmp eax, ATOM(A_DRAG)
  jne .tell
.known:
  cmp r13d, ATOM(A_SEVERAL)
  je .several
  mov ecx, r13d
  mov edx, r14d
  call give
  mov r15d, eax
  jmp .tell

.several:                                         ; several at once: the property has pairs, what is
  mov ecx, r12d                                   ; wanted and the property for it, and gets a 0 for
  mov edx, r14d                                   ; the property of what there isn't
  mov r8d, TABLE_MAX / 4
  call xc_prop
  test rax, rax
  jz .tell
  cmp r8d, 32
  jne .tell
  mov rsi, rax
  mov r13d, edx                                   ; r13d = its type
  and ecx, ~7
  mov [rsp + 32], ecx
  lea rdi, [rsi + rcx]
.pair:
  cmp rsi, rdi
  jae .pairs
  movbe ecx, [rsi]
  movbe edx, [rsi + 4]
  call give                                       ; (that doesn't wait for a packet: .pkt stays)
  neg eax
  and [rsi + 4], eax
  add rsi, 8
  jmp .pair
.pairs:
  mov r10d, [rsp + 32]
  mov r9, rsi
  sub r9, r10
  mov ecx, r12d
  mov edx, r14d
  mov r8d, r13d
  mov eax, 32
  call xc_set
  mov r15d, 1
.tell:
  mov ecx, r12d
  call xc_mail
  mov dword [rdi], XV_GIVEN
  mov eax, [rbx + xc_t.event + 4]                 ; the time, who asks, the selection, and what was
  mov [rdi + 4], eax                              ; wanted, as they came
  mov eax, [rbx + xc_t.event + 12]
  mov [rdi + 8], eax
  mov rax, [rbx + xc_t.event + 16]
  mov [rdi + 12], rax
  xor eax, eax
  test r15d, r15d
  cmovnz eax, r14d
  movbe [rdi + 20], eax
  call xc_send
  add rsp, 40
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; eax = give(r12d = who asks, ecx = what is wanted, edx = a property of theirs): it is in there: 1; 0:
; there is no such thing
give:
  push rdx
  sub rsp, 32
  xor r10d, r10d                                  ; "it went well", "it didn't": with nothing in it
  mov eax, 32
  cmp ecx, ATOM(A_SUCCESS)
  je .end
  cmp ecx, ATOM(A_FAILURE)
  je .end
  mov eax, 8
  lea r9, [s_type]
  mov r10d, S_TYPE
  cmp ecx, ATOM(A_TYPE)
  je .type
  lea r9, [rbx + dr_t.value]
  mov r10d, [rbx + dr_t.value_n]
  cmp ecx, ATOM(A_ICON)
  je .set
  xor eax, eax
  jmp .out
.type:
  movbe r8d, [rbx + xc_t.event + 16]
  cmp r8d, ATOM(A_OURS)
  jne .set
  mov dword [rbx + dr_t.typed], 1
  jmp .set
.end:
  mov [rbx + dr_t.ended], ecx
.set:
  mov r8d, ecx
  mov ecx, r12d
  mov edx, [rsp + 32]
  call xc_set
  mov eax, 1
.out:
  add rsp, 40
  ret

; ── words ───────────────────────────────────────────────────────────────────────────────────────

; t_w(rcx = UTF-16, NUL-terminated): to the end of .text, SHOWN_MAX characters of it at most
t_w:
  mov edx, [rbx + dr_t.text_n]
  mov r8d, SHOWN_MAX
.ch:
  movzx eax, word [rcx]
  add rcx, 2
  test eax, eax
  jz .end
  cmp edx, TEXT_MAX
  jae .end
  mov [rbx + rdx*2 + dr_t.text], ax
  inc edx
  dec r8d
  jnz .ch
.end:
  mov word [rbx + rdx*2 + dr_t.text], 0
  mov [rbx + dr_t.text_n], edx
  ret

; t_b(rcx = bytes, ISO 8859-1, NUL-terminated): to the end of .text.  IRIX has said them, so what isn't
; a character is a space
t_b:
  mov edx, [rbx + dr_t.text_n]
.ch:
  movzx eax, byte [rcx]
  inc rcx
  test eax, eax
  jz t_w.end
  test eax, 0x60
  jnz .put
  mov eax, ' '
.put:
  cmp edx, TEXT_MAX
  jae t_w.end
  mov [rbx + rdx*2 + dr_t.text], ax
  inc edx
  jmp .ch

; t_n(ecx = a number): to the end of .text
t_n:
  sub rsp, 40
  mov eax, ecx
  lea rcx, [rsp + 39]
  mov byte [rcx], 0
  mov r8d, 10
.digit:
  xor edx, edx
  div r8d
  add dl, '0'
  dec rcx
  mov [rcx], dl
  test eax, eax
  jnz .digit
  call t_b
  add rsp, 40
  ret

; t_title(): the window's title, in quotes
t_title:
  sub rsp, 40
  lea rcx, [w_q]
  call t_w
  lea rcx, [rbx + dr_t.title]
  call t_b
  lea rcx, [w_q]
  add rsp, 40
  jmp t_w

; t_reason(rcx = why not): to the end of .text, after the window's title if that belongs to it, and
; with the server's words after it, if there are any (XE_REFUSED)
t_reason:
  push rsi
  sub rsp, 32
  mov rsi, rcx
  cmp word [rcx], ' '
  jne .why
  call t_title
.why:
  mov rcx, rsi
  call t_w
  lea rcx, [rbx + xc_t.said]
  call t_b
  add rsp, 32
  pop rsi
  ret

; log_line(): .text is a line for the log, and .text is empty again
log_line:
  and dword [rbx + dr_t.text_n], 0
  lea rcx, [rbx + dr_t.text]

; drop_say(rcx = a line for the log, UTF-16, TEXT_MAX characters at most): it waits for the main thread
; (any thread: host/dragout.asm's too)
drop_say:
  push rsi
  push rdi
  sub rsp, 72
  mov rdi, rcx
  mov ecx, LINE
  call os_valloc
  test rax, rax
  jz .out
  mov rsi, rax
  mov ecx, 65001                                  ; CP_UTF8
  xor edx, edx
  mov r8, rdi
  mov r9d, -1
  lea rax, [rsi + 8]
  mov [rsp + 32], rax
  mov qword [rsp + 40], LINE - 8
  mov [rsp + 48], rdx
  mov [rsp + 56], rdx
  call WideCharToMultiByte
  mov rax, [lines]
.add:
  mov [rsi], rax
  lock cmpxchg [lines], rsi
  jne .add
.out:
  add rsp, 72
  pop rdi
  pop rsi
  ret

; drop_tick(): the drops' and drags' lines go to the log (the main thread)
drop_tick:
  xor eax, eax
  cmp [lines], rax
  je .ret
  push rbx
  push rsi
  sub rsp, 40
  xchg [lines], rax
  xor ebx, ebx
.turn:                                            ; (the first one first)
  mov rcx, [rax]
  mov [rax], rbx
  mov rbx, rax
  mov rax, rcx
  test rax, rax
  jnz .turn
.line:
  lea rcx, [rbx + 8]
  call log_str
  call log_nl
  mov rsi, [rbx]
  mov rcx, rbx
  call os_vfree
  mov rbx, rsi
  test rbx, rbx
  jnz .line
  add rsp, 40
  pop rsi
  pop rbx
.ret:
  ret
