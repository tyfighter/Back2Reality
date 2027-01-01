;
; media.asm - CD-ROM drives whose discs come and go: a CD image or a Windows folder into an emulated
; drive, and out of it, while the machine runs (-R; the window's menu; tools/drive.py)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The drives are the machine's from the start (-R C,ID: empty; -R C,ID,PATH: with a disc in it),
;  because IRIX looks for drives once, when it boots.  A disc is a file, mapped, and the drive
;  (sys/scsidev.asm) reads the map: a CD image as it is, or what host/iso9660.asm makes of a
;  folder.  To the guest it is a CD like any other: IRIX's mediad finds it and mounts it on /CDROM.
;  Nothing of ours runs in IRIX.  docs/files.md "CDs": how it is used, and what IRIX does with it.
;
;  Three threads, each with its part:
;    - The window's (gfx/screen.asm) has the menu: the one of the title bar gets a line for each
;      drive (media_menu).  What is chosen there goes to the control thread, so the display never
;      waits for a disc.
;    - The control thread (host/control.asm) does what takes time: opens and builds discs, shows
;      Windows' file dialogs and messages (media_chosen), answers other programs (media_request),
;      closes discs that are done with (media_closed).
;    - The host side (the main thread, with the devices held) puts discs in the drives and takes
;      them out when the control thread asks (ask, host_do), notices what the guest has ejected
;      (media_tick), and writes the log, which the control thread may not (sys/log.asm).
;
;  Taking a disc out.  The guest can lock the drive (PREVENT ALLOW MEDIUM REMOVAL), and then, as on
;  the machine, the disc stays in (MR_LOCKED) until the guest ejects it - or the host insists, as
;  with a paperclip in the drive's hole.  IRIX's mediad locks every disc it finds, and looks at the
;  drive again only when IRIX has ejected it: after the paperclip /CDROM stays mounted, what reads
;  it gets errors, and the next disc isn't noticed until it has been ejected in IRIX and put in
;  again (seen in 5.3 and 6.2).
;
;  Changing a disc.  mediad asks an empty drive every 3 seconds whether a disc is in it, and knows
;  of a change only if one time there was none: the drive's UNIT ATTENTION goes to a command whose
;  answer it doesn't look at (has_media's C9h; docs/files.md "Finding a disc").  So after one disc
;  has gone out the next waits until the guest has found the drive empty (SDM_SEEN), or for SWAP_MAX
;  if the guest doesn't look: the PROM's monitor, sash, an IRIX without mediad.
;
;  A disc that is out stays mapped while the controller is in the middle of a transfer from it
;  (scsi_paused).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "iso9660.inc"
%include "dialog.inc"
%include "control.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)
%include "wtext.inc"                              ; (sys/: WSTR)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

global media_attach, media_start, media_tick, media_menu, media_shown, media_chosen, media_request
global media_closed, media_setup, media_in, log_wide, log_why

extern sdev_attach, sdev_medium, sdev_insert, sdev_eject ; (sys/scsidev.asm)
extern scsi_paused, s1_paused                     ; (sys/wd33c93.asm; the Onyx's: sys/s1scsi.asm)
extern rtc_behind                                 ; (sys/ds1216.asm)
extern g_ctl_hwnd, ctl_ask                        ; (host/control.asm)
extern dlg_tell, dlg_error, dlg_pick, dlg_short   ; (host/dialog.asm)
extern page_disc                                  ; (host/page.asm)
extern log_str, log_dec, log_nl, log_flush
extern os_valloc, os_vfree                        ; (sys/osutil.asm)
extern MultiByteToWideChar, WideCharToMultiByte, GetLastError, ExitProcess
extern GetFullPathNameW, GetFileAttributesW, CreateFileW, GetFileSizeEx, CreateFileMappingA
extern MapViewOfFile, CloseHandle, GetTickCount64, Sleep
extern PostMessageW, wsprintfW, CreatePopupMenu, AppendMenuW, ModifyMenuW, EnableMenuItem

DRIVES_MAX    equ 16                              ; (two buses of eight)
PATH_MAX      equ 32768                           ; a path's longest, UTF-16 units
SHOWN_MAX     equ 1024                            ; ... kept for the log and the menu
DEV_CDROM     equ 2                               ; (sys/scsidev.asm's)
SWAP_MAX      equ 5000                            ; ms: the longest a new disc waits for the guest to
                                                  ;   find the drive empty

; what came of another program's request (MC_INSERT and its like, host/control.inc)
MR_DONE       equ 1
MR_LOCKED     equ 2                               ; the guest keeps the disc in
MR_NODRIVE    equ 3                               ; no such CD-ROM drive
MR_OPEN       equ 4                               ; the image or the folder can't be read
MR_BIG        equ 5                               ; the folder is more than IRIX can read from a CD
MR_MANY       equ 6                               ; too many files or folders in it
MR_WRITE      equ 7                               ; its image can't be written to the temporary folder
MR_SILENT     equ 8                               ; the machine isn't running
MR_BAD        equ 9                               ; not a request, or a fault of ours

; a disc: an image, mapped
struc disc_t
  .iso:     resb iso_t_size                       ; its .base, .size and .file; a folder's counts
  .drv:     resq 1                                ; the drive it is for
  .next:    resq 1                                ; (drv_t.old's)
  .folder:  resd 1                                ; 1: made of a folder
            resd 1
  .path:    resw SHOWN_MAX                        ; where it is from (UTF-16, cut to fit)
endstruc

; a CD-ROM drive
struc drv_t
  .ctl:     resd 1                                ; its controller and target
  .id:      resd 1
  .flags:   resd 1                                ; SDM_* as of the last media_tick
            resd 1
  .disc:    resq 1                                ; the host side's: the disc in it, or 0,
  .old:     resq 1                                ;   those out of it but not done with,
  .out_at:  resq 1                                ;   and when one last went out (GetTickCount64)
  .cur:     resq 1                                ; the control thread's: the disc it last put in
  .first:   resq 1                                ; -R's folder, to build in media_start (its path)
  .wait:    resd 1                                ; the control thread's: 1, the next is being read
            resd 1
  .menu:    resq WINS_MAX                         ; its menu in each window
endstruc

; what the control thread asks of the host side
RQ_EJECT      equ 1
RQ_FORCE      equ 2
RQ_INSERT     equ 3

; the menu's items: MENU_DRIVES + the drive's number * 64 + MI_* * 16
MI_NAME       equ 0                               ; what is in the drive
MI_FOLDER     equ 1
MI_IMAGE      equ 2
MI_EJECT      equ 3

MF_GRAYED     equ 0x0001
MF_POPUP      equ 0x0010
MF_SEPARATOR  equ 0x0800

section .rdata
align 8, db 0
answers:      ADDRS w_open, w_big, w_many, w_write, w_silent, w_bad   ; MR_OPEN ... MR_BAD
iso_mr:       db 0, MR_OPEN, MR_BIG, MR_MANY, MR_WRITE, MR_BAD     ; ISOE_* as MR_*

s_in:         db "in: ", 0
s_out:        db "out: ", 0
s_byguest:    db "ejected by the guest: ", 0
s_left:       db "files or folders that can't be read, and aren't on it: ", 0
s_noopen:     db "b2r: cannot open the CD ", 0
s_nofit:      db "b2r: -R: more than a CD can hold for IRIX (2 GB, 65535 folders, a million files): ", 0
s_nowrite:    db "b2r: -R: cannot write the CD image to the temporary folder: ", 0

align 2, db 0
w_none:       dw 0
WSTR w_drive,   "CD-ROM drive %u,%u"
WSTR w_empty,   "Empty"
WSTR w_wait,    "Getting the next CD ready..."
WSTR w_mfolder, "Insert a folder..."
WSTR w_mimage,  "Insert a CD image..."
WSTR w_meject,  "Eject"
WSTR w_tfolder, "A folder for the CD-ROM drive"
WSTR w_timage,  "A CD image for the CD-ROM drive"
WSTR w_locked,  `IRIX is using the CD in this drive, and keeps the drive locked. Eject it in IRIX first.\n\nTake it out anyway? Programs that read it get errors, and IRIX won't notice the next CD until you eject that one in IRIX and insert it again.`
; (each with the path, then Windows' words for its error)
WSTR w_open,    `Windows can't open it.\n\n%.600s\n\n%s`
WSTR w_big,     `That is more than IRIX can read from one CD (2 GB).\n\n%.600s`
WSTR w_many,    `Too many files or folders for one CD (65,535 folders, a million files).\n\n%.600s`
WSTR w_write,   `The image for the CD can't be written to the temporary folder.\n\n%.600s\n\n%s`
WSTR w_silent,  "The emulated machine doesn't answer."
WSTR w_bad,     `The image for the CD came out wrong: a fault in B2R (host/iso9660.asm).\n\n%.600s`
; (how many, the first one's path, Windows' words)
WSTR w_left,    `The CD is in the drive. Files or folders that can't be read, and aren't on it: %u. The first:\n\n%.600s\n\n%s`

section .bss
alignb 64
drvs:         resb DRIVES_MAX * drv_t_size
ndrv:         resd 1
nwins:        resd 1                              ; the windows with our menu
rq_drv:       resq 1                              ; what is asked (host_do): the drive,
rq_disc:      resq 1                              ;   RQ_INSERT's disc,
rq_op:        resd 1                              ;   and RQ_*
              resd 1
wtext_ptr:    array PATH_MAX * 2                  ; a request's text
wfull_ptr:    array PATH_MAX * 2                  ; (disc_open's)
wname:        resw DLG_LINE                       ; (the menu's)
werr:         resw DLG_WORDS                      ; (dlg_error's)
wmsg:         resw 1100                           ; a message (wsprintfW writes 1024 at most)
narrow:       resb SHOWN_MAX * 3 + 4              ; (log_wide's)

section .text

; ── the drives' log lines (the main thread) ─────────────────────────────────────────────────────

; log_wide(rcx = UTF-16, NUL-terminated, SHOWN_MAX at most): to the log, as UTF-8
log_wide:
  sub rsp, 72
  mov r8, rcx
  mov ecx, 65001                                  ; CP_UTF8
  xor edx, edx
  mov r9d, -1
  lea rax, [narrow]
  mov [rsp + 32], rax
  mov qword [rsp + 40], SHOWN_MAX * 3
  mov [rsp + 48], rdx
  mov [rsp + 56], rdx
  call WideCharToMultiByte
  lea rcx, [narrow]
  call log_str
  add rsp, 72
  ret

; log_why(ecx = an error of Windows'): its words for it, to the log: a line of their own, since the
; interface cuts a long one off
log_why:
  sub rsp, 40
  lea rdx, [werr]
  call dlg_error
  LOG "b2r: Windows says: "
  mov rcx, rax
  call log_wide
  LOG NL, FLUSH
  add rsp, 40
  ret

; say(rbx = a drive, rcx = text): "b2r: CD-ROM 0,4: text"
say:
  push rsi
  sub rsp, 32
  mov rsi, rcx
  LOG "b2r: CD-ROM ", DEC dword [rbx + drv_t.ctl], ",", DEC dword [rbx + drv_t.id], ": ", STR rsi
  add rsp, 32
  pop rsi
  ret

; say_in(rbx = a drive, rsi = the disc that has gone in): what it is, and what isn't on it
say_in:
  sub rsp, 40
  lea rcx, [s_in]
  call say
  lea rcx, [rsi + disc_t.path]
  call log_wide
  LOG " ("
  cmp dword [rsi + disc_t.folder], 0
  je .size
  LOG DEC dword [rsi + disc_t.iso + iso_t.nfiles], " files, ", \
      DEC dword [rsi + disc_t.iso + iso_t.ndirs], " folders, "
.size:
  mov rcx, [rsi + disc_t.iso + iso_t.size]
  shr rcx, 10
  LOG DEC rcx, " KB)", NL
  cmp dword [rsi + disc_t.iso + iso_t.nleft], 0
  je .out
  lea rcx, [s_left]
  call say
  LOG DEC dword [rsi + disc_t.iso + iso_t.nleft], ".  The first: "
  lea rcx, [rsi + disc_t.iso + iso_t.left]
  call log_wide
  LOG " (Windows' error ", DEC dword [rsi + disc_t.iso + iso_t.err], ")", NL
.out:
  add rsp, 40
  ret

; ── discs ───────────────────────────────────────────────────────────────────────────────────────

; find_drive(rcx = "C,ID" and what follows, UTF-16) -> rdx = what follows (0: it isn't that: a
; controller 0 or 1, a target 0 to 7, then a comma or the end), rax = the drive, or 0: there is
; none at that place, which is r8d = the controller, r9d = the target
find_drive:
  movzx r8d, word [rcx]
  sub r8d, '0'
  cmp r8d, 1
  ja .bad
  cmp word [rcx + 2], ','
  jne .bad
  movzx r9d, word [rcx + 4]
  sub r9d, '0'
  cmp r9d, 7
  ja .bad
  lea rdx, [rcx + 6]
  cmp word [rdx], 0
  je .ok
  cmp word [rdx], ','
  jne .bad
.ok:
  lea rax, [drvs]
  mov ecx, [ndrv]
.drive:
  dec ecx
  js .none
  cmp r8d, [rax + drv_t.ctl]
  jne .next
  cmp r9d, [rax + drv_t.id]
  je .ret
.next:
  add rax, drv_t_size
  jmp .drive
.bad:
  xor edx, edx
.none:
  xor eax, eax
.ret:
  ret

; eax = is_folder(rcx = a path, UTF-16): 1 when Windows says so
is_folder:
  sub rsp, 40
  call GetFileAttributesW
  cmp eax, -1                                     ; (nothing there: the open will say why)
  je .no
  shr eax, 4                                      ; FILE_ATTRIBUTE_DIRECTORY
  and eax, 1
  add rsp, 40
  ret
.no:
  xor eax, eax
  add rsp, 40
  ret

; disc_open(rcx = a CD image's or a folder's path, UTF-16) -> rax = its disc, or 0 with edx = MR_*
; and Windows' error above it.  (One at a time: media_start's, then the control thread's)
disc_open:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rsi, rcx
  mov ecx, disc_t_size
  call os_valloc
  mov edx, MR_MANY
  test rax, rax
  jz .out
  mov rbx, rax
  mov rcx, rsi
  mov edx, PATH_MAX
  mov r8, [wfull_ptr]
  xor r9d, r9d
  call GetFullPathNameW
  dec eax                                         ; (0: not a path at all)
  cmp eax, PATH_MAX - 1
  jae .err
  mov rsi, [wfull_ptr]                            ; a copy to show (the disc is all zeros: its end)
  lea rdi, [rbx + disc_t.path]
  mov ecx, SHOWN_MAX - 1
.copy:
  lodsw
  test ax, ax
  jz .copied
  stosw
  dec ecx
  jnz .copy
.copied:
  mov rcx, [wfull_ptr]
  call is_folder
  test eax, eax
  jz .image

  ; a folder: an image made of it, its dates to suit the guest's clock
  mov dword [rbx + disc_t.folder], 1
  call rtc_behind
  mov [rbx + disc_t.iso + iso_t.now], rax
  mov [rbx + disc_t.iso + iso_t.years], edx
  mov rcx, [wfull_ptr]
  lea rdx, [rbx + disc_t.iso]
  call iso_build
  test eax, eax
  jz .ok
  lea rcx, [iso_mr]
  movzx edi, byte [rcx + rax]
  mov eax, [rbx + disc_t.iso + iso_t.err]
  jmp .fail

  ; an image: mapped as it is
.image:
  mov rcx, [wfull_ptr]
  mov edx, 0x80000000                             ; GENERIC_READ
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 3                         ; OPEN_EXISTING
  mov qword [rsp + 40], 0x80                      ; FILE_ATTRIBUTE_NORMAL
  mov qword [rsp + 48], 0
  call CreateFileW
  cmp rax, -1
  je .err
  mov [rbx + disc_t.iso + iso_t.file], rax
  mov rcx, rax
  lea rdx, [rbx + disc_t.iso + iso_t.size]
  call GetFileSizeEx
  mov edi, 38                                     ; (ERROR_HANDLE_EOF: an empty file isn't mapped,
  cmp qword [rbx + disc_t.iso + iso_t.size], 0    ; and Windows' own error for that says little)
  je .close
  mov rcx, [rbx + disc_t.iso + iso_t.file]
  xor edx, edx
  mov r8d, 2                                      ; PAGE_READONLY
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateFileMappingA
  test rax, rax
  jz .err_file
  mov rsi, rax
  mov rcx, rax
  mov edx, 4                                      ; FILE_MAP_READ
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  call MapViewOfFile
  mov [rbx + disc_t.iso + iso_t.base], rax
  test rax, rax
  jz .err_map
  mov rcx, rsi                                    ; (the view keeps it)
  call CloseHandle
.ok:
  mov rax, rbx
  jmp .out
.err_map:
  call GetLastError
  mov edi, eax
  mov rcx, rsi
  call CloseHandle
  jmp .close
.err_file:
  call GetLastError
  mov edi, eax
.close:
  mov rcx, [rbx + disc_t.iso + iso_t.file]
  call CloseHandle
  mov eax, edi
  jmp .open
.err:
  call GetLastError
.open:
  mov edi, MR_OPEN
.fail:                                            ; edi = MR_*, eax = Windows' error
  shl eax, 16
  or edi, eax
  mov rcx, rbx
  call os_vfree
  mov edx, edi
  xor eax, eax
.out:
  BACK 64, rbx, rsi, rdi

; disc_close(rcx = a disc, in no drive): unmapped, its file closed (a folder's is gone with that)
disc_close:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rcx, [rbx + disc_t.iso + iso_t.base]
  mov rdx, [rbx + disc_t.iso + iso_t.file]
  call iso_free
  mov rcx, rbx
  call os_vfree
  BACK 32, rbx

; ── the start of a run (the main thread) ────────────────────────────────────────────────────────

; eax = media_attach(rcx = -R's "C,ID" or "C,ID,PATH"): a CD-ROM drive, and the disc that is in it
; when the machine starts.  0; 1: it isn't that (it says so).  An image that can't be opened ends
; the run.  A folder's is made later, when the guest's clock is known (media_start)
media_attach:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov r8, rcx
  xor ecx, ecx                                    ; CP_ACP
  xor edx, edx
  mov r9d, -1
  mov rax, [wtext_ptr]
  mov [rsp + 32], rax
  mov qword [rsp + 40], PATH_MAX
  call MultiByteToWideChar
  test eax, eax
  jz .bad
  mov rcx, [wtext_ptr]
  call find_drive
  test rdx, rdx
  jz .bad
  mov rsi, rdx
  mov rbx, rax
  test rax, rax
  jnz .drive                                      ; (named before: this one counts)
  imul ebx, [ndrv], drv_t_size
  lea rax, [drvs]
  add rbx, rax
  inc dword [ndrv]
  mov [rbx + drv_t.ctl], r8d
  mov [rbx + drv_t.id], r9d
.drive:
  mov ecx, [rbx + drv_t.ctl]
  mov edx, [rbx + drv_t.id]
  mov r8d, DEV_CDROM
  xor r9d, r9d
  mov [rsp + 32], r9
  mov [rbx + drv_t.first], r9
  mov [rbx + drv_t.disc], r9
  mov [rbx + drv_t.cur], r9
  call sdev_attach
  cmp word [rsi], 0
  je .ok
  add rsi, 2
  mov rcx, rsi
  call is_folder
  test eax, eax
  jnz .folder
  mov rcx, rsi
  call disc_open
  test rax, rax
  jz .fatal
  mov rcx, rbx
  mov rdx, rax
  call start_with
  jmp .ok
.folder:
  mov ecx, PATH_MAX * 2
  call os_valloc
  mov edx, MR_MANY
  test rax, rax
  jz .fatal
  mov [rbx + drv_t.first], rax
  mov rdi, rax
.copy:
  lodsw
  stosw
  test ax, ax
  jnz .copy
.ok:
  xor eax, eax
  jmp .out
.fatal:
  mov rcx, rsi
  call fatal
.bad:
  LOG "b2r: -R takes C,ID (an empty CD-ROM drive) or C,ID,PATH (a CD image or a folder)", NL
  mov eax, 1
.out:
  BACK 64, rbx, rsi, rdi

; fatal(rcx = -R's path, edx = disc_open's answer): why there is no disc; the end of the run
fatal:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  movzx eax, dx
  lea rcx, [s_nofit]
  cmp eax, MR_BIG
  je .say
  cmp eax, MR_MANY
  je .say
  lea rcx, [s_nowrite]
  cmp eax, MR_WRITE
  je .say
  lea rcx, [s_noopen]
.say:
  call log_str
  mov word [rbx + (SHOWN_MAX - 1) * 2], 0         ; (log_wide's room)
  mov rcx, rbx
  call log_wide
  LOG NL, FLUSH
  mov ecx, esi
  shr ecx, 16
  jz .end
  call log_why
.end:
  mov ecx, 2
  call ExitProcess

; start_with(rcx = a drive, rdx = a disc): the drive has the disc in it from the start
start_with:
  push rbx
  push rsi
  sub rsp, 56
  mov rbx, rcx
  mov rsi, rdx
  mov [rsi + disc_t.drv], rbx
  mov [rbx + drv_t.disc], rsi
  mov [rbx + drv_t.cur], rsi
  mov ecx, [rbx + drv_t.ctl]
  mov edx, [rbx + drv_t.id]
  mov r8d, DEV_CDROM
  mov r9, [rsi + disc_t.iso + iso_t.base]
  mov rax, [rsi + disc_t.iso + iso_t.size]
  mov [rsp + 32], rax
  call sdev_attach
  call say_in
  BACK 56, rbx, rsi

; media_start(): the guest's clock is set (clock_start): -R's folders made discs of.  (Before the
; control thread starts)
media_start:
  push rbx
  push rsi
  sub rsp, 40
  mov esi, [ndrv]
  test esi, esi
  jz .out
  lea rbx, [drvs]
.drive:
  mov rcx, [rbx + drv_t.first]
  test rcx, rcx
  jz .next
  call disc_open
  test rax, rax
  jz .fatal
  mov rcx, rbx
  mov rdx, rax
  call start_with
  mov rcx, [rbx + drv_t.first]
  call os_vfree
.next:
  add rbx, drv_t_size
  dec esi
  jnz .drive
.out:
  BACK 40, rbx, rsi
.fatal:
  mov rcx, [rbx + drv_t.first]
  call fatal

; ── the host side (the main thread, with the devices held) ──────────────────────────────────────

; media_tick(): what the guest has ejected, and discs done with.  Called with every turn of the host
; side (host/b2r.asm); a few calls when nothing is going on
media_tick:
  cmp dword [ndrv], 0
  jne .go
  ret
.go:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  lea rbx, [drvs]
  mov edi, [ndrv]
.drive:
  mov ecx, [rbx + drv_t.ctl]
  mov edx, [rbx + drv_t.id]
  call sdev_medium
  mov [rbx + drv_t.flags], eax
  test eax, SDM_OUT
  jz .old
  cmp qword [rbx + drv_t.disc], 0
  je .old
  lea rcx, [s_byguest]
  call gone
.old:
  mov rsi, [rbx + drv_t.old]
  test rsi, rsi
  jz .next
  cmp qword [g_ctl_hwnd], 0
  je .next
  mov ecx, [rbx + drv_t.ctl]
  mov edx, [rbx + drv_t.id]
  call scsi_paused
  test eax, eax
  jnz .next
  mov ecx, [rbx + drv_t.ctl]
  mov edx, [rbx + drv_t.id]
  call s1_paused
  test eax, eax
  jnz .next
  mov rax, [rsi + disc_t.next]
  mov [rbx + drv_t.old], rax
  mov rcx, [g_ctl_hwnd]                           ; closing a big file takes a while: not here
  mov edx, WM_CLOSED
  xor r8d, r8d
  mov r9, rsi
  call PostMessageW
  jmp .old
.next:
  add rbx, drv_t_size
  dec edi
  jnz .drive
  BACK 32, rbx, rsi, rdi

; eax = host_do(): what ask asks: a disc into a drive or out of it.  MR_*
host_do:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, [rq_drv]
  mov rsi, [rq_disc]
  mov ecx, [rbx + drv_t.ctl]
  mov edx, [rbx + drv_t.id]
  cmp dword [rq_op], RQ_INSERT
  je .insert
  xor r8d, r8d
  cmp dword [rq_op], RQ_FORCE
  sete r8b
  call sdev_eject
  mov edi, MR_LOCKED
  test eax, eax
  jnz .done
  cmp qword [rbx + drv_t.disc], 0                 ; (it was empty)
  je .did
  lea rcx, [s_out]
  call gone
  jmp .did
.insert:
  mov r8, [rsi + disc_t.iso + iso_t.base]
  mov r9, [rsi + disc_t.iso + iso_t.size]
  call sdev_insert
  mov [rsi + disc_t.drv], rbx
  mov [rbx + drv_t.disc], rsi
  call say_in
.did:
  mov edi, MR_DONE
.done:
  mov ecx, [rbx + drv_t.ctl]                      ; (as it is now: change looks at it next)
  mov edx, [rbx + drv_t.id]
  call sdev_medium
  mov [rbx + drv_t.flags], eax
  mov eax, edi
  BACK 32, rbx, rsi, rdi

; gone(rbx = a drive, rcx = how): its disc is out: logged, and kept until it is done with.
; Clobbers rsi
gone:
  sub rsp, 40
  mov rsi, [rbx + drv_t.disc]
  call say
  lea rcx, [rsi + disc_t.path]
  call log_wide
  call log_nl
  mov rax, [rbx + drv_t.old]
  mov [rsi + disc_t.next], rax
  mov [rbx + drv_t.old], rsi
  mov qword [rbx + drv_t.disc], 0
  call GetTickCount64
  mov [rbx + drv_t.out_at], rax
  add rsp, 40
  ret

; ── the control thread's part ───────────────────────────────────────────────────────────────────

; media_shown(): what is in the drives, in their menus, for the first time
media_shown:
  push rbx
  push rsi
  sub rsp, 40
  lea rbx, [drvs]
  mov esi, [ndrv]
.drive:
  dec esi
  js .out
  mov rcx, rbx
  call menu_show
  add rbx, drv_t_size
  jmp .drive
.out:
  BACK 40, rbx, rsi

; media_closed(rcx = a disc, done with): its file closed
media_closed:
  push rbx
  sub rsp, 32
  mov rbx, [rcx + disc_t.drv]
  cmp rcx, [rbx + drv_t.cur]                      ; (if it is still what the menu says is in it)
  jne .close
  and qword [rbx + drv_t.cur], 0
.close:
  call disc_close
  mov rcx, rbx
  call menu_show
  BACK 32, rbx

; eax = media_request(rcx = a COPYDATASTRUCT): another program's: done, and what came of it: MR_*,
; and Windows' error above it.  (Also while a dialog or a message of this module is open, from its
; loop: so nothing of theirs may be in wtext)
media_request:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rdi, [rcx]                                  ; dwData
  mov edx, [rcx + 8]                              ; cbData
  mov rsi, [rcx + 16]                             ; lpData
  shr edx, 1
  cmp edx, PATH_MAX
  jae .bad
  mov r8, [wtext_ptr]
  mov ecx, edx
  mov rax, rdi
  mov rdi, r8
  rep movsw
  mov word [rdi], 0
  mov rdi, rax
  mov rcx, r8
  call find_drive
  test rdx, rdx
  jz .bad
  mov rsi, rdx
  mov rbx, rax
  mov eax, MR_NODRIVE
  test rbx, rbx
  jz .out
  cmp rdi, MC_INSERT
  je .insert
  xor r8d, r8d
  cmp rdi, MC_EJECT
  je .eject
  cmp rdi, MC_FORCE
  jne .bad
  inc r8d
.eject:
  mov rcx, rbx
  xor edx, edx
  call change
  jmp .out
.insert:
  cmp word [rsi], 0                               ; (the comma and a path after it)
  je .bad
  mov ecx, 1
  call wait_show
  lea rcx, [rsi + 2]
  call disc_open
  mov rsi, rax
  mov edi, edx
  test rsi, rsi
  jz .inserted
  mov rcx, rbx
  mov rdx, rsi
  xor r8d, r8d
  call change
  mov edi, eax
  cmp eax, MR_DONE
  je .inserted
  mov rcx, rsi
  call disc_close
.inserted:
  xor ecx, ecx
  call wait_show
  mov eax, edi
  jmp .out
.bad:
  mov eax, MR_BAD
.out:
  BACK 32, rbx, rsi, rdi

; eax = change(rcx = a drive, rdx = a disc or 0, r8d = 1: locked or not): what is in the drive out
; of it, and the disc in, once the guest has seen the drive empty (the header).  MR_DONE, else the
; disc isn't in it
change:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  mov edx, RQ_EJECT
  test r8d, r8d
  jz .out_it
  mov edx, RQ_FORCE
.out_it:
  xor r8d, r8d
  call ask
  cmp eax, MR_DONE
  jne .out
  test rsi, rsi
  jz .out
.wait:
  test dword [rbx + drv_t.flags], SDM_SEEN
  jnz .in
  cmp qword [rbx + drv_t.out_at], 0               ; (none has been in it)
  je .in
  call GetTickCount64
  sub rax, [rbx + drv_t.out_at]
  cmp rax, SWAP_MAX
  jae .in
  mov ecx, 20
  call Sleep
  jmp .wait
.in:
  mov rcx, rbx
  mov edx, RQ_INSERT
  mov r8, rsi
  call ask
  cmp eax, MR_DONE
  jne .out
  mov [rbx + drv_t.cur], rsi                      ; (the menu says so: wait_show)
.out:
  BACK 40, rbx, rsi

; eax = ask(rcx = a drive, edx = RQ_*, r8 = its disc): the host side does it.  MR_*; MR_SILENT: it
; didn't, and won't
ask:
  sub rsp, 40
  mov [rq_drv], rcx
  mov [rq_op], edx
  mov [rq_disc], r8
  lea rcx, [host_do]
  call ctl_ask
  cmp eax, ASK_SILENT
  mov ecx, MR_SILENT
  cmove eax, ecx
  add rsp, 40
  ret

; ── the window's menu ───────────────────────────────────────────────────────────────────────────

; media_menu(rcx = the menu of a window just made, edx = its number): a line a drive in it (the window's thread,
; before media_start)
media_menu:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov rsi, rcx
  mov [rsp + 32], edx
  cmp dword [ndrv], 0
  je .out
  lea rbx, [drvs]
  mov r12d, MENU_DRIVES
  mov r13d, [ndrv]
.drive:
  call CreatePopupMenu
  mov rdi, rax
  mov ecx, [rsp + 32]
  mov [rbx + drv_t.menu + rcx*8], rax
  mov rcx, rdi
  mov edx, MF_GRAYED
  lea r8d, [r12 + MI_NAME * 16]
  lea r9, [w_empty]
  call AppendMenuW
  mov rcx, rdi
  mov edx, MF_SEPARATOR
  xor r8d, r8d
  xor r9d, r9d
  call AppendMenuW
  mov rcx, rdi
  xor edx, edx
  lea r8d, [r12 + MI_FOLDER * 16]
  lea r9, [w_mfolder]
  call AppendMenuW
  mov rcx, rdi
  xor edx, edx
  lea r8d, [r12 + MI_IMAGE * 16]
  lea r9, [w_mimage]
  call AppendMenuW
  mov rcx, rdi
  mov edx, MF_GRAYED
  lea r8d, [r12 + MI_EJECT * 16]
  lea r9, [w_meject]
  call AppendMenuW
  lea rcx, [wmsg]
  lea rdx, [w_drive]
  mov r8d, [rbx + drv_t.ctl]
  mov r9d, [rbx + drv_t.id]
  call wsprintfW
  mov rcx, rsi
  mov edx, MF_POPUP
  mov r8, rdi
  lea r9, [wmsg]
  call AppendMenuW
  add rbx, drv_t_size
  add r12d, 64
  dec r13d
  jnz .drive
  mov ecx, [rsp + 32]                             ; (a window can be made again: gfx/screen.asm win_own)
  inc ecx
  cmp ecx, [nwins]
  jbe .out
  mov [nwins], ecx
.out:
  BACK 48, rbx, rsi, rdi, r12, r13

; menu_show(rcx = a drive): what is in it (drv_t.cur), in its menus, and whether there is anything
; to eject (the control thread)
menu_show:
  push rbx
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov rbx, rcx
  lea rax, [drvs]
  sub rcx, rax
  mov rax, rcx
  xor edx, edx
  mov ecx, drv_t_size
  div ecx
  shl eax, 6
  lea r12d, [rax + MENU_DRIVES]                   ; its items
  lea r13, [w_wait]
  cmp dword [rbx + drv_t.wait], 0
  jne .named
  lea r13, [w_empty]
  mov rcx, [rbx + drv_t.cur]
  test rcx, rcx
  jz .named
  add rcx, disc_t.path
  lea rdx, [wname]
  call dlg_short
  mov r13, rax
.named:
  xor edi, edi
.window:
  cmp edi, [nwins]
  jae .out
  mov rcx, [rbx + drv_t.menu + rdi*8]
  lea edx, [r12 + MI_NAME * 16]
  mov r8d, MF_GRAYED                              ; (MF_BYCOMMAND is 0)
  mov r9d, edx
  mov [rsp + 32], r13
  call ModifyMenuW
  mov rcx, [rbx + drv_t.menu + rdi*8]
  lea edx, [r12 + MI_EJECT * 16]
  xor r8d, r8d
  cmp qword [rbx + drv_t.cur], 0
  sete r8b                                        ; MF_GRAYED when there is nothing in it
  call EnableMenuItem
  inc edi
  jmp .window
.out:
  lea ecx, [r12 - MENU_DRIVES]
  shr ecx, 6
  mov rdx, [rbx + drv_t.cur]
  test rdx, rdx
  jz .tell
  add rdx, disc_t.path
.tell:
  call page_disc                                  ; (the interface wants to know, too)
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rbx
  ret

; wait_show(rbx = a drive, ecx = 1: its next disc is being read, or waits for the guest; 0: not any
; more): in its menus
wait_show:
  mov [rbx + drv_t.wait], ecx
  mov rcx, rbx
  jmp menu_show

; media_chosen(ecx = an item of the menu, rdx = the window): done, and the person told what they
; can't see: why it wasn't, or what isn't on the disc
media_chosen:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rdx
  mov edi, ecx
  shr edi, 4
  and edi, 3                                      ; MI_*
  sub ecx, MENU_DRIVES
  shr ecx, 6
  imul ebx, ecx, drv_t_size
  lea rax, [drvs]
  add rbx, rax
  xor r8d, r8d
  cmp edi, MI_EJECT
  je .put
  mov rcx, rsi
  mov edx, DP_IMAGE
  lea r8, [w_timage]
  cmp edi, MI_FOLDER
  jne .pick
  mov edx, DP_FOLDER
  lea r8, [w_tfolder]
.pick:
  call dlg_pick
  test rax, rax
  jz .out
  mov r8, rax
.put:
  mov rdi, r8
  mov rcx, rbx
  mov rdx, rsi
  call put_in
  test rdi, rdi
  jz .out
  mov rcx, rdi
  call os_vfree
.out:
  BACK 32, rbx, rsi, rdi

; eax = media_setup(rcx = the window, rdx = a folder's path): it as a CD in the first drive.  1; 0: it
; isn't in it, and the person knows why; -1: the machine has no CD-ROM drive
media_setup:
  or eax, -1
  cmp dword [ndrv], 0
  je .out
  mov r8, rdx
  mov rdx, rcx
  lea rcx, [drvs]
  jmp put_in
.out:
  ret

; media_in(ecx = a drive's number, rdx = a window, r8 = the path of a CD image or a folder): into it (the interface's menu)
media_in:
  cmp ecx, [ndrv]
  jae .out
  imul ecx, ecx, drv_t_size
  lea rax, [drvs]
  add rcx, rax
  jmp put_in
.out:
  ret

; eax = put_in(rcx = a drive, rdx = the window, r8 = the path of a CD image or a folder, or 0): what is
; in the drive out of it, and that in: 1.  0: not so, and the person has been told why
put_in:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 56
  mov rbx, rcx
  mov r12, rdx
  mov rdi, r8
  xor esi, esi                                    ; the disc to put in: none
  xor r13d, r13d
  xor r14d, r14d                                  ; the answer
  test rdi, rdi
  jz .change
  mov ecx, 1
  call wait_show
  mov rcx, rdi
  call disc_open
  mov rsi, rax
  mov edi, edx
  xor ecx, ecx
  call wait_show
  mov edx, edi
  mov r8, [wfull_ptr]
  test rsi, rsi
  jz .why
.change:
  mov ecx, 1
  test rsi, rsi                                   ; (an eject is over at once)
  jz .now
  call wait_show
.now:
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, r13d
  call change
  mov edi, eax
  xor ecx, ecx
  call wait_show
  mov edx, edi
  cmp edi, MR_DONE
  je .changed
  cmp edi, MR_LOCKED
  jne .failed
  mov rcx, r12
  lea rdx, [w_locked]
  mov r8d, MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2
  call dlg_tell
  mov r13d, 1
  cmp eax, IDYES
  je .change
  xor edx, edx
.failed:                                          ; edx = the answer (0: nothing to say)
  mov edi, edx
  test rsi, rsi
  jz .drop
  mov rcx, rsi
  call disc_close
.drop:
  mov edx, edi
  lea r8, [w_none]
  test edx, edx
  jz .done
.why:                                             ; edx = the answer, r8 = the path
  mov rcx, r12
  call explain
  jmp .done
.changed:
  inc r14d
  test rsi, rsi
  jz .done
  cmp dword [rsi + disc_t.iso + iso_t.nleft], 0   ; (the disc is there: only this thread closes it)
  je .done
  mov ecx, [rsi + disc_t.iso + iso_t.err]
  lea rdx, [werr]
  call dlg_error
  lea rcx, [wmsg]
  lea rdx, [w_left]
  mov r8d, [rsi + disc_t.iso + iso_t.nleft]
  lea r9, [rsi + disc_t.iso + iso_t.left]
  mov [rsp + 32], rax
  call wsprintfW
  mov rcx, r12
  lea rdx, [wmsg]
  mov r8d, MB_ICONINFO
  call dlg_tell
.done:
  mov eax, r14d
  BACK 56, rbx, rsi, rdi, r12, r13, r14

; explain(rcx = the window, edx = MR_* and Windows' error above it, r8 = the path): why not
explain:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov rdi, r8
  mov ecx, edx
  shr ecx, 16
  lea rdx, [werr]
  call dlg_error
  lea rcx, [wmsg]
  movzx edx, si
  sub edx, MR_OPEN
  lea r8, [answers]
  mov rdx, [r8 + rdx*8]
  mov r8, rdi
  mov r9, rax
  call wsprintfW
  mov rcx, rbx
  lea rdx, [wmsg]
  mov r8d, MB_ICONERROR
  call dlg_tell
  BACK 32, rbx, rsi, rdi
