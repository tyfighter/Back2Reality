;
; share.inc - folders that Windows and IRIX both use (host/share.asm), as the file server
; (host/nfs.asm), the menu (host/shareui.asm), the drops (host/drop.asm) and test/sharetest.py see
; them
;

%ifndef SHARE_INC
%define SHARE_INC 1

%include "irixfile.inc"

; how something ends: NFS version 2's numbers (RFC 1094), which to 31 are IRIX's own errors' too
NE_OK         equ 0
NE_PERM       equ 1
NE_NOENT      equ 2
NE_IO         equ 5
NE_ACCES      equ 13
NE_EXIST      equ 17
NE_XDEV       equ 18
NE_NOTDIR     equ 20
NE_ISDIR      equ 21
NE_INVAL      equ 22
NE_FBIG       equ 27
NE_NOSPC      equ 28
NE_ROFS       equ 30
NE_MLINK      equ 31
NE_LONG       equ 63                              ; a name or a path is too long
NE_NOTEMPTY   equ 66
NE_DQUOT      equ 69
NE_STALE      equ 70                              ; what the handle stood for is gone

; the kinds of file there are in a shared folder, by NFS's numbers
NF_REG        equ 1
NF_DIR        equ 2
NF_LNK        equ 5

FH_BYTES      equ 32                              ; a handle: how IRIX says which file it means
NAME_MAX      equ 255                             ; the longest name, and path, that IRIX has
PATH_MAX      equ 1024
SIZE_MAX      equ 0x7fffffff                      ; the largest file it can use this way
IO_MAX        equ 8192                            ; the most that is read or written at once

; what a file is now (g_st)
struc st_t
  .size:      resq 1
  .atime:     resq 1                              ; last read, written, changed: FILETIMEs (sh_date)
  .mtime:     resq 1
  .ctime:     resq 1
  .attr:      resd 1                              ; Windows' attributes, and what kind of link it is
  .tag:       resd 1                              ;   (a reparse tag; 0: none, or no matter which)
  .links:     resd 1                              ; its names
  .kind:      resd 1                              ; NF_*
  .mode:      resd 1                              ; IRIX's permissions
  .id:        resd 1                              ; its number in IRIX
  .disk:      resd 1                              ; its file system's: DISK_*, or a drive's
endstruc

; The numbers of the file systems.  To IRIX, what has another number than /host is on a disk of its own
; (NFS's fsid, which its client makes a device of for stat: make_local_fsid in 5.3's and 6.2's kernels).
; So its desktop copies a file and removes it, if it is moved from one to another, and renames it only
; within one (fiFile::checkSource, 0d5c484c in 5.3's libdesktopIcon.so, 0d55a20c in 6.2's), as Windows
; can do it.  Any numbers do, but always the same
DISK_TOP      equ 0x1a5e                          ; /host itself
DISK_DROP     equ 0x1a5f                          ; what was dropped on the window

; what is to be set of one; -1: not that
struc sa_t
  .mode:      resd 1
  .uid:       resd 1
  .gid:       resd 1
  .size:      resd 1
  .atime:     resd 2                              ; seconds and microseconds of IRIX's
  .mtime:     resd 2
endstruc
SA_NOW        equ 1000000                         ; microseconds: "the server's present"

SHARES        equ 32                              ; the most folders shared at a time
; why one can't be shared (share_add), besides Windows' own errors
SE_FULL       equ 0x10001                         ; there are SHARES of them
SE_TWICE      equ 0x10002                         ; it is shared already
SE_NOMEM      equ 0x10003
; why something can't be dropped (stage_add), besides those
SE_BIG        equ 0x10004                         ; a file with more than SIZE_MAX bytes

; a folder that is shared, or something that was dropped on the window
struc sh_t
  .node:      resd 1                              ; its number (0: this place is free)
  .ro:        resd 1                              ; RO_*: what IRIX may do there
  .path:      resq 1                              ; as \\?\..., without a "\" at the end; the same as
  .shown:     resq 1                              ;   people write it
  .units:     resd 1                              ; .path's
  .disk:      resd 1                              ; as st_t.disk
  .news:      resd 1                              ; for the log: SN_*
  .bytes:     resd 1                              ; its name in IRIX, in /host, with a 0 after it
  .name:      resb IF_ROOM
  alignb 8
endstruc
RO_NOT        equ 0                               ; everything
RO_READ       equ 1                               ; read
RO_DROP       equ 2                               ; read, and take it out of its folder, of which
                                                  ;   Windows hears nothing
SN_NEW        equ 1                               ; it is shared
SN_OLD        equ 2                               ; it was

%endif
