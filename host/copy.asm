;
; copy.asm - files into IRIX and out of it while it runs, as its users would copy them: over B2R's
; own Ethernet link (host/link.asm), with IRIX's own remote shell and tar.  docs/files.md "Copies"
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Nothing of B2R's is in IRIX for this.  B2R is another machine on its Ethernet, and does
;  what one would do:    tar cf - files | rsh iris -l user "cd folder && tar xf -"
;  IRIX's rshd logs the user in and runs the command as them, so what they may read and write is
;  what can be copied, and what comes in is theirs.  tar and rshd are in every IRIX, with the same
;  options, the same archive (POSIX's ustar) and the same protocol since 4.0.5.
;
;  The remote shell (by IRIX 6.5.5).  B2R connects to port 514 from a
;  port of 512 to 1023, and sends four strings, each with its 0: the port for errors (none: they
;  come with the rest), its own user, IRIX's user, and the command.  The answer is a 0 byte, then
;  what the command writes; or a 1 and why not.  It lets in a user without a password, and one with
;  a password if B2R's name is in /etc/hosts.equiv (root's: in /.rhosts) and both names are the
;  same: they always are.
;
;  The commands (s_in and its like) are scripts for /bin/sh, run by the user's login shell whichever
;  it is: one word in single quotes, so without any inside, and less than the 1024 bytes csh takes.
;  Names never are in a command: the script reads them, a line each, from the same stream that the
;  archive comes down afterwards (sh reads a line byte by byte, so it takes none of the archive).
;  What the user's .cshrc writes comes before the line "b2r-begin"; what comes after it that the
;  script isn't known to write is IRIX's complaint (said), and is shown as it is.  tar's exit status
;  says little: it is 0 after "cannot create".
;
;  Who.  A copy for "whoever is logged in on the screen" asks ps who has a window manager running
;  (s_who); for that any account will do (who_users).  Tried on 5.3 and 6.2, 2026-12-15, and on
;  6.5.22, 2026-12-17.
;
;  In.  What Windows has is an archive that is made as it is sent: the names, dates and modes of
;  host/irixfile.asm, a name at most 99 bytes after the last / that splits it, 155 before it (tar's
;  limits), a file below 2 GiB (IRIX 5.3's, and its tar's).  What is dropped on the window goes into
;  the user's Desktop folder, $HOME/Desktop, which is where 6.5 has it; 5.3 and 6.2 have none, so it
;  is made, and their desktop is told of each file (telldesktop's getfile: an icon on the
;  background).  That command ends a path at a space, so there a name of the top has "_" for one.
;
;  Out.  The archive is IRIX's word, and nothing in it is trusted: a file goes nowhere but under the
;  folder chosen, whatever its name says; what Windows doesn't allow in a name is "_"; names that
;  are the same to Windows (Makefile, makefile) are told apart by "~1".  Links to files (hard ones)
;  are copies; symbolic links and devices are left out, and counted.
;
;  Who runs what.  A copy is asked for with copy_new and copy_queue, by any thread; this module's
;  thread does them one after another (worker).  It may show a window (how far it is, after a
;  second), questions and messages, if there is a person (cj_t.hwnd).  It may not write the log: its
;  lines wait for the main thread (copy_tick).  test/copytest.py plays IRIX.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "link.inc"
%include "irixfile.inc"
%include "osutil.inc"
%include "dialog.inc"
%include "copy.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

global copy_new, copy_queue, copy_answer, copy_stop, copy_tick, copy_name

extern link_open, link_put, link_get, link_shut, link_close, link_wait ; (host/link.asm)
extern if_name, if_apart, if_date, if_exec, if_path, if_device ; (host/irixfile.asm)
extern os_valloc, os_vfree, os_thread, os_reserve, os_grow ; (sys/osutil.asm)
extern rtc_behind                                 ; (sys/ds1216.asm)
extern dlg_tell, dlg_error, ole_start, g_ole_create ; (host/dialog.asm)
extern log_str, log_nl                            ; (sys/log.asm)
extern AcquireSRWLockExclusive, ReleaseSRWLockExclusive, CreateEventA, SetEvent, WaitForSingleObject
extern GetTickCount64, GetLastError, WideCharToMultiByte, PostMessageW
extern CreateFileW, ReadFile, WriteFile, CloseHandle, GetFileSizeEx, SetFileTime, DeleteFileW
extern CreateDirectoryW, GetFileAttributesW, GetFileAttributesExW, SetFileAttributesW, CopyFileW
extern FindFirstFileExW, FindNextFileW, FindClose

RSHD          equ 514
REC           equ 512                             ; tar's blocks, and how many bytes it writes at once
TAPE          equ 10240
NAME_99       equ 99                              ; a header's longest name, and what may be before it
PREFIX_155    equ 155
BIG           equ 1 << 31                         ; a file of this many bytes is too big
ABUF          equ 256 << 10                       ; the archive on its way out,
RBUF          equ 64 << 10                        ;   and what has come
LINE_MAX      equ 1024
LINE_SAID     equ 4 * LINE_MAX                    ; a line for IRIX: a path, every \ twice
SAID_MAX      equ 1000                            ; what IRIX complains of, bytes kept
TEXT_MAX      equ 6000                            ; a message's characters
SHOWN_MAX     equ 600                             ; ... of a path in it
NAME_MAX      equ 256                             ; an archive's longest path, and its 0
PROG_AFTER    equ 1000                            ; ms until the progress window is begun (Windows shows
                                                  ;   it a second after that, at the soonest),
PROG_EVERY    equ 200                             ;   and between two looks at it
STOP_WAIT     equ 5000                            ; ms that IRIX has to finish when it is stopped
ANSWERS       equ 64                              ; answers kept (a power of 2)
LOGS          equ 16                              ; lines for the log that can wait (a power of 2)
LOG_SLOT      equ 4096
HASH_N        equ 1 << 16
NAMES_LOT     equ 1000

CR_END        equ 0x100                           ; (inside: the stream has ended)

; why something was left out, instead of an error of Windows'
LO_LINK       equ 0x10000                         ; a link to a folder
LO_BIG        equ 0x10001
LO_LONG       equ 0x10002                         ; its name is too long for IRIX's tar
LO_CHANGED    equ 0x10003                         ; it changed while it was being read
LO_SYMLINK    equ 0x10004
LO_DEVICE     equ 0x10005
LO_NAME       equ 0x10006                         ; a name that leads elsewhere

ATTR_READONLY equ 0x01                            ; Windows' file attributes
ATTR_DIR      equ 0x10
ATTR_REPARSE  equ 0x400
TAG_SURROGATE equ 0x20000000                      ; a reparse tag's: it leads elsewhere

; a file or a folder on its way in
struc ent_t
  .wide:    resq 1                                ; its Windows name; one of the items: its whole path
  .name:    resq 1                                ; its IRIX name
  .size:    resq 1
  .date:    resq 1                                ; a FILETIME
  .attr:    resd 1
  .hash:    resd 1                                ; CRC-32C of its IRIX name
  .nlen:    resd 1
  .flags:   resd 1                                ; EF_*
  .first:   resq 1                                ; its IRIX name as it was before a "~N" came in, and
  .flen:    resd 1                                ;   that one's bytes
            resd 1
endstruc
EF_CHANGED    equ 1                               ; another may have the same IRIX name
EF_ITEM       equ 2                               ; (what was asked for itself, not found in a folder)
EF_ASK        equ 4                               ; IRIX is to be asked whether it has that name,
EF_THERE      equ 8                               ;   and has it
EF_LEFT       equ 16                              ; left out
EF_SENT       equ 32                              ; it went: a file all of it, a folder itself

; a folder still to be read: its Windows path (with \\?\) and its IRIX path follow
struc fd_t
  .size:    resd 1                                ; all of it, a multiple of 8
  .wbytes:  resd 1                                ; the first one's bytes, its 0 too
  .ibytes:  resd 1                                ; the second one's
            resd 1
endstruc

; a name in the Windows folder that IRIX's files come to
struc on_t
  .next:    resq 1                                ; the next with the same place in h_irix,
  .wnext:   resq 1                                ;   and in h_win
  .up:      resq 1                                ; the folder it is in (0: the one chosen)
  .name:    resq 1                                ; IRIX's name,
  .wide:    resq 1                                ;   and Windows'
  .nlen:    resd 1
  .hash:    resd 1                                ; of .up and .name,
  .whash:   resd 1                                ;   of .up and .wide in small letters
  .made:    resd 1                                ; 1: the folder is there
endstruc

; IProgressDialog's methods, by their places in the vtable (ShlObj_core.h)
COM_RELEASE   equ 2 * 8
PD_START      equ 3 * 8
PD_STOP       equ 4 * 8
PD_TITLE      equ 5 * 8
PD_STOPPED    equ 7 * 8                           ; HasUserCancelled
PD_SET        equ 9 * 8                           ; SetProgress64
PD_LINE       equ 10 * 8

; SH name: a command for the user's shell: the script (of one to five strings) in /bin/sh
%macro SH 2-*.nolist
%1:
  db "exec /bin/sh -c '"
  db 'PATH=/usr/sbin:/usr/bsd:/sbin:/usr/bin:/bin:/usr/etc:/etc; export PATH; echo b2r-begin; '
  %rep %0 - 1
  %rotate 1
  db %1
  %endrep
  db "'", 0
  %rotate 1
  times -(($ - %1) / 1001) db 0                   ; (an error: too long for csh)
%endmacro

section .rdata
align 8, db 0
clsid_prog:   dd 0xf8383852                       ; CLSID_ProgressDialog
              dw 0xfcd3, 0x11d1
              db 0xa6, 0xb9, 0x00, 0x60, 0x97, 0xdf, 0x5b, 0xd4
iid_prog:     dd 0xebbc7c04                       ; IID_IProgressDialog
              dw 0x315e, 0x11d2
              db 0xb6, 0x2f, 0x00, 0x60, 0x97, 0xdf, 0x5b, 0xd4
ustar:        db "ustar", 0, "00"                 ; a header's magic and version

; Files in.  It reads the folder ('': the Desktop), says where that is, what room there is, whether
; the user may write there (0), and for each name it reads whether there is something of that name, up
; to an empty line; then the archive, to the stream's end
SH s_in, \
  'IFS= read d; case "$d" in "") d=$HOME/Desktop; [ -d "$d" ] || mkdir "$d";; esac; ', \
  'if cd "$d"; then echo b2r-at; pwd; df -k . | tail -1; [ -w . ]; echo $?; ', \
  'while IFS= read f && [ "$f" ]; do ', \
  'if [ -f "./$f" ] || [ -d "./$f" ] || [ -h "./$f" ]; then echo has; else echo not; fi; done; ', \
  'tar xoBf - 2>&1; echo "b2r-end $?"; else echo b2r-end 1; fi'

; Files out.  It reads the folder, names up to an empty line, patterns up to another; says how many
; KB they are, and writes the archive.  A link that is asked for by its name is what it leads to.
; (IRIX's old sh: "IFS= read" leaves IFS empty, and "$@" is one word while it is; a pattern's names
; are only whole then)
SH s_out, \
  'i=$IFS; IFS= read d; if cd "$d"; then while IFS= read f && [ "$f" ]; do IFS=$i; set x ${1+"$@"} "$f"; shift; done; ', \
  'while IFS= read f && [ "$f" ]; do IFS=; for g in $f; do IFS=$i; set x ${1+"$@"} "$g"; shift; done; done; ', \
  'IFS=$i; L=; if [ $# = 1 ] && [ -h "$1" ]; then ', \
  'if [ -d "$1" ]; then set x "$1/."; shift; else L=L; fi; fi; echo b2r-size; du -sk ${1+"$@"} 2>/dev/null; echo b2r-tar; ', \
  'exec 3>&1; e=`tar c${L}f - ${1+"$@"} 2>&1 >&3`; echo "b2r-end $?"; echo "$e"; else echo b2r-end 1; fi'

; Who is at the screen: the owner of the window manager, the desktop, or the session's last program
SH s_who, \
  'ps -ef | awk "/[4]Dwm|[d]esktopManager|[m]wm|[t]wm|[r]eaper/ {print \$1; exit}"; echo b2r-end 0'

; What is in the folder it reads the path of: where that is, then a name a line, folders (and links to
; folders) with a / after it
SH s_list, \
  'IFS= read d; if cd "$d"; then echo b2r-at; pwd; ls -ap 2>/dev/null; echo b2r-end 0; else echo b2r-end 1; fi'

; The files it reads the paths of, to the desktop: an icon each.  Only where the desktop is
; desktopManager (to 6.2): 6.5's fm shows what is in ~/Desktop by itself, and its telldesktop, which
; has no "getfile", waits for an answer that doesn't come while nobody is logged in (6.5.22, live)
SH s_icons, \
  'DISPLAY=:0; export DISPLAY; t=/usr/lib/desktop; while IFS= read f && [ "$f" ]; do ', \
  '[ -x $t/desktopManager ] && $t/telldesktop "getfile $f"; done; echo b2r-end 0'

; The files it reads the paths of: gone
SH s_rm, \
  'while IFS= read f && [ "$f" ]; do rm -f "$f"; done; echo b2r-end 0'

s_begin:      db "b2r-begin", 0
s_at:         db "b2r-at", 0
s_size:       db "b2r-size", 0
s_tar:        db "b2r-tar", 0
s_end:        db "b2r-end", 0
S_END         equ $ - s_end                       ; with the space after it
s_has:        db "has", 0
s_not:        db "not", 0
align 8, db 0
kinds:        ADDRS copy_in, copy_out, list, run     ; CJ_*
who_users:    db "lp", 0, "guest", 0, "root", 0, 0 ; (accounts every IRIX has)

s_dot:        db ".", 0, 0
s_nl:         db 10

WSTR w_in,      "b2r: copied into IRIX: "
WSTR w_out,     "b2r: copied out of IRIX: "
WSTR w_notin,   "b2r: not copied into IRIX: "
WSTR w_notout,  "b2r: not copied out of IRIX: "
WSTR w_files,   " files, "
WSTR w_file,    " file, "
WSTR w_folders, " folders, "
WSTR w_folder,  " folder, "
WSTR w_kb,      " KB, to "
WSTR w_s_,      "'s "
WSTR w_time,    ", in "
WSTR w_point,   "."
WSTR w_s,       " s"
WSTR w_nl2,     `\n\n`
WSTR w_space,   " "
WSTR w_lq,      " ("
WSTR w_rq,      ")"
WSTR w_silent,  "IRIX doesn't answer B2R. Either it isn't up yet, or its disk hasn't been set up for this. That takes one small script, run once: the menu of B2R's window has it, under Copy files."
WSTR w_noshell, "IRIX's remote shell service (rshd, which its inetd starts) is off, and B2R copies files with that."
WSTR w_login,   "IRIX doesn't let B2R in as "
WSTR w_login2,  ": "
WSTR w_login3,  " If that account has a password, IRIX's file /etc/hosts.equiv needs a line that says b2r; for root it is the file /.rhosts."
WSTR w_nobody,  "Nobody is logged in on IRIX's screen, and B2R copies as the one who is. Log in there first."
WSTR w_dir,     "The folder in IRIX can't be used. IRIX says: "
WSTR w_denied,  "IRIX doesn't let "
WSTR w_denied2, " write in "
WSTR w_room,    "There isn't room for that in IRIX: it takes "
WSTR w_room2,   " MB, and there are "
WSTR w_room3,   " MB free on the disk that has "
WSTR w_there,   "IRIX already has something of that name: "
WSTR w_there2,  "Windows already has something of that name: "
WSTR w_open,    "Windows can't read it: "
WSTR w_write,   "Windows can't write it: "
WSTR w_none,    "IRIX has nothing to copy there."
WSTR w_broken,  "The connection to IRIX broke off."
WSTR w_stopped, "Stopped."
WSTR w_fault,   "IRIX's answer makes no sense."
WSTR w_part,    "Not everything was copied."
WSTR w_maybe,   "IRIX complains about something, so not everything may be there."
WSTR w_left,    "Left out: "
WSTR w_left2,   ". The first: "
WSTR w_says,    "IRIX says: "
WSTR w_q,       'IRIX already has "'
WSTR w_qone,    '"'
WSTR w_qmore,   '" and more of these'
WSTR w_qin,     " in "
WSTR w_qend,    `.\n\nYes: replace it.\nNo: keep both. The new one gets ~1 in its name.\nCancel: copy nothing.`
WSTR w_q2,      "Windows already has "
WSTR w_qend2,   `.\n\nYes: replace it, and whatever else of these there is.\nNo: keep both. The new ones get ~1 in their names.\nCancel: stop here.`
WSTR w_pin,     "Copying into IRIX"
WSTR w_pout,    "Copying out of IRIX"
WSTR w_of,      " of "
WSTR w_pfiles,  " files"
WSTR w_pfile,   " file"
WSTR w_lo_link, "a link to a folder"
WSTR w_lo_big,  "2 GB or more: too big for IRIX"
WSTR w_lo_long, "its path is too long for IRIX's tar"
WSTR w_lo_chg,  "it changed while it was being copied"
WSTR w_lo_sym,  "a symbolic link"
WSTR w_lo_dev,  "a device or a pipe"
WSTR w_lo_name, "a path that leads out of the folder"
align 8, db 0
w_los:        ADDRS w_lo_link, w_lo_big, w_lo_long, w_lo_chg, w_lo_sym, w_lo_dev, w_lo_name
answers_w:    ADDRS 0, t_answer.part, t_answer.part, t_answer.stopped, t_answer.silent ; by CR_*
              ADDRS t_answer.noshell, t_answer.login, t_answer.nobody, t_answer.dir, t_answer.room
              ADDRS t_answer.there, t_answer.open, t_answer.write, t_answer.none, t_answer.broken
              ADDRS t_answer.fault, t_answer.denied

mdays:        dw 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334

section .bss
alignb 64
; the copies that wait, and the answers
q_lock:       resq 1
q_first:      resq 1
q_last:       resq 1
q_event:      resq 1                              ; set when there is one (0: no thread yet)
last_num:     resd 1
now_num:      resd 1                              ; the one being done (0: none)
answers:      resd ANSWERS                        ; CR_*, and Windows' error above it
; the log's lines
alignb 64
lq_head:      resd 1                              ; lines written, and lines logged
lq_tail:      resd 1
lq_ptr:       array LOGS * LOG_SLOT

; the copy being done
alignb 64
job:          resq 1
began:        resq 1                              ; when it began (GetTickCount64),
t0:           resq 1                              ;   and what PROG_AFTER counts from
stop:         resd 1                              ; 1: to be stopped; 2: being wound up,
              resd 1
stop_by:      resq 1                              ;   until then at the latest
user:         resb CJ_USER                        ; IRIX's user
idir:         resb LINE_MAX                       ; the folder in IRIX, as pwd has it
barred:       resd 1                              ; 0: the user may write there
              resd 1
room:         resq 1                              ; KB free there
need:         resq 1                              ; KB it takes
total:        resq 1                              ; bytes of it in all, as far as is known,
done:         resq 1                              ;   and how many have gone
nbytes:       resq 1                              ; the files' bytes copied,
nfiles:       resd 1                              ;   the files
ndirs:        resd 1                              ;   and the folders
files_all:    resd 1                              ; how many files there are (0: that isn't known)
nleft:        resd 1                              ; left out,
left_err:     resd 1                              ;   why the first was (Windows' error, LO_*),
left_path:    resw SHOWN_MAX + 4                  ;   and what it was
err:          resd 1                              ; Windows' error, CR_OPEN's and CR_WRITE's
counting:     resd 1                              ; 1: the first time through: how much there is
said_n:       resd 1                              ; what IRIX said,
said:         resb SAID_MAX + 8
ended:        resd 1                              ; 1: the script has come to its end,
end_code:     resd 1                              ;   with this status

; the connection, and what comes from it
alignb 8
cn:           resq 1
rpos:         resd 1                              ; rbuf: what hasn't been looked at (from before its
rend:         resd 1                              ;   start on after unread)
texting:      resd 1                              ; 1: what comes while something goes is text
line_n:       resd 1
line:         resb LINE_MAX + 8
tmp_line_ptr: array LINE_SAID + 8                 ; (cn_line's)

; the archive
alignb 8
an:           resq 1                              ; bytes in abuf,
apast:        resq 1                              ;   and gone before them
a_list:       resb ar_t_size                      ; the items' ent_ts,
a_ents:       resb ar_t_size                      ;   a folder's,
a_text:       resb ar_t_size                      ;   its names,
a_keep:       resb ar_t_size                      ;   the items', and what else lasts a copy,
a_dirs:       resb ar_t_size                      ;   the folders still to be read (fd_t)
nitems:       resd 1
              resd 1
dirs_at:      resq 1                              ; the next of them
broken:       resq 1                              ; a file in IRIX that isn't whole (a list: next, path)
guest_now:    resq 1                              ; the guest's date, and the years it is behind
guest_years:  resd 1
clash_n:      resd 1
nthere:       resd 1                              ; items whose names IRIX has already,
              resd 1
there_first:  resq 1                              ;   and the first of them (an ent_t)
ipath_base:   resq 1                              ; where a name goes in ipath
path_root:    resq 1                              ; path: a Windows path with \\?\,
path_show:    resq 1                              ;   the same as people write it,
path_end:     resq 1                              ;   and where a name goes after it
ipath_end:    resq 1                              ; ipath: the same file's, in IRIX; its end
fsize:        resq 1
h_irix:       resq 1                              ; HASH_N lists of on_t, by .hash,
h_win:        resq 1                              ;   and by .whash
dest_root:    resq 1                              ; dest: the Windows folder chosen, with \\?\ first,
dest_show:    resq 1                              ;   the same as people write it,
dest_end:     resq 1                              ;   and where a name goes after it
apos:         resq 1                              ; the archive's bytes read
there_ans:    resd 1                              ; what the person said: CJF_OVER, CJF_BOTH
e_mode:       resd 1                              ; an entry's mode,
e_time:       resq 1                              ;   its date (a FILETIME),
e_size:       resq 1                              ;   and its bytes
alignb 8
wfd:          resb 592                            ; a WIN32_FIND_DATAW: its fields' places
WFD_ATTR      equ 0
WFD_WRITE     equ 20
WFD_SIZEHI    equ 28
WFD_SIZELO    equ 32
WFD_TAG       equ 36
WFD_NAME      equ 44
hdr:          resb REC + 8                        ; a header read
nm:           resb NAME_MAX + 8                   ; its path,
lnk:          resb NAME_MAX + 8                   ;   and what a hard link is the same as
nm_try:       resb IF_ROOM                        ; (child's)
wtry:         resw IF_ROOM + 4

; the progress window
alignb 8
prog_dlg:     resq 1                              ; an IProgressDialog (0: none),
prog_last:    resq 1                              ;   and when it was last told something
com_tried:    resd 1                              ; 1: there is none to be had

alignb 2
text_n:       resd 1
text_ptr:     array (TEXT_MAX + 8) * 2            ; a message
werr:         resw DLG_WORDS
path_ptr:     array IF_PATH
dest_ptr:     array IF_PATH
ipath_ptr:    array 65536
abuf_ptr:     array ABUF + REC                    ; (REC: unread's)
rbuf_ptr:     array RBUF

section .text

; ── asking for a copy (any thread) ──────────────────────────────────────────────────────────────

; rax = copy_new(rcx = the bytes of what .win, .names and .globs are to point at): a cj_t, all zeros
; but .win, which is the room for them, after it.  0: no memory
copy_new:
  sub rsp, 40
  add rcx, cj_t_size + 8
  call os_valloc
  test rax, rax
  jz .out
  lea rcx, [rax + cj_t_size]
  mov [rax + cj_t.win], rcx
.out:
  add rsp, 40
  ret

; eax = copy_queue(rcx = a cj_t, filled in): it is done after those that wait already; its number,
; for copy_answer.  It isn't the caller's any more.  0: no thread for it
copy_queue:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  lea rcx, [q_lock]
  call AcquireSRWLockExclusive
  cmp qword [q_event], 0
  jne .running
  xor ecx, ecx                                    ; (it resets itself)
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [q_event], rax
  lea rcx, [worker]
  xor edx, edx
  xor r8d, r8d
  call os_thread
.running:
  mov esi, [last_num]
  inc esi
  mov [last_num], esi
  mov [rbx + cj_t.num], esi
  mov eax, esi
  and eax, ANSWERS - 1
  lea rcx, [answers]
  mov dword [rcx + rax*4], CR_WAIT
  lea rax, [q_first]                              ; to the end
  mov rcx, [q_last]
  test rcx, rcx
  jz .first
  lea rax, [rcx + cj_t.next]
.first:
  mov [rax], rbx
  mov [q_last], rbx
  lea rcx, [q_lock]
  call ReleaseSRWLockExclusive
  mov rcx, [q_event]
  call SetEvent
  mov eax, esi
  BACK 40, rbx, rsi

; eax = copy_answer(ecx = a number of copy_queue's): CR_*, and Windows' error above it (bit 16 up);
; CR_WAIT as long as it isn't done
copy_answer:
  and ecx, ANSWERS - 1
  lea rax, [answers]
  mov eax, [rax + rcx*4]
  ret

; copy_stop(ecx = a number): that copy is to be stopped, or isn't begun if it still waits (0: the one
; being done is to be stopped, whichever it is)
copy_stop:
  test ecx, ecx
  jz .now
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  lea rcx, [q_lock]
  call AcquireSRWLockExclusive
  xor esi, esi                                    ; among those that wait?  (rdx: the one before)
  xor edx, edx
  mov rax, [q_first]
.one:
  test rax, rax
  jz .begun
  cmp [rax + cj_t.num], ebx
  je .waits
  mov rdx, rax
  mov rax, [rax + cj_t.next]
  jmp .one
.waits:
  mov rsi, rax
  mov rcx, [rsi + cj_t.next]
  lea r8, [q_first]
  lea r9, [rdx + cj_t.next]
  test rdx, rdx
  cmovnz r8, r9
  mov [r8], rcx
  cmp [q_last], rsi
  jne .unlock
  mov [q_last], rdx
  jmp .unlock
.begun:                                           ; the one being done?  (While the lock is held,
  cmp ebx, [now_num]                              ; the next one can't begin, and get the stop)
  jne .unlock
  call .now
.unlock:
  lea rcx, [q_lock]
  call ReleaseSRWLockExclusive
  test rsi, rsi
  jz .ret
  and ebx, ANSWERS - 1
  lea rax, [answers]
  mov dword [rax + rbx*4], CR_STOPPED
  mov rcx, rsi
  call os_vfree
.ret:
  BACK 40, rbx, rsi
.now:
  cmp dword [stop], 0
  jne .out
  mov dword [stop], 1
.out:
  ret

; copy_tick(): the copies' lines to the log (the main thread)
copy_tick:
  mov eax, [lq_tail]
  cmp eax, [lq_head]
  jne .go
  ret
.go:
  sub rsp, 40
.line:
  and eax, LOGS - 1
  shl eax, 12
  mov rcx, [lq_ptr]
  add rcx, rax
  call log_str
  call log_nl
  inc dword [lq_tail]
  mov eax, [lq_tail]
  cmp eax, [lq_head]
  jne .line
  add rsp, 40
  ret

; ── the copies' thread ──────────────────────────────────────────────────────────────────────────

; DWORD worker(): the copies, one after another, for the rest of the run
worker:
  push rbx
  push rsi
  sub rsp, 40
.next:
  lea rcx, [q_lock]
  call AcquireSRWLockExclusive
  mov rbx, [q_first]
  test rbx, rbx
  jz .none
  mov rax, [rbx + cj_t.next]
  mov [q_first], rax
  test rax, rax
  jnz .taken
  mov [q_last], rax
.taken:
  mov eax, [rbx + cj_t.num]
  mov dword [stop], 0
  mov [now_num], eax
.none:
  lea rcx, [q_lock]
  call ReleaseSRWLockExclusive
  test rbx, rbx
  jnz .copy
  mov rcx, [q_event]
  mov edx, -1
  call WaitForSingleObject
  jmp .next
.copy:
  mov [job], rbx
  call begin
  mov eax, [rbx + cj_t.kind]
  lea rcx, [kinds]
  call [rcx + rax*8 - 8]
  mov esi, eax
  call cn_end
  call prog_end
  mov ecx, esi
  call report
  movzx eax, word [err]
  shl eax, 16
  or eax, esi
  mov ecx, [rbx + cj_t.num]
  and dword [now_num], 0
  and ecx, ANSWERS - 1
  lea rdx, [answers]
  mov [rdx + rcx*4], eax                          ; (after its lines for the log)
  mov ecx, esi
  call message                                    ; (last: whoever waits for the answer doesn't wait until
  mov rcx, rbx                                    ; the person has read it)
  call os_vfree
  jmp .next

; begin(): a new copy: nothing counted, nothing said
begin:
  push rdi
  sub rsp, 32
  call GetTickCount64
  mov [began], rax
  mov [t0], rax
  xor eax, eax
  lea rdi, [user]
  mov ecx, said - user
  rep stosb
  mov [said], al
  mov [ended], eax
  mov [end_code], eax
  mov [cn], rax
  mov [prog_dlg], rax
  mov [prog_last], rax
  mov [path_show], rax
  mov [an], rax
  mov [apast], rax
  mov [nitems], eax
  mov [broken], rax
  mov [there_ans], eax
  add rsp, 32
  pop rdi
  ret

; eax = memory(): the arenas, empty.  0, or CR_FAULT
memory:
  push rbx
  sub rsp, 32
  cmp qword [a_list + ar_t.base], 0
  jne .have
%macro ARENA 2                                    ; which, MiB
  lea rcx, [%1]
  mov edx, (%2) << 20
  call os_reserve
  test rax, rax
  jz .bad
%endmacro
  ARENA a_ents, 512
  ARENA a_text, 1024
  ARENA a_keep, 1024
  ARENA a_dirs, 1024
  ARENA a_list, 256                               ; (last: then they are all there)
.have:
  xor eax, eax
  mov [a_list + ar_t.used], rax
  mov [a_ents + ar_t.used], rax
  mov [a_text + ar_t.used], rax
  mov [a_keep + ar_t.used], rax
  mov [a_dirs + ar_t.used], rax
  mov [dirs_at], rax
.out:
  BACK 32, rbx
.bad:
  mov eax, CR_FAULT
  jmp .out

; ── the conversation with IRIX ──────────────────────────────────────────────────────────────────

; eax = cn_open(rcx = IRIX's user, rdx = a command): the command, run by IRIX as that user.  0, or
; CR_*: what IRIX's rshd says is in said
cn_open:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov rdi, rdx
  xor eax, eax
  mov [rpos], eax
  mov [rend], eax
  mov [line_n], eax
  mov [texting], eax
  mov [ended], eax
  mov [end_code], eax
  mov ecx, RSHD
  call link_open
  mov [cn], rax
  mov rbx, rax
  mov eax, CR_FAULT
  test rbx, rbx
  jz .out                                         ; (all are open: not this module's)
.wait:
  mov edx, [rbx + tc_t.news]
  mov eax, [rbx + tc_t.state]
  cmp eax, TC_OPEN
  je .open
  cmp eax, TC_DEAD
  je .dead
  call idle
  test eax, eax
  jz .wait
  jmp .close
.dead:
  mov ecx, [rbx + tc_t.err]
  mov eax, CR_SILENT
  cmp ecx, LE_SILENT
  je .close
  mov eax, CR_NOSHELL
  cmp ecx, LE_REFUSED
  je .close
  mov eax, CR_BROKEN
  jmp .close
.open:
  lea rcx, [hdr]                                  ; no port for errors; our user, its user
  mov byte [rcx], 0
  mov edx, 1
  call cn_put
  test eax, eax                                   ; (each answer counts: a stop is told only once)
  jnz .close
  mov rcx, rsi
  call cn_putz
  test eax, eax
  jnz .close
  mov rcx, rsi
  call cn_putz
  test eax, eax
  jnz .close
  mov rcx, rdi
  call cn_putz
  test eax, eax
  jnz .close
  call rd_byte
  cmp eax, -1
  je .lost
  test eax, eax
  jz .out                                         ; it is in
.why:
  call rd_line                                    ; why not
  test eax, eax
  jnz .login
  call said_line
  jmp .why
.login:
  mov eax, CR_LOGIN
  jmp .close
.lost:
  mov eax, edx
  cmp eax, CR_END
  jne .close
  mov eax, CR_BROKEN
.close:
  mov ebx, eax
  call cn_end
  mov eax, ebx
.out:
  BACK 32, rbx, rsi, rdi

; cn_end(): the connection is done with, however far it was
cn_end:
  sub rsp, 40
  mov rcx, [cn]
  test rcx, rcx
  jz .out
  mov qword [cn], 0
  call link_close
.out:
  add rsp, 40
  ret

; eax = idle(edx = the connection's .news when there was nothing to do): until there is something
; new, a tenth of a second at most; the person sees how far it is.  0, or CR_STOPPED
idle:
  sub rsp, 40
  mov rcx, [cn]
  mov r8d, 100
  call link_wait
  call prog
  xor eax, eax
  cmp dword [stop], 0
  je .out
  cmp dword [stop], 1
  je .stopped
  call GetTickCount64
  cmp rax, [stop_by]
  mov eax, 0
  jb .out
.stopped:
  mov eax, CR_STOPPED
.out:
  add rsp, 40
  ret

; eax = cn_putz(rcx = a string): it and its 0, sent
cn_putz:
  mov rdx, rcx
.len:
  inc rdx
  cmp byte [rdx - 1], 0
  jne .len
  sub rdx, rcx
; eax = cn_put(rcx = bytes, rdx = how many): sent, when there is room for them.  0; CR_END: the script
; has ended, and won't read them; CR_BROKEN; CR_STOPPED: all the same they are sent, if IRIX takes
; them in time, so that a file that breaks off is the one being read
cn_put:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, [cn]
  mov rsi, rcx
  mov rdi, rdx
  xor r12d, r12d
.more:
  cmp dword [stop], 1
  jne .go
  mov r12d, CR_STOPPED
  call winding
.go:
  mov r13d, [rbx + tc_t.news]
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  call link_put
  mov eax, eax
  add rsi, rax
  sub rdi, rax
  jz .all
  cmp dword [texting], 0
  je .state
  xor ecx, ecx
  call rd_text
.state:
  mov eax, CR_BROKEN
  cmp dword [rbx + tc_t.state], TC_DEAD
  je .out
  mov eax, CR_END
  cmp dword [rbx + tc_t.eof], 0
  jne .out
  mov edx, r13d
  call idle
  test eax, eax
  jz .more
  test r12d, r12d
  jnz .out                                        ; (and not in time)
  mov r12d, eax
  call winding
  jmp .more
.all:
  mov eax, r12d
.out:
  BACK 32, rbx, rsi, rdi, r12, r13

; winding(): the copy is being wound up, and IRIX has STOP_WAIT for its part
winding:
  sub rsp, 40
  call GetTickCount64
  add rax, STOP_WAIT
  mov [stop_by], rax
  mov dword [stop], 2
  add rsp, 40
  ret

; eax = cn_line(rcx = a string): it as a line for sh's read: a \ twice, since one means that the next
; character is only itself.  (What can't be in a line isn't: a name has no control characters)
cn_line:
  mov rdx, [tmp_line_ptr]
  mov r8, rdx
.ch:
  mov al, [rcx]
  inc rcx
  test al, al
  jz .end
  cmp al, 10
  je .ch
  mov [rdx], al
  inc rdx
  cmp al, '\'
  jne .ch2
  mov [rdx], al
  inc rdx
.ch2:
  mov rax, [tmp_line_ptr]
  lea rax, [rax + LINE_SAID]
  cmp rdx, rax
  jb .ch
.end:
  mov byte [rdx], 10
  inc rdx
  mov rcx, r8
  sub rdx, r8
  jmp cn_put

; ── what comes ──────────────────────────────────────────────────────────────────────────────────

; eax = rd_more(ecx = 1: wait for it): more bytes in rbuf, when all of them have been looked at.  0;
; CR_END: there won't be any; RD_NONE: there are none now (ecx = 0); CR_BROKEN, CR_STOPPED
RD_NONE       equ 0x200
rd_more:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, [cn]
  mov edi, ecx
.again:
  mov eax, CR_STOPPED
  cmp dword [stop], 1
  je .out
  mov esi, [rbx + tc_t.news]
  mov eax, [rbx + tc_t.eof]                       ; (before link_get: then there is nothing after it)
  mov [rsp + 56 + 8], eax                         ; (the caller's shadow space)
  mov rcx, rbx
  mov rdx, [rbuf_ptr]
  mov r8d, RBUF
  call link_get
  test eax, eax
  jnz .got
  mov eax, CR_END
  cmp dword [rsp + 56 + 8], 0
  jne .out
  mov eax, CR_BROKEN
  cmp dword [rbx + tc_t.state], TC_DEAD
  je .out
  mov eax, RD_NONE
  test edi, edi
  jz .out
  mov edx, esi
  call idle
  test eax, eax
  jz .again
  jmp .out
.got:
  mov [rend], eax
  and dword [rpos], 0
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi

; eax = rd_byte(): the next byte; -1: there is none, and edx = why
rd_byte:
  sub rsp, 40
  movsxd rax, dword [rpos]
  cmp eax, [rend]
  jne .have
  mov ecx, 1
  call rd_more
  test eax, eax
  jnz .none
.have:
  mov rcx, [rbuf_ptr]
  movzx eax, byte [rcx + rax]
  inc dword [rpos]
  add rsp, 40
  ret
.none:
  mov edx, eax
  or eax, -1
  add rsp, 40
  ret

; eax = rd_line(): the next line, in line, without its end.  0, or rd_more's.  (.wait: ecx as for
; rd_more: a line that isn't all there yet goes on with the next call)
rd_line:
  mov ecx, 1
.wait:
  push rbx
  sub rsp, 32
  mov ebx, ecx
.byte:
  movsxd rax, dword [rpos]
  cmp eax, [rend]
  jne .have
  mov ecx, ebx
  call rd_more
  test eax, eax
  jz .byte
  cmp eax, CR_END
  jne .out
  cmp dword [line_n], 0                           ; (the last one needn't have an end)
  je .out
  jmp .whole
.have:
  mov rcx, [rbuf_ptr]
  mov al, [rcx + rax]
  inc dword [rpos]
  cmp al, 10
  je .whole
  cmp al, 13
  je .byte
  mov edx, [line_n]
  cmp edx, LINE_MAX
  jae .byte
  lea rcx, [line]
  mov [rcx + rdx], al
  inc dword [line_n]
  jmp .byte
.whole:
  mov edx, [line_n]
  lea rcx, [line]
  mov byte [rcx + rdx], 0
  and dword [line_n], 0
  xor eax, eax
.out:
  BACK 32, rbx

; eax = rd_text(ecx = 1: up to the end of the stream; 0: what is there): lines: the script's end
; (ended, end_code), and the rest is IRIX's to say.  0; CR_BROKEN, CR_STOPPED
rd_text:
  push rbx
  sub rsp, 32
  mov ebx, ecx
.line:
  mov ecx, ebx
  call rd_line.wait
  test eax, eax
  jnz .none
  lea rcx, [s_end]
  call line_is
  test eax, eax
  jz .said
  mov dword [ended], 1
  xor edx, edx                                    ; its status
  inc rcx
.digit:
  movzx eax, byte [rcx]
  inc rcx
  sub eax, '0'
  cmp eax, 9
  ja .number
  lea edx, [rdx + rdx*4]
  lea edx, [rax + rdx*2]
  jmp .digit
.number:
  mov [end_code], edx
  jmp .line
.said:
  call said_line
  jmp .line
.none:
  cmp eax, CR_END
  je .ok
  cmp eax, RD_NONE
  jne .out
.ok:
  xor eax, eax
.out:
  BACK 32, rbx

; eax = line_is(rcx = a word): 1: the line is that word, or starts with it and a space; rcx = after it
line_is:
  lea rdx, [line]
.ch:
  mov al, [rcx]
  test al, al
  jz .word
  cmp al, [rdx]
  jne .no
  inc rcx
  inc rdx
  jmp .ch
.word:
  mov rcx, rdx
  mov al, [rdx]
  test al, al
  jz .yes
  cmp al, ' '
  je .yes
.no:
  xor eax, eax
  ret
.yes:
  mov eax, 1
  ret

; said_line(): the line is something IRIX says: kept, if there is room
said_line:
  lea rcx, [line]
  cmp byte [rcx], 0
  je .out
  mov edx, [said_n]
  lea r8, [said]
  test edx, edx
  jz .ch
  cmp edx, SAID_MAX - 4
  jae .out
  mov byte [r8 + rdx], 10
  inc edx
.ch:
  mov al, [rcx]
  inc rcx
  test al, al
  jz .end
  cmp edx, SAID_MAX
  jae .end
  mov [r8 + rdx], al
  inc edx
  jmp .ch
.end:
  mov byte [r8 + rdx], 0
  mov [said_n], edx
.out:
  ret

; eax = rd_begin(): the lines up to the script's first.  0, or why there is none
rd_begin:
  sub rsp, 40
.line:
  call rd_line
  test eax, eax
  jnz .none
  lea rcx, [s_begin]
  call line_is
  test eax, eax
  jnz .begin
  call said_line                                  ; (the user's .cshrc, as a rule)
  jmp .line
.begin:
  xor eax, eax
  mov [said_n], eax
  mov [said], al
.out:
  add rsp, 40
  ret
.none:
  cmp eax, CR_END
  jne .out
  mov eax, CR_FAULT                               ; (a shell that doesn't run commands, and says so)
  jmp .out

; eax = rd_until(rcx = a word): the lines up to that one: what they are is IRIX's to say.  0; CR_DIR:
; the script has ended instead, as it does when it can't go into the folder; or why there is none
rd_until:
  push rbx
  sub rsp, 32
  mov rbx, rcx
.line:
  call rd_line
  test eax, eax
  jnz .none
  mov rcx, rbx
  call line_is
  test eax, eax
  jnz .there
  lea rcx, [s_end]
  call line_is
  test eax, eax
  jnz .dir
  call said_line
  jmp .line
.there:
  xor eax, eax
.out:
  BACK 32, rbx
.dir:
  mov eax, CR_DIR
  jmp .out
.none:
  cmp eax, CR_END
  jne .out
  mov eax, CR_BROKEN
  jmp .out

; eax = who(): user = the one the copy is for: the one asked for, or whoever is at IRIX's screen.  0,
; or CR_*
who:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, [job]
  lea rsi, [rsi + cj_t.user]
  lea rdi, [user]
  cmp byte [rsi], 0
  je .ask
  mov ecx, CJ_USER
  rep movsb
  mov byte [rdi - 1], 0
  xor eax, eax
  jmp .out
.ask:
  lea rbx, [who_users]
.user:
  and dword [said_n], 0
  mov byte [said], 0
  mov rcx, rbx
  lea rdx, [s_who]
  call cn_open
  test eax, eax
  jz .in
  cmp eax, CR_LOGIN
  jne .out
.len:                                             ; not as that one: the next
  inc rbx
  cmp byte [rbx - 1], 0
  jne .len
  cmp byte [rbx], 0
  jne .user
  mov eax, CR_LOGIN
  lea rsi, [who_users]                            ; (who the message is about)
  mov ecx, 3
  rep movsb
  jmp .out
.in:
  call rd_begin
  test eax, eax
  jnz .close
  call rd_line
  test eax, eax
  jnz .close
  lea rcx, [s_end]
  call line_is
  mov edx, CR_NOBODY
  test eax, eax
  jnz .no
  lea rcx, [line]                                 ; a name: no spaces, not too long
  mov edx, CR_FAULT
.ch:
  mov al, [rcx]
  inc rcx
  mov [rdi], al
  inc rdi
  test al, al
  jz .named
  cmp al, ' '
  jbe .no
  lea r8, [line + CJ_USER]
  cmp rcx, r8
  jb .ch
.no:
  mov eax, edx
  jmp .close
.named:
  xor eax, eax
.close:
  mov ebx, eax
  call cn_end
  mov eax, ebx
  cmp eax, CR_END
  jne .out
  mov eax, CR_BROKEN
.out:
  BACK 32, rbx, rsi, rdi

; list_run(rcx = a script that reads paths and does something with each, rdx = a function that says
; them, each with cn_line): as the user; what comes of it doesn't matter
list_run:
  push rbx
  push rsi
  sub rsp, 40
  mov esi, [said_n]
  mov [rsp + 32], rcx
  mov rbx, rdx
  and qword [path_show], 0                        ; (path has other things in it from here on)
  cmp dword [stop], 2
  jne .open
  call winding                                    ; (time for this as well)
.open:
  mov rdx, [rsp + 32]
  lea rcx, [user]
  call cn_open
  test eax, eax
  jnz .out
  mov dword [texting], 1
  call rbx
  lea rcx, [hdr]
  mov byte [rcx], 10
  mov edx, 1
  call cn_put
  mov rcx, [cn]
  call link_shut
  mov ecx, 1
  call rd_text
  call cn_end
.out:
  mov [said_n], esi                               ; (nor what it said)
  lea rcx, [said]
  mov byte [rcx + rsi], 0
  BACK 40, rbx, rsi

; ── into IRIX: what there is in Windows ─────────────────────────────────────────────────────────

; eax = items_in(): the copy's files and folders, as the items (a_list, nitems).  0; CR_OPEN: there is
; none of them; CR_FAULT
items_in:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rax, [job]
  mov rsi, [rax + cj_t.win]
  cmp byte [rax + cj_t.dir], 0                    ; for the Desktop: a name without spaces
  sete r13b
.item:
  cmp word [rsi], 0
  je .all
  mov rcx, rsi
  mov rdx, [path_ptr]
  mov [path_show], rsi                            ; (until it is known)
  call if_path
  test rax, rax
  jz .cant
  mov [path_root], rax
  mov [path_show], rdx
  mov [path_end], r8
  ; a whole drive needs its \, or it would be the drive's current folder
  mov word [r8], 0
  cmp word [r8 - 2], ':'
  jne .look
  mov dword [r8], '\'
.look:
  mov rcx, rax
  xor edx, edx                                    ; GetFileExInfoStandard
  lea r8, [wfd]                                   ; (attributes, times, size, as WIN32_FIND_DATAW has)
  call GetFileAttributesExW
  mov r8, [path_end]
  mov word [r8], 0
  test eax, eax
  jz .cant
  lea rcx, [a_list]
  mov edx, ent_t_size
  call os_grow
  test rax, rax
  jz .full
  mov rbx, rax
  mov rdi, [path_root]
  mov rdx, [path_end]
  sub rdx, rdi
  add rdx, 2
  mov r12, rdx
  add rdx, 7
  and rdx, -8
  lea rcx, [a_keep]
  call os_grow
  test rax, rax
  jz .full
  mov [rbx + ent_t.wide], rax
  mov rcx, r12
  xchg rsi, rdi                                   ; (the path, kept)
  xchg rdi, rax
  rep movsb
  mov rsi, rax
  mov rcx, [path_end]                             ; its name: after the last "\"
.name:
  sub rcx, 2
  cmp word [rcx], '\'
  jne .name
  add rcx, 2
  lea rdx, [a_keep]
  mov r8d, EF_CHANGED | EF_ITEM | EF_ASK          ; (files of two folders may have one name)
  call ent_fill
  test eax, eax
  jz .full
  test r13b, r13b
  jz .spaces
  mov rdx, [rbx + ent_t.name]
  mov ecx, [rbx + ent_t.nlen]
.space:
  cmp byte [rdx + rcx - 1], ' '
  jne .nospace
  mov byte [rdx + rcx - 1], '_'
.nospace:
  dec ecx
  jnz .space
  call ent_hash
.spaces:
  mov rdx, [rbx + ent_t.name]                     ; (C: is C)
  mov ecx, [rbx + ent_t.nlen]
  cmp ecx, 2
  jne .named
  cmp byte [rdx + 1], ':'
  jne .named
  mov dword [rbx + ent_t.nlen], 1
  mov dword [rbx + ent_t.flen], 1
  call ent_hash
.named:
  inc dword [nitems]
  jmp .next
.cant:
  call GetLastError
  mov ecx, eax
  call left_out
.next:
  add rsi, 2
  cmp word [rsi - 2], 0
  jne .next
  jmp .item
.all:
  xor eax, eax
  cmp [nitems], eax
  jne .out
  mov eax, [left_err]
  mov [err], eax
  mov eax, CR_OPEN
.out:
  BACK 32, rbx, rsi, rdi, r12, r13
.full:
  mov eax, CR_FAULT
  jmp .out

; eax = ent_fill(rbx = an ent_t, rcx = its Windows name, rdx = the arena for its IRIX name, r8d = EF_*):
; from wfd: its size, date and attributes; and its IRIX name.  0: no memory
ent_fill:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rcx
  mov rdi, rdx
  mov [rbx + ent_t.flags], r8d
  mov eax, [wfd + WFD_ATTR]
  mov [rbx + ent_t.attr], eax
  mov rax, [wfd + WFD_WRITE]
  mov [rbx + ent_t.date], rax
  mov eax, [wfd + WFD_SIZEHI]
  shl rax, 32
  mov ecx, [wfd + WFD_SIZELO]
  or rax, rcx
  mov [rbx + ent_t.size], rax
  mov rcx, rdi
  mov edx, IF_ROOM
  call os_grow
  test rax, rax
  jz .out
  mov [rbx + ent_t.name], rax
  mov rcx, rsi
  mov rdx, rax
  call if_name
  mov [rbx + ent_t.nlen], eax
  or [rbx + ent_t.flags], edx                     ; (EF_CHANGED)
  mov [rbx + ent_t.flen], eax
  mov rcx, [rbx + ent_t.name]
  mov [rbx + ent_t.first], rcx
  add rax, 1 + 7 - IF_ROOM                        ; (what it and a 0 don't need)
  and rax, -8
  add [rdi + ar_t.used], rax
  call ent_hash
  mov eax, 1
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; ent_hash(rbx = an ent_t): .hash of its IRIX name.  Clobbers rax, rcx, rdx
ent_hash:
  mov rdx, [rbx + ent_t.name]
  mov ecx, [rbx + ent_t.nlen]
  mov eax, -1
.byte:
  crc32 eax, byte [rdx]
  inc rdx
  dec ecx
  jnz .byte
  mov [rbx + ent_t.hash], eax
  ret

; eax = alike(rbx = an ent_t, rcx = the first of all there are, edx = how many): 1: another one has its
; IRIX name.  Clobbers the volatile registers
alike:
  push rsi
  push rdi
  mov r8, rcx
  mov r9d, edx
  mov eax, [rbx + ent_t.hash]
.other:
  cmp [r8 + ent_t.hash], eax
  jne .differ
  cmp r8, rbx
  je .differ
  mov ecx, [rbx + ent_t.nlen]
  cmp [r8 + ent_t.nlen], ecx
  jne .differ
  mov rsi, [rbx + ent_t.name]
  mov rdi, [r8 + ent_t.name]
  repe cmpsb
  je .same
.differ:
  add r8, ent_t_size
  dec r9d
  jnz .other
  xor eax, eax
  jmp .out
.same:
  mov eax, 1
.out:
  pop rdi
  pop rsi
  ret

; eax = rename(rbx = an ent_t, rcx = the arena for names): its next name: with "~N" for the next N.
; 0: no memory
rename:
  sub rsp, 40
  mov edx, IF_ROOM
  call os_grow
  test rax, rax
  jz .out
  mov [rbx + ent_t.name], rax
  mov rcx, [rbx + ent_t.first]
  mov edx, [rbx + ent_t.flen]
  mov r8d, [clash_n]
  inc dword [clash_n]
  mov r9, rax
  call if_apart
  mov [rbx + ent_t.nlen], eax
  call ent_hash
  mov eax, 1
.out:
  add rsp, 40
  ret

; eax = apart(rbx = the first of a folder's ent_ts, esi = how many, rdi = the arena for names): no two
; IRIX names the same.  0, or CR_FAULT
apart:
  push rbx
  push rbp
  push r12
  sub rsp, 32
  mov r12, rbx
  mov ebp, esi
  mov dword [clash_n], 1
  test ebp, ebp
  jz .done
.one:
  test dword [rbx + ent_t.flags], EF_CHANGED
  jz .next
.again:
  mov rcx, r12
  mov edx, esi
  call alike
  test eax, eax
  jz .next
  mov rcx, rdi
  call rename
  test eax, eax
  jnz .again
  mov eax, CR_FAULT
  jmp .out
.next:
  add rbx, ent_t_size
  dec ebp
  jnz .one
.done:
  xor eax, eax
.out:
  add rsp, 32
  pop r12
  pop rbp
  pop rbx
  ret

; ent_left(rbx = an ent_t, ecx = Windows' error or LO_*): it isn't copied.  Clobbers as left_out
ent_left:
  or dword [rbx + ent_t.flags], EF_LEFT
; left_out(ecx = Windows' error or LO_*): what path_show names isn't copied.  (Once: not while
; counting).  Clobbers rax, rcx, rdx, r8
left_out:
  cmp dword [counting], 0
  jne .out
  inc dword [nleft]
  cmp dword [nleft], 1
  jne .out
  mov [left_err], ecx
  mov rcx, [path_show]
  lea rdx, [left_path]
  mov r8d, SHOWN_MAX
.copy:
  mov ax, [rcx]
  mov [rdx], ax
  test ax, ax
  jz .out
  add rcx, 2
  add rdx, 2
  dec r8d
  jnz .copy
  mov word [rdx], 0
.out:
  ret

; path_is(): path holds a path with \\?\: path_root and path_show.  Clobbers rax, rcx
path_is:
  mov rax, [path_ptr]
  mov [path_root], rax
  mov rcx, 0x005c0043004e0055                     ; "UNC\" as UTF-16: \\?\UNC\server\share is shown as it
  cmp [rax + 8], rcx                              ; is, \\?\C:\x as C:\x
  je .all
  add rax, 8
.all:
  mov [path_show], rax
  ret

; ent_path(rbx = an ent_t): its Windows path in path (path_root, path_show), its IRIX path in ipath
; (ipath_end), from those of the folder it is in (path_end, ipath: ipath_base's bytes of it)
ent_path:
  push rsi
  push rdi
  mov rsi, [rbx + ent_t.wide]
  mov rdi, [path_end]
  test dword [rbx + ent_t.flags], EF_ITEM
  jz .copy
  mov rdi, [path_ptr]                             ; an item: its own
.copy:
  lodsw
  stosw
  test ax, ax
  jnz .copy
  call path_is
  mov rsi, [rbx + ent_t.name]
  mov ecx, [rbx + ent_t.nlen]
  mov rdi, [ipath_base]
  rep movsb
  mov byte [rdi], 0
  mov [ipath_end], rdi
  pop rdi
  pop rsi
  ret

; eax = emit(rbx = the first of some ent_ts, esi = how many): into the archive with them; folders go
; to the end of those still to be read.  While counting: only how much they are.  0, or cn_put's
emit:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  test esi, esi
  jz .done
.one:
  cmp dword [stop], 1
  je .stopped
  call ent_path
  test dword [rbx + ent_t.attr], ATTR_DIR
  jnz .folder
  cmp dword [counting], 0
  je .file
  mov rax, [rbx + ent_t.size]
  mov ecx, BIG
  cmp rax, rcx
  jae .next
  inc dword [nfiles]
  add rax, REC * 2 - 1                            ; (a header, and whole blocks)
  and rax, -REC
  add [total], rax
  shr rax, 10
  inc rax
  add [need], rax
  jmp .next
.file:
  call file_in
  test eax, eax
  jnz .out
  or dword [rbx + ent_t.flags], EF_SENT
  jmp .next
.folder:
  cmp dword [counting], 0
  jne .count
  mov rdi, [ipath_end]                            ; (a folder's name ends in a / there)
  mov word [rdi], '/'
  inc qword [ipath_end]
  call ab_room
  test eax, eax
  jnz .out
  mov rcx, [abuf_ptr]
  add rcx, [an]
  mov edx, 0o755
  xor r8d, r8d
  mov r9, [rbx + ent_t.date]
  mov eax, '5'
  call header
  mov rdi, [ipath_end]
  dec rdi
  mov byte [rdi], 0
  mov [ipath_end], rdi
  test eax, eax
  jnz .put
  mov ecx, LO_LONG
  call ent_left
  jmp .next
.put:
  add qword [an], REC
  inc dword [ndirs]
  or dword [rbx + ent_t.flags], EF_SENT
  jmp .later
.count:
  mov rax, [ipath_end]
  mov rcx, [ipath_ptr]
  lea rcx, [rcx + PREFIX_155 + NAME_99]
  cmp rax, rcx
  ja .next                                        ; (too long for a header: it won't be in it)
  add qword [total], REC
  add qword [need], 4
.later:
  call dir_later
  test eax, eax
  jnz .out
.next:
  add rbx, ent_t_size
  dec esi
  jnz .one
.done:
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi
.stopped:
  call winding
  mov eax, CR_STOPPED
  jmp .out

; eax = dir_later(): the folder that path and ipath name, to the end of those to be read.  0, or
; CR_FAULT
dir_later:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  mov rsi, [path_root]
  mov rdi, rsi
.len:
  add rdi, 2
  cmp word [rdi - 2], 0
  jne .len
  sub rdi, rsi                                    ; rdi = the one path's bytes, r12 = the other's
  mov rax, [ipath_ptr]
  mov r12, [ipath_end]
  sub r12, rax
  inc r12
  lea rdx, [rdi + r12 + fd_t_size + 7]
  and rdx, -8
  mov [rsp + 56 + 8], rdx                         ; (the caller's shadow space)
  lea rcx, [a_dirs]
  call os_grow
  test rax, rax
  jz .full
  mov rdx, [rsp + 56 + 8]
  mov [rax + fd_t.size], edx
  mov [rax + fd_t.wbytes], edi
  mov [rax + fd_t.ibytes], r12d
  mov rcx, rdi
  lea rdi, [rax + fd_t_size]
  rep movsb
  mov rsi, [ipath_ptr]
  mov rcx, r12
  rep movsb
  xor eax, eax
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret
.full:
  mov eax, CR_FAULT
  jmp .out

; eax = emit_dirs(): the folders still to be read, until there are no more.  0, or cn_put's
emit_dirs:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
.dir:
  mov rax, [dirs_at]
  cmp rax, [a_dirs + ar_t.used]
  jae .done
  add rax, [a_dirs + ar_t.base]
  mov ecx, [rax + fd_t.size]
  add [dirs_at], rcx
  lea rsi, [rax + fd_t_size]                      ; its path, and a "\"
  mov rdi, [path_ptr]
  mov r12, rax
  mov ecx, [r12 + fd_t.wbytes]
  rep movsb
  mov word [rdi - 2], '\'
  mov [path_end], rdi
  mov word [rdi], 0
  call path_is
  mov ecx, [r12 + fd_t.ibytes]
  mov rdi, [ipath_ptr]
  rep movsb
  mov byte [rdi - 1], '/'
  mov [ipath_base], rdi
  call prog
  call scan
  test eax, eax
  jnz .out
  mov rbx, [a_ents + ar_t.base]
  mov rax, [a_ents + ar_t.used]
  xor edx, edx
  mov ecx, ent_t_size
  div rcx
  mov esi, eax
  lea rdi, [a_text]
  cmp dword [counting], 0
  jne .emit
  call apart
  test eax, eax
  jnz .out
.emit:
  call emit
  test eax, eax
  jz .dir
  jmp .out
.done:
  xor eax, eax
.out:
  BACK 40, rbx, rsi, rdi, r12

; eax = scan(): what is in the folder path names (a \ after it): a_ents, their names in a_text.  0, or
; CR_FAULT
scan:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56
  and qword [a_ents + ar_t.used], 0
  and qword [a_text + ar_t.used], 0
  mov rdi, [path_end]
  mov rax, [path_ptr]
  lea rax, [rax + (IF_UNITS - 300) * 2]           ; (a path as long as Windows' longest)
  mov ecx, 206                                    ; ERROR_FILENAME_EXCED_RANGE
  cmp rdi, rax
  jae .left
  mov dword [rdi], '*'                            ; (and a 0)
  mov rcx, [path_root]
  mov edx, 1                                      ; FindExInfoBasic
  lea r8, [wfd]
  xor r9d, r9d                                    ; FindExSearchNameMatch
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 2                         ; FIND_FIRST_EX_LARGE_FETCH
  call FindFirstFileExW
  mov r12, rax
  cmp rax, -1
  jne .entry
  call GetLastError
  mov ecx, eax
  mov rdi, [path_end]
  mov word [rdi], 0
  cmp ecx, 2                                      ; ERROR_FILE_NOT_FOUND: nothing in it (a drive's
  je .ok                                          ; top folder has no "." to find)
.left:
  call left_out
  jmp .ok
.entry:
  lea rsi, [wfd + WFD_NAME]
  cmp dword [rsi], '.'                            ; "." and ".."
  je .next
  cmp dword [rsi], 0x002e002e
  jne .named
  cmp word [rsi + 4], 0
  je .next
.named:
  mov eax, [wfd + WFD_ATTR]
  test eax, ATTR_DIR
  jz .take
  test eax, ATTR_REPARSE
  jz .take
  test dword [wfd + WFD_TAG], TAG_SURROGATE
  jz .take
  mov rdi, [path_end]                             ; a link to a folder: it could lead in circles
.link:
  lodsw
  stosw
  test ax, ax
  jnz .link
  mov ecx, LO_LINK
  call left_out
  jmp .next
.take:
  lea rcx, [a_ents]
  mov edx, ent_t_size
  call os_grow
  test rax, rax
  jz .full
  mov rbx, rax
  mov rdi, rsi
.len:
  add rdi, 2
  cmp word [rdi - 2], 0
  jne .len
  sub rdi, rsi
  lea rdx, [rdi + 7]
  and rdx, -8
  lea rcx, [a_text]
  call os_grow
  test rax, rax
  jz .full
  mov [rbx + ent_t.wide], rax
  mov rcx, rdi
  mov rdi, rax
  rep movsb
  lea rcx, [wfd + WFD_NAME]
  lea rdx, [a_text]
  xor r8d, r8d
  call ent_fill
  test eax, eax
  jz .full
.next:
  mov rcx, r12
  lea rdx, [wfd]
  call FindNextFileW
  test eax, eax
  jnz .entry
  call GetLastError
  mov rdi, [path_end]
  mov word [rdi], 0
  mov ecx, eax
  cmp eax, 18                                     ; ERROR_NO_MORE_FILES; or it breaks off
  je .close
  call left_out
.close:
  mov rcx, r12
  call FindClose
.ok:
  xor eax, eax
.out:
  BACK 56, rbx, rsi, rdi, r12
.full:
  mov rcx, r12
  call FindClose
  mov eax, CR_FAULT
  jmp .out

; ── into IRIX: the archive ──────────────────────────────────────────────────────────────────────

; eax = ab_room(): room in abuf for REC bytes.  0, or cn_put's
ab_room:
  xor eax, eax
  cmp qword [an], ABUF
  je ab_flush
  ret

; eax = ab_flush(): what is in abuf, sent.  0, or cn_put's
ab_flush:
  sub rsp, 40
  call prog
  mov rdx, [an]
  add [apast], rdx
  and qword [an], 0
  mov rcx, [abuf_ptr]
  call cn_put
  mov rcx, [apast]
  mov [done], rcx
  add rsp, 40
  ret

; octal(rdi = where, rax = a number, ecx = digits): it there.  Clobbers rax, rcx, rdx
octal:
  mov edx, eax
  and edx, 7
  add edx, '0'
  mov [rdi + rcx - 1], dl
  shr rax, 3
  dec ecx
  jnz octal
  ret

; rax = unix_time(rax = a date, rtc_date's form, from 1970 on): the seconds since 1970 began.
; Clobbers rcx, rdx, r8-r11
unix_time:
  mov r8, rax
  shr rax, 40
  mov r9d, eax                                    ; the year,
  mov rcx, r8
  shr rcx, 32
  movzx ecx, cl                                   ;   the month
  cmp ecx, 3
  sbb eax, 0                                      ; the last year whose 29 February is over
  mov r10d, eax
  xor edx, edx
  mov r11d, 100
  div r11d
  mov edx, eax
  shr edx, 2
  sub edx, eax
  shr r10d, 2
  lea eax, [r10 + rdx - (1969 / 4 - 1969 / 100 + 1969 / 400)]
  imul r9d, r9d, 365
  lea eax, [rax + r9 - 1970 * 365]
  lea rdx, [mdays]
  movzx ecx, word [rdx + rcx*2 - 2]
  add eax, ecx
  mov ecx, r8d
  shr ecx, 24
  lea eax, [rax + rcx - 1]                        ; days
  imul rax, rax, 86400
  mov ecx, r8d
  shr ecx, 16
  movzx ecx, cl
  imul ecx, ecx, 3600
  add rax, rcx
  mov ecx, r8d
  shr ecx, 8
  movzx ecx, cl
  imul ecx, ecx, 60
  add rax, rcx
  movzx ecx, r8b
  add rax, rcx
  ret

; eax = header(rcx = REC bytes, al = the type, edx = the mode, r8 = the size, r9 = a FILETIME): the
; header of what ipath names (ipath_end), there.  0: its name is too long for one
header:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov rbx, rcx
  mov r12d, edx
  mov r13, r8
  mov [rsp + 32], eax
  mov [rsp + 40], r9
  mov rdi, rcx
  xor eax, eax
  mov ecx, REC / 8
  rep stosq
  mov rsi, [ipath_ptr]
  mov rdx, [ipath_end]
  sub rdx, rsi
  xor ecx, ecx
  cmp edx, NAME_99
  jbe .name
  lea ecx, [rdx - NAME_99 - 1]                    ; split at a / that leaves NAME_99 at most
.slash:
  cmp ecx, PREFIX_155
  ja .long
  lea eax, [rcx + 1]
  cmp eax, edx                                    ; (not at a folder's own)
  jae .long
  cmp byte [rsi + rcx], '/'
  je .split
  inc ecx
  jmp .slash
.long:
  xor eax, eax
  jmp .out
.split:
  mov eax, ecx
  lea rdi, [rbx + 345]                            ; what is before it
  rep movsb
  inc rsi
  lea ecx, [rax + 1]
.name:
  sub edx, ecx
  mov ecx, edx
  mov rdi, rbx
  rep movsb
  mov eax, r12d
  lea rdi, [rbx + 100]
  mov ecx, 7
  call octal
  xor eax, eax                                    ; the owner and the group: tar's o option makes
  lea rdi, [rbx + 108]                            ; them the user's
  mov ecx, 7
  call octal
  lea rdi, [rbx + 116]
  mov ecx, 7
  call octal
  mov rax, r13
  lea rdi, [rbx + 124]
  mov ecx, 11
  call octal
  lea rcx, [rsp + 40]
  mov rdx, [guest_now]
  mov r8d, [guest_years]
  call if_date
  call unix_time
  lea rdi, [rbx + 136]
  mov ecx, 11
  call octal
  mov al, [rsp + 32]
  mov [rbx + 156], al
  mov rax, [ustar]
  mov [rbx + 257], rax
  mov rcx, rbx
  call checksum
  lea rdi, [rbx + 148]
  mov ecx, 6
  call octal
  mov word [rbx + 148 + 6], 0x2000                ; (a 0 and a space)
  mov eax, 1
.out:
  BACK 48, rbx, rsi, rdi, r12, r13

; eax = checksum(rcx = a header): the sum of its bytes, those of the sum itself as spaces.  Clobbers
; rcx, rdx
checksum:
  mov eax, 8 * ' '
  xor edx, edx
.byte:
  lea r8d, [rdx - 148]
  cmp r8d, 8
  jb .next
  movzx r8d, byte [rcx + rdx]
  add eax, r8d
.next:
  inc edx
  cmp edx, REC
  jb .byte
  ret

; eax = read_some(rcx = a file, rdx = where, r8d = bytes wanted): bytes read; 0: edx = Windows' error,
; or LO_CHANGED: it has ended before its time
read_some:
  sub rsp, 56
  lea r9, [rsp + 40]
  mov qword [rsp + 32], 0
  call ReadFile
  test eax, eax
  jz .error
  mov eax, [rsp + 40]
  mov edx, LO_CHANGED
.out:
  add rsp, 56
  ret
.error:
  call GetLastError
  mov edx, eax
  xor eax, eax
  jmp .out

; eax = file_in(rbx = an ent_t, with ent_path's paths): the file into the archive, or left out.  0,
; or cn_put's
file_in:
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 64
  call prog
  mov rcx, [path_root]
  mov edx, 0x80000000                             ; GENERIC_READ
  mov r8d, 7                                      ; FILE_SHARE_READ, _WRITE, _DELETE
  xor r9d, r9d
  mov qword [rsp + 32], 3                         ; OPEN_EXISTING
  mov qword [rsp + 40], 0x08000000                ; FILE_FLAG_SEQUENTIAL_SCAN
  mov [rsp + 48], r9
  call CreateFileW
  cmp rax, -1
  je .cant
  mov rsi, rax
  mov rcx, rax
  lea rdx, [fsize]
  call GetFileSizeEx
  test eax, eax
  jz .cant_size
  mov r12, [fsize]                                ; r12 = what is to come of it
  mov ecx, LO_BIG
  mov eax, BIG
  cmp r12, rax
  jae .left
  cmp qword [an], ABUF - 0x10000                  ; (its start is read before its header is made)
  jbe .room
  call ab_flush
  test eax, eax
  jnz .close
.room:
  mov r13, [abuf_ptr]                             ; r13 = its header,
  add r13, [an]
  xor r14d, r14d                                  ;   r14 = its bytes that are there after it
  test r12, r12
  jz .head
  mov r8d, ABUF - REC
  sub r8, [an]
  cmp r8, r12
  cmova r8, r12
  mov rcx, rsi
  lea rdx, [r13 + REC]
  call read_some
  mov ecx, edx
  mov r14d, eax
  test eax, eax
  jz .left
.head:
  lea rcx, [r13 + REC]
  mov edx, r14d
  call if_exec
  mov edx, 0o644
  test eax, eax
  jz .mode
  mov edx, 0o755
.mode:
  test dword [rbx + ent_t.attr], ATTR_READONLY
  jz .mode2
  and edx, 0o555
.mode2:
  mov rcx, r13
  mov eax, '0'
  mov r8, [fsize]
  mov r9, [rbx + ent_t.date]
  call header
  mov ecx, LO_LONG
  test eax, eax
  jz .left
  sub r12, r14
  add r14, REC
  add [an], r14
.more:
  test r12, r12
  jz .whole
  mov r8d, ABUF
  sub r8, [an]
  jnz .read
  call ab_flush
  test eax, eax
  jz .more
  cmp eax, CR_STOPPED                             ; stopped in the middle of it
  jne .close
  call break_it
  mov eax, CR_STOPPED
  jmp .close
.read:
  cmp r8, r12
  cmova r8, r12
  mov rdx, [abuf_ptr]
  add rdx, [an]
  mov rcx, rsi
  call read_some
  test eax, eax
  jz .spoilt
  add [an], rax
  sub r12, rax
  jmp .more
.whole:
  inc dword [nfiles]
  mov rax, [fsize]
  add [nbytes], rax
.pad:                                             ; whole blocks
  mov rcx, [an]
  mov rdi, [abuf_ptr]
  add rdi, rcx
  neg rcx
  and ecx, REC - 1
  add [an], rcx
  xor eax, eax
  rep stosb
.close:
  mov edi, eax
  mov rcx, rsi
  call CloseHandle
  mov eax, edi
.out:
  add rsp, 64
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

.spoilt:                                          ; the header has promised more than there is now:
  mov ecx, LO_CHANGED                             ; zeros, and the file goes again afterwards
  call ent_left
  call break_it
.zeros:
  test r12, r12
  jz .pad
  mov ecx, ABUF
  sub rcx, [an]
  jnz .fill
  call ab_flush
  test eax, eax
  jnz .close
  jmp .zeros
.fill:
  cmp rcx, r12
  cmova rcx, r12
  mov rdi, [abuf_ptr]
  add rdi, [an]
  add [an], rcx
  sub r12, rcx
  xor eax, eax
  rep stosb
  jmp .zeros

.cant_size:
  call GetLastError
  mov ecx, eax
.left:                                            ; ecx = why
  call ent_left
  xor eax, eax
  jmp .close
.cant:
  call GetLastError
  mov ecx, eax
  call ent_left
  xor eax, eax
  jmp .out

; break_it(): IRIX has a part of the file that ipath names, which is to go again
break_it:
  push rsi
  push rdi
  sub rsp, 40
  lea rcx, [a_keep]
  mov rdx, [ipath_ptr]
  neg rdx
  add rdx, [ipath_end]
  add rdx, 16
  and rdx, -8
  call os_grow
  test rax, rax
  jz .out
  mov rcx, [broken]
  mov [rax], rcx
  mov [broken], rax
  lea rdi, [rax + 8]
  mov rsi, [ipath_ptr]
.ch:
  lodsb
  stosb
  test al, al
  jnz .ch
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; eax = emit_all(): all of the items, and what is in them, into the archive.  0, or cn_put's
emit_all:
  push rbx
  push rsi
  sub rsp, 40
  xor eax, eax
  mov [dirs_at], rax
  mov [a_dirs + ar_t.used], rax
  mov [nfiles], eax
  mov [ndirs], eax
  mov rax, [ipath_ptr]
  mov [ipath_base], rax
  mov rbx, [a_list + ar_t.base]
  mov esi, [nitems]
  call emit
  test eax, eax
  jnz .out
  call emit_dirs
.out:
  BACK 40, rbx, rsi

; eax = ab_end(): the archive's end: two blocks of zeros, and more to a whole record, so that tar's
; last read gets all it wants.  0, or cn_put's
ab_end:
  push rdi
  sub rsp, 32
  call ab_flush
  test eax, eax
  jnz .out
  mov rax, [apast]
  add rax, 2 * REC + TAPE - 1
  xor edx, edx
  mov ecx, TAPE
  div rcx
  imul rcx, rax, TAPE
  sub rcx, [apast]
  mov [an], rcx
  mov rdi, [abuf_ptr]
  xor eax, eax
  rep stosb
  call ab_flush
.out:
  add rsp, 32
  pop rdi
  ret

; ── into IRIX ───────────────────────────────────────────────────────────────────────────────────

; df_room(): line is df's for the folder: room = the KB it has free, the third word from the end
df_room:
  or qword [room], -1                             ; (a df that says it otherwise: no limit known)
  lea r8, [line]
  mov rdx, r8
.end:
  inc rdx
  cmp byte [rdx - 1], 0
  jne .end
  dec rdx
  mov ecx, 3
.word:
  dec rdx
  cmp rdx, r8
  jb .out
  cmp byte [rdx], ' '
  jbe .word
.in:
  cmp rdx, r8
  je .out
  dec rdx
  cmp byte [rdx], ' '
  ja .in
  dec ecx
  jnz .word
  inc rdx
  call number
  jc .out
  mov [room], rax
.out:
  ret

; rax = number(rdx = digits); carry: there are none.  Clobbers rcx, rdx
number:
  xor eax, eax
  movzx ecx, byte [rdx]
  sub ecx, '0'
  cmp ecx, 10
  cmc
  jc .out
.digit:
  lea rax, [rax + rax*4]
  lea rax, [rcx + rax*2]
  inc rdx
  movzx ecx, byte [rdx]
  sub ecx, '0'
  cmp ecx, 10
  jb .digit
  clc
.out:
  ret

; eax = names_there(): the items with EF_ASK: EF_THERE for those whose name IRIX has (nthere,
; there_first).  0, or what went wrong
names_there:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  and dword [nthere], 0
  mov rbx, [a_list + ar_t.base]
  mov edi, [nitems]
.lot:                                             ; so many at a time that the answers never fill the
  mov esi, NAMES_LOT                              ; way back while names are still going
  cmp esi, edi
  cmova esi, edi
  sub edi, esi
  call .ask
  test eax, eax
  jnz .out
  test edi, edi
  jnz .lot
.out:
  BACK 32, rbx, rsi, rdi

.ask:                                             ; rbx, esi = some of them; rbx = after them
  push rbx
  push rsi
  sub rsp, 40
.one:
  test dword [rbx + ent_t.flags], EF_ASK
  jz .asked
  mov rcx, [rbx + ent_t.name]                     ; (there is room for a 0)
  mov edx, [rbx + ent_t.nlen]
  mov byte [rcx + rdx], 0
  call cn_line
  test eax, eax
  jnz .ret
.asked:
  add rbx, ent_t_size
  dec esi
  jnz .one
  mov rbx, [rsp + 48]
  mov esi, [rsp + 40]
.answer:
  test dword [rbx + ent_t.flags], EF_ASK
  jz .next
  and dword [rbx + ent_t.flags], ~(EF_ASK | EF_THERE)
  call rd_line
  test eax, eax
  jnz .none
  lea rcx, [s_not]
  call line_is
  test eax, eax
  jnz .next
  lea rcx, [s_has]
  call line_is
  test eax, eax
  jz .odd
  or dword [rbx + ent_t.flags], EF_THERE
  inc dword [nthere]
  cmp dword [nthere], 1
  jne .next
  mov [there_first], rbx
.next:
  add rbx, ent_t_size
  dec esi
  jnz .answer
  xor eax, eax
.ret:
  add rsp, 40
  pop rsi
  add rsp, 8                                      ; (not rbx: it has gone on)
  ret
.none:
  cmp eax, CR_END
  jne .ret
  mov eax, CR_BROKEN
  jmp .ret
.odd:
  call said_line
  mov eax, CR_FAULT
  jmp .ret

; eax = names_free(): the items whose names IRIX has get others that it hasn't.  0, or what went wrong
names_free:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov edi, 1                                      ; "~1" for all of them, then "~2", ...
.round:
  mov rbx, [a_list + ar_t.base]
  mov esi, [nitems]
.one:
  test dword [rbx + ent_t.flags], EF_THERE
  jz .next
  mov [clash_n], edi
.again:
  lea rcx, [a_keep]
  call rename
  test eax, eax
  jz .full
  mov rcx, [a_list + ar_t.base]
  mov edx, [nitems]
  call alike
  test eax, eax
  jnz .again
  or dword [rbx + ent_t.flags], EF_ASK
.next:
  add rbx, ent_t_size
  dec esi
  jnz .one
  call names_there
  test eax, eax
  jnz .out
  cmp [nthere], eax
  je .out
  inc edi
  cmp edi, 1000
  jb .round
.full:
  mov eax, CR_FAULT
.out:
  BACK 32, rbx, rsi, rdi

; eax = may_in(): 0, or CR_DENIED: the user can't write in the folder, and something new is to be in it
; (what is there already may still be theirs)
may_in:
  xor eax, eax
  cmp [barred], eax
  je .out
  mov rdx, [a_list + ar_t.base]
  mov ecx, [nitems]
.one:
  test dword [rdx + ent_t.flags], EF_THERE
  jz .new
  add rdx, ent_t_size
  dec ecx
  jnz .one
.out:
  ret
.new:
  mov eax, CR_DENIED
  ret

; eax = copy_in(): the job's files and folders into IRIX.  CR_*
copy_in:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov r12, [job]
  call memory
  test eax, eax
  jnz .out
  call items_in
  test eax, eax
  jnz .out
  mov rbx, [a_list + ar_t.base]
  mov esi, [nitems]
  lea rdi, [a_keep]
  call apart
  test eax, eax
  jnz .out
  call rtc_behind
  mov [guest_now], rax
  mov [guest_years], edx
  call who
  test eax, eax
  jnz .out
  lea rcx, [user]
  lea rdx, [s_in]
  call cn_open
  test eax, eax
  jnz .out

  ; the folder: where it is, what room there is, and what has the names already
  lea rcx, [r12 + cj_t.dir]
  call cn_line
  test eax, eax
  jnz .out
  call rd_begin
  test eax, eax
  jnz .out
  lea rcx, [s_at]
  call rd_until
  test eax, eax
  jnz .out
  call rd_line
  test eax, eax
  jnz .lost
  lea rsi, [line]
  lea rdi, [idir]
  mov ecx, LINE_MAX / 8
  rep movsq
  mov byte [rdi - 1], 0
  call rd_line
  test eax, eax
  jnz .lost
  call df_room
  call rd_line
  test eax, eax
  jnz .lost
  movzx eax, byte [line]
  sub eax, '0'
  mov [barred], eax
  call names_there
  test eax, eax
  jnz .out
  call may_in
  test eax, eax
  jnz .out
  cmp [nthere], eax
  je .names
  mov ecx, [r12 + cj_t.flags]
  test ecx, CJF_OVER
  jnz .names
  test ecx, CJF_BOTH
  jnz .both
  mov rdx, [there_first]
  mov eax, CR_THERE
  cmp qword [r12 + cj_t.hwnd], 0
  je .out
  call ask_in
  mov ecx, eax
  mov eax, CR_STOPPED
  test ecx, ecx
  jz .out
  test ecx, CJF_OVER
  jnz .names
.both:
  call names_free
  test eax, eax
  jnz .out
  call may_in
  test eax, eax
  jnz .out
.names:

  ; how much it is, and whether there is room for it
  mov dword [counting], 1
  call emit_all
  mov ecx, [nfiles]
  mov [files_all], ecx
  xor ecx, ecx
  mov [counting], ecx
  mov [nfiles], ecx
  mov [ndirs], ecx
  test eax, eax
  jnz .out
  mov rcx, [need]
  mov eax, CR_ROOM
  cmp rcx, [room]
  ja .out

  ; the archive
  lea rcx, [s_nl]
  mov edx, 1
  call cn_put
  test eax, eax
  jnz .short
  mov dword [texting], 1
  call emit_all
  test eax, eax
  jnz .short
  call ab_end
  test eax, eax
  jnz .short
  mov rcx, [cn]
  call link_shut
  mov ecx, 1
  call rd_text
  mov ebx, eax
  test eax, eax
  jnz .after
  mov ebx, CR_BROKEN
  cmp [ended], eax
  je .after
  mov ebx, CR_DONE
  mov eax, [nleft]
  or eax, [said_n]
  or eax, [end_code]
  jz .after
  mov ebx, CR_PART
.after:
  call cn_end
  call clean
  cmp ebx, CR_STOPPED
  ja .end
  cmp byte [r12 + cj_t.dir], 0
  jne .end
  call icons
.end:
  mov eax, ebx
.out:
  BACK 40, rbx, rsi, rdi, r12
.lost:
  cmp eax, CR_END
  jne .out
  mov eax, CR_BROKEN
  jmp .out
.short:                                           ; not all of it went
  mov ebx, eax
  cmp eax, CR_STOPPED
  je .stopped
  cmp eax, CR_END
  jne .after
  mov ecx, 1                                      ; tar has given up: it has said why
  call rd_text
  mov ebx, CR_PART
  cmp dword [said_n], 0
  jne .after
  mov ebx, CR_BROKEN
  jmp .after
.stopped:
  call ab_flush                                   ; the files that are whole, then the stream's end:
  mov rcx, [cn]                                   ; tar takes it for a broken one, and ends
  call link_shut
  mov ecx, 1
  call rd_text
  and dword [said_n], 0
  test eax, eax
  jz .after
  mov eax, ebx                                    ; (it isn't done with them yet, so nobody knows)
  jmp .out

; clean(): the files IRIX has only a part of: gone
clean:
  sub rsp, 40
  cmp qword [broken], 0
  je .out
  lea rcx, [s_rm]
  lea rdx, [.say]
  call list_run
.out:
  add rsp, 40
  ret
.say:                                             ; their paths
  push rbx
  sub rsp, 32
  mov rbx, [broken]
.one:
  lea rcx, [rbx + 8]
  call at_line
  mov rbx, [rbx]
  test rbx, rbx
  jnz .one
  BACK 32, rbx

; icons(): an icon on IRIX's desktop for each of the items that wasn't there before
icons:
  sub rsp, 40
  call prog_end
  lea rcx, [s_icons]
  lea rdx, [.say]
  call list_run
  add rsp, 40
  ret
.say:                                             ; their paths
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [a_list + ar_t.base]
  mov esi, [nitems]
.one:
  mov eax, [rbx + ent_t.flags]
  and eax, EF_SENT | EF_THERE | EF_LEFT
  cmp eax, EF_SENT
  jne .next
  mov rcx, [rbx + ent_t.name]
  mov edx, [rbx + ent_t.nlen]
  mov r8, [ipath_ptr]
.ch:
  mov al, [rcx]
  mov [r8], al
  inc rcx
  inc r8
  dec edx
  jnz .ch
  mov byte [r8], 0
  mov rcx, [ipath_ptr]
  call at_line
.next:
  add rbx, ent_t_size
  dec esi
  jnz .one
  BACK 40, rbx, rsi

; eax = at_line(rcx = a path in the folder at): its whole path, as a line for IRIX (cn_line)
at_line:
  push rsi
  push rdi
  sub rsp, 40
  mov rdi, [path_ptr]                             ; (nothing else is in it by now)
  mov rdx, rcx
  lea rsi, [idir]
.at:
  lodsb
  stosb
  test al, al
  jnz .at
  mov byte [rdi - 1], '/'
  mov rsi, rdx
.ch:
  lodsb
  stosb
  test al, al
  jnz .ch
  mov rcx, [path_ptr]
  call cn_line
  add rsp, 40
  pop rdi
  pop rsi
  ret

; ── out of IRIX: the archive ────────────────────────────────────────────────────────────────────

; eax = rd_rec(rcx = where, edx = bytes): that many of the stream's.  0; CR_END: it has ended before
; them, and edx = how many there were; or rd_more's
rd_rec:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rdi, rcx
  mov ebx, edx
  mov r12d, edx
.more:
  mov ecx, [rend]
  sub ecx, [rpos]
  jnz .have
  mov ecx, 1
  call rd_more
  test eax, eax
  jz .more
  mov edx, r12d
  sub edx, ebx
  jmp .out
.have:
  cmp ecx, ebx
  cmova ecx, ebx
  movsxd rax, dword [rpos]
  mov rsi, [rbuf_ptr]
  add rsi, rax
  add [rpos], ecx
  add [apos], rcx
  sub ebx, ecx
  rep movsb
  test ebx, ebx
  jnz .more
  xor eax, eax
.out:
  BACK 40, rbx, rsi, rdi, r12

; unread(edx = bytes, REC at most, the last that rd_rec has put at the start of hdr): the stream has
; them again.  Those of them that rbuf no longer has go before its start, where there is room
unread:
  push rsi
  push rdi
  mov eax, [rpos]
  sub eax, edx
  mov [rpos], eax
  jge .out                                        ; (they are all still there)
  movsxd rcx, eax
  mov rdi, [rbuf_ptr]
  add rdi, rcx
  lea rsi, [hdr]
  neg ecx
  rep movsb
.out:
  pop rdi
  pop rsi
  ret

; eax = rd_skip(rcx = bytes): the stream without its next ones.  0, or rd_more's
rd_skip:
  push rbx
  sub rsp, 32
  mov rbx, rcx
.more:
  test rbx, rbx
  jz .done
  mov ecx, [rend]
  sub ecx, [rpos]
  jnz .have
  call prog
  mov ecx, 1
  call rd_more
  test eax, eax
  jz .more
  jmp .out
.have:
  cmp rcx, rbx
  cmova rcx, rbx
  add [rpos], ecx
  add [apos], rcx
  sub rbx, rcx
  jmp .more
.done:
  xor eax, eax
.out:
  BACK 32, rbx

; rax = octal_in(rcx = a header's field, edx = its bytes): the number; spaces may be before it.
; Clobbers rcx, rdx, r8
octal_in:
  xor eax, eax
.space:
  cmp byte [rcx], ' '
  jne .digit
  inc rcx
  dec edx
  jnz .space
  ret
.digit:
  movzx r8d, byte [rcx]
  sub r8d, '0'
  cmp r8d, 7
  ja .out
  shl rax, 3
  or rax, r8
  inc rcx
  dec edx
  jnz .digit
.out:
  ret

; ── the names in Windows ────────────────────────────────────────────────────────────────────────

; eax = nodes(): no names yet.  0, or CR_FAULT
nodes:
  push rdi
  sub rsp, 32
  cmp qword [h_win], 0
  jne .have
  mov ecx, 2 * 8 * HASH_N
  call os_valloc
  test rax, rax
  mov ecx, CR_FAULT
  jz .out
  mov [h_irix], rax
  add rax, 8 * HASH_N
  mov [h_win], rax
.have:
  mov rdi, [h_irix]
  xor eax, eax
  mov ecx, 2 * HASH_N
  rep stosq
.out:
  mov eax, ecx
  add rsp, 32
  pop rdi
  ret

; rax = known(rcx = a folder (on_t) or 0, rdx = a name in it, r8d = its bytes): what IRIX has by that
; name (on_t); 0: that hasn't come yet, and r9d = its hash.  Clobbers the volatile registers
known:
  push rsi
  push rdi
  or r9d, -1
  crc32 r9, rcx
  mov r10, rdx
  mov r11d, r8d
.byte:
  crc32 r9d, byte [r10]
  inc r10
  dec r11d
  jnz .byte
  movzx eax, r9w                                  ; (HASH_N)
  mov r10, [h_irix]
  mov rax, [r10 + rax*8]
  mov r10, rcx
.one:
  test rax, rax
  jz .out
  cmp [rax + on_t.hash], r9d
  jne .next
  cmp [rax + on_t.up], r10
  jne .next
  cmp [rax + on_t.nlen], r8d
  jne .next
  mov rsi, rdx
  mov rdi, [rax + on_t.name]
  mov ecx, r8d
  repe cmpsb
  je .out
.next:
  mov rax, [rax + on_t.next]
  jmp .one
.out:
  pop rdi
  pop rsi
  ret

; edx = win_name(rcx = an IRIX name, edx = its bytes): wtry = its Windows name.  Its length
win_name:
  lea r8, [wtry]

; edx = copy_name(rcx = an IRIX name, edx = its bytes, r8 = room for COPY_NAME units): what a copy calls
; it in Windows, there, NUL-terminated, unless something else there has that name already: the
; characters that Windows doesn't allow are "_", and so is a dot or a space at the end; the name of a
; device (CON, LPT1.txt) gets a "_" before it.  Its length.  (Any thread)
copy_name:
  push rsi
  push rdi
  mov rsi, rcx
  mov rdi, r8
  mov r9, r8
  mov r8d, edx
  call if_device
  lea r10, [r9 + (COPY_NAME - 1) * 2]             ; (Windows' longest)
  jc .ch
  mov word [rdi], '_'
  add rdi, 2
.ch:
  movzx eax, byte [rsi]
  inc rsi
  cmp al, ' '
  jb .sub
  cmp al, 0x7f                                    ; (0x80 to 0x9f are control characters too)
  jb .ascii
  cmp al, 0xa0
  jae .put
.sub:
  mov eax, '_'
  jmp .put
.ascii:
  cmp al, '"'
  je .sub
  cmp al, '*'
  je .sub
  cmp al, '/'
  je .sub
  cmp al, ':'
  je .sub
  cmp al, '<'
  je .sub
  cmp al, '>'
  je .sub
  cmp al, '?'
  je .sub
  cmp al, '\'
  je .sub
  cmp al, '|'
  je .sub
.put:
  mov [rdi], ax
  add rdi, 2
  cmp rdi, r10
  jae .end
  dec r8d
  jnz .ch
.end:
  cmp word [rdi - 2], '.'
  je .last
  cmp word [rdi - 2], ' '
  jne .ended
.last:
  mov word [rdi - 2], '_'
.ended:
  mov word [rdi], 0
  sub rdi, r9
  mov edx, edi
  shr edx, 1
  pop rdi
  pop rsi
  ret

; ax = small(ax = a character): the small letter of a capital one (Latin-1: what win_name makes)
small:
  cmp ax, 'A'
  jb .out
  cmp ax, 'Z'
  jbe .yes
  cmp ax, 0xc0
  jb .out
  cmp ax, 0xde
  ja .out
  cmp ax, 0xd7
  je .out
.yes:
  add ax, 32
.out:
  ret

; rax = alike_win(rcx = a folder (on_t) or 0): a name of this copy in that folder that is wtry's, to
; Windows; 0: none, and r9d = wtry's hash.  Clobbers the volatile registers
alike_win:
  push rsi
  or r9d, -1
  crc32 r9, rcx
  lea rsi, [wtry]
.ch:
  lodsw
  call small
  crc32 r9d, ax
  test ax, ax
  jnz .ch
  movzx eax, r9w
  mov r10, [h_win]
  mov r8, [r10 + rax*8]
.one:
  test r8, r8
  jz .out
  cmp [r8 + on_t.whash], r9d
  jne .next
  cmp [r8 + on_t.up], rcx
  jne .next
  lea rsi, [wtry]
  mov r10, [r8 + on_t.wide]
.cmp:
  lodsw
  call small
  mov r11d, eax
  mov ax, [r10]
  add r10, 2
  call small
  cmp ax, r11w
  jne .next
  test ax, ax
  jnz .cmp
  jmp .out
.next:
  mov r8, [r8 + on_t.wnext]
  jmp .one
.out:
  mov rax, r8
  pop rsi
  ret

; rax = child(rcx = a folder (on_t) or 0, rdx = a name in it, r8d = its bytes): what it is in Windows
; (on_t), made if it is new.  0: ecx = CR_*
child:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov [rsp + 36], r8d
  call known
  test rax, rax
  jnz .out
  mov r12d, r9d                                   ; its hash
  xor r13d, r13d                                  ; N of "~N" (0: none)
.try:
  mov rcx, rsi
  mov edx, edi
  test r13d, r13d
  jz .name
  mov r8d, r13d
  lea r9, [nm_try]
  call if_apart
  lea rcx, [nm_try]
  mov edx, eax
.name:
  call win_name
  mov r14d, edx
  mov rcx, rbx
  call alike_win
  test rax, rax
  jnz .again
  mov [rsp + 32], r9d
  test rbx, rbx
  jnz .make
  ; in the folder chosen: there may be something of that name already
  mov rdi, [dest_end]
  lea rdx, [wtry]
.ch:
  mov ax, [rdx]
  mov [rdi], ax
  add rdx, 2
  add rdi, 2
  test ax, ax
  jnz .ch
  mov rcx, [dest_root]
  call GetFileAttributesW
  mov edi, [rsp + 36]
  cmp eax, -1
  je .make
  mov eax, [there_ans]
  test eax, CJF_OVER
  jnz .make
  test eax, CJF_BOTH
  jnz .again
  mov rax, [dest_show]
  mov [path_show], rax
  mov rax, [job]
  mov ecx, CR_THERE
  cmp qword [rax + cj_t.hwnd], 0
  je .none
  call ask_out
  mov [there_ans], eax
  mov ecx, CR_STOPPED
  test eax, eax
  jz .none
  test eax, CJF_OVER
  jnz .make
.again:
  inc r13d
  cmp r13d, 100000
  jb .try
  mov ecx, CR_FAULT
  jmp .none

.make:
  lea edx, [rdi + r14*2 + on_t_size + 2 + 7]
  and edx, -8
  lea rcx, [a_keep]
  call os_grow
  mov ecx, CR_FAULT
  test rax, rax
  jz .none
  mov [rax + on_t.up], rbx
  mov [rax + on_t.nlen], edi
  mov [rax + on_t.hash], r12d
  and dword [rax + on_t.made], 0
  mov r8d, [rsp + 32]
  mov [rax + on_t.whash], r8d
  movzx ecx, r12w                                 ; first in its lists
  mov rdx, [h_irix]
  mov r9, [rdx + rcx*8]
  mov [rax + on_t.next], r9
  mov [rdx + rcx*8], rax
  movzx ecx, r8w
  mov rdx, [h_win]
  mov r9, [rdx + rcx*8]
  mov [rax + on_t.wnext], r9
  mov [rdx + rcx*8], rax
  mov ecx, edi
  lea rdi, [rax + on_t_size]
  mov [rax + on_t.wide], rdi
  mov r8, rsi
  lea rsi, [wtry]
  mov edx, ecx
  lea ecx, [r14 + 1]
  rep movsw
  mov [rax + on_t.name], rdi
  mov rsi, r8
  mov ecx, edx
  rep movsb
.out:
  BACK 40, rbx, rsi, rdi, r12, r13, r14
.none:
  xor eax, eax
  jmp .out

; node_path(rcx = an on_t): its Windows path in dest, after the folder chosen; path_show for it
node_path:
  push rsi
  push rdi
  sub rsp, NAME_MAX * 8 + 8
  xor edx, edx
.up:
  mov [rsp + rdx*8], rcx                          ; it and the folders it is in (a path of NAME_MAX
  inc edx                                         ; bytes has fewer than that)
  mov rcx, [rcx + on_t.up]
  test rcx, rcx
  jnz .up
  mov rdi, [dest_end]
.down:
  dec edx
  mov rsi, [rsp + rdx*8]
  mov rsi, [rsi + on_t.wide]
.ch:
  lodsw
  stosw
  test ax, ax
  jnz .ch
  mov word [rdi - 2], '\'
  test edx, edx
  jnz .down
  mov word [rdi - 2], 0
  mov rax, [dest_show]
  mov [path_show], rax
  add rsp, NAME_MAX * 8 + 8
  pop rdi
  pop rsi
  ret

; eax = made(rcx = an on_t): the folder is there in Windows.  0, or Windows' error
made:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  xor eax, eax
  cmp dword [rbx + on_t.made], 0
  jne .out
  call node_path
  mov rcx, [dest_root]
  xor edx, edx
  call CreateDirectoryW
  test eax, eax
  jnz .new
  call GetLastError
  cmp eax, 183                                    ; ERROR_ALREADY_EXISTS: fine, if it is a folder
  jne .out
  mov rcx, [dest_root]
  call GetFileAttributesW
  test eax, ATTR_DIR
  mov eax, 183
  jz .out
  jmp .is
.new:
  inc dword [ndirs]
.is:
  mov dword [rbx + on_t.made], 1
  xor eax, eax
.out:
  BACK 32, rbx

; rax = place(rcx = a path from the archive): what it is in Windows (on_t), the folders it is in
; there.  0: it isn't to be: ecx = CR_*, or, with edx = why (LO_*, or Windows' error), 0: left out;
; 0 for both: it is the folder chosen itself
place:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  xor ebx, ebx                                    ; rbx = the folder so far (0: the one chosen)
.part:
  cmp byte [rsi], '/'                             ; (a whole path is one from the folder, too)
  jne .name
  inc rsi
  jmp .part
.name:
  xor ecx, ecx
  xor edx, edx
  mov rax, rbx
  cmp byte [rsi], 0
  je .out
  test rbx, rbx                                   ; something comes after it: it is a folder
  jz .top
  mov rcx, rbx
  call made
  mov edx, eax
  test eax, eax
  jnz .left
.top:
  mov rdi, rsi
.len:
  inc rdi
  cmp byte [rdi], 0
  je .end
  cmp byte [rdi], '/'
  jne .len
.end:
  mov r8, rdi
  sub r8, rsi
  cmp byte [rsi], '.'
  jne .take
  cmp r8d, 1
  je .skip
  cmp r8d, 2
  jne .take
  mov edx, LO_NAME
  cmp byte [rsi + 1], '.'
  je .left
.take:
  mov rcx, rbx
  mov rdx, rsi
  call child
  test rax, rax
  jz .out                                         ; (ecx says why)
  mov rbx, rax
.skip:
  mov rsi, rdi
  jmp .part
.left:
  xor ecx, ecx
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi

; rax = find(rcx = a path from the archive): what has come by that path (on_t), or 0
find:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  xor ebx, ebx
.part:
  cmp byte [rsi], '/'
  jne .name
  inc rsi
  jmp .part
.name:
  mov rax, rbx
  cmp byte [rsi], 0
  je .out
  mov rdi, rsi
.len:
  inc rdi
  cmp byte [rdi], 0
  je .end
  cmp byte [rdi], '/'
  jne .len
.end:
  mov r8, rdi
  sub r8, rsi
  cmp r8d, 1
  jne .look
  cmp byte [rsi], '.'
  je .skip
.look:
  mov rcx, rbx
  mov rdx, rsi
  call known
  test rax, rax
  jz .out
  mov rbx, rax
.skip:
  mov rsi, rdi
  jmp .part
.out:
  BACK 32, rbx, rsi, rdi

; ── out of IRIX: the files ──────────────────────────────────────────────────────────────────────

; eax = entry(): the header in hdr: nm, lnk, e_mode, e_time, e_size.  0: it isn't one
entry:
  push rsi
  push rdi
  sub rsp, 40
  lea rcx, [hdr]
  call checksum
  mov edi, eax
  lea rcx, [hdr + 148]
  mov edx, 8
  call octal_in
  cmp eax, edi
  jne .no
  lea rcx, [hdr + 100]
  mov edx, 8
  call octal_in
  mov [e_mode], eax
  lea rcx, [hdr + 124]
  mov edx, 12
  call octal_in
  mov [e_size], rax
  lea rcx, [hdr + 136]
  mov edx, 12
  call octal_in
  mov rcx, 11644473600                            ; 1601, where a FILETIME starts
  add rax, rcx
  imul rax, rax, 10000000
  mov [e_time], rax
  lea rdi, [nm]
  cmp dword [hdr + 257], 'usta'
  jne .name
  lea rsi, [hdr + 345]
  cmp byte [rsi], 0
  je .name
  mov ecx, PREFIX_155
  call .take
  mov byte [rdi], '/'
  inc rdi
.name:
  lea rsi, [hdr]
  mov ecx, 100
  call .take
  mov byte [rdi], 0
  cmp byte [rdi - 1], '/'                         ; (a folder, whatever its type says: tars before
  jne .file                                       ; POSIX's have no type for one)
  mov byte [hdr + 156], '5'
.file:
  lea rdi, [lnk]
  lea rsi, [hdr + 157]
  mov ecx, 100
  call .take
  mov byte [rdi], 0
  mov eax, 1
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret
.no:
  xor eax, eax
  jmp .out
.take:                                            ; up to ecx bytes, or a 0
  lodsb
  test al, al
  jz .taken
  stosb
  dec ecx
  jnz .take
.taken:
  ret

; eax = unpack(): the archive that comes, into the Windows folder, and what IRIX says after it.  CR_*
unpack:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  xor eax, eax
  mov [apos], rax
.entry:
  mov rax, [apos]
  mov [done], rax
  call prog
  lea rcx, [hdr]
  mov edx, REC
  call rd_rec
  test eax, eax
  jnz .short
  cmp byte [hdr], 0                               ; a block of zeros: the end
  je .end
  call entry
  mov edx, REC
  test eax, eax
  jz .text
  ; what is it
  mov r12, [e_size]
  movzx esi, byte [hdr + 156]                     ; its type
  lea eax, [rsi - '1']
  cmp eax, 5
  ja .sized
  xor r12d, r12d                                  ; (links, devices, folders: no data follows them)
.sized:
  mov r13, r12
  neg r13
  and r13d, REC - 1                               ; what fills its last block
  mov edx, LO_SYMLINK
  cmp esi, '2'
  je .left_name
  mov edx, LO_DEVICE
  lea eax, [rsi - '3']
  cmp eax, 1
  jbe .left_name
  cmp esi, '6'
  je .left_name
  lea rcx, [nm]
  call place
  mov rbx, rax
  mov eax, ecx
  test ecx, ecx
  jnz .out                                        ; (stopped, something is there, no memory)
  test edx, edx
  jnz .left_name
  test rbx, rbx
  jz .skip                                        ; (the folder itself)
  cmp esi, '1'
  je .link
  cmp esi, '5'
  je .folder
  ; a file
  mov rcx, rbx
  mov rdx, r12
  call file_out
  test eax, eax
  jnz .out
  mov rcx, r13
  call rd_skip
  test eax, eax
  jz .entry
  jmp .lost
.folder:
  mov rcx, rbx
  call made
  test eax, eax
  jz .skip
  mov edx, eax
  jmp .left_node
.link:
  lea rcx, [lnk]
  call find
  mov edx, 2                                      ; ERROR_FILE_NOT_FOUND
  test rax, rax
  jz .left_node
  mov rcx, rax
  mov rdx, rbx
  call link_out
  mov edx, eax
  test eax, eax
  jz .skip
.left_node:                                       ; edx = why it isn't there; its path is in dest
  mov esi, edx
  mov rcx, rbx
  call node_path
  mov ecx, esi
  call left_out
  jmp .skip
.left_name:                                       ; ... its path is the archive's
  mov esi, edx
  call nm_wide
  mov ecx, esi
  call left_out
.skip:
  lea rcx, [r12 + r13]
  call rd_skip
  test eax, eax
  jz .entry
  jmp .lost

.end:                                             ; then up to the script's end.  tar writes whole
  lea rcx, [hdr]                                  ; records, and one too many when the archive fills
  mov edx, S_END                                  ; its last (6.5.5)
  call rd_rec
  test eax, eax
  jnz .short
  mov rax, 'b2r-end '
  cmp [hdr], rax
  je .found
  mov ecx, REC - S_END
  call rd_skip
  test eax, eax
  jz .end
  jmp .lost
.found:
  mov edx, S_END
  call unread
  mov ecx, 1
  call rd_text
  test eax, eax
  jnz .out
  mov eax, CR_BROKEN
  cmp dword [ended], 0
  je .out
  mov eax, [nfiles]
  or eax, [ndirs]
  or eax, [nleft]
  mov eax, CR_NONE
  jz .out
  mov ecx, [nleft]
  or ecx, [said_n]
  or ecx, [end_code]
  mov eax, CR_DONE
  jz .out
  mov eax, CR_PART
.out:
  BACK 32, rbx, rsi, rdi, r12, r13

.short:                                           ; edx = the bytes there were
  cmp eax, CR_END
  jne .out
.text:                                            ; not an archive: what it says instead
  call unread
  mov ecx, 1
  call rd_text
  test eax, eax
  jnz .out
  mov eax, CR_FAULT
  jmp .out
.lost:
  cmp eax, CR_END
  jne .out
  mov eax, CR_BROKEN
  jmp .out

; nm_wide(): nm in path, as UTF-16: path_show
nm_wide:
  lea rcx, [nm]
  mov rdx, [path_ptr]
  mov [path_show], rdx
.ch:
  movzx eax, byte [rcx]
  inc rcx
  mov [rdx], ax
  add rdx, 2
  test eax, eax
  jnz .ch
  ret

; eax = link_out(rcx = an on_t that has come, rdx = another): the other one the same file again.  0, or
; Windows' error
link_out:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rdx
  call node_path
  mov rsi, [dest_root]
  mov rdi, [path_ptr]
.ch:
  lodsw
  stosw
  test ax, ax
  jnz .ch
  mov rcx, rbx
  call node_path
  mov rcx, [path_ptr]
  mov rdx, [dest_root]
  xor r8d, r8d                                    ; (over what is there)
  call CopyFileW
  test eax, eax
  jz .error
  inc dword [nfiles]
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi
.error:
  call GetLastError
  jmp .out

; rax = create(ecx = its attributes): the file dest names, empty; -1: Windows says why
create:
  sub rsp, 72
  mov [rsp + 40], rcx
  mov rcx, [dest_root]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov [rsp + 48], r9
  call CreateFileW
  add rsp, 72
  ret

; eax = file_out(rcx = an on_t, rdx = its bytes, next in the stream): the file, or left out.  0; CR_*
file_out:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 64
  mov r12, rdx
  call node_path
  mov edi, 0x80                                   ; FILE_ATTRIBUTE_NORMAL
  test dword [e_mode], 0o200
  jnz .make
  mov edi, ATTR_READONLY                          ; (its owner can't write it there, either)
.make:
  mov ecx, edi
  call create
  mov rbx, rax
  cmp rax, -1
  jne .made
  call GetLastError
  mov esi, eax
  cmp eax, 5                                      ; ERROR_ACCESS_DENIED: what is there is read-only,
  jne .left                                       ; perhaps; that it is to be replaced has been said
  mov rcx, [dest_root]
  mov edx, 0x80
  call SetFileAttributesW
  test eax, eax
  jz .left
  mov ecx, edi
  call create
  mov rbx, rax
  cmp rax, -1
  jne .made
.left:
  mov ecx, esi
  call left_out
  mov rcx, r12
  call rd_skip
  jmp .end
.made:
  mov r13, r12
.more:
  test r13, r13
  jz .whole
  mov r8d, [rend]
  sub r8d, [rpos]
  jnz .have
  mov rax, [apos]
  mov [done], rax
  call prog
  mov ecx, 1
  call rd_more
  test eax, eax
  jz .more
  mov esi, eax
  jmp .broken
.have:
  cmp r8, r13
  cmova r8, r13
  movsxd rax, dword [rpos]
  mov rdx, [rbuf_ptr]
  add rdx, rax
  add [rpos], r8d
  add [apos], r8
  sub r13, r8
  mov rcx, rbx
  lea r9, [rsp + 40]
  mov qword [rsp + 32], 0
  call WriteFile
  test eax, eax
  jnz .more
  call GetLastError                               ; (no room, as a rule: the rest won't go either)
  mov [err], eax
  mov esi, CR_WRITE
.broken:                                          ; not a part of it
  mov rcx, rbx
  call CloseHandle
  mov rcx, [dest_root]
  mov edx, 0x80
  call SetFileAttributesW
  mov rcx, [dest_root]
  call DeleteFileW
  mov eax, esi
  jmp .end
.whole:
  mov rcx, rbx
  xor edx, edx
  xor r8d, r8d
  lea r9, [e_time]
  call SetFileTime
  mov rcx, rbx
  call CloseHandle
  inc dword [nfiles]
  add [nbytes], r12
  xor eax, eax
.end:
  cmp eax, CR_END
  jne .out
  mov eax, CR_BROKEN
.out:
  BACK 64, rbx, rsi, rdi, r12, r13

; eax = say_names(rcx = names, each with its 0, and one 0 more; or 0): a line each, and an empty one.
; 0, or cn_put's
say_names:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  test rcx, rcx
  jz .end
.name:
  cmp byte [rbx], 0
  je .end
  mov rcx, rbx
  call cn_line
  test eax, eax
  jnz .out
.len:
  inc rbx
  cmp byte [rbx - 1], 0
  jne .len
  jmp .name
.end:
  lea rcx, [s_nl]
  mov edx, 1
  call cn_put
.out:
  BACK 32, rbx

; eax = say_dir(): the job's folder, as a line: '': the user's home
say_dir:
  mov rcx, [job]
  add rcx, cj_t.dir
  cmp byte [rcx], 0
  jne cn_line
  lea rcx, [s_dot]
  jmp cn_line

; eax = copy_out(): the job's files and folders out of IRIX.  CR_*
copy_out:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, [job]
  call memory
  test eax, eax
  jnz .out
  call nodes
  test eax, eax
  jnz .out
  mov eax, [rbx + cj_t.flags]
  and eax, CJF_OVER | CJF_BOTH
  mov [there_ans], eax
  mov rcx, [rbx + cj_t.win]                       ; the Windows folder
  mov [path_show], rcx
  mov rdx, [dest_ptr]
  call if_path
  test rax, rax
  jz .nofolder
  mov rcx, [dest_ptr]
  lea rcx, [rcx + (IF_UNITS - 2000) * 2]          ; (a path from the archive goes after it)
  cmp r8, rcx
  mov ecx, 206                                    ; ERROR_FILENAME_EXCED_RANGE
  ja .nofolder2
  mov [dest_root], rax
  mov [dest_show], rdx
  mov [path_show], rdx
  mov dword [r8], '\'                             ; (and a 0)
  add r8, 2
  mov [dest_end], r8
  mov rcx, rax
  call GetFileAttributesW
  cmp eax, -1
  je .nofolder
  test eax, ATTR_DIR
  mov ecx, 267                                    ; ERROR_DIRECTORY
  jz .nofolder2
  call who
  test eax, eax
  jnz .out
  lea rcx, [user]
  lea rdx, [s_out]
  call cn_open
  test eax, eax
  jnz .out
  call say_dir
  test eax, eax
  jnz .out
  lea rcx, [s_dot]                                ; (nothing named: all that is in the folder)
  mov rax, [rbx + cj_t.globs]
  test rax, rax
  jz .names
  cmp byte [rax], 0
  je .names
  xor ecx, ecx
.names:
  mov rax, [rbx + cj_t.names]
  test rax, rax
  jz .say
  cmp byte [rax], 0
  cmovne rcx, rax
.say:
  call say_names
  test eax, eax
  jnz .out
  mov rcx, [rbx + cj_t.globs]
  call say_names
  test eax, eax
  jnz .out
  call rd_begin
  test eax, eax
  jnz .out
  lea rcx, [s_size]
  call rd_until
  test eax, eax
  jnz .out
.size:                                            ; how much it is: du's lines, KB and a name each
  call rd_line
  test eax, eax
  jnz .lost
  lea rcx, [s_tar]
  call line_is
  test eax, eax
  jnz .tar
  lea rdx, [line]
  call number
  shl rax, 10
  add [total], rax
  jmp .size
.tar:
  call unpack
.out:
  BACK 32, rbx, rsi, rdi
.lost:
  cmp eax, CR_END
  jne .out
  mov eax, CR_BROKEN
  jmp .out
.nofolder:
  call GetLastError
  mov ecx, eax
.nofolder2:
  mov [err], ecx
  mov eax, CR_WRITE
  jmp .out

; ── an order to IRIX ────────────────────────────────────────────────────────────────────────────

; eax = run(): what the job's .dir says, done by its user's shell.  CR_DONE once that has taken it: what it
; says is read to its end, and an end that comes with IRIX's own is as good
run:
  sub rsp, 40
  call who
  test eax, eax
  jnz .out
  lea rcx, [user]
  mov rdx, [job]
  add rdx, cj_t.dir
  call cn_open
  test eax, eax
  jnz .out
  mov ecx, 1
  call rd_text
  mov eax, CR_DONE
.out:
  add rsp, 40
  ret

; ── what there is in IRIX ───────────────────────────────────────────────────────────────────────

; eax = list(): what is in the job's folder, for the window that asks (WM_LISTED).  CR_*
list:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  call memory
  test eax, eax
  jnz .out
  call who
  test eax, eax
  jnz .out
  lea rcx, [user]
  lea rdx, [s_list]
  call cn_open
  test eax, eax
  jnz .out
  call say_dir
  test eax, eax
  jnz .out
  call rd_begin
  test eax, eax
  jnz .out
  lea rcx, [s_at]
  call rd_until
  test eax, eax
  jnz .out
.line:
  call rd_line
  test eax, eax
  jnz .lost
  lea rcx, [s_end]
  call line_is
  test eax, eax
  jnz .all
  lea rsi, [line]
  mov rdi, rsi
.len:
  inc rdi
  cmp byte [rdi - 1], 0
  jne .len
  sub rdi, rsi
  cmp edi, 1                                      ; (an empty line can't be a name)
  je .line
  cmp word [rsi], './'
  je .line
  cmp word [rsi], '..'
  jne .take
  cmp word [rsi + 2], '/'
  je .line
.take:
  lea rcx, [a_text]
  mov edx, edi
  call os_grow
  test rax, rax
  jz .full
  mov ecx, edi
  mov rdi, rax
  rep movsb
  jmp .line
.all:
  mov rcx, [a_text + ar_t.used]
  mov edi, ecx
  inc rcx
  call os_valloc
  test rax, rax
  jz .full
  mov rbx, rax
  mov rsi, [a_text + ar_t.base]
  mov ecx, edi
  mov rdi, rax
  rep movsb
  mov rcx, [job]
  mov rcx, [rcx + cj_t.hwnd]
  mov edx, WM_LISTED
  mov r8d, CR_DONE
  mov r9, rbx
  call PostMessageW
  test eax, eax
  jnz .done
  mov rcx, rbx                                    ; (it has gone)
  call os_vfree
.done:
  mov eax, CR_DONE
.out:
  BACK 32, rbx, rsi, rdi
.lost:
  cmp eax, CR_END
  jne .out
  mov eax, CR_BROKEN
  jmp .out
.full:
  mov eax, CR_FAULT
  jmp .out

; ── how far it is ───────────────────────────────────────────────────────────────────────────────

; prog(): what the person sees of it: Windows' own progress window, once the copy has taken
; PROG_AFTER; and whether they have stopped it there.  Called often; mostly nothing
prog:
  mov rax, [job]
  cmp qword [rax + cj_t.hwnd], 0
  jne .person
  ret
.person:
  push rbx
  sub rsp, 64
  call GetTickCount64
  mov rcx, rax
  sub rcx, [prog_last]
  cmp rcx, PROG_EVERY
  jb .out
  mov rbx, [prog_dlg]
  test rbx, rbx
  jnz .there
  mov rcx, rax
  sub rcx, [t0]
  cmp rcx, PROG_AFTER
  jb .out
  mov [prog_last], rax
  mov rcx, [job]
  cmp dword [rcx + cj_t.kind], CJ_LIST
  je .out
  cmp dword [com_tried], 0
  jne .out
  inc dword [com_tried]                           ; (put back when there is one)
  call ole_start
  test eax, eax
  jz .out
  lea rcx, [clsid_prog]
  xor edx, edx
  mov r8d, 1                                      ; CLSCTX_INPROC_SERVER
  lea r9, [iid_prog]
  lea rax, [rsp + 48]
  mov [rsp + 32], rax
  call [g_ole_create]
  test eax, eax
  js .out
  and dword [com_tried], 0
  mov rbx, [rsp + 48]
  mov [prog_dlg], rbx
  lea rdx, [w_pin]
  mov rcx, [job]
  cmp dword [rcx + cj_t.kind], CJ_IN
  je .title
  lea rdx, [w_pout]
.title:
  mov rcx, rbx
  mov rax, [rbx]
  call [rax + PD_TITLE]
  mov rcx, rbx
  mov rdx, [job]
  mov rdx, [rdx + cj_t.hwnd]
  xor r8d, r8d
  mov r9d, 2                                      ; PROGDLG_AUTOTIME: how long it will take
  and qword [rsp + 32], 0
  mov rax, [rbx]
  call [rax + PD_START]
  call GetTickCount64
.there:
  mov [prog_last], rax
  mov rcx, rbx
  mov rax, [rbx]
  call [rax + PD_STOPPED]
  test eax, eax
  jz .show
  cmp dword [stop], 0
  jne .show
  mov dword [stop], 1
.show:
  and dword [text_n], 0                           ; "160 of 300 files"
  mov ecx, [nfiles]
  call t_n
  mov ecx, [files_all]
  test ecx, ecx
  jz .all
  lea rcx, [w_of]
  call t_w
  mov ecx, [files_all]
  call t_n
.all:
  mov eax, [files_all]
  test eax, eax
  cmovz eax, [nfiles]
  lea rcx, [w_pfile]
  lea rdx, [w_pfiles]
  cmp eax, 1
  cmovne rcx, rdx
  call t_w
  mov rcx, rbx
  mov edx, 1
  mov r8, [text_ptr]
  xor r9d, r9d
  mov [rsp + 32], r9
  mov rax, [rbx]
  call [rax + PD_LINE]
  mov r8, [path_show]                             ; what is being copied
  test r8, r8
  jz .far
  mov rcx, rbx
  mov edx, 2
  mov r9d, 1                                      ; (a long path is cut in its middle)
  and qword [rsp + 32], 0
  mov rax, [rbx]
  call [rax + PD_LINE]
.far:
  mov rcx, rbx
  mov rdx, [done]
  mov r8, [total]
  test r8, r8
  jz .out
  cmp rdx, r8
  cmova rdx, r8
  mov rax, [rbx]
  call [rax + PD_SET]
.out:
  BACK 64, rbx

; prog_end(): without the progress window from here on
prog_end:
  push rbx
  sub rsp, 32
  mov rbx, [prog_dlg]
  test rbx, rbx
  jz .out
  and qword [prog_dlg], 0
  mov rcx, rbx
  mov rax, [rbx]
  call [rax + PD_STOP]
  mov rcx, rbx
  mov rax, [rbx]
  call [rax + COM_RELEASE]
  call GetTickCount64                             ; (and no new one for a while)
  mov [t0], rax
.out:
  BACK 32, rbx

; ── messages ────────────────────────────────────────────────────────────────────────────────────

; t_w(rcx = UTF-16, NUL-terminated): to the end of text, SHOWN_MAX characters of it at most.  (t_*:
; clobber the volatile registers)
t_w:
  mov edx, [text_n]
  mov r8, [text_ptr]
  mov r9d, SHOWN_MAX
.ch:
  mov ax, [rcx]
  add rcx, 2
  test ax, ax
  jz .end
  cmp edx, TEXT_MAX
  jae .end
  mov [r8 + rdx*2], ax
  inc edx
  dec r9d
  jnz .ch
.end:
  mov word [r8 + rdx*2], 0
  mov [text_n], edx
  ret

; t_b(rcx = bytes, ISO 8859-1, NUL-terminated): to the end of text
t_b:
  mov edx, [text_n]
  mov r8, [text_ptr]
.ch:
  movzx eax, byte [rcx]
  inc rcx
  test eax, eax
  jz .end
  cmp edx, TEXT_MAX
  jae .end
  mov [r8 + rdx*2], ax
  inc edx
  jmp .ch
.end:
  mov word [r8 + rdx*2], 0
  mov [text_n], edx
  ret

; t_n(rcx = a number): to the end of text
t_n:
  sub rsp, 40
  mov rax, rcx
  lea rcx, [rsp + 39]
  mov byte [rcx], 0
  mov r8d, 10
.digit:
  xor edx, edx
  div r8
  add dl, '0'
  dec rcx
  mov [rcx], dl
  test rax, rax
  jnz .digit
  call t_b
  add rsp, 40
  ret

; t_many(ecx = a number, rdx = the word for one, r8 = for more or none): both to the end of text
t_many:
  push rbx
  sub rsp, 32
  mov rbx, rdx
  cmp ecx, 1
  cmovne rbx, r8
  call t_n
  mov rcx, rbx
  call t_w
  BACK 32, rbx

; t_why(ecx = Windows' error, or LO_*): to the end of text, in words
t_why:
  sub rsp, 40
  cmp ecx, LO_LINK
  jae .ours
  lea rdx, [werr]
  call dlg_error
  mov rcx, rax
  jmp .text
.ours:
  sub ecx, LO_LINK
  lea rax, [w_los]
  mov rcx, [rax + rcx*8]
.text:
  call t_w
  add rsp, 40
  ret

; t_end(): a full stop after text, if it has none
t_end:
  mov edx, [text_n]
  mov rcx, [text_ptr]
  cmp word [rcx + rdx*2 - 2], '.'
  je .out
  lea rcx, [w_point]
  jmp t_w
.out:
  ret

%macro T 1                                        ; T name: its text
  lea rcx, [%1]
  call t_w
%endmacro

; t_said(): what IRIX has said, after what text has: a line for each of its lines
t_said:
  lea rcx, [said]
  jmp t_b

; t_rest(): what was left out, and what IRIX said, if anything
t_rest:
  sub rsp, 40
  cmp dword [nleft], 0
  je .said
  T w_nl2
  T w_left
  mov ecx, [nleft]
  call t_n
  T w_left2
  T left_path
  T w_lq
  mov ecx, [left_err]
  call t_why
  T w_rq
.said:
  cmp dword [said_n], 0
  je .out
  T w_nl2
  T w_says
  call t_said
.out:
  add rsp, 40
  ret

; t_answer(ecx = CR_*): what came of the copy, in words, with all that is known about it
t_answer:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, [job]
  lea rdx, [answers_w]
  mov rbx, [rdx + rcx*8]
  jmp rbx

.part:
  lea rcx, [w_part]
  lea rax, [w_maybe]
  cmp dword [nleft], 0
  cmove rcx, rax
  call t_w
  call t_rest
  jmp .out
.stopped:
  T w_stopped
  jmp .out
.silent:
  T w_silent
  jmp .out
.noshell:
  T w_noshell
  jmp .out
.login:
  T w_login
  lea rcx, [user]
  call t_b
  T w_login2
  call t_said
  call t_end
  T w_login3
  jmp .out
.nobody:
  T w_nobody
  jmp .out
.dir:
  T w_dir
  call t_said
  jmp .out
.room:
  T w_room
  mov rcx, [need]
  shr rcx, 10
  inc rcx
  call t_n
  T w_room2
  mov rcx, [room]
  shr rcx, 10
  call t_n
  T w_room3
  lea rcx, [idir]
  call t_b
  T w_point
  jmp .out
.there:
  cmp dword [rsi + cj_t.kind], CJ_OUT
  je .there_out
  T w_there
  call t_first
  jmp .out
.there_out:
  T w_there2
  mov rcx, [path_show]
  call t_w
  jmp .out
.open:
  T w_open
  T left_path
  T w_lq
  mov ecx, [err]
  call t_why
  T w_rq
  jmp .out
.write:
  T w_write
  mov rcx, [path_show]
  call t_w
  T w_lq
  mov ecx, [err]
  call t_why
  T w_rq
  jmp .out
.none:
  T w_none
  call t_rest
  jmp .out
.broken:
  T w_broken
  call t_rest
  jmp .out
.denied:
  T w_denied
  lea rcx, [user]
  call t_b
  T w_denied2
  lea rcx, [idir]
  call t_b
  T w_point
  jmp .out
.fault:
  T w_fault
  call t_rest
.out:
  BACK 40, rbx, rsi

; t_first(): the name of the first item whose name IRIX has already
t_first:
  mov rdx, [there_first]
  mov rcx, [rdx + ent_t.name]
  mov r9d, [rdx + ent_t.nlen]
  mov edx, [text_n]
  mov r8, [text_ptr]
.ch:
  movzx eax, byte [rcx]
  inc rcx
  cmp edx, TEXT_MAX
  jae .end
  mov [r8 + rdx*2], ax
  inc edx
  dec r9d
  jnz .ch
.end:
  mov word [r8 + rdx*2], 0
  mov [text_n], edx
  ret

; report(ecx = CR_*): what came of the copy: a line for the log
report:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, ecx
  mov rsi, [job]
  cmp dword [rsi + cj_t.kind], CJ_LIST
  jae .out
  and dword [text_n], 0
  cmp dword [rsi + cj_t.kind], CJ_IN
  sete dil
  cmp ebx, CR_PART
  jbe .done
  mov eax, [nfiles]
  or eax, [ndirs]
  jnz .done
  lea rcx, [w_notin]
  lea rdx, [w_notout]
  test dil, dil
  cmovz rcx, rdx
  call t_w
  mov ecx, ebx
  call t_answer
  jmp .log
.done:
  lea rcx, [w_in]
  lea rdx, [w_out]
  test dil, dil
  cmovz rcx, rdx
  call t_w
  mov ecx, [nfiles]
  lea rdx, [w_file]
  lea r8, [w_files]
  call t_many
  mov ecx, [ndirs]
  lea rdx, [w_folder]
  lea r8, [w_folders]
  call t_many
  mov rcx, [nbytes]
  shr rcx, 10
  call t_n
  T w_kb
  test dil, dil
  jz .win
  lea rcx, [user]
  call t_b
  T w_s_
  lea rcx, [idir]
  call t_b
  jmp .took
.win:
  mov rcx, [dest_end]                             ; (the folder, without what was copied last)
  mov word [rcx - 2], 0
  mov rcx, [dest_show]
  call t_w
.took:
  T w_time
  call GetTickCount64
  sub rax, [began]
  xor edx, edx
  mov ecx, 100
  div rcx
  xor edx, edx
  mov ecx, 10
  div rcx
  mov edi, edx
  mov rcx, rax
  call t_n
  T w_point
  mov ecx, edi
  call t_n
  T w_s
  cmp ebx, CR_DONE
  je .log
  T w_point
  T w_space
  mov ecx, ebx
  call t_answer
.log:
  call log_put
.out:
  BACK 32, rbx, rsi, rdi

; message(ecx = CR_*): ... and a message for the person, if there is one, until it is answered; unless all
; is well, or they have stopped it themselves.  The window that asked for a list is told as well
message:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov rsi, [job]
  cmp qword [rsi + cj_t.hwnd], 0
  je .out
  cmp ebx, CR_DONE
  je .out
  cmp dword [rsi + cj_t.kind], CJ_LIST
  je .tell
  cmp ebx, CR_STOPPED
  je .out
.tell:
  and dword [text_n], 0
  mov ecx, ebx
  call t_answer
  mov rcx, [rsi + cj_t.hwnd]
  mov rdx, [text_ptr]
  mov r8d, MB_ICONERROR
  mov eax, MB_ICONWARNING
  cmp ebx, CR_PART
  cmove r8d, eax
  call dlg_tell
  cmp dword [rsi + cj_t.kind], CJ_LIST
  jne .out
  mov rcx, [rsi + cj_t.hwnd]
  mov edx, WM_LISTED
  mov r8d, ebx
  xor r9d, r9d
  call PostMessageW
.out:
  BACK 40, rbx, rsi

; log_put(): text as one line for the log (copy_tick), if there is room among those that wait
log_put:
  push rbx
  sub rsp, 64
  mov eax, [lq_head]
  sub eax, [lq_tail]
  cmp eax, LOGS
  jae .out
  mov rcx, [text_ptr]                             ; no ends of lines in it
  mov word [rcx + (LOG_SLOT / 3 - 1) * 2], 0      ; (3 bytes a character at most)
  mov rdx, rcx
.ch:
  mov ax, [rcx]
  add rcx, 2
  cmp ax, 10
  jne .put
  mov ax, ' '
  cmp word [rcx], 10                              ; (one space for several)
  je .ch
.put:
  mov [rdx], ax
  add rdx, 2
  test ax, ax
  jnz .ch
  mov ebx, [lq_head]
  and ebx, LOGS - 1
  shl ebx, 12
  mov rax, [lq_ptr]
  add rbx, rax
  mov ecx, 65001                                  ; CP_UTF8
  xor edx, edx
  mov r8, [text_ptr]
  mov r9d, -1
  mov [rsp + 32], rbx
  mov qword [rsp + 40], LOG_SLOT
  mov [rsp + 48], rdx
  mov [rsp + 56], rdx
  call WideCharToMultiByte
  test eax, eax
  jz .out
  inc dword [lq_head]                             ; (last: x86 keeps stores in order)
.out:
  BACK 64, rbx

; eax = ask_in(), ask_out(): the person, about what is there already: CJF_OVER, CJF_BOTH; 0: neither
ask_in:
  sub rsp, 40
  and dword [text_n], 0
  T w_q
  call t_first
  lea rcx, [w_qone]
  lea rdx, [w_qmore]
  cmp dword [nthere], 1
  cmovne rcx, rdx
  call t_w
  T w_qin
  lea rcx, [idir]
  call t_b
  T w_qend
  jmp ask_out.ask
ask_out:
  sub rsp, 40
  and dword [text_n], 0
  T w_q2
  mov rcx, [dest_show]
  call t_w
  T w_qend2
.ask:
  mov rcx, [job]
  mov rcx, [rcx + cj_t.hwnd]
  mov rdx, [text_ptr]
  mov r8d, MB_YESNOCANCEL | MB_ICONQUESTION
  call dlg_tell
  mov ecx, eax
  mov eax, CJF_OVER
  cmp ecx, IDYES
  je .out
  mov eax, CJF_BOTH
  cmp ecx, IDCANCEL
  jne .out
  xor eax, eax
.out:
  add rsp, 40
  ret
