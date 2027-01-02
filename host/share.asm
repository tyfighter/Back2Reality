;
; share.asm - folders of Windows' that IRIX uses directly: what a file, its name, its date and its
; permissions are on the other side, and what IRIX wants done with them.  The file server that IRIX
; talks to is host/nfs.asm; docs/files.md "Shared folders" describes the whole
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  IRIX mounts one folder of B2R's, /host, and what is shared is in it, a folder each.  Nothing
;  is copied and nothing is kept: every question is answered from Windows, and what IRIX writes is in
;  the file on Windows when its write returns (in Windows' cache, as with any program here).
;
;  Nodes.  NFS speaks of files by handles that it was given before, not by their paths.  So every
;  file that IRIX has seen has a node here: which folder it is in, and its name on Windows.  From
;  those comes its path whenever something is to be done with it, so a folder can be renamed with all
;  that is in it.  A node whose file turns out to be gone, or to be something else, goes too
;  (node_kill), and who still has its handle is told that it is stale.  A node's number is the file's
;  number in IRIX (its inode), and it is the place in a folder that a listing goes on from
;  (list_read), so files can come and go while one is read.
;
;  Names.  if_stored and if_shown (host/irixfile.asm) say what a name is on the other side.  Windows
;  takes makefile and Makefile for the same and IRIX doesn't, so what Windows finds is compared letter
;  by letter (resolve).  If it is another file, the one that IRIX means has the marked form of
;  its name, or will get it.
;
;  Dates.  The guest's clock is in 1999 (sys/ds1216.asm "The year"), the files' dates are not.  IRIX
;  says its time in every question, so the difference is known, and it is taken off every date after
;  the guest's present (sh_date): what was written last on either side is also the newest in IRIX,
;  and make works.  Dates from before that are IRIX's own and stay.  A date that IRIX sets goes the
;  other way (date_set).
;
;  Permissions.  Windows decides, for the user who runs B2R, whoever asks in IRIX: so every user
;  sees himself as the owner, and the same letters for owner, group and others.  w is Windows'
;  read-only attribute, x is whether it looks like a program (if_exec); if IRIX says otherwise, its
;  word is kept in an extended attribute of the file, $LXMOD, where WSL has it too.  Of a mode that
;  IRIX sets only the owner's letters count.
;
;  Links.  A link of Windows' to a file is that file; one to a folder isn't shown, because it can lead
;  in a circle.  IRIX's symbolic links are WSL's on Windows, whose programs can't follow them, but see
;  them and can copy and delete them.
;
;  Open files.  NFS has no open and no close.  A file stays open for a moment after it was read or
;  written (files), which saves the opening for every 8 KB of a long one.  No longer than that: while
;  a file is open, Windows lets no other program put a new one in its place, which is how many editors
;  save.
;
;  Looking ahead.  The first time that a new file is opened to be read takes 2 to 5 ms, whatever its
;  size (INFERRED: Windows' virus scanner looks at it first; measured 2026-12-15).  IRIX asks for one
;  file after another, and to say whether it is a program it has to be opened: a tree with thousands
;  of files went by at 300 a second.  But Windows does several at once.  So while openings are slow,
;  a few threads open the files that come next in the folder, and close them again (ahead).
;
;  What was dropped.  Files that a person drops on the window come to IRIX in a folder of their own,
;  /host/.dropN (stage_new, stage_add), from which its desktop takes them to the place they were dropped
;  on (host/drop.asm).  Their bytes are Windows', read when IRIX reads them.  The desktop moves them,
;  because only then does it open a file with the program whose icon it was dropped on.  To IRIX they
;  are on another disk than everything else (DISK_DROP), so what it does is copy a file and then remove
;  it.  So from there everything can be removed, and nothing is: it has a mark (nd_t.gone), IRIX doesn't
;  find it any more, and Windows hears nothing of it.  Anything else that would change something is
;  refused, as in a folder that IRIX may only read.  The folder stays for the run, since a program may
;  have a file of it open for as long as it likes.
;
;  Somebody else has it.  Windows doesn't rename a folder while anything in it is open, whoever has it,
;  and a file may be open so that no one else can write, rename or delete it.  Mostly that is over in
;  a moment, as with the files that are looked at ahead, so IRIX's question waits a little (again).
;
;  Who runs what.  All of it is the server's one thread, with share_lock taken for each question; the
;  control thread takes it to share a folder or to stop that, a drop's thread to put things into its
;  folder, and the main thread tries to, for the log (share_tick).  The threads that look ahead know
;  only paths, and have no part in anything else.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "share.inc"
%include "osutil.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global share_init, share_add, share_drop, share_tick, share_enter, share_leave, share_idle
global g_shares_ptr
global sh_find, sh_handle, sh_asker, sh_date, sh_stat, sh_lookup, sh_read, sh_write, sh_setattr
global sh_create, sh_mkdir, sh_remove, sh_rename, sh_link, sh_symlink, sh_readlink, sh_statfs
global sh_dir, sh_next, sh_mount, g_st, g_asker, g_mounted, g_slow
global stage_new, stage_add, stage_seen

extern if_path, if_stored, if_shown, if_exec, if_apart, if_name ; (host/irixfile.asm)
extern if_to_utf8, if_from_utf8
extern os_reserve, os_grow, os_thread             ; (sys/osutil.asm)
extern log_str, log_nl                            ; (sys/log.asm)
extern log_wide                                   ; (host/media.asm)
extern AcquireSRWLockExclusive, TryAcquireSRWLockExclusive, ReleaseSRWLockExclusive
extern CreateFileW, CloseHandle, ReadFile, WriteFile, GetLastError, SetLastError
extern GetFileInformationByHandleEx
extern SetFileInformationByHandle, GetFileAttributesW, SetFileAttributesW, FindFirstFileExW
extern FindNextFileW, FindClose, CreateDirectoryW, RemoveDirectoryW, CreateHardLinkW, MoveFileExW
extern DeviceIoControl, GetDiskFreeSpaceExW, GetSystemTimePreciseAsFileTime, GetTickCount64
extern CompareStringOrdinal, GetFinalPathNameByHandleW
extern GetVolumeInformationByHandleW
extern NtQueryEaFile, NtSetEaFile
extern CreateSemaphoreA, ReleaseSemaphore, WaitForSingleObject, Sleep

NODES         equ 1 << 23                         ; the most files that IRIX can have seen in a run
HASHES        equ 1 << 18
FILES         equ 32                              ; files open at once,
FILE_MS       equ 60                              ;   each for so long after its last use
LOOK_MS       equ 30                              ;   (which is looked at so often)
LISTS         equ 8                               ; folders whose listing is kept
AHEADN        equ 8                               ; threads that look ahead,
AHEAD_FAR     equ 64                              ;   so many files,
AHEADS        equ 128                             ;   which wait here (a power of 2),
AHEAD_MS      equ 1000                            ;   for so long after something was slow
DROPS         equ 1 << 20                         ; the most things dropped in a run, and their folders
PIECES        equ 4 << 30                         ; the addresses their names and paths have
TRIES         equ 8                               ; how often again tries: 0.26 s in all, or 0.33
MAGIC         equ 0x65736e69                      ; "inse"

EPOCH         equ 116444736000000000              ; 1970 as a FILETIME
SECOND        equ 10000000                        ; its units
DAY           equ 86400 * SECOND

; nd_t.exec
X_YES         equ 1                               ; it can be run
X_SET         equ 2                               ; ... because IRIX said so, or said not
X_KNOWN       equ 0x80                            ; that is right, if .when and .bytes are
X_AHEAD       equ 0x40                            ; it isn't known, but looked at ahead

; nd_t.share of what isn't in a shared folder (the others: a place in g_shares, so below 0x80)
DR_FOLDER     equ 0xfe                            ; a drop's folder, and
DR_THING      equ 0xff                            ;   something in it, as it was dropped
SEEN_FOUND    equ 1                               ; IRIX has looked for that, and found it
SEEN_USED     equ 2                               ; ... has taken something of it, or read further than
START_MAX     equ 0x10000                         ;   this in a file: the start may only tell its kind

; Windows'
READ_ATTR     equ 0x0080                          ; FILE_READ_ATTRIBUTES and so on
WRITE_ATTR    equ 0x0100
READ_EA       equ 0x0008
WRITE_EA      equ 0x0010
READ_DATA     equ 0x0001
DELETE        equ 0x00010000
GENERIC_READ  equ 0x80000000
GENERIC_WRITE equ 0x40000000
SHARE_ALL     equ 7
CREATE_NEW    equ 1
OPEN_EXISTING equ 3
F_BACKUP      equ 0x02000000                      ; folders too
F_LINK        equ 0x00200000                      ; a link itself, not where it leads
ATTR_RO       equ 0x0001
ATTR_DIR      equ 0x0010
ATTR_NORMAL   equ 0x0080
ATTR_LINK     equ 0x0400                          ; (a reparse point)
ATTR_SET      equ 0x31a7                          ; those that can be set
ATTR_AWAY     equ 0x00441000                      ; its bytes aren't here: OFFLINE, RECALL_ON_OPEN,
                                                  ;   RECALL_ON_DATA_ACCESS
TAG_LXLINK    equ 0xa000001d                      ; WSL's symbolic link
TAG_SOCKET    equ 0x80000023                      ; WSL's sockets, pipes and devices: to + 3
TAG_OTHER     equ 29                              ; the bit of a tag whose link leads somewhere else
INFO_BASIC    equ 0                               ; FILE_INFO_BY_HANDLE_CLASS
INFO_STANDARD equ 1
INFO_DISPOSE  equ 4
INFO_END      equ 6
INFO_TAG      equ 9
INFO_DISPOSE2 equ 21
INFO_RENAME2  equ 22
FSCTL_SET_LINK equ 0x900a4
FSCTL_GET_LINK equ 0x900a8
ERR_NOFILE    equ 2
ERR_NOPATH    equ 3
ERR_ACCESS    equ 5
ERR_SHARED    equ 32                              ; somebody has it open, and doesn't let others
ERR_EOF       equ 38
ERR_EXISTS    equ 80
ERR_PARAM     equ 87
ERR_FILLED    equ 145                             ; the folder isn't empty
ERR_THERE     equ 183
ERR_NOTDIR    equ 267

; a file that IRIX has seen.  64 bytes; its number is its place in nodes, from 1
struc nd_t
  .name:      resq 1                              ; its name on Windows, UTF-16, a piece; 0: a
                                                  ;   shared folder itself, what was dropped, a
                                                  ;   drop's folder, and the top, /host
  .when:      resq 1                              ; .exec is right for what was last changed then,
  .bytes:     resq 1                              ;   and has so many bytes.  (A folder in a drop:
                                                  ;   .when something was last taken out of it)
  .gen:       resd 1                              ; goes up when the number is another file's
  .parent:    resd 1                              ; the folder it is in
  .child:     resd 1                              ; the first that is in it (a folder)
  .next:      resd 1                              ; the next in the same folder (or the next that is
  .prev:      resd 1                              ;   free), and the one before
  .chain:     resd 1                              ; the next with the same hash
  .said:      resd 1                              ; x_said when .exec was looked up
  .units:     resw 1                              ; its name's
  .share:     resb 1                              ; a shared folder's place in g_shares, or DR_*
  .kind:      resb 1                              ; NF_*; 0: free
  .exec:      resb 1                              ; X_*
  .open:      resb 1                              ; its place in files, + 1; 0: it isn't open
  .gone:      resb 1                              ; 1: it has been taken out of a drop
  .seen:      resb 1                              ; SEEN_*: something dropped, what IRIX did with it
  .item:      resd 1                              ; with DR_*: its place in drops
  alignb 64
endstruc

struc of_t
  .handle:    resq 1
  .used:      resq 1                              ; ms, when last
  .node:      resd 1                              ; whose it is (0: free)
  .write:     resd 1                              ; 1: it can be written
  alignb 32
endstruc

; what was in a folder when its listing was last begun: the numbers, going up
struc ls_t
  .ar:        resb ar_t_size
  .node:      resd 1
  .gen:       resd 1
  .n:         resd 1
  .used:      resd 1                              ; (list_clock then)
endstruc

; a file to be opened ahead
struc ah_t
  .full:      resd 1                              ; 1: until that is done
  .path:      resb 1020
endstruc

; a node's number in a register becomes its place, and back
%macro AT 1
  shl %1, 6
  add %1, [nd_base]
%endmacro
%macro NUM 1
  sub %1, [nd_base]
  shr %1, 6
%endmacro

section .rdata
align 2
; Windows' errors in NFS's words (the rest: NE_IO)
errors:       dw ERR_NOFILE, NE_NOENT, ERR_NOPATH, NE_NOENT, ERR_ACCESS, NE_ACCES, 15, NE_NOENT
              dw 17, NE_XDEV, 19, NE_ROFS, 32, NE_ACCES, 33, NE_ACCES, 39, NE_NOSPC
              dw ERR_EXISTS, NE_EXIST, 112, NE_NOSPC, 123, NE_NOENT, 145, NE_NOTEMPTY
              dw ERR_THERE, NE_EXIST, 206, NE_LONG, 223, NE_FBIG, ERR_NOTDIR, NE_NOTDIR
              dw 1142, NE_MLINK, 1295, NE_DQUOT, 1314, NE_PERM, 1920, NE_ACCES, 0

align 4, db 0
ea_ask:       dd 0                                ; a FILE_GET_EA_INFORMATION
              db 6, "$LXMOD", 0
ea_ask_n      equ $ - ea_ask

s_head:       db "b2r: shared folder: /host/", 0
s_is:         db " is ", 0
s_ro:         db " (read only)", 0
s_was:        db ": not any more", 0
s_mounted:    db "b2r: shared folders: IRIX has mounted them", 0
align 2
w_nowhere:    dw __?utf16le?__("\\?\<>"), 0        ; a path that no file can have
W_NOWHERE     equ ($ - w_nowhere) / 2 - 1

section .data
align 4
g_slow:       dd 5000                             ; an opening is slow that takes longer: 0.5 ms, in
                                                  ; FILETIME's units (0: every one is, for the test)

section .bss
alignb 64
nodes:        resb ar_t_size
nd_base:      resq 1                              ; (nodes' .base)
nd_free:      resd 1                              ; the first free node (0: none: take a new one)
run:          resd 1                              ; this run's number: in every handle
share_lock:   resq 1
top_date:     resq 1                              ; when /host last changed: a FILETIME
lag:          resq 1                              ; the host's clock - the guest's: FILETIME's units
lag_from:     resq 1                              ; dates up to here are IRIX's own
lag_known:    resd 1
lag_big:      resd 1                              ; 1: it is years
stamp:        resd 1                              ; who asks: his clock,
g_asker:      resd 2                              ;   user and group
x_said:       resd 1                              ; counts up when IRIX says whether a file can be run
                                                  ;   (it may have other names, so other nodes)
win_err:      resd 1                              ; what Windows last had against something
news:         resd 1                              ; 1: something for the log
g_mounted:    resd 1                              ; 1: IRIX has mounted /host; 2: the log says so
list_clock:   resd 1
it_n:         resd 1                              ; sh_dir's listing: how many, and the next one
it_at:        resd 1
it_dir:       resq 1                              ;   the folder,
it_list:      resq 1                              ;   its numbers,
it_first:     resd 1                              ;   "." and ".." before them: 0, 1; 2: past those
looked:       resq 1                              ; ms: when share_idle last looked
slow_at:      resq 1                              ; ms: when an opening was last slow
ah_ready:     resq 1                              ; a semaphore: as many as wait in aheads
ah_head:      resd 1                              ; where the next one goes there
ah_tail:      resd 1                              ; the one whose turn it is
ah_none:      resd 1                              ; those before this one aren't opened any more
alignb 16
g_st:         resb st_t_size
alignb 64
g_shares_ptr: array SHARES * sh_t_size
drops:        resb ar_t_size                      ; an sh_t for each thing dropped, and each drop
drop_n:       resd 1                              ; the last drop's number
alignb 8
pieces:       resb ar_t_size                      ; names and paths (piece_new)
spare:        resq 20                             ; ... each size's first free one, by the size's
                                                  ;   power of two; it has where the next one is
alignb 64
files:        resb FILES * of_t_size
lists:        resb LISTS * ls_t_size
aheads_ptr:   array AHEADS * ah_t_size

; resolve's
res_found:    resd 1                              ; 1: it is there
res_units:    resd 1                              ; its name on Windows, or the one it would get
res_name:     resq 1
res_other:    resw 264                            ; the name of the other file that has the plain one
res_taken:    resd 1                              ; 1: there is one
res_plain:    resw 264
res_mark:     resw 264

alignb 16
ov:           resb 32                             ; an OVERLAPPED: where to read and write
iosb:         resq 2
found:        resb 592                            ; a WIN32_FIND_DATAW
path1_ptr:    array IF_PATH
path2_ptr:    array IF_PATH
renaming_ptr: array 24 + IF_PATH                  ; a FILE_RENAME_INFO
reparse_ptr:  array 16384                         ; a REPARSE_DATA_BUFFER
hash_ptr:     array HASHES * 4

section .text

; ── Windows' errors ─────────────────────────────────────────────────────────────────────────────

; eax = failed(): Windows' last error, in NFS's words, and in win_err.  eax = wrong(ecx = an error):
; that one.  Clobbers the volatile registers
failed:
  sub rsp, 40
  call GetLastError
  mov [win_err], eax
  mov ecx, eax
  add rsp, 40
wrong:
  lea rdx, [errors]
.next:
  movzx eax, word [rdx]
  test eax, eax
  jz .io
  add rdx, 4
  cmp eax, ecx
  jne .next
  movzx eax, word [rdx - 2]
  ret
.io:
  mov eax, NE_IO
  ret

; rax = open(rcx = a path, edx = what for, r8d = F_*): its handle, or -1
open:
  sub rsp, 72
  mov [rsp + 40], r8
  mov r8d, SHARE_ALL
  xor r9d, r9d
  mov dword [rsp + 32], OPEN_EXISTING
  mov [rsp + 48], r9
  call CreateFileW
  add rsp, 72
  ret

; carry = again(ecx = how often it has been tried already to do something that Windows refused because
; somebody else has a file open): set: a little time has gone by, and it is worth another try; clear:
; that was often enough.  Clobbers the volatile registers
again:
  cmp ecx, TRIES
  jae .no                                         ; (1, 2, 4, ... 128 ms: Windows' own ticks make the
  sub rsp, 40                                     ; first ones longer)
  mov eax, 1
  shl eax, cl
  mov ecx, eax
  call Sleep
  add rsp, 40
  stc
  ret
.no:
  clc
  ret

; rax = now(): the host's present, a FILETIME
now:
  sub rsp, 40
  lea rcx, [rsp + 32]
  call GetSystemTimePreciseAsFileTime
  mov rax, [rsp + 32]
  add rsp, 40
  ret

; ── names and paths ─────────────────────────────────────────────────────────────────────────────
; Each is a piece of `pieces`, which grows: a power of two in size, 16 bytes at least, and which one
; in front of it.  A piece given back is the next of its size.

; rax = piece_new(ecx = bytes, up to 256 KiB): 0: there is no memory
piece_new:
  push rbx
  sub rsp, 32
  add ecx, 8 - 1
  or ecx, 16 - 1
  bsr ebx, ecx
  inc ebx                                         ; ebx = its power of two
  lea rdx, [spare]
  mov rax, [rdx + rbx*8]
  test rax, rax
  jz .grow
  mov rcx, [rax]                                  ; (the next one)
  mov [rdx + rbx*8], rcx
  jmp .out
.grow:
  xor edx, edx
  bts edx, ebx
  lea rcx, [pieces]
  call os_grow
  test rax, rax
  jz .out
  mov [rax], rbx
  add rax, 8
.out:
  BACK 32, rbx

; piece_free(rcx = a piece, or 0)
piece_free:
  test rcx, rcx
  jz .out
  mov rax, [rcx - 8]
  lea rdx, [spare]
  mov r8, [rdx + rax*8]
  mov [rcx], r8
  mov [rdx + rax*8], rcx
.out:
  ret

; ── nodes ───────────────────────────────────────────────────────────────────────────────────────

; eax = hashed(rcx = a folder's node, rdx = a name on Windows, r8d = its units): its place in hash.
; Clobbers r9
hashed:
  mov rax, rcx
  NUM rax
  xor r9d, r9d
.unit:
  cmp r9d, r8d
  jae .end
  crc32 eax, word [rdx + r9*2]
  inc r9d
  jmp .unit
.end:
  and eax, HASHES - 1
  ret

; rax = node_find(rcx = a folder's node, rdx = a name on Windows, r8d = its units): its node; 0: IRIX
; hasn't seen it
node_find:
  push rsi
  push rdi
  push rbx
  mov rbx, rdx
  call hashed
  mov r9, [hash_ptr]
  mov eax, [r9 + rax*4]
  NUM rcx
  mov r10, rcx                                    ; the folder's number
.next:
  test eax, eax
  jz .out
  AT rax
  cmp [rax + nd_t.parent], r10d
  jne .chain
  cmp [rax + nd_t.units], r8w
  jne .chain
  mov rsi, rbx
  mov rdi, [rax + nd_t.name]
  test rdi, rdi
  jz .chain
  mov ecx, r8d
  repe cmpsw
  je .out
.chain:
  mov eax, [rax + nd_t.chain]
  jmp .next
.out:
  pop rbx
  pop rdi
  pop rsi
  ret

; node_link(rcx = a node with its name, rdx = the folder it is in from now on).  node_unlink(rcx = a
; node): out of there, and out of hash
node_link:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rcx, rdx
  mov r10, rdx
  NUM r10
  mov r11, rbx
  NUM r11
  mov [rbx + nd_t.parent], r10d
  mov eax, [rdx + nd_t.child]
  mov [rbx + nd_t.next], eax
  and dword [rbx + nd_t.prev], 0
  mov [rdx + nd_t.child], r11d
  test eax, eax
  jz .first
  AT rax
  mov [rax + nd_t.prev], r11d
.first:
  mov rdx, [rbx + nd_t.name]
  test rdx, rdx
  jz .out
  movzx r8d, word [rbx + nd_t.units]
  call hashed
  mov rdx, [hash_ptr]
  mov ecx, [rdx + rax*4]
  mov [rbx + nd_t.chain], ecx
  mov [rdx + rax*4], r11d
.out:
  BACK 32, rbx

node_unlink:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, [rbx + nd_t.parent]
  AT rsi
  mov eax, [rbx + nd_t.next]
  mov ecx, [rbx + nd_t.prev]
  test eax, eax
  jz .last
  mov rdx, rax
  AT rdx
  mov [rdx + nd_t.prev], ecx
.last:
  test ecx, ecx
  jz .first
  AT rcx
  mov [rcx + nd_t.next], eax
  jmp .chained
.first:
  mov [rsi + nd_t.child], eax
.chained:
  mov rdx, [rbx + nd_t.name]
  test rdx, rdx
  jz .out
  mov rcx, rsi
  movzx r8d, word [rbx + nd_t.units]
  call hashed
  mov rdx, [hash_ptr]
  lea rdx, [rdx + rax*4]                          ; who says where it is
  mov r11, rbx
  NUM r11
.look:
  mov eax, [rdx]
  test eax, eax
  jz .out                                         ; (it always is there)
  cmp eax, r11d
  je .here
  AT rax
  lea rdx, [rax + nd_t.chain]
  jmp .look
.here:
  mov eax, [rbx + nd_t.chain]
  mov [rdx], eax
.out:
  BACK 40, rbx, rsi

; eax = node_name(rcx = a node, rdx = a name on Windows, r8d = its units, 0: none): 1: it has it; 0:
; no memory, and the node is as it was.  (node_link comes after it, node_unlink before)
node_name:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  xor eax, eax
  test r8d, r8d
  jz .have
  lea ecx, [r8 + r8]
  call piece_new
  test rax, rax
  jz .out
.have:
  xchg rax, [rbx + nd_t.name]
  mov rcx, rax
  call piece_free
  mov [rbx + nd_t.units], di
  mov ecx, edi
  mov rdi, [rbx + nd_t.name]
  rep movsw
  mov eax, 1
.out:
  BACK 32, rbx, rsi, rdi

; rax = node_new(rcx = the folder it is in, rdx = its name on Windows, r8d = the name's units, r9d =
; NF_*): 0: there is no memory, or there are too many
node_new:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r13d, r9d
  mov eax, [nd_free]
  test eax, eax
  jz .grow
  AT rax
  mov rbx, rax
  mov eax, [rbx + nd_t.next]
  mov [nd_free], eax
  jmp .have
.grow:
  lea rcx, [nodes]
  mov edx, nd_t_size
  call os_grow                                    ; (zeros)
  test rax, rax
  jz .out
  mov rbx, rax
.have:
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  call node_name
  test eax, eax
  jz .nomem
  mov [rbx + nd_t.kind], r13b
  xor eax, eax
  mov [rbx + nd_t.child], eax
  mov [rbx + nd_t.when], rax
  mov [rbx + nd_t.share], al
  mov [rbx + nd_t.exec], al
  mov [rbx + nd_t.open], al
  mov [rbx + nd_t.gone], al
  mov [rbx + nd_t.seen], al
  mov rcx, rbx
  mov rdx, r12
  call node_link
  mov rax, rbx
  jmp .out
.nomem:
  mov eax, [nd_free]
  mov [rbx + nd_t.next], eax
  mov rax, rbx
  NUM rax
  mov [nd_free], eax
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi, r12, r13

; node_kill(rcx = a node): the file is gone, and what was in it with it: their handles mean nothing
; from now on
node_kill:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rdi, rcx
  mov rbx, rcx
.down:
  mov eax, [rbx + nd_t.child]
  test eax, eax
  jz .one
  AT rax
  mov rbx, rax
  jmp .down
.one:
  mov esi, [rbx + nd_t.parent]
  AT rsi
  mov rcx, rbx
  call file_shut
  mov rcx, rbx
  call node_unlink
  mov rcx, rbx
  xor edx, edx
  xor r8d, r8d
  call node_name
  inc dword [rbx + nd_t.gen]
  mov byte [rbx + nd_t.kind], 0
  mov eax, [nd_free]
  mov [rbx + nd_t.next], eax
  mov rax, rbx
  NUM rax
  mov [nd_free], eax
  cmp rbx, rdi
  je .out
  mov rbx, rsi
  jmp .down
.out:
  BACK 32, rbx, rsi, rdi

; rax = node_of(rcx = a folder's node, rdx = a name that is in it on Windows, r8d = its units, r9d =
; NF_*): its node, a new one if need be; 0: no room for one
node_of:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12d, r9d
  call node_find
  test rax, rax
  jz .new
  cmp [rax + nd_t.kind], r12b
  je .out
  mov rcx, rax                                    ; (another one by that name now)
  call node_kill
.new:
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  mov r9d, r12d
  call node_new
.out:
  BACK 40, rbx, rsi, rdi, r12

; ── paths ───────────────────────────────────────────────────────────────────────────────────────

; rax = path_of(rcx = a node that isn't the top, rdx = room for IF_PATH bytes): its path on Windows,
; with a 0 after it, and rdx = where that is (there is room for "\", a name and a 0); 0: it is too
; long
path_of:
  push rbx
  push rsi
  push rdi
  mov rbx, rcx
  mov r9, rdx
  lea rdx, [rdx + IF_UNITS * 2]
  mov word [rdx], 0
  mov r8, rdx                                     ; it is made from its end
.up:
  mov rsi, [rbx + nd_t.name]
  test rsi, rsi
  jz .share
  movzx ecx, word [rbx + nd_t.units]
  lea eax, [rcx*2 + 2]
  sub r8, rax
  cmp r8, r9
  jb .long
  mov word [r8], '\'
  lea rdi, [r8 + 2]
  rep movsw
  mov eax, [rbx + nd_t.parent]
  AT rax
  mov rbx, rax
  jmp .up
.share:
  mov rcx, rbx
  call share_of
  mov rsi, rax
  mov ecx, [rsi + sh_t.units]
  mov rsi, [rsi + sh_t.path]
  lea eax, [rcx*2]
  sub r8, rax
  cmp r8, r9
  jb .long
  mov rdi, r8
  rep movsw
  mov rax, r8
.out:
  pop rdi
  pop rsi
  pop rbx
  ret
.long:
  xor eax, eax
  jmp .out

; rax = share_of(rcx = a node that isn't the top): the shared folder it is in, or what was dropped
; that it is or is in, or the drop's folder that it is.  Clobbers rcx
share_of:
  cmp qword [rcx + nd_t.name], 0
  je .this
  mov ecx, [rcx + nd_t.parent]
  AT rcx
  jmp share_of
.this:
  movzx eax, byte [rcx + nd_t.share]
  cmp eax, DR_FOLDER
  jae .drop
  imul eax, eax, sh_t_size
  mov rcx, [g_shares_ptr]
  add rax, rcx
  ret
.drop:
  mov eax, [rcx + nd_t.item]
  imul rax, rax, sh_t_size
  add rax, [drops + ar_t.base]
  ret

; carry = dropped(rcx = a node): set: it was dropped, or is in something that was, or is a drop's
; folder.  Clobbers rax, rcx
dropped:
  cmp dword [rcx + nd_t.parent], 0
  je .no
  call share_of
  cmp dword [rax + sh_t.ro], RO_DROP
  je .yes
.no:
  clc
  ret
.yes:
  stc
  ret

; used(rcx = a node): IRIX has begun with it, or has taken it out of a drop: what was dropped says so
; (stage_seen).
; Clobbers rax, rcx
used:
  cmp dword [drop_n], 0
  je .ret
  call dropped
  jnc .ret
  mov ecx, [rax + sh_t.node]
  AT rcx
  or byte [rcx + nd_t.seen], SEEN_USED
.ret:
  ret

; ZF = itself(rbx = a node): it is a shared folder itself, whose drive may be there again later.
; (What was dropped is gone like any file)
itself:
  cmp qword [rbx + nd_t.name], 0
  jne .ret
  test byte [rbx + nd_t.share], 0x80              ; (DR_*)
.ret:
  ret

; rax = path_open(rcx = a node, rdx = room): the same for opening it: what may be a whole drive, with a
; "\" at its end
path_open:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call path_of
  test rax, rax
  jz .out
  cmp qword [rbx + nd_t.name], 0
  jne .out
  cmp byte [rbx + nd_t.kind], NF_DIR              ; (a file can have been dropped)
  jne .out
  mov dword [rdx], '\'
.out:
  BACK 32, rbx

; rax = path_in(rcx = a folder's node, rdx = room, r8 = a name on Windows, r9d = its units): the path
; of that in it; 0: it is too long
path_in:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, r8
  mov [rsp + 32], r9
  call path_of
  test rax, rax
  jz .out
  mov word [rdx], '\'
  lea rdi, [rdx + 2]
  mov ecx, [rsp + 32]
  rep movsw
  mov word [rdi], 0
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; ── open files ──────────────────────────────────────────────────────────────────────────────────

; file_shut(rcx = a node): its file isn't open any more, if it was
file_shut:
  movzx eax, byte [rcx + nd_t.open]
  test eax, eax
  jnz .go
  ret
.go:
  sub rsp, 40
  mov byte [rcx + nd_t.open], 0
  dec eax
  imul eax, eax, of_t_size
  lea rdx, [files]
  mov dword [rdx + rax + of_t.node], 0
  mov rcx, [rdx + rax + of_t.handle]
  call CloseHandle
  add rsp, 40
  ret

; files_shut(ecx = ms): those that nobody has used for so long are closed; eax = how many stay open
files_shut:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov r12d, ecx
  call GetTickCount64
  mov rsi, rax
  lea rbx, [files]
  xor edi, edi
.file:
  mov ecx, [rbx + of_t.node]
  test ecx, ecx
  jz .next
  mov rax, rsi
  sub rax, [rbx + of_t.used]
  cmp rax, r12
  jb .stays
  AT rcx
  call file_shut
  jmp .next
.stays:
  inc edi
.next:
  add rbx, of_t_size
  lea rax, [files + FILES * of_t_size]
  cmp rbx, rax
  jb .file
  mov eax, edi
  BACK 40, rbx, rsi, rdi, r12

; file_keep(rcx = a file's node, rdx = its handle, r8d = 1: it can be written): it stays open for a
; while, instead of the one that nobody has used for the longest, if need be
file_keep:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  mov r12d, r8d
  lea rax, [files]
  mov rdi, rax                                    ; the best place so far
  mov ecx, FILES
.place:
  cmp dword [rax + of_t.node], 0
  je .free
  mov rdx, [rax + of_t.used]
  cmp rdx, [rdi + of_t.used]
  cmovb rdi, rax
  add rax, of_t_size
  dec ecx
  jnz .place
  mov ecx, [rdi + of_t.node]
  AT rcx
  call file_shut
  jmp .take
.free:
  mov rdi, rax
.take:
  mov [rdi + of_t.handle], rsi
  mov [rdi + of_t.write], r12d
  mov rax, rbx
  NUM rax
  mov [rdi + of_t.node], eax
  call GetTickCount64
  mov [rdi + of_t.used], rax
  lea rax, [files]
  mov rcx, rdi
  sub rcx, rax
  shr ecx, 5                                      ; (an of_t is 32 bytes)
  inc ecx
  mov [rbx + nd_t.open], cl
  BACK 40, rbx, rsi, rdi, r12

; rax = file_open(rcx = a file's node, edx = 1: to write to it): its handle, which stays open for a
; while; or -1, and win_err says why
file_open:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  movzx eax, byte [rbx + nd_t.open]
  test eax, eax
  jz .new
  dec eax
  shl eax, 5
  lea rdi, [files]
  add rdi, rax
  cmp [rdi + of_t.write], esi
  jae .have
  call file_shut                                  ; (open for reading only)
.new:
  mov rcx, rbx
  mov rdx, [path1_ptr]
  call path_of
  test rax, rax
  jz .long
  mov r13, rax
  xor r12d, r12d
.try:
  call .open
  cmp rax, -1
  jne .opened
  call GetLastError
  mov [win_err], eax
  test esi, esi
  jz .fail
  cmp eax, ERR_ACCESS
  je .readonly
  cmp eax, ERR_SHARED                             ; a program on Windows reads it
  jne .fail
  mov ecx, r12d
  inc r12d
  call again
  jc .try
  jmp .fail
.readonly:
  ; Read-only on Windows?  IRIX looks at a file's permissions when a program opens it, and what is
  ; open stays writable (a program may even create a file that way).  So what comes here is right, and
  ; the attribute is only in the way
  mov rcx, r13
  call GetFileAttributesW
  mov r12d, eax
  cmp eax, -1
  je .fail
  test eax, ATTR_RO
  jz .fail
  mov rcx, r13
  mov edx, r12d
  and edx, ~ATTR_RO
  mov eax, ATTR_NORMAL
  cmovz edx, eax
  call SetFileAttributesW
  test eax, eax
  jz .fail
  call .open
  mov rdi, rax
  mov rcx, r13
  mov edx, r12d
  call SetFileAttributesW
  mov rax, rdi
  cmp rax, -1
  je .fail
.opened:
  mov rdi, rax
  mov rcx, rbx
  mov rdx, rax
  mov r8d, esi
  call file_keep
  mov rax, rdi
  jmp .out
.have:
  call GetTickCount64
  mov [rdi + of_t.used], rax
  mov rax, [rdi + of_t.handle]
.out:
  BACK 32, rbx, rsi, rdi, r12, r13
.long:
  mov dword [win_err], 206
.fail:
  mov rax, -1
  jmp .out

.open:
  mov rcx, r13
  mov edx, GENERIC_READ
  mov eax, GENERIC_READ | GENERIC_WRITE
  test esi, esi
  cmovnz edx, eax
  xor r8d, r8d
  jmp open

; ── dates ───────────────────────────────────────────────────────────────────────────────────────

; sh_asker(ecx = the guest's clock, seconds since 1970, edx = a user, r8d = his group): who asks from
; now on.  The first one's clock says how far the guest is behind; a later one's that is a day or more
; off (IRIX's clock has been set) says it again
sh_asker:
  push rbx
  sub rsp, 32
  mov [stamp], ecx
  mov [g_asker], edx
  mov [g_asker + 4], r8d
  movsxd rbx, ecx
  imul rbx, rbx, SECOND
  mov rax, EPOCH
  add rbx, rax                                    ; the guest's present
  call now
  mov rcx, rax
  sub rcx, rbx                                    ; the host's ahead of it
  cmp dword [lag_known], 0
  je .set
  mov rax, rcx
  sub rax, [lag]
  mov rdx, rax
  neg rdx
  cmovs rdx, rax
  mov rax, DAY
  cmp rdx, rax
  jb .out
.set:
  mov dword [lag_known], 1
  ; IRIX's clock starts at the host's time of day, so the difference is whole days, and the seconds
  ; of dates stay what they are: what is within 3 s of a minute is that minute
  mov rax, rcx
  add rax, 3 * SECOND
  mov r8, 60 * SECOND
  cqo
  idiv r8
  mov rdx, rax
  imul rdx, r8                                    ; the minute before or at that
  mov rax, rcx
  sub rax, rdx
  mov r8, rax
  neg r8
  cmovs r8, rax
  cmp r8, 3 * SECOND
  cmovb rcx, rdx
  mov [lag], rcx
  mov rax, 730 * DAY
  xor edx, edx
  cmp rcx, rax
  setg dl
  mov [lag_big], edx
  mov rax, DAY
  add rbx, rax                                    ; (a day for what isn't quite the same clock)
  mov [lag_from], rbx
.out:
  BACK 32, rbx

; eax = sh_date(rcx = a FILETIME): the date as IRIX sees it: seconds since 1970, and edx =
; microseconds
sh_date:
  mov rax, rcx
  cmp dword [lag_big], 0
  je .move
  cmp rax, [lag_from]
  jle .moved
.move:
  sub rax, [lag]
.moved:
  mov rcx, EPOCH
  sub rax, rcx
  jl .first
  xor edx, edx
  mov ecx, SECOND
  div rcx
  cmp rax, 0x7fffffff
  ja .last
  mov r8, rax
  mov eax, edx
  xor edx, edx
  mov ecx, 10
  div ecx
  mov edx, eax
  mov eax, r8d
  ret
.first:
  xor eax, eax
  xor edx, edx
  ret
.last:
  mov eax, 0x7fffffff
  xor edx, edx
  ret

; rax = date_set(ecx = seconds, edx = microseconds, as IRIX sets a date): the FILETIME for it; 0: it
; isn't to be set
date_set:
  cmp ecx, -1
  je .none
  cmp edx, SA_NOW
  je now
  mov eax, ecx                                    ; within 2 s of the question's own time it is the
  sub eax, [stamp]                                ; present: what is written now has Windows' date,
  add eax, 2                                      ; and the two clocks may be apart by a little
  cmp eax, 4
  jbe now
  movsxd rax, ecx
  imul rax, rax, SECOND
  imul edx, edx, 10
  movsxd rdx, edx
  add rax, rdx
  mov rdx, EPOCH
  add rax, rdx
  cmp dword [lag_big], 0
  je .move
  mov edx, [stamp]                                ; what is older than a year was so before B2R, and
  sub edx, 365 * 86400                            ; stays
  cmp ecx, edx
  jl .out
.move:
  add rax, [lag]
.out:
  ret
.none:
  xor eax, eax
  ret

; ── what a file is ──────────────────────────────────────────────────────────────────────────────

; eax = st_handle(rcx = a file's handle): 1: g_st has Windows' part of it; 0: win_err says why not
st_handle:
  push rbx
  push rdi
  sub rsp, 88                                     ; + 32: what Windows says
  mov rbx, rcx
  lea rdi, [g_st]
  mov edx, INFO_BASIC
  mov r9d, 40
  call .ask
  jz .out
  mov rax, [rsp + 32 + 16]                        ; its dates (some file systems have only the one)
  mov [rdi + st_t.mtime], rax
  mov rcx, [rsp + 32 + 8]
  test rcx, rcx
  cmovz rcx, rax
  mov [rdi + st_t.atime], rcx
  mov rcx, [rsp + 32 + 24]
  test rcx, rcx
  cmovz rcx, rax
  mov [rdi + st_t.ctime], rcx
  mov eax, [rsp + 32 + 32]
  mov [rdi + st_t.attr], eax
  mov edx, INFO_STANDARD
  mov r9d, 24
  call .ask
  jz .out
  mov rax, [rsp + 32 + 8]
  mov [rdi + st_t.size], rax
  mov eax, [rsp + 32 + 16]
  mov [rdi + st_t.links], eax
  and dword [rdi + st_t.tag], 0
  test dword [rdi + st_t.attr], ATTR_LINK
  jz .done
  mov edx, INFO_TAG
  mov r9d, 8
  call .ask
  jz .out
  mov eax, [rsp + 32 + 4]
  mov [rdi + st_t.tag], eax
.done:
  mov eax, 1
.out:
  add rsp, 88
  pop rdi
  pop rbx
  ret
.ask:                                             ; ZF: it can't be said
  sub rsp, 40
  mov rcx, rbx
  lea r8, [rsp + 48 + 32]
  call GetFileInformationByHandleEx
  test eax, eax
  jnz .asked
  call GetLastError
  mov [win_err], eax
  xor eax, eax
.asked:
  add rsp, 40
  test eax, eax
  ret

; eax = st_path(rcx = a path): 0: g_st has Windows' part of what is there; else Windows' error
st_path:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rsi, rcx
  mov r8d, F_BACKUP | F_LINK
  call .stat
  jz .closed
  mov eax, [g_st + st_t.tag]
  test eax, eax
  jz .ok
  cmp eax, TAG_LXLINK
  je .ok
  bt eax, TAG_OTHER
  jc .follow
  sub eax, TAG_SOCKET
  cmp eax, 3
  jbe .none
  jmp .plain                                      ; (a file in the cloud, a packed one: just a file)
.follow:
  mov r8d, F_BACKUP
  call .stat
  jz .none
  test dword [g_st + st_t.attr], ATTR_DIR
  jnz .none                                       ; a folder that is somewhere else
.plain:
  and dword [g_st + st_t.tag], 0
.ok:
  xor eax, eax
.out:
  BACK 48, rbx, rsi, rdi
.none:
  mov eax, ERR_NOFILE
  jmp .out

.closed:                                          ; it can't be opened even for that (a system's file):
  cmp edi, ERR_NOFILE                             ; its folder knows it too
  je .error
  cmp edi, ERR_NOPATH
  je .error
  mov rcx, rsi
  xor edx, edx
  call find
  cmp rax, -1
  je .error
  mov rcx, rax
  call FindClose
  lea rdx, [found]
  lea rcx, [g_st]
  mov eax, [rdx]
  mov [rcx + st_t.attr], eax
  mov r8d, [rdx + 36]
  test eax, ATTR_LINK
  jz .nolink
  bt r8d, TAG_OTHER
  jc .error
.nolink:
  and dword [rcx + st_t.tag], 0
  mov rax, [rdx + 12]
  mov [rcx + st_t.atime], rax
  mov rax, [rdx + 20]
  mov [rcx + st_t.mtime], rax
  mov [rcx + st_t.ctime], rax
  mov eax, [rdx + 28]
  shl rax, 32
  mov r8d, [rdx + 32]
  or rax, r8
  mov [rcx + st_t.size], rax
  mov dword [rcx + st_t.links], 1
  jmp .ok
.error:
  mov eax, edi
  jmp .out

.stat:                                            ; ZF: it isn't to be had, and edi says why
  sub rsp, 40
  mov rcx, rsi
  mov edx, READ_ATTR
  call open
  cmp rax, -1
  je .bad
  mov rbx, rax
  mov rcx, rax
  call st_handle
  mov [rsp + 32], eax
  mov edi, [win_err]
  mov rcx, rbx
  call CloseHandle
  mov eax, [rsp + 32]
  add rsp, 40
  test eax, eax
  ret
.bad:
  call GetLastError
  mov edi, eax
  add rsp, 40
  xor eax, eax
  ret

; rax = find(rcx = a path, or one with a * at its end, edx = 2 for that): what the folder says of it is
; in found: a handle for FindNextFileW and FindClose; -1: an error
find:
  sub rsp, 56
  mov [rsp + 40], rdx                             ; FIND_FIRST_EX_LARGE_FETCH, or none
  mov edx, 1                                      ; FindExInfoBasic: no short names
  lea r8, [found]
  xor r9d, r9d
  mov [rsp + 32], r9
  call FindFirstFileExW
  add rsp, 56
  ret

; eax = kind_now(): what g_st's is: NF_*
kind_now:
  mov eax, NF_LNK
  cmp dword [g_st + st_t.tag], TAG_LXLINK
  je .ret
  mov eax, NF_DIR
  test dword [g_st + st_t.attr], ATTR_DIR
  jnz .ret
  mov eax, NF_REG
.ret:
  ret

; eax = exec_of(rcx = a file's node, and g_st is the file's): X_YES: it can be run in IRIX; 0
exec_of:
  push rbx
  push rsi
  push rdi
  sub rsp, 96                                     ; + 80: its handle, if it was opened for this
  mov rbx, rcx
  movzx eax, byte [rbx + nd_t.exec]
  test eax, X_KNOWN
  jz .look
  mov rcx, [g_st + st_t.ctime]
  cmp rcx, [rbx + nd_t.when]
  jne .look
  mov ecx, [x_said]
  cmp ecx, [rbx + nd_t.said]
  jne .look
  mov rcx, [g_st + st_t.size]
  cmp rcx, [rbx + nd_t.bytes]
  je .out
.look:
  xor edi, edi
  test dword [g_st + st_t.attr], ATTR_AWAY        ; (reading it would fetch it from wherever it is)
  jnz .said
  or qword [rsp + 80], -1
  movzx eax, byte [rbx + nd_t.open]
  test eax, eax
  jz .open
  dec eax
  shl eax, 5
  lea rsi, [files]
  mov rsi, [rsi + rax + of_t.handle]
  jmp .read
.open:
  mov rcx, rbx
  mov rdx, [path1_ptr]
  call path_of
  test rax, rax
  jz .no
  mov rcx, rax
  mov edx, READ_DATA | READ_EA | READ_ATTR
  call open_timed
  cmp rax, -1
  je .no                                          ; (someone has it for himself: next time, maybe)
  mov rsi, rax
  mov [rsp + 80], rax
  mov ecx, [rbx + nd_t.parent]
  AT rcx
  mov rdx, rbx
  NUM rdx
  call ahead
.read:
  mov rcx, rsi
  call ea_read
  test eax, eax
  js .first
  mov edi, X_SET
  test eax, 0o100                                 ; (its owner's: who asks)
  jz .close
  mov edi, X_SET | X_YES
  jmp .close
.first:                                           ; nobody said: its first bytes do
  lea rax, [ov]
  mov qword [rax + 16], 0
  mov [rsp + 32], rax
  mov rcx, rsi
  lea rdx, [rsp + 48]
  mov r8d, 20
  lea r9, [rsp + 72]
  mov dword [r9], 0
  call ReadFile
  lea rcx, [rsp + 48]
  mov edx, [rsp + 72]
  call if_exec
  mov edi, eax
.close:
  mov rcx, [rsp + 80]
  cmp rcx, -1
  je .said
  call CloseHandle
.said:
  mov eax, edi
  or eax, X_KNOWN
  mov [rbx + nd_t.exec], al
  mov ecx, [x_said]
  mov [rbx + nd_t.said], ecx
  mov rcx, [g_st + st_t.ctime]
  mov [rbx + nd_t.when], rcx
  mov rcx, [g_st + st_t.size]
  mov [rbx + nd_t.bytes], rcx
.out:
  and eax, X_YES
  BACK 96, rbx, rsi, rdi
.no:
  xor eax, eax
  jmp .out

; rax = open_timed(rcx = a path, edx = what for): open, and slow_at if it takes long
open_timed:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  call now
  mov rbx, rax
  mov rcx, rsi
  mov edx, edi
  xor r8d, r8d
  call open
  mov rsi, rax
  mov rcx, rbx
  call slow_since
  mov rax, rsi
  BACK 32, rbx, rsi, rdi

; slow_since(rcx = when an opening began): it has ended now: was it slow?
slow_since:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call now
  sub rax, rbx
  mov ecx, [g_slow]
  cmp rax, rcx
  jb .out
  call GetTickCount64
  mov [slow_at], rax
.out:
  BACK 32, rbx

; ahead(rcx = a folder's node, edx = the number of a file in it, 0: none): IRIX goes through that
; folder, and is at that file.  If openings are slow now, those after it are opened ahead: as far as
; its listing is known, they haven't been looked at, and there is room
ahead:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  call GetTickCount64
  sub rax, [slow_at]
  cmp rax, AHEAD_MS
  ja .out
  mov rax, rbx
  NUM rax
  mov ecx, [rbx + nd_t.gen]
  lea rdi, [lists]
  mov edx, LISTS
.list:
  cmp [rdi + ls_t.node], eax
  jne .nextlist
  cmp [rdi + ls_t.gen], ecx
  je .known
.nextlist:
  add rdi, ls_t_size
  dec edx
  jnz .list
  jmp .out
.known:
  mov r12, [rdi + ls_t.ar + ar_t.base]
  mov r13d, [rdi + ls_t.n]
  xor ecx, ecx                                    ; the first whose number is above esi
  mov r8d, r13d
.half:
  cmp ecx, r8d
  jae .found
  lea eax, [rcx + r8]
  shr eax, 1
  cmp [r12 + rax*4], esi
  jbe .above
  mov r8d, eax
  jmp .half
.above:
  lea ecx, [rax + 1]
  jmp .half
.found:
  mov esi, ecx
  lea eax, [rcx + AHEAD_FAR]
  cmp r13d, eax
  cmova r13d, eax
.file:
  cmp esi, r13d
  jae .out
  mov edi, [r12 + rsi*4]
  AT rdi
  inc esi
  cmp byte [rdi + nd_t.kind], NF_REG              ; (or gone since)
  jne .file
  test byte [rdi + nd_t.exec], X_KNOWN | X_AHEAD
  jnz .file
  mov rax, rbx
  NUM rax
  cmp [rdi + nd_t.parent], eax
  jne .file
  mov rcx, rdi
  call ahead_put
  test eax, eax
  jz .out
  or byte [rdi + nd_t.exec], X_AHEAD
  jmp .file
.out:
  BACK 32, rbx, rsi, rdi, r12, r13

; eax = ahead_put(rcx = a file's node): 1: it will be opened ahead (or can't be); 0: there is no room
ahead_put:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, [ah_head]
  and ebx, AHEADS - 1
  imul ebx, ebx, ah_t_size
  mov rax, [aheads_ptr]
  add rbx, rax
  xor eax, eax
  cmp dword [rbx + ah_t.full], 0
  jne .out
  mov rdx, [path1_ptr]
  call path_of
  test rax, rax
  jz .done
  mov rsi, rax
  mov rcx, [path1_ptr]
  lea rcx, [rcx + IF_UNITS * 2 + 2]               ; (path_of's end, and its 0)
  sub rcx, rax
  cmp rcx, ah_t_size - ah_t.path
  ja .done                                        ; (too long: then it isn't)
  lea rdi, [rbx + ah_t.path]
  rep movsb
  cmp qword [ah_ready], 0
  jne .go
  xor ecx, ecx
  xor edx, edx
  mov r8d, AHEADS
  xor r9d, r9d
  call CreateSemaphoreA
  test rax, rax
  jz .done
  mov [ah_ready], rax
  mov esi, AHEADN
.thread:
  lea rcx, [ahead_run]
  xor edx, edx
  mov r8d, 65536
  call os_thread
  dec esi
  jnz .thread
.go:
  mov dword [rbx + ah_t.full], 1
  inc dword [ah_head]
  mov rcx, [ah_ready]
  mov edx, 1
  xor r8d, r8d
  call ReleaseSemaphore
.done:
  mov eax, 1
.out:
  BACK 32, rbx, rsi, rdi

; DWORD ahead_run(): a thread that looks ahead, for the rest of the run
ahead_run:
  push rbx
  push rsi
  sub rsp, 72
.next:
  mov rcx, [ah_ready]
  mov edx, -1
  call WaitForSingleObject
  mov eax, 1
  lock xadd [ah_tail], eax
  mov esi, eax
  and eax, AHEADS - 1
  imul eax, eax, ah_t_size
  mov rbx, [aheads_ptr]
  add rbx, rax
  sub esi, [ah_none]
  js .done
  lea rcx, [rbx + ah_t.path]
  call GetFileAttributesW
  cmp eax, -1
  je .done
  test eax, ATTR_AWAY | ATTR_DIR | ATTR_LINK      ; (exec_of doesn't read those that are away either)
  jnz .done
  call now
  mov rsi, rax
  lea rcx, [rbx + ah_t.path]
  mov edx, READ_DATA
  mov r8d, SHARE_ALL
  xor r9d, r9d
  mov dword [rsp + 32], OPEN_EXISTING
  mov dword [rsp + 40], r9d
  mov [rsp + 48], r9
  call CreateFileW
  cmp rax, -1
  je .done
  mov rcx, rax
  call CloseHandle
  mov rcx, rsi
  call slow_since
.done:
  mov dword [rbx + ah_t.full], 0
  jmp .next

; exec_keep(rcx = a file's node, rdx = a handle of it, r8d = 1: who can run it was said anew): its date
; or its permissions have been set here, so it has changed, but not its first bytes: what was known of
; them still holds.  (Opening it to look again, as exec_of does for a file that has changed, costs up
; to 3 ms for one that has just been written: INFERRED, Windows' virus scanner reads it then)
exec_keep:
  push rbx
  push rsi
  sub rsp, 88                                     ; + 32: a FILE_BASIC_INFO
  mov rbx, rcx
  movzx esi, byte [rcx + nd_t.exec]
  mov byte [rcx + nd_t.exec], 0
  test esi, X_KNOWN
  jz .out
  test r8d, r8d
  jnz .out
  mov eax, [x_said]
  cmp eax, [rcx + nd_t.said]
  jne .out
  mov rcx, rdx
  mov edx, INFO_BASIC
  lea r8, [rsp + 32]
  mov r9d, 40
  call GetFileInformationByHandleEx
  test eax, eax
  jz .out
  mov rax, [rsp + 32 + 24]                        ; (as st_handle takes it)
  test rax, rax
  cmovz rax, [rsp + 32 + 16]
  mov [rbx + nd_t.when], rax
  mov [rbx + nd_t.exec], sil
.out:
  BACK 88, rbx, rsi

; eax = ea_read(rcx = a file's handle): the permissions that IRIX, or WSL, has said it has; -1: nobody
; has.  eax = ea_write(rcx = a file's handle, edx = permissions): 1: it has them now; 0: there is no
; place for them on this file system, or they may not be set
ea_read:
  sub rsp, 136                                    ; + 80: a FILE_FULL_EA_INFORMATION
  lea rdx, [iosb]
  lea r8, [rsp + 80]
  mov r9d, 48
  mov qword [rsp + 32], 1                         ; one,
  lea rax, [ea_ask]                               ;   this one,
  mov [rsp + 40], rax
  mov qword [rsp + 48], ea_ask_n
  mov qword [rsp + 56], 0
  mov qword [rsp + 64], 1                         ;   wherever it is
  mov word [rsp + 80 + 6], 0
  call NtQueryEaFile
  test eax, eax
  js .none
  cmp word [rsp + 80 + 6], 4                      ; the value's length
  jne .none
  mov eax, [rsp + 80 + 8 + 7]
  and eax, 0o777
  add rsp, 136
  ret
.none:
  or eax, -1
  add rsp, 136
  ret
ea_write:
  sub rsp, 72
  inc dword [x_said]
  and dword [rsp + 40], 0
  mov dword [rsp + 44], 6 << 8 | 4 << 16          ; no flags, the name's length, the value's
  mov rax, "$LXMOD"
  mov [rsp + 48], rax                             ; (and a 0)
  and edx, 0o777
  or edx, 0o100000                                ; a file
  mov [rsp + 55], edx
  mov byte [rsp + 59], 0
  lea rdx, [iosb]
  lea r8, [rsp + 40]
  mov r9d, 20
  call NtSetEaFile
  not eax
  shr eax, 31
  add rsp, 72
  ret

; eax = st_irix(rcx = a node, and g_st has Windows' part of its file): NE_OK, and g_st is complete
st_irix:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rax, rcx
  NUM rax
  mov [g_st + st_t.id], eax
  call kind_now
  mov [g_st + st_t.kind], eax
  cmp eax, NF_DIR
  je .dir
  cmp eax, NF_LNK
  je .link
  mov eax, NE_FBIG
  cmp qword [g_st + st_t.size], SIZE_MAX
  ja .out
  mov rcx, rbx
  call exec_of
  neg eax
  and eax, 0o111
  or eax, 0o666
  test dword [g_st + st_t.attr], ATTR_RO
  jz .share
  and eax, ~0o222
  jmp .share
.dir:
  mov qword [g_st + st_t.size], 512               ; (Windows' is 0, or means something else)
  mov dword [g_st + st_t.links], 1                ; (with 2 and more some programs count the folders in
  mov eax, 0o777                                  ; it, and stop looking for more)
  jmp .share
.link:
  mov rcx, rbx                                    ; (some programs go by the length of a link's text)
  xor edx, edx
  call sh_readlink
  test eax, eax
  jnz .out
  mov [g_st + st_t.size], rdx
  mov eax, 0o777
.share:
  mov [g_st + st_t.mode], eax
  mov rcx, rbx
  call share_of
  mov ecx, [rax + sh_t.disk]
  mov [g_st + st_t.disk], ecx
  mov eax, [rax + sh_t.ro]
  cmp eax, RO_DROP
  je .drop
  cmp eax, RO_NOT
  je .ok
  and dword [g_st + st_t.mode], ~0o222
.ok:
  xor eax, eax
.out:
  BACK 32, rbx
.drop:                                            ; what is copied from there keeps its permissions
  and dword [g_st + st_t.mode], 0o755
  cmp dword [g_st + st_t.kind], NF_DIR
  jne .ok
  mov rax, [rbx + nd_t.when]                      ; what is in it isn't what it was, to IRIX
  cmp rax, [g_st + st_t.mtime]
  jbe .ok
  mov [g_st + st_t.mtime], rax
  mov [g_st + st_t.ctime], rax
  jmp .ok

; eax = sh_stat(rcx = a node): NE_OK, and g_st is what its file is now; or an error.  A file that is
; gone, or isn't what it was, is no more IRIX's: NE_STALE.  (What it has open is closed first: an
; editor on Windows may have put a new file in its place since, and IRIX asks this before it reads
; again)
sh_stat:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov r8, [top_date]                              ; /host, and a drop's folder, where everybody may
  mov edx, 0o555                                  ; remove what is in it
  mov r9d, DISK_TOP
  cmp dword [rcx + nd_t.parent], 0
  je .top
  mov r8, [rcx + nd_t.when]
  mov edx, 0o777
  mov r9d, DISK_DROP
  cmp byte [rcx + nd_t.share], DR_FOLDER
  je .top
  call file_shut
  mov rcx, rbx
  mov rdx, [path1_ptr]
  call path_open
  mov ecx, NE_LONG
  test rax, rax
  jz .error
  mov rcx, rax
  call st_path
  test eax, eax
  jnz .bad
  call kind_now
  cmp al, [rbx + nd_t.kind]
  jne .gone
  mov rcx, rbx
  call st_irix
.out:
  BACK 32, rbx
.error:
  mov eax, ecx
  jmp .out
.bad:
  mov [win_err], eax
  mov ecx, eax
  call itself
  je .io
  cmp eax, ERR_NOFILE
  je .gone
  cmp eax, ERR_NOPATH
  je .gone
  call wrong
  jmp .out
.io:
  mov eax, NE_IO
  jmp .out
.gone:
  call itself
  je .io
  mov rcx, rbx
  call node_kill
  mov eax, NE_STALE
  jmp .out
.top:                                             ; nothing on Windows is like it
  lea rcx, [g_st]
  mov qword [rcx + st_t.size], 512
  mov [rcx + st_t.atime], r8
  mov [rcx + st_t.mtime], r8
  mov [rcx + st_t.ctime], r8
  mov dword [rcx + st_t.attr], ATTR_DIR
  and dword [rcx + st_t.tag], 0
  mov dword [rcx + st_t.links], 1
  mov dword [rcx + st_t.kind], NF_DIR
  mov [rcx + st_t.mode], edx
  mov [rcx + st_t.disk], r9d
  NUM rbx
  mov [rcx + st_t.id], ebx
  xor eax, eax
  jmp .out

; eax = st_open(rcx = the node of a file that is open): the same, from its handle
st_open:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  movzx eax, byte [rbx + nd_t.open]
  dec eax
  shl eax, 5
  lea rcx, [files]
  mov rcx, [rcx + rax + of_t.handle]
  call st_handle
  test eax, eax
  jz .failed
  and dword [g_st + st_t.tag], 0                  ; (it is open, so no link)
  mov rcx, rbx
  call st_irix
.out:
  BACK 32, rbx
.failed:
  mov ecx, [win_err]
  call wrong
  jmp .out

; ── a name in a folder ──────────────────────────────────────────────────────────────────────────

; eax = resolve(rcx = a folder's node, rdx = an IRIX name, r8d = its bytes): NE_OK: res_found = 1: the
; folder has it: its name on Windows is at res_name, res_units long, its path at rdx, and found is what
; Windows says of it; res_found = 0: it hasn't, and that is the name that a new one gets.  Or an
; error
resolve:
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
  mov eax, NE_LONG
  cmp edi, NAME_MAX
  ja .out
  and dword [res_found], 0
  and dword [res_taken], 0
  and dword [res_units], 0
  mov word [res_mark], 0                          ; (it may have none)
  xor r12d, r12d                                  ; 0: the plain name; 1: the one with a mark
  lea r13, [res_plain]
.try:
  mov rcx, rsi
  mov edx, edi
  mov r8, r13
  mov r9d, r12d
  call if_stored
  mov r14d, eax
  test eax, eax
  jz .noform
  cmp r12d, [res_taken]                           ; (the name for a new one)
  jne .notthis
  mov [res_name], r13
  mov [res_units], eax
.notthis:
  mov rcx, rbx
  mov rdx, [path2_ptr]
  mov r8, r13
  mov r9d, r14d
  call path_in
  test rax, rax
  jz .long
  mov [rsp + 32], rax
  mov rcx, rax
  xor edx, edx
  call find
  cmp rax, -1
  je .none
  mov rcx, rax
  call FindClose
  lea rcx, [found + 44]
  xor edx, edx
.same:
  mov ax, [rcx + rdx*2]
  cmp ax, [r13 + rdx*2]
  jne .other
  inc edx
  test ax, ax
  jnz .same
  mov dword [res_found], 1
  mov [res_name], r13
  mov [res_units], r14d
  mov rdx, [rsp + 32]
  xor eax, eax
  jmp .out
.other:                                           ; one that Windows takes for it
  test r12d, r12d
  jnz .absent
  mov dword [res_taken], 1
  and dword [res_units], 0
  lea rdx, [res_other]
  xor r8d, r8d
.copy:
  mov ax, [rcx + r8*2]
  mov [rdx + r8*2], ax
  inc r8d
  test ax, ax
  jnz .copy
  jmp .marked
.none:
  call GetLastError
  mov [win_err], eax
  cmp eax, ERR_NOFILE
  je .absent
  cmp eax, 18                                     ; ERROR_NO_MORE_FILES
  je .absent
  cmp eax, 123                                    ; ERROR_INVALID_NAME
  je .absent
  mov ecx, eax
  cmp eax, ERR_NOPATH
  je .gone
  call wrong
  jmp .out
.gone:                                            ; the folder itself isn't there
  mov eax, NE_IO
  call itself
  je .out
  mov rcx, rbx
  call node_kill
  mov eax, NE_STALE
  jmp .out
.absent:
  test r12d, r12d
  jnz .end
.marked:
  mov r12d, 1
  lea r13, [res_mark]
  jmp .try
.noform:
  test r12d, r12d
  jnz .end                                        ; (too long with a mark)
  mov eax, NE_INVAL                               ; a 0 in it, or nothing at all
  jmp .out
.end:
  xor eax, eax
.out:
  BACK 40, rbx, rsi, rdi, r12, r13, r14
.long:
  mov eax, NE_LONG
  jmp .out

; rax = named(rcx = /host's node, or a drop's folder's, rdx = a name there, r8d = its bytes): the node
; of the shared folder, or of what was dropped, with that name; 0: there is none.  Clobbers rcx, r9,
; r10, r11
named:
  mov r11d, [rcx + nd_t.child]
.one:
  test r11d, r11d
  jz .none
  AT r11
  mov rcx, r11
  call share_of
  cmp [rax + sh_t.bytes], r8d
  jne .next
  cmp byte [r11 + nd_t.gone], 0
  jne .next
  mov r9d, r8d
.byte:
  dec r9d
  js .this
  mov r10b, [rdx + r9]
  cmp r10b, [rax + sh_t.name + r9]
  je .byte
.next:
  mov r11d, [r11 + nd_t.next]
  jmp .one
.this:
  mov rax, r11
  ret
.none:
  xor eax, eax
  ret

; ZF = given(rcx = a node): it is /host or a drop's folder, where everything has the name that it was
; given here, and Windows isn't asked
given:
  cmp dword [rcx + nd_t.parent], 0
  je .ret
  cmp byte [rcx + nd_t.share], DR_FOLDER
.ret:
  ret

; eax = look(rcx = a folder's node, rdx = an IRIX name, r8d = its bytes): NE_OK, and rdx = the node of
; what has that name; or an error.  (resolve's results are this name's, unless it is ".", ".." or one
; that was given here)
look:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov eax, NE_NOTDIR
  cmp byte [rbx + nd_t.kind], NF_DIR
  jne .out
  mov rdx, rbx
  cmp edi, 1
  jne .two
  cmp byte [rsi], '.'
  je .ok
.two:
  cmp edi, 2
  jne .name
  cmp word [rsi], '..'
  jne .name
  mov edx, [rbx + nd_t.parent]
  test edx, edx
  jz .top
  AT rdx
  jmp .ok
.top:                                             ; (above /host is /host, here)
  mov rdx, rbx
  jmp .ok
.name:
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  call given
  je .given
  call resolve
  test eax, eax
  jnz .out
  cmp dword [res_found], 0
  je .none
  mov rcx, rdx
  call found_kind
  test eax, eax
  jz .none
  mov rcx, rbx
  mov rdx, [res_name]
  mov r8d, [res_units]
  mov r9d, eax
  call node_of
  mov rdx, rax
  mov eax, NE_IO
  test rdx, rdx
  jz .out                                         ; (no memory)
  cmp byte [rdx + nd_t.gone], 0
  jne .none
.ok:
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi
.given:
  call named
  mov rdx, rax
  test rax, rax
  jz .none
  or byte [rdx + nd_t.seen], SEEN_FOUND
  jmp .ok
.none:
  mov eax, NE_NOENT
  jmp .out

; eax = found_kind(rcx = the path of what is in found): NF_*; 0: it isn't shown to IRIX: a link of
; Windows' to a folder or to nothing; a socket, pipe or device of WSL's
found_kind:
  mov eax, [found]
  mov edx, [found + 36]
  test eax, ATTR_LINK
  jz .plain
  cmp edx, TAG_LXLINK
  je .link
  bt edx, TAG_OTHER
  jc .other
  sub edx, TAG_SOCKET
  cmp edx, 3
  jbe .none
.plain:
  mov edx, NF_DIR
  test eax, ATTR_DIR
  mov eax, NF_REG
  cmovnz eax, edx
  ret
.link:
  mov eax, NF_LNK
  ret
.none:
  xor eax, eax
  ret
.other:
  sub rsp, 40
  call st_path
  test eax, eax
  mov eax, NF_REG
  mov edx, 0
  cmovnz eax, edx
  add rsp, 40
  ret

; eax = sh_lookup(rcx = a folder's node, rdx = an IRIX name, r8d = its bytes): NE_OK, and rdx = the
; node of what has that name, g_st = what it is; or an error
sh_lookup:
  push rbx
  sub rsp, 32
  call look
  test eax, eax
  jnz .out
  mov rbx, rdx
  mov rcx, rdx
  call sh_stat
  mov rdx, rbx
  cmp eax, NE_STALE                               ; (gone since)
  jne .out
  mov eax, NE_NOENT
.out:
  BACK 32, rbx

; eax = writable(rcx = a node): NE_OK: what is in this folder, or this file, may be changed; NE_ROFS
writable:
  cmp dword [rcx + nd_t.parent], 0
  je .no
  call share_of
  cmp dword [rax + sh_t.ro], 0
  jne .no
  xor eax, eax
  ret
.no:
  mov eax, NE_ROFS
  ret

; eax = new_name(rcx = a folder's node, rdx = an IRIX name, r8d = its bytes): NE_OK: the folder hasn't
; got it, may have it, and resolve's results say how: rdx = the path for it; NE_EXIST: it is there;
; or another error
new_name:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  call writable
  test eax, eax
  jnz .out
  mov eax, NE_NOTDIR
  cmp byte [rbx + nd_t.kind], NF_DIR
  jne .out
  mov eax, NE_EXIST
  cmp edi, 1
  jne .two
  cmp byte [rsi], '.'
  je .out
.two:
  cmp edi, 2
  jne .name
  cmp word [rsi], '..'
  je .out
.name:
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  call resolve
  test eax, eax
  jnz .out
  mov eax, NE_EXIST
  cmp dword [res_found], 0
  jne .out
  mov rcx, rbx
  call new_path
.out:
  BACK 32, rbx, rsi, rdi

; eax = new_path(rcx = a folder's node): NE_OK, and rdx = the path of what resolve says a new one is
; called there
new_path:
  sub rsp, 40
  mov r8, [res_name]
  mov r9d, [res_units]
  mov eax, NE_LONG
  test r9d, r9d
  jz .out
  mov rdx, [path2_ptr]
  call path_in
  mov rdx, rax
  xor eax, eax
  mov ecx, NE_LONG
  test rdx, rdx
  cmovz eax, ecx
.out:
  add rsp, 40
  ret

; ── reading and writing ─────────────────────────────────────────────────────────────────────────

; eax = sh_read(rcx = a file's node, edx = from where, r8d = how many bytes, r9 = room for them):
; NE_OK, and edx = how many there were, g_st = what the file is now; or an error
sh_read:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56                                     ; + 48: how many came
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12, r9
  mov eax, NE_ISDIR
  cmp byte [rbx + nd_t.kind], NF_DIR
  je .out
  mov eax, NE_INVAL
  cmp byte [rbx + nd_t.kind], NF_REG
  jne .out
  cmp esi, START_MAX
  jb .open
  call used
  mov rcx, rbx
.open:
  xor edx, edx
  call file_open
  cmp rax, -1
  je .closed
  lea r10, [ov]
  mov [r10 + 16], rsi
  mov [rsp + 32], r10
  mov rcx, rax
  mov rdx, r12
  mov r8d, edi
  lea r9, [rsp + 48]
  mov dword [r9], 0
  call ReadFile
  test eax, eax
  jnz .stat
  call GetLastError
  mov [win_err], eax
  cmp eax, ERR_EOF
  je .stat
  mov ecx, eax
  call wrong
  jmp .out
.stat:
  mov rcx, rbx
  call st_open
  mov edx, [rsp + 48]
.out:
  BACK 56, rbx, rsi, rdi, r12
.closed:
  mov rcx, rbx
  call not_open
  jmp .out

; eax = not_open(rcx = a node): what it means that file_open couldn't: if it is gone, it is stale
not_open:
  sub rsp, 40
  mov eax, [win_err]
  cmp eax, ERR_NOFILE
  je .gone
  cmp eax, ERR_NOPATH
  je .gone
  mov ecx, eax
  call wrong
  add rsp, 40
  ret
.gone:
  call node_kill
  mov eax, NE_STALE
  add rsp, 40
  ret

; eax = sh_write(rcx = a file's node, edx = where, r8d = how many bytes, r9 = them): NE_OK, and g_st =
; what the file is now; or an error
sh_write:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 56                                     ; + 48: how many went
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12, r9
  mov eax, NE_ISDIR
  cmp byte [rbx + nd_t.kind], NF_DIR
  je .out
  mov eax, NE_INVAL
  cmp byte [rbx + nd_t.kind], NF_REG
  jne .out
  call writable
  test eax, eax
  jnz .out
  mov eax, NE_FBIG
  lea rcx, [rsi + rdi]
  cmp rcx, SIZE_MAX
  ja .out
  mov rcx, rbx
  mov edx, 1
  call file_open
  cmp rax, -1
  je .closed
  lea r10, [ov]
  mov [r10 + 16], rsi
  mov [rsp + 32], r10
  mov rcx, rax
  mov rdx, r12
  mov r8d, edi
  lea r9, [rsp + 48]
  mov dword [r9], 0
  call WriteFile
  test eax, eax
  jz .failed
  mov eax, NE_NOSPC
  cmp [rsp + 48], edi
  jne .out
  mov byte [rbx + nd_t.exec], 0                   ; (its first bytes may be other ones)
  mov rcx, rbx
  call st_open
.out:
  BACK 56, rbx, rsi, rdi, r12
.failed:
  call failed
  jmp .out
.closed:
  mov rcx, rbx
  call not_open
  jmp .out

; ── what IRIX sets ──────────────────────────────────────────────────────────────────────────────

; eax = sh_setattr(rcx = a node, rdx = an sa_t): NE_OK, and g_st = what the file is now; or an error.
; Owners, and a folder's permissions, are taken and forgotten: there is nothing on Windows for them
sh_setattr:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 96                                     ; + 32: a FILE_BASIC_INFO, + 72: a size, + 80:
                                                  ;   r12d later
  mov rbx, rcx
  mov rsi, rdx
  call writable
  test eax, eax
  jnz .out
  mov rcx, rbx
  call sh_stat
  test eax, eax
  jnz .out
  cmp dword [rsi + sa_t.size], -1
  je .sized
  mov eax, NE_ISDIR
  cmp dword [g_st + st_t.kind], NF_DIR
  je .out
  mov eax, NE_INVAL
  cmp dword [g_st + st_t.kind], NF_REG
  jne .out
  mov eax, [rsi + sa_t.size]
  mov [rsp + 72], rax
  cmp eax, SIZE_MAX
  mov eax, NE_FBIG
  ja .out
  mov rcx, rbx
  mov edx, 1
  call file_open
  cmp rax, -1
  je .closed
  mov rcx, rax
  mov edx, INFO_END
  lea r8, [rsp + 72]
  mov r9d, 8
  call SetFileInformationByHandle
  test eax, eax
  jz .failed
  mov byte [rbx + nd_t.exec], 0
.sized:

  ; the rest with one handle of its own
  lea rdi, [rsp + 32]
  xor eax, eax
  mov [rdi], rax                                  ; (0: not to be changed)
  mov [rdi + 24], rax
  mov [rdi + 32], rax
  mov ecx, [rsi + sa_t.atime]
  mov edx, [rsi + sa_t.atime + 4]
  call date_set
  mov [rdi + 8], rax
  mov ecx, [rsi + sa_t.mtime]
  mov edx, [rsi + sa_t.mtime + 4]
  call date_set
  mov [rdi + 16], rax
  test rax, rax
  jnz .dated
  mov eax, [rsi + sa_t.size]                      ; a file emptied that was empty is new all the same
  cmp rax, [g_st + st_t.size]                     ; (Windows doesn't think so)
  jne .dated
  call now
  mov [rdi + 16], rax
.dated:
  xor r12d, r12d                                  ; 1: whether it can be run is to be said
  mov r13d, [rsi + sa_t.mode]
  cmp r13d, -1
  je .moded
  cmp dword [g_st + st_t.kind], NF_REG
  jne .moded
  ; only the owner's letters count: IRIX 6.2's chmod -w, with a umask of 022, leaves the group's w
  test r13d, 0o100
  setnz al
  test dword [g_st + st_t.mode], 0o111
  setnz cl
  cmp al, cl
  setne r12b
  mov eax, [g_st + st_t.attr]
  and eax, ATTR_SET
  mov ecx, eax
  and ecx, ~ATTR_RO
  test r13d, 0o200
  jnz .rw
  or ecx, ATTR_RO
.rw:
  cmp eax, ecx
  je .moded
  mov eax, ATTR_NORMAL
  test ecx, ecx
  cmovz ecx, eax
  mov [rdi + 32], ecx
.moded:
  mov rax, [rdi + 8]
  or rax, [rdi + 16]
  jz .undated
  mov rcx, rbx                                    ; (what was written before has its date first)
  call file_shut
  mov eax, 1
.undated:
  or eax, r12d
  or eax, [rdi + 32]
  jz .stat                                        ; (nothing)
  mov rcx, rbx
  mov rdx, [path1_ptr]
  call path_open
  test rax, rax
  jz .long
  mov rcx, rax
  mov edx, READ_ATTR | WRITE_ATTR
  mov eax, READ_ATTR | WRITE_ATTR | WRITE_EA
  test r12d, r12d
  cmovnz edx, eax
  mov [rsp + 80], r12d
  mov r8d, F_BACKUP
  cmp dword [g_st + st_t.kind], NF_LNK
  jne .nolink
  or r8d, F_LINK
.nolink:
  call open
  cmp rax, -1
  je .failed
  mov r12, rax
  cmp dword [rsp + 80], 0
  je .nomode
  mov rcx, rax
  mov edx, r13d
  call ea_write                                   ; (where there is no place for it, the content goes on
.nomode:                                          ; deciding)
  mov rcx, r12
  mov edx, INFO_BASIC
  mov r8, rdi
  mov r9d, 40
  call SetFileInformationByHandle
  mov edi, eax
  call GetLastError
  mov [win_err], eax
  mov rcx, rbx
  mov rdx, r12
  mov r8d, [rsp + 80]
  call exec_keep
  mov rcx, r12
  call CloseHandle
  mov ecx, [win_err]
  test edi, edi
  jz .wrong
.stat:
  mov rcx, rbx
  call sh_stat
.out:
  BACK 96, rbx, rsi, rdi, r12, r13
.long:
  mov eax, NE_LONG
  jmp .out
.failed:
  call failed
  jmp .out
.wrong:
  call wrong
  jmp .out
.closed:
  mov rcx, rbx
  call not_open
  jmp .out

; ── making and removing ─────────────────────────────────────────────────────────────────────────

; eax = sh_create(rcx = a folder's node, rdx = an IRIX name, r8d = its bytes, r9 = an sa_t): NE_OK: a
; file of that name is there, an empty one if there was none, and rdx = its node, g_st = what it is;
; or an error
sh_create:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 112                                    ; + 56: the name, + 64: its bytes, + 72: an sa_t or
                                                  ;   a FILE_BASIC_INFO
  mov rbx, rcx
  mov rsi, r9
  mov [rsp + 56], rdx
  mov [rsp + 64], r8d
  mov eax, [rsi + sa_t.mode]                      ; a pipe, a socket or a device?  Windows has no such
  cmp eax, -1                                     ; files
  je .file
  and eax, 0o170000
  jz .file
  cmp eax, 0o100000
  mov eax, NE_PERM
  jne .out
.file:
  call new_name
  cmp eax, NE_EXIST
  je .there
  test eax, eax
  jnz .out
.make:
  mov rcx, rdx
  mov edx, GENERIC_READ | GENERIC_WRITE
  mov r8d, SHARE_ALL
  xor r9d, r9d
  mov dword [rsp + 32], CREATE_NEW
  mov dword [rsp + 40], ATTR_NORMAL
  mov [rsp + 48], r9
  call CreateFileW
  mov r12, rax
  cmp rax, -1
  jne .made
  call failed
  cmp eax, NE_EXIST                               ; (Windows has one that find didn't show, so by its
  jne .out                                        ; short name: then with a mark)
  call use_mark
  test eax, eax
  jz .full
  mov rcx, rbx
  call new_path
  test eax, eax
  jz .make
  jmp .out
.made:
  mov rcx, rbx
  mov rdx, [res_name]
  mov r8d, [res_units]
  mov r9d, NF_REG
  call node_of
  mov r13, rax
  test rax, rax
  jz .nomem
  mov rcx, rax                                    ; (what may be open is one of that name that is gone)
  call file_shut
  mov eax, [rsi + sa_t.mode]
  cmp eax, -1
  je .moded
  test eax, 0o100
  jz .norun
  mov rcx, r12
  mov edx, eax
  call ea_write
.norun:
  test dword [rsi + sa_t.mode], 0o200
  jnz .moded
  lea r8, [rsp + 72]                              ; read only, but for whoever has it open
  xor eax, eax
  mov [r8], rax
  mov [r8 + 8], rax
  mov [r8 + 16], rax
  mov [r8 + 24], rax
  mov qword [r8 + 32], ATTR_RO
  mov rcx, r12
  mov edx, INFO_BASIC
  mov r9d, 40
  call SetFileInformationByHandle
.moded:
  mov rcx, r13
  mov rdx, r12
  mov r8d, 1
  call file_keep
  mov eax, [rsi + sa_t.size]                      ; more than that only if it is asked for
  inc eax
  cmp eax, 1
  ja .more
  mov eax, [rsi + sa_t.atime]
  and eax, [rsi + sa_t.mtime]
  cmp eax, -1
  jne .more
  mov rcx, r13
  call st_open
  mov rdx, r13
.out:
  BACK 112, rbx, rsi, rdi, r12, r13
.more:
  mov rcx, r13
  mov rdx, rsi
  call sh_setattr
  mov rdx, r13
  jmp .out
.nomem:
  mov rcx, r12
  call CloseHandle
  mov eax, NE_IO
  jmp .out
.full:
  mov eax, NE_LONG
  jmp .out

.there:                                           ; as if it was opened, and emptied if that is said
  mov rcx, rbx
  mov rdx, [rsp + 56]
  mov r8d, [rsp + 64]
  call sh_lookup
  mov ecx, NE_EXIST                               ; (a link of Windows' that isn't shown)
  cmp eax, NE_NOENT
  cmove eax, ecx
  test eax, eax
  jnz .out
  mov r13, rdx
  mov eax, NE_ISDIR
  cmp dword [g_st + st_t.kind], NF_DIR
  je .out
  mov eax, NE_EXIST
  cmp dword [g_st + st_t.kind], NF_REG
  jne .out
  mov ecx, [rsi + sa_t.size]
  cmp ecx, -1
  je .same
  lea rdx, [rsp + 72]
  mov rax, -1
  mov [rdx], rax
  mov [rdx + 8], rax
  mov [rdx + 16], rax
  mov [rdx + 24], rax
  mov [rdx + sa_t.size], ecx
  mov rcx, r13
  call sh_setattr
  mov rdx, r13
  jmp .out
.same:
  xor eax, eax
  mov rdx, r13
  jmp .out

; eax = use_mark(): the name that resolve has made with a mark is the one to take: 1; 0: it has none
use_mark:
  lea rax, [res_mark]
  cmp [res_name], rax
  je .no                                          ; (it was that one already)
  mov [res_name], rax
  xor ecx, ecx
.unit:
  cmp word [rax + rcx*2], 0
  je .end
  inc ecx
  cmp ecx, NAME_MAX
  jb .unit
.end:
  mov [res_units], ecx
  mov eax, ecx
  ret
.no:
  xor eax, eax
  ret

; eax = sh_mkdir(rcx = a folder's node, rdx = an IRIX name, r8d = its bytes): NE_OK: there is a new
; folder, and rdx = its node, g_st = what it is; or an error
sh_mkdir:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  call new_name
  test eax, eax
  jnz .out
.make:
  mov rcx, rdx
  xor edx, edx
  call CreateDirectoryW
  test eax, eax
  jnz .made
  call failed
  cmp eax, NE_EXIST
  jne .out
  call use_mark
  test eax, eax
  mov eax, NE_LONG
  jz .out
  mov rcx, rbx
  call new_path
  test eax, eax
  jz .make
  jmp .out
.made:
  mov rcx, rbx
  mov rdx, [res_name]
  mov r8d, [res_units]
  mov r9d, NF_DIR
  call node_of
  mov rsi, rax
  mov eax, NE_IO
  test rsi, rsi
  jz .out
  mov rcx, rsi
  call sh_stat
  mov rdx, rsi
.out:
  BACK 40, rbx, rsi

; eax = sh_remove(rcx = a folder's node, rdx = an IRIX name, r8d = its bytes, r9d = 1: it is a folder):
; NE_OK: it is gone; or an error
sh_remove:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12d, r9d
  call dropped
  setc r13b
  jc .may
  mov rcx, rbx
  call writable
  test eax, eax
  jnz .out
.may:
  mov rcx, rsi
  mov edx, edi
  call dots
  jnc .name
  mov eax, NE_INVAL
  jmp .out
.name:
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  call look
  test eax, eax
  jnz .out
  mov rbx, rdx
  cmp byte [rbx + nd_t.kind], NF_DIR
  sete al
  movzx eax, al
  cmp eax, r12d
  je .right
  mov eax, NE_NOTDIR
  mov ecx, NE_ISDIR
  test r12d, r12d
  cmovz eax, ecx
  jmp .out
.right:
  test r13b, r13b
  jnz .take
  mov rcx, rbx
  call file_shut
  mov rcx, rbx
  mov rdx, [path1_ptr]
  call path_of
  mov ecx, NE_LONG
  test rax, rax
  jz .error
  mov rcx, rax
  call path_remove
  test eax, eax
  jz .gone
  mov [win_err], eax
  mov ecx, eax
  call wrong
  cmp eax, NE_NOENT
  jne .out
  mov rcx, rbx                                    ; (it was gone already)
  call node_kill
  mov eax, NE_NOENT
  jmp .out
.gone:
  mov rcx, rbx
  call node_kill
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi, r12, r13
.error:
  mov eax, ecx
  jmp .out
.take:
  mov rcx, rbx
  call take
  jmp .out

; eax = take(rcx = the node of something in a drop): NE_OK: it isn't there any more, to IRIX; on Windows
; all is as it was; or NE_NOTEMPTY: it is a folder with something in it
take:
  push rbx
  sub rsp, 32 + IF_ROOM
  mov rbx, rcx
  cmp byte [rcx + nd_t.kind], NF_DIR
  jne .empty
  mov edx, 2                                      ; (past "." and "..")
  call sh_dir
  test eax, eax
  jnz .out
  lea rcx, [rsp + 32]
  call sh_next
  mov ecx, eax
  mov eax, NE_NOTEMPTY
  test ecx, ecx
  jnz .out
.empty:
  mov byte [rbx + nd_t.gone], 1
  mov rcx, rbx
  call used
  call now
  mov ecx, [rbx + nd_t.parent]
  AT rcx
  mov [rcx + nd_t.when], rax
  xor eax, eax
.out:
  add rsp, 32 + IF_ROOM
  pop rbx
  ret

; carry = dots(rcx = an IRIX name, edx = its bytes): set: it is "." or ".."
dots:
  cmp edx, 1
  jne .two
  cmp byte [rcx], '.'
  je .yes
.two:
  cmp edx, 2
  jne .no
  cmp word [rcx], '..'
  je .yes
.no:
  clc
  ret
.yes:
  stc
  ret

; rax = delete_open(rcx = a path): its handle, to remove or rename it with; or -1, and GetLastError says
; why
delete_open:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  xor ebx, ebx
.try:
  mov rcx, rsi
  mov edx, DELETE
  mov r8d, F_BACKUP | F_LINK
  call open
  cmp rax, -1
  jne .out
  call GetLastError
  cmp eax, ERR_SHARED
  jne .fail
  mov ecx, ebx
  inc ebx
  call again
  jc .try
  mov eax, ERR_SHARED
.fail:
  mov ecx, eax                                    ; (Sleep may have said something of its own)
  call SetLastError
  mov rax, -1
.out:
  BACK 40, rbx, rsi

; eax = path_remove(rcx = a path): 0: that file, link or empty folder is gone, though it may be open,
; or read only; else Windows' error
path_remove:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rsi, rcx
  call delete_open
  mov rbx, rax
  cmp rax, -1
  je .error
  mov dword [rsp + 32], 1 | 2 | 0x10              ; DELETE, POSIX_SEMANTICS, IGNORE_READONLY_ATTRIBUTE
  mov rcx, rax
  mov edx, INFO_DISPOSE2
  lea r8, [rsp + 32]
  mov r9d, 4
  call SetFileInformationByHandle
  xor edi, edi
  test eax, eax
  jnz .close
  call GetLastError
  mov edi, eax
  mov ecx, eax
  call unknown
  jnc .close
  mov rcx, rsi                                    ; a file system without that: the older way
  call make_rw
  mov byte [rsp + 32], 1
  mov rcx, rbx
  mov edx, INFO_DISPOSE
  lea r8, [rsp + 32]
  mov r9d, 1
  call SetFileInformationByHandle
  xor edi, edi
  test eax, eax
  jnz .close
  call GetLastError
  mov edi, eax
.close:
  mov rcx, rbx
  call CloseHandle
.out:
  mov eax, edi
  BACK 48, rbx, rsi, rdi
.error:
  call GetLastError
  mov edi, eax
  jmp .out

; carry = unknown(ecx = an error): set: Windows can't do that on this file system
unknown:
  cmp ecx, 1                                      ; ERROR_INVALID_FUNCTION
  je .yes
  cmp ecx, 50                                     ; ERROR_NOT_SUPPORTED
  je .yes
  cmp ecx, ERR_PARAM
  je .yes
  cmp ecx, 124                                    ; ERROR_INVALID_LEVEL
  je .yes
  clc
  ret
.yes:
  stc
  ret

; make_rw(rcx = a path): what is there isn't read only
make_rw:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call GetFileAttributesW
  cmp eax, -1
  je .out
  test eax, ATTR_RO
  jz .out
  and eax, ~ATTR_RO
  mov edx, ATTR_NORMAL
  cmovnz edx, eax
  mov rcx, rbx
  call SetFileAttributesW
.out:
  BACK 32, rbx

; eax = sh_rename(rcx = a folder's node, rdx = an IRIX name in it, r8d = its bytes, r9 = the folder it
; goes to, [rsp + 40] = its name there, [rsp + 48] = that one's bytes): NE_OK: it has the new name,
; and what had that before is gone; or an error, and all is as it was
sh_rename:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov rbx, rcx
  mov rsi, r9
  mov r12, [rsp + 32 + 56 + 40]
  mov r13d, [rsp + 32 + 56 + 48]
  mov r14, rdx
  mov r15d, r8d
  call dropped
  jc .drop
  mov rcx, rbx
  call writable
  test eax, eax
  jnz .out
  mov rcx, rsi
  call writable
  test eax, eax
  jnz .out
  mov rcx, r14
  mov edx, r15d
  call dots
  jc .inval
  mov rcx, r12
  mov edx, r13d
  call dots
  jc .inval
  mov rcx, rbx
  mov rdx, r14
  mov r8d, r15d
  call look
  test eax, eax
  jnz .out
  mov rbx, rdx                                    ; what is renamed
  xor edi, edi                                    ; what has the new name: nothing yet
  mov rcx, rsi
  mov rdx, r12
  mov r8d, r13d
  call look
  test eax, eax
  jz .there
  cmp eax, NE_NOENT
  jne .out
  cmp dword [res_found], 0                        ; (something is there that isn't shown)
  jne .exists
  ; another name in capitals for the same file: then it isn't in its own way
  cmp dword [res_taken], 0
  je .free
  mov rax, rsi
  NUM rax
  cmp eax, [rbx + nd_t.parent]
  jne .free
  mov rcx, [rbx + nd_t.name]
  movzx r8d, word [rbx + nd_t.units]
  lea rdx, [res_other]
  cmp word [rdx + r8*2], 0
  jne .free
.unit:
  dec r8d
  js .itself
  mov ax, [rcx + r8*2]
  cmp ax, [rdx + r8*2]
  je .unit
  jmp .free
.itself:
  lea rax, [res_plain]
  mov [res_name], rax
  xor ecx, ecx
.len:
  cmp word [rax + rcx*2], 0
  je .plain
  inc ecx
  jmp .len
.plain:
  mov [res_units], ecx
  jmp .free
.there:
  xor eax, eax
  cmp rdx, rbx
  je .out                                         ; (to its own name)
  mov rdi, rdx
  mov cl, [rbx + nd_t.kind]
  mov dl, [rdi + nd_t.kind]
  cmp cl, NF_DIR
  jne .file
  mov eax, NE_NOTDIR
  cmp dl, NF_DIR
  jne .out
  jmp .free
.file:
  mov eax, NE_ISDIR
  cmp dl, NF_DIR
  je .out
.free:
  cmp byte [rbx + nd_t.kind], NF_DIR
  jne .shut
  mov rax, rsi                                    ; a folder: not into itself
.up:
  cmp rax, rbx
  je .inval
  mov eax, [rax + nd_t.parent]
  test eax, eax
  jz .shutall
  AT rax
  jmp .up
.shutall:                                         ; (Windows doesn't, with a file open in it)
  xor ecx, ecx
  call files_shut
  mov eax, [ah_head]                              ; nor are more of them opened ahead
  mov [ah_none], eax
  jmp .paths
.shut:
  mov rcx, rbx
  call file_shut
  test rdi, rdi
  jz .paths
  mov rcx, rdi
  call file_shut
.paths:
  mov rcx, rbx
  mov rdx, [path1_ptr]
  call path_of
  test rax, rax
  jz .long
  mov r14, rax
  mov rcx, rsi
  call new_path
  test eax, eax
  jnz .out
  mov rcx, r14
  call path_rename
  test eax, eax
  jnz .wrong
  test rdi, rdi
  jz .moved
  mov rcx, rdi
  call node_kill
.moved:
  mov rcx, rbx
  mov rdx, [res_name]
  mov r8d, [res_units]
  mov r9, rsi
  call node_move
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi, r12, r13, r14, r15
.inval:
  mov eax, NE_INVAL
  jmp .out
.exists:
  mov eax, NE_EXIST
  jmp .out
.long:
  mov eax, NE_LONG
  jmp .out
.wrong:
  mov [win_err], eax
  mov ecx, eax
  call wrong
  jmp .out
.drop:                                            ; out of a drop: only copied.  (Who asks didn't
  mov eax, NE_XDEV                                ; look whether it is the same disk: mv)
  cmp rsi, rbx
  jne .out
  mov eax, NE_ROFS
  cmp r13d, 5
  jb .out
  cmp dword [r12], '.nfs'                         ; what IRIX calls a file that is to go while it is
  jne .out                                        ; open (6.5.5): then
  mov rcx, rbx                                    ; it is gone
  mov rdx, r14
  mov r8d, r15d
  xor r9d, r9d
  call sh_remove
  jmp .out

; node_move(rcx = a node, rdx = its new name on Windows, r8d = that one's units, r9 = the folder it is
; in now)
node_move:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12, r9
  mov rcx, r9                                     ; (one by that name whose file has been gone for a
  call node_find                                  ; while)
  test rax, rax
  jz .free
  cmp rax, rbx
  je .free
  mov rcx, rax
  call node_kill
.free:
  mov rcx, rbx
  call node_unlink
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  call node_name
  mov edi, eax
  mov rcx, rbx
  mov rdx, r12
  call node_link
  test edi, edi
  jnz .out
  mov rcx, rbx                                    ; (no memory for its name: it has to be found again)
  call node_kill
.out:
  BACK 40, rbx, rsi, rdi, r12

; eax = path_rename(rcx = a path, rdx = the new one, which may be a file's or an empty folder's that is
; there): 0: done; else Windows' error
path_rename:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rsi, rcx
  mov rdi, rdx
  call delete_open
  mov rbx, rax
  cmp rax, -1
  je .error
  mov r8, [renaming_ptr]
  mov dword [r8], 1 | 2 | 0x40                    ; REPLACE_IF_EXISTS, POSIX_SEMANTICS,
  and qword [r8 + 8], 0                           ; IGNORE_READONLY_ATTRIBUTE
  xor ecx, ecx
.copy:
  mov ax, [rdi + rcx*2]
  mov [r8 + 20 + rcx*2], ax
  inc ecx
  test ax, ax
  jnz .copy
  lea eax, [rcx*2 - 2]
  mov [r8 + 16], eax
  and dword [rsp + 32], 0
.try:
  test rbx, rbx
  jz .old
  mov rcx, rbx
  mov edx, INFO_RENAME2
  mov r8, [renaming_ptr]
  mov r9d, [r8 + 16]
  add r9d, 24
  call SetFileInformationByHandle
  jmp .tried
.old:
  mov rcx, rsi
  mov rdx, rdi
  mov r8d, 1                                      ; MOVEFILE_REPLACE_EXISTING
  call MoveFileExW
.tried:
  xor r12d, r12d
  test eax, eax
  jnz .close
  call GetLastError
  mov r12d, eax
  mov ecx, eax
  call unknown
  jc .older
  cmp r12d, ERR_ACCESS                            ; (it is a folder, and something in it is open)
  jne .close
  mov ecx, [rsp + 32]
  inc dword [rsp + 32]
  call again
  jc .try
.close:
  mov rcx, rbx                                    ; (0 is fine)
  call CloseHandle
.out:
  mov eax, r12d
  BACK 40, rbx, rsi, rdi, r12
.older:                                           ; a file system without that: the older way
  mov rcx, rbx
  xor ebx, ebx
  test rcx, rcx
  jz .out
  call CloseHandle
  mov rcx, rdi
  call make_rw
  mov rcx, rsi
  call GetFileAttributesW
  test eax, ATTR_DIR
  jz .try
  mov rcx, rdi                                    ; (it doesn't put a folder in another one's place)
  call RemoveDirectoryW
  test eax, eax
  jnz .try
  call GetLastError
  cmp eax, ERR_FILLED                             ; (the other one has to be empty)
  jne .try
.error:
  call GetLastError
  mov r12d, eax
  jmp .out

; eax = sh_link(rcx = a file's node, rdx = a folder's, r8 = an IRIX name, r9d = its bytes): NE_OK: the
; file has that name as well; or an error
sh_link:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov eax, NE_PERM
  cmp byte [rbx + nd_t.kind], NF_REG
  jne .out
  cmp dword [rdx + nd_t.parent], 0
  je .other
  mov rcx, rbx                                    ; within one shared folder (or a file that IRIX may
  call share_of                                   ; only read had a name that it may write to)
  mov r10, rax
  mov rcx, rdx
  call share_of
  cmp rax, r10
  jne .other
  mov rcx, rdx
  mov rdx, r8
  mov r8d, r9d
  call new_name
  test eax, eax
  jnz .out
  mov rsi, rdx
  mov rcx, rbx
  mov rdx, [path1_ptr]
  call path_of
  mov rdx, rax
  mov eax, NE_LONG
  test rdx, rdx
  jz .out
  mov rcx, rsi
  xor r8d, r8d
  call CreateHardLinkW
  test eax, eax
  jz .failed
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi
.other:
  mov eax, NE_XDEV
  jmp .out
.failed:
  call failed
  mov ecx, [win_err]
  mov edx, eax
  call unknown
  mov eax, edx
  jnc .out
  mov eax, NE_PERM                                ; (a file system without them)
  jmp .out

; eax = sh_symlink(rcx = a folder's node, rdx = an IRIX name, r8d = its bytes, r9 = where it is to
; lead, [rsp + 40] = the bytes of that): NE_OK: there is a symbolic link of that name; or an error
sh_symlink:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 88
  mov r12, r9
  mov edi, [rsp + 88 + 32 + 40]
  mov eax, NE_LONG
  cmp edi, PATH_MAX
  ja .out
  call new_name
  test eax, eax
  jnz .out
  mov rsi, rdx
  mov rcx, rdx
  mov edx, GENERIC_WRITE | DELETE
  mov r8d, SHARE_ALL
  xor r9d, r9d
  mov dword [rsp + 32], CREATE_NEW
  mov dword [rsp + 40], F_BACKUP | F_LINK
  mov [rsp + 48], r9
  call CreateFileW
  mov rbx, rax
  cmp rax, -1
  je .failed
  mov rcx, r12                                    ; its text, in UTF-8, as WSL has it
  mov edx, edi
  mov r8, [reparse_ptr]
  lea r8, [r8 + 12]
  call if_to_utf8
  mov rdx, [reparse_ptr]
  mov dword [rdx], TAG_LXLINK
  lea ecx, [rax + 4]
  mov [rdx + 4], ecx                              ; (its length in 16 bits, and 16 that are 0)
  mov dword [rdx + 8], 2                          ; (the kind of text)
  lea r9d, [rax + 12]
  mov rcx, rbx
  mov r8, rdx
  mov edx, FSCTL_SET_LINK
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  lea rax, [rsp + 64]
  mov [rsp + 48], rax
  mov qword [rsp + 56], 0
  call DeviceIoControl
  mov edi, eax
  mov rcx, rbx
  call CloseHandle
  xor eax, eax
  test edi, edi
  jnz .out
  mov rcx, rsi                                    ; not on this file system: no empty file instead
  call path_remove
  mov eax, NE_PERM
.out:
  BACK 88, rbx, rsi, rdi, r12
.failed:
  call failed
  jmp .out

; eax = sh_readlink(rcx = a symbolic link's node, rdx = room for PATH_MAX bytes, or 0): NE_OK, and edx
; = the bytes of where it leads, which is there (with no 0 after it); or an error
sh_readlink:
  push rbx
  push rsi
  push rdi
  sub rsp, 80                                     ; + 72: how much Windows says
  mov rsi, rcx
  mov rdi, rdx
  mov eax, NE_INVAL
  cmp byte [rsi + nd_t.kind], NF_LNK
  jne .out
  mov rdx, [path1_ptr]
  call path_of
  mov rcx, rax
  mov eax, NE_LONG
  test rcx, rcx
  jz .out
  mov edx, READ_ATTR
  mov r8d, F_BACKUP | F_LINK
  call open
  mov rbx, rax
  cmp rax, -1
  je .gone
  mov rcx, rax
  mov edx, FSCTL_GET_LINK
  xor r8d, r8d
  xor r9d, r9d
  mov rax, [reparse_ptr]
  mov [rsp + 32], rax
  mov qword [rsp + 40], 16384
  lea rax, [rsp + 72]
  mov dword [rax], 0
  mov [rsp + 48], rax
  mov [rsp + 56], r8
  call DeviceIoControl
  mov rcx, rbx
  mov ebx, eax
  call CloseHandle
  mov eax, NE_IO
  test ebx, ebx
  jz .out
  mov rcx, [reparse_ptr]
  cmp dword [rcx], TAG_LXLINK
  jne .out
  movzx edx, word [rcx + 4]
  sub edx, 4
  jb .out
  lea eax, [rdx + 12]
  cmp eax, [rsp + 72]
  mov eax, NE_IO
  ja .out
  mov eax, NE_LONG
  cmp edx, 2 * PATH_MAX
  ja .out
  add rcx, 12
  mov r8, [reparse_ptr]
  lea r8, [r8 + 8192]
  call if_from_utf8
  mov edx, eax
  mov eax, NE_LONG
  cmp edx, PATH_MAX
  ja .out
  xor eax, eax
  test rdi, rdi
  jz .out
  mov rsi, [reparse_ptr]
  lea rsi, [rsi + 8192]
  mov ecx, edx
  rep movsb
.out:
  BACK 80, rbx, rsi, rdi
.gone:
  call GetLastError
  mov [win_err], eax
  mov rcx, rsi
  call not_open
  jmp .out

; eax = sh_statfs(rcx = a node): NE_OK: edx = the blocks of IO_MAX bytes that its disk has, r8d = how
; many are free, r9d = how many of those are for B2R; or an error.  Of /host: the least that any
; shared folder has, because IRIX asks only there
sh_statfs:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 64                                     ; + 40: for B2R, in all, free
  mov rdi, rcx
  mov r12, -1                                     ; the least so far, and the disk's
  xor r13d, r13d
  call given
  je .all
  call share_of
  mov rbx, rax
  mov esi, 1
  jmp .share
.all:
  mov rbx, [g_shares_ptr]
  mov esi, SHARES
.share:
  cmp dword [rbx + sh_t.node], 0
  je .next
  mov ecx, [rbx + sh_t.node]
  AT rcx
  mov rdx, [path1_ptr]
  call path_open
  test rax, rax
  jz .next
  mov rcx, rax
  lea rdx, [rsp + 40]
  lea r8, [rsp + 48]
  lea r9, [rsp + 56]
  call GetDiskFreeSpaceExW
  test eax, eax
  jz .next
  mov rax, [rsp + 40]
  cmp rax, r12
  jae .next
  mov r12, rax
  mov r13, [rsp + 48]
  mov rax, [rsp + 56]
  mov [rsp + 32], rax
.next:
  add rbx, sh_t_size
  dec esi
  jnz .share
  cmp r12, -1
  jne .some
  xor r12d, r12d
  mov [rsp + 32], r12
.some:
  mov rcx, r13
  call .blocks
  mov edx, eax
  mov rcx, [rsp + 32]
  call .blocks
  mov r8d, eax
  mov rcx, r12
  call .blocks
  mov r9d, eax
  xor eax, eax
  BACK 64, rbx, rsi, rdi, r12, r13
.blocks:                                          ; less than 1 TB, whatever it is: IRIX's df has 31
  shr rcx, 13                                     ; bits for the half KB
  mov eax, 0x7ffffff
  cmp rcx, rax
  cmovb rax, rcx
  ret

; ── listing a folder ────────────────────────────────────────────────────────────────────────────

; eax = sh_dir(rcx = a folder's node, edx = where to go on from, 0: from the start): NE_OK, and sh_next
; has what is in it; or an error.  The place after a file is its number + 1, and they come in the
; order of their numbers: so nothing is left out, or comes twice, when files come and go between two
; questions.  What is in the folder is looked up at the start, and again if it was forgotten since
sh_dir:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov eax, NE_NOTDIR
  cmp byte [rbx + nd_t.kind], NF_DIR
  jne .out
  mov [it_dir], rbx
  xor eax, eax
  mov [it_first], eax
  mov [it_at], eax
  mov r8, rbx
  NUM r8
  mov r9d, [rbx + nd_t.gen]
  lea rdi, [lists]
  mov ecx, LISTS
  mov rdx, rdi                                    ; the one not used for the longest
.list:
  cmp [rdi + ls_t.node], r8d
  jne .next
  cmp [rdi + ls_t.gen], r9d
  je .known
.next:
  mov eax, [rdi + ls_t.used]
  cmp eax, [rdx + ls_t.used]
  cmovb rdx, rdi
  add rdi, ls_t_size
  dec ecx
  jnz .list
  mov rdi, rdx
  jmp .read
.known:
  test esi, esi
  jnz .have
.read:
  mov rcx, rdi
  mov rdx, rbx
  call list_read
  test eax, eax
  jnz .out
  test esi, esi
  jnz .have
  mov rcx, rbx
  xor edx, edx
  call ahead
.have:
  inc dword [list_clock]
  mov eax, [list_clock]
  mov [rdi + ls_t.used], eax
  mov eax, [rdi + ls_t.n]
  mov [it_n], eax
  mov rdx, [rdi + ls_t.ar + ar_t.base]
  mov [it_list], rdx
  test esi, esi
  jz .ok
  mov dword [it_first], 1
  cmp esi, 1
  je .ok
  mov dword [it_first], 2
  xor ecx, ecx                                    ; the first whose number isn't below esi
  mov r8d, eax
.half:
  cmp ecx, r8d
  jae .found
  lea eax, [rcx + r8]
  shr eax, 1
  cmp [rdx + rax*4], esi
  jb .above
  mov r8d, eax
  jmp .half
.above:
  lea ecx, [rax + 1]
  jmp .half
.found:
  mov [it_at], ecx
.ok:
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi

; eax = sh_next(rcx = room for IF_ROOM bytes): the number of the next that is in sh_dir's folder; edx =
; the bytes of its name, which is there, r8d = the place after it; 0: that was all
sh_next:
  push rbx
  push rdi
  sub rsp, 40
  mov rdi, rcx
  mov rbx, [it_dir]
  mov eax, [it_first]
  cmp eax, 1
  ja .file
  inc dword [it_first]
  mov word [rdi], '..'
  lea edx, [rax + 1]
  mov r8d, edx
  mov ecx, [rbx + nd_t.parent]
  test eax, eax
  mov rax, rbx
  jz .self
  test ecx, ecx
  jz .self                                        ; (above /host is /host, here)
  mov eax, ecx
  jmp .out
.self:
  NUM rax
  jmp .out
.file:
  mov eax, [it_at]
  cmp eax, [it_n]
  jae .none
  inc dword [it_at]
  mov rdx, [it_list]
  mov eax, [rdx + rax*4]
  mov [rsp + 32], eax
  mov rcx, rax
  AT rcx
  cmp byte [rcx + nd_t.kind], 0                   ; (gone since)
  je .file
  cmp byte [rcx + nd_t.gone], 0                   ; (taken out of a drop)
  jne .file
  mov rax, rbx
  NUM rax
  cmp [rcx + nd_t.parent], eax
  jne .file
  mov rdx, rdi
  call node_shown
  test eax, eax
  jz .file
  mov edx, eax
  mov eax, [rsp + 32]
  lea r8d, [rax + 1]
.out:
  add rsp, 40
  pop rdi
  pop rbx
  ret
.none:
  xor eax, eax
  jmp .out

; eax = node_shown(rcx = a node, rdx = room for IF_ROOM bytes): its name in IRIX, and its bytes; 0: it
; has none
node_shown:
  mov r8, rdx
  mov rax, rcx
  mov rcx, [rax + nd_t.name]
  movzx edx, word [rax + nd_t.units]
  test rcx, rcx
  jnz if_shown
  push rsi
  push rdi
  mov rcx, rax                                    ; the one it was given
  call share_of
  mov rsi, rax
  mov eax, [rsi + sh_t.bytes]
  add rsi, sh_t.name
  mov rdi, r8
  mov ecx, eax
  rep movsb
  pop rdi
  pop rsi
  ret

; eax = list_read(rcx = an ls_t, rdx = a folder's node): NE_OK: it has the numbers of all that is in
; the folder now; or an error
list_read:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32 + IF_ROOM
  mov rdi, rcx
  mov rbx, rdx
  and dword [rdi + ls_t.node], 0
  cmp qword [rdi + ls_t.ar + ar_t.base], 0
  jne .room
  mov edx, NODES * 4
  call os_reserve                                 ; (.ar is its first field)
  test rax, rax
  jz .io
.room:
  and qword [rdi + ls_t.ar + ar_t.used], 0
  mov rcx, rbx
  call given
  je .given
  mov rdx, [path1_ptr]
  call path_of
  test rax, rax
  jz .long
  mov dword [rdx], '\' | '*' << 16
  mov word [rdx + 4], 0
  mov rcx, rax
  mov r12, rax
  mov edx, 2
  call find
  mov r13, rax
  cmp rax, -1
  jne .entry
  call GetLastError
  mov [win_err], eax
  mov ecx, eax
  cmp eax, ERR_NOFILE                             ; (a drive with nothing on it)
  je .sort
  cmp eax, ERR_NOPATH
  je .gone
  call wrong
  jmp .out
.entry:
  lea rcx, [found + 44]
  mov eax, [rcx]                                  ; "." and ".."
  cmp eax, '.'
  je .next
  cmp eax, '.' | '.' << 16
  jne .name
  cmp word [rcx + 4], 0
  je .next
.name:
  xor esi, esi
.len:
  inc esi
  cmp word [rcx + rsi*2], 0
  jne .len
  mov edx, esi                                    ; one that has no name in IRIX isn't shown
  lea r8, [rsp + 32]
  call if_shown
  test eax, eax
  jz .next
  xor eax, eax
  test dword [found], ATTR_LINK
  jz .kind
  mov rcx, rbx                                    ; (a link: where it leads says whether)
  mov rdx, [path2_ptr]
  lea r8, [found + 44]
  mov r9d, esi
  call path_in
  test rax, rax
  jz .next
.kind:
  mov rcx, rax
  call found_kind
  test eax, eax
  jz .next
  mov rcx, rbx
  lea rdx, [found + 44]
  mov r8d, esi
  mov r9d, eax
  call node_of
  test rax, rax
  jz .nomem
  mov rsi, rax
  NUM rsi
  mov rcx, rdi
  mov edx, 4
  call os_grow
  test rax, rax
  jz .nomem
  mov [rax], esi
.next:
  mov rcx, r13
  lea rdx, [found]
  call FindNextFileW
  test eax, eax
  jnz .entry
  call GetLastError
  mov esi, eax
  mov rcx, r13
  call FindClose
  cmp esi, 18                                     ; ERROR_NO_MORE_FILES
  je .sort
  mov [win_err], esi
  mov ecx, esi
  call wrong
  jmp .out
.sort:
  mov rcx, [rdi + ls_t.ar + ar_t.base]
  mov rdx, [rdi + ls_t.ar + ar_t.used]
  shr edx, 2
  mov [rdi + ls_t.n], edx
  call sort
  mov rax, rbx
  NUM rax
  mov [rdi + ls_t.node], eax
  mov eax, [rbx + nd_t.gen]
  mov [rdi + ls_t.gen], eax
  xor eax, eax
.out:
  add rsp, 32 + IF_ROOM
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.nomem:
  mov rcx, r13
  call FindClose
.io:
  mov eax, NE_IO
  jmp .out
.long:
  mov eax, NE_LONG
  jmp .out
.gone:
  mov eax, NE_IO
  call itself
  je .out
  mov rcx, rbx
  call node_kill
  mov eax, NE_STALE
  jmp .out

.given:
  mov esi, [rbx + nd_t.child]
.one:
  test esi, esi
  jz .sort
  mov r12d, esi
  AT r12
  cmp byte [r12 + nd_t.share], DR_FOLDER
  jne .list
  mov rcx, r12                                    ; (a drop with nothing in it any more isn't listed.
  call stage_left                                 ; The others are: without, a program that is in one
  test eax, eax                                   ; couldn't say where it is, since IRIX's getcwd looks
  jz .skip                                        ; for it there)
.list:
  mov rcx, rdi
  mov edx, 4
  call os_grow
  test rax, rax
  jz .io
  mov [rax], esi
.skip:
  mov esi, [r12 + nd_t.next]
  jmp .one

; sort(rcx = numbers, edx = how many): going up (Shell's sort: most of them are in order as they come)
sort:
  push rsi
  push rdi
  mov r8d, 1
.gap:                                             ; 1, 4, 13, 40, ...
  lea eax, [r8 + r8*2 + 1]
  cmp eax, edx
  jae .pass
  mov r8d, eax
  jmp .gap
.pass:
  mov r9d, r8d
.one:
  cmp r9d, edx
  jae .done
  mov eax, [rcx + r9*4]
  mov r10d, r9d
.move:
  cmp r10d, r8d
  jb .put
  mov r11d, r10d
  sub r11d, r8d
  mov esi, [rcx + r11*4]
  cmp esi, eax
  jbe .put
  mov [rcx + r10*4], esi
  mov r10d, r11d
  jmp .move
.put:
  mov [rcx + r10*4], eax
  inc r9d
  jmp .one
.done:
  mov eax, r8d                                    ; / 3
  mov r8d, 0xaaaaaaab
  imul rax, r8
  shr rax, 33
  mov r8d, eax
  test eax, eax
  jnz .pass
  pop rdi
  pop rsi
  ret

; ── handles and mounting ────────────────────────────────────────────────────────────────────────

; eax = sh_find(rcx = a handle): NE_OK, and rdx = the node that it is for; or NE_STALE
sh_find:
  cmp dword [rcx], MAGIC
  jne .no
  mov eax, [rcx + 4]
  cmp eax, [run]
  jne .no
  mov edx, [rcx + 8]
  test edx, edx
  jz .no
  shl rdx, 6
  cmp rdx, [nodes + ar_t.used]
  jae .no
  add rdx, [nd_base]
  mov eax, [rcx + 12]
  cmp eax, [rdx + nd_t.gen]
  jne .no
  cmp byte [rdx + nd_t.kind], 0
  je .no
  xor eax, eax
  ret
.no:
  mov eax, NE_STALE
  ret

; sh_handle(rcx = a node, rdx = room for FH_BYTES bytes): its handle
sh_handle:
  mov dword [rdx], MAGIC
  mov eax, [run]
  mov [rdx + 4], eax
  mov rax, rcx
  NUM rax
  mov [rdx + 8], eax
  mov eax, [rcx + nd_t.gen]
  mov [rdx + 12], eax
  xor eax, eax
  mov [rdx + 16], rax
  mov [rdx + 24], rax
  ret

; eax = sh_mount(rcx = a path, edx = its bytes): NE_OK, and rdx = the node of the folder that it leads
; to from /host: "/" is all that is shared, "/NAME" one of them; or an error
sh_mount:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  mov rbx, [nd_base]
  add rbx, nd_t_size
.slash:
  test edi, edi
  jz .end
  cmp byte [rsi], '/'
  jne .name
  inc rsi
  dec edi
  jmp .slash
.name:
  xor r8d, r8d
.len:
  inc r8d
  cmp r8d, edi
  jae .look
  cmp byte [rsi + r8], '/'
  jne .len
.look:
  mov rcx, rbx
  mov rdx, rsi
  add rsi, r8
  sub edi, r8d
  call look
  test eax, eax
  jnz .out
  mov rbx, rdx
  jmp .slash
.end:
  mov eax, NE_NOTDIR
  cmp byte [rbx + nd_t.kind], NF_DIR
  jne .out
  cmp dword [rbx + nd_t.parent], 0
  jne .ok
  mov dword [g_mounted], 1
  mov dword [news], 1
.ok:
  mov rdx, rbx
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi

; ── sharing a folder ────────────────────────────────────────────────────────────────────────────

; eax = share_init(): /host, with nothing in it yet: 1; 0: no memory.  (The main thread, before the
; others start; again does nothing)
share_init:
  push rbx
  sub rsp, 32
  mov eax, 1
  cmp dword [run], 0
  jne .out
  lea rcx, [nodes]
  mov edx, NODES * nd_t_size
  call os_reserve
  test rax, rax
  jz .out
  mov [nd_base], rax
  lea rcx, [drops]
  mov edx, DROPS * sh_t_size
  call os_reserve
  test rax, rax
  jz .out
  lea rcx, [pieces]
  mov rdx, PIECES
  call os_reserve
  test rax, rax
  jz .out
  lea rcx, [nodes]
  mov edx, 2 * nd_t_size                          ; (0 isn't a number)
  call os_grow
  test rax, rax
  jz .out
  mov byte [rax + nd_t_size + nd_t.kind], NF_DIR
  call now
  mov [top_date], rax
  rdtsc
  or eax, 1
  mov [run], eax
  mov eax, 1
.out:
  BACK 32, rbx

; share_enter(), share_leave(): what is here is for this thread alone in between
share_enter:
  lea rcx, [share_lock]
  jmp AcquireSRWLockExclusive
share_leave:
  lea rcx, [share_lock]
  jmp ReleaseSRWLockExclusive

; eax = share_add(rcx = a folder's path, UTF-16, edx = 1: IRIX may only read it): 0: IRIX has it in
; /host, and rdx = its sh_t; SE_TWICE: rdx = the one it has already; else SE_FULL, SE_NOMEM or Windows'
; error
share_add:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 80                                     ; + 64: the units of r12's, + 68: the drive's number
  mov rsi, rcx
  mov r15d, edx
  call share_enter
  mov ecx, SE_NOMEM
  cmp dword [run], 0                              ; (share_init had no memory)
  je .error
  mov rcx, rsi
  mov rdx, [path1_ptr]
  call if_path
  mov ecx, 206
  test rax, rax
  jz .error
  mov r12, rax                                    ; r12 = the path, r13 = as people write it, r14 = its
  mov r13, rdx                                    ;   end
  mov r14, r8

  ; a folder?  And what it really is called, if a link leads to it
  mov dword [r14], '\'
  mov rcx, rax
  mov edx, READ_ATTR
  mov r8d, F_BACKUP
  call open
  mov word [r14], 0
  mov rbx, rax
  cmp rax, -1
  je .closed
  mov rcx, rax
  call st_handle
  mov edi, eax
  mov rcx, rbx
  xor edx, edx
  xor r8d, r8d
  lea r9, [rsp + 68]
  mov [r9], edx                                   ; (0: it isn't to be had)
  mov [rsp + 32], rdx
  mov [rsp + 40], rdx
  mov [rsp + 48], rdx
  mov [rsp + 56], rdx
  call GetVolumeInformationByHandleW
  mov rcx, rbx
  mov rdx, [path2_ptr]
  mov r8d, IF_UNITS
  xor r9d, r9d
  call GetFinalPathNameByHandleW
  mov esi, eax
  mov rcx, rbx
  call CloseHandle
  mov ecx, [win_err]
  test edi, edi
  jz .error
  mov ecx, ERR_NOTDIR
  test dword [g_st + st_t.attr], ATTR_DIR
  jz .error
  lea eax, [rsi - 1]
  cmp eax, IF_UNITS - 1
  jb .final
  mov rsi, r14                                    ; (not to be had: then as it is)
  sub rsi, r12
  shr esi, 1
  jmp .path
.final:
  mov r12, [path2_ptr]
  cmp word [r12 + rsi*2 - 2], '\'
  jne .path
  dec esi
  mov word [r12 + rsi*2], 0
.path:
  mov [rsp + 64], esi

  ; shared already?  And a place for it
  xor edi, edi
  mov rbx, [g_shares_ptr]
  mov esi, SHARES
.place:
  mov eax, [rbx + sh_t.node]
  or eax, [rbx + sh_t.news]
  jnz .used
  test rdi, rdi
  cmovz rdi, rbx
  jmp .next
.used:
  cmp dword [rbx + sh_t.node], 0
  je .next
  mov rcx, r12
  mov edx, -1
  mov r8, [rbx + sh_t.path]
  mov r9d, -1
  mov dword [rsp + 32], 1                         ; (capitals don't matter)
  call CompareStringOrdinal
  cmp eax, 2                                      ; CSTR_EQUAL
  je .twice
.next:
  add rbx, sh_t_size
  dec esi
  jnz .place
  mov ecx, SE_FULL
  test rdi, rdi
  jz .error
  mov rbx, rdi

  ; its name in IRIX: the folder's own, or a drive's letter
  mov rsi, r14
.front:
  cmp rsi, r13
  jbe .last
  cmp word [rsi - 2], '\'
  je .last
  sub rsi, 2
  jmp .front
.last:
  mov rdx, r14
  sub rdx, rsi
  shr edx, 1                                      ; its units
  cmp edx, 2
  jne .named
  cmp word [rsi + 2], ':'
  jne .named
  dec edx
.named:
  mov rcx, rsi
  lea r8, [rbx + sh_t.name]
  call if_shown
  test eax, eax
  jnz .alone
  mov rax, "folder"
  mov [rbx + sh_t.name], rax
  mov eax, 6
.alone:
  mov [rbx + sh_t.bytes], eax
  mov rcx, rbx
  mov rdx, [nd_base]
  add rdx, nd_t_size
  call name_apart

  ; its path, both ways, in one piece of memory
  mov edi, [rsp + 64]
  mov rax, r14
  sub rax, r13
  lea ecx, [rax + rdi*2 + 4]
  call piece_new
  mov ecx, SE_NOMEM
  test rax, rax
  jz .error
  mov [rbx + sh_t.path], rax
  mov [rbx + sh_t.units], edi
  lea ecx, [rdi + 1]
  mov rsi, r12
  mov rdi, rax
  rep movsw
  mov [rbx + sh_t.shown], rdi
  mov rcx, r14
  sub rcx, r13
  shr ecx, 1
  inc ecx
  mov rsi, r13
  rep movsw
  mov [rbx + sh_t.ro], r15d

  ; and it is there
  mov rcx, [nd_base]
  add rcx, nd_t_size
  xor edx, edx
  xor r8d, r8d
  mov r9d, NF_DIR
  call node_new
  mov ecx, SE_NOMEM
  test rax, rax
  jz .free
  mov r8, rax
  mov rax, rbx
  mov rcx, [g_shares_ptr]
  sub rax, rcx
  xor edx, edx
  mov ecx, sh_t_size
  div rcx
  mov [r8 + nd_t.share], al
  NUM r8
  mov [rbx + sh_t.node], r8d
  mov eax, [rsp + 68]
  test eax, eax
  cmovz eax, r8d                                  ; (a drive without a number: none of the others)
  mov [rbx + sh_t.disk], eax
  mov dword [rbx + sh_t.news], SN_NEW
  call changed
  xor esi, esi
.out:
  call share_leave
  mov eax, esi
  mov rdx, rbx
  BACK 80, rbx, rsi, rdi, r12, r13, r14, r15
.twice:
  mov ecx, SE_TWICE
.error:
  mov esi, ecx
  jmp .out
.closed:
  call GetLastError
  mov esi, eax
  jmp .out
.free:
  mov esi, ecx
  mov rcx, rbx
  call path_free
  jmp .out

; changed(): /host isn't what it was
changed:
  sub rsp, 40
  call now
  mov [top_date], rax
  mov dword [news], 1
  add rsp, 40
  ret

; path_free(rcx = an sh_t)
path_free:
  mov rax, rcx
  mov rcx, [rax + sh_t.path]
  and qword [rax + sh_t.path], 0
  jmp piece_free

; name_apart(rcx = an sh_t, not in use yet, with its name, rdx = /host's node, or a drop's folder's): no
; other there has that name: "~1" and so on at its end, or before its last dot; and a 0 after it
name_apart:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32 + IF_ROOM
  mov rbx, rcx
  mov r13, rdx
  xor r12d, r12d
  lea rsi, [rbx + sh_t.name]                      ; its own name, for all the tries
  lea rdi, [rsp + 32]
  mov ecx, IF_ROOM / 8
  rep movsq
  mov esi, [rbx + sh_t.bytes]
.try:
  mov rcx, r13
  lea rdx, [rbx + sh_t.name]
  mov r8d, [rbx + sh_t.bytes]
  mov byte [rdx + r8], 0
  call named
  test rax, rax
  jz .out
  inc r12d
  lea rcx, [rsp + 32]
  mov edx, esi
  mov r8d, r12d
  lea r9, [rbx + sh_t.name]
  call if_apart
  mov [rbx + sh_t.bytes], eax
  jmp .try
.out:
  add rsp, 32 + IF_ROOM
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; share_drop(ecx = a place in g_shares): that folder isn't shared any more
share_drop:
  push rbx
  sub rsp, 32
  imul ecx, ecx, sh_t_size
  mov rbx, [g_shares_ptr]
  add rbx, rcx
  call share_enter
  mov ecx, [rbx + sh_t.node]
  test ecx, ecx
  jz .out
  AT rcx
  call node_kill
  and dword [rbx + sh_t.node], 0
  mov dword [rbx + sh_t.news], SN_OLD             ; (its place is free once the log has said so)
  call changed
.out:
  call share_leave
  BACK 32, rbx

; ── what was dropped on the window ──────────────────────────────────────────────────────────────

; eax = stage_new(): a folder /host/.dropN for what is dropped at one time, with nothing in it yet: its
; number, for the two below, and rdx = its name there, with a 0 after it; 0: no memory.  (These take
; share_lock themselves: a drop's thread)
stage_new:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  call share_enter
  xor edi, edi
  cmp dword [run], 0
  je .out
  lea rcx, [drops]
  mov edx, sh_t_size
  call os_grow                                    ; (zeros)
  test rax, rax
  jz .out
  mov rbx, rax
  lea rax, [w_nowhere]
  mov [rbx + sh_t.path], rax
  mov dword [rbx + sh_t.units], W_NOWHERE
.name:
  inc dword [drop_n]
  mov rax, ".drop"
  mov [rbx + sh_t.name], rax
  lea rsi, [rbx + sh_t.name + 5]                  ; the number after it: its digits, from the last
  mov eax, [drop_n]
  mov r8d, 10
  xor ecx, ecx
.count:
  inc ecx
  xor edx, edx
  div r8d
  test eax, eax
  jnz .count
  lea eax, [rcx + 5]
  mov [rbx + sh_t.bytes], eax
  mov byte [rsi + rcx], 0
  mov eax, [drop_n]
.digit:
  xor edx, edx
  div r8d
  add edx, '0'
  mov [rsi + rcx - 1], dl
  dec ecx
  jnz .digit
  mov rcx, [nd_base]
  add rcx, nd_t_size
  mov rsi, rcx
  lea rdx, [rbx + sh_t.name]
  mov r8d, [rbx + sh_t.bytes]
  call named                                      ; (a shared folder may be called that)
  test rax, rax
  jnz .name
  mov rcx, rsi
  mov rdx, rbx
  mov r8d, DR_FOLDER
  mov r9d, NF_DIR
  call stage_node
  test rax, rax
  jz .out
  mov rsi, rax
  mov edi, [rbx + sh_t.node]
  call now
  mov [rsi + nd_t.when], rax
  mov [top_date], rax
.out:
  call share_leave
  mov eax, edi
  lea rdx, [rbx + sh_t.name]
  BACK 32, rbx, rsi, rdi

; rax = stage_node(rcx = the node of the folder it is in, rdx = its sh_t, r8d = DR_*, r9d = NF_*): a new
; node for it; 0: no memory
stage_node:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rdx
  mov esi, r8d
  mov dword [rbx + sh_t.ro], RO_DROP
  mov dword [rbx + sh_t.disk], DISK_DROP
  xor edx, edx
  xor r8d, r8d
  call node_new
  test rax, rax
  jz .out
  mov [rax + nd_t.share], sil
  mov r8, rax
  mov rax, rbx
  sub rax, [drops + ar_t.base]
  xor edx, edx
  mov ecx, sh_t_size
  div rcx
  mov [r8 + nd_t.item], eax
  mov rax, r8
  NUM r8
  mov [rbx + sh_t.node], r8d
.out:
  BACK 40, rbx, rsi

; eax = stage_add(ecx = a drop's number, rdx = a file's or a folder's path, UTF-16): 0: it is in the
; drop's folder, and rdx = its sh_t, with its name there; else why not: SE_BIG, SE_NOMEM or Windows'
; error
stage_add:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov r15d, ecx
  mov rsi, rdx
  call share_enter
  mov rcx, rsi
  mov rdx, [path1_ptr]
  call if_path
  mov esi, 206
  test rax, rax
  jz .out
  mov r12, rax                                    ; r12 = the path, r13 = as people write it, r14 = its
  mov r13, rdx                                    ;   end
  mov r14, r8

  ; Windows lets B2R read it?  What is it, and what is it really called, if a link leads to it
  cmp word [r14 - 2], ':'
  jne .open
  mov dword [r14], '\'                            ; (a whole drive)
.open:
  mov rcx, r12
  mov edx, READ_DATA | READ_ATTR
  mov r8d, F_BACKUP
  call open
  mov word [r14], 0
  mov rbx, rax
  cmp rax, -1
  je .closed
  mov rcx, rax
  call st_handle
  mov edi, eax
  mov rcx, rbx
  mov rdx, [path2_ptr]
  mov r8d, IF_UNITS
  xor r9d, r9d
  call GetFinalPathNameByHandleW
  mov esi, eax
  mov rcx, rbx
  call CloseHandle
  test edi, edi
  mov eax, [win_err]
  jz .error
  mov edi, NF_DIR
  test dword [g_st + st_t.attr], ATTR_DIR
  jnz .kind
  mov edi, NF_REG
  cmp qword [g_st + st_t.size], SIZE_MAX
  mov eax, SE_BIG
  ja .error
.kind:
  lea eax, [rsi - 1]
  cmp eax, IF_UNITS - 1
  jb .final
  mov rsi, r14                                    ; (not to be had: then as it is)
  sub rsi, r12
  shr esi, 1
  jmp .path
.final:
  mov r12, [path2_ptr]
  cmp word [r12 + rsi*2 - 2], '\'
  jne .path
  dec esi
.path:

  ; its path, in memory of its own
  lea rcx, [drops]
  mov edx, sh_t_size
  call os_grow
  test rax, rax
  jz .nomem
  mov rbx, rax
  mov [rbx + sh_t.units], esi
  lea ecx, [rsi*2 + 2]
  call piece_new
  test rax, rax
  jz .nomem
  mov [rbx + sh_t.path], rax
  mov r8d, edi
  mov rdi, rax
  mov ecx, esi
  mov rsi, r12
  rep movsw
  mov [rdi], cx
  mov edi, r8d

  ; its name there: its own, as a copy of it would have (host/copy.asm); a drive's letter
  cmp word [r14 - 2], ':'
  jne .front
  mov word [r14 - 2], 0
  sub r14, 2
.front:
  cmp r14, r13
  jbe .last
  cmp word [r14 - 2], '\'
  je .last
  sub r14, 2
  jmp .front
.last:
  mov rcx, r14
  lea rdx, [rbx + sh_t.name]
  call if_name
  mov [rbx + sh_t.bytes], eax
  mov rcx, rbx
  mov edx, r15d
  AT rdx
  call name_apart                                 ; (files of two folders may have one name)

  mov ecx, r15d
  AT rcx
  mov rdx, rbx
  mov r8d, DR_THING
  mov r9d, edi
  call stage_node
  test rax, rax
  jz .nomem
  xor esi, esi
.out:
  call share_leave
  mov eax, esi
  mov rdx, rbx
  BACK 32, rbx, rsi, rdi, r12, r13, r14, r15
.closed:
  call GetLastError
.error:
  mov esi, eax
  jmp .out
.nomem:
  mov esi, SE_NOMEM
  jmp .out

; eax = stage_seen(ecx = a drop's number): how many of the things in it IRIX has looked for, and found;
; edx = how many it has begun with (SEEN_USED); r8d = how many it has taken out, as it does with what it
; has moved
stage_seen:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, ecx
  call share_enter
  mov ecx, ebx
  AT rcx
  xor ebx, ebx
  xor esi, esi
  xor edi, edi
  mov ecx, [rcx + nd_t.child]
.thing:
  test ecx, ecx
  jz .all
  AT rcx
  bt dword [rcx + nd_t.seen], 0                   ; SEEN_FOUND,
  adc ebx, 0
  bt dword [rcx + nd_t.seen], 1                   ;   SEEN_USED
  adc esi, 0
  movzx eax, byte [rcx + nd_t.gone]
  add edi, eax
  mov ecx, [rcx + nd_t.next]
  jmp .thing
.all:
  call share_leave
  mov eax, ebx
  mov edx, esi
  mov r8d, edi
  BACK 32, rbx, rsi, rdi

; eax = stage_left(rcx = the node of a drop's folder): how many things are still in it, for IRIX.
; Clobbers rcx, rdx
stage_left:
  xor edx, edx
  mov ecx, [rcx + nd_t.child]
.thing:
  test ecx, ecx
  jz .all
  AT rcx
  cmp byte [rcx + nd_t.gone], 1
  adc edx, 0
  mov ecx, [rcx + nd_t.next]
  jmp .thing
.all:
  mov eax, edx
  ret

; ── the rest ────────────────────────────────────────────────────────────────────────────────────

; eax = share_idle(): what nobody has used for a while is closed; for how many ms that can wait now, -1:
; for ever.  (Between questions, in share_enter)
share_idle:
  push rbx
  sub rsp, 32
  call GetTickCount64
  mov rbx, rax
  sub rax, [looked]
  mov edx, LOOK_MS
  cmp rax, rdx
  mov eax, edx
  jb .out
  mov [looked], rbx
  mov ecx, FILE_MS
  call files_shut
  test eax, eax
  mov eax, LOOK_MS
  mov edx, -1
  cmovz eax, edx
.out:
  BACK 32, rbx

; share_tick(): what there is to say of the shared folders, in the log (the main thread, which doesn't
; wait for the server: then it is said the next time)
share_tick:
  cmp dword [news], 0
  jne .go
  ret
.go:
  push rbx
  push rsi
  sub rsp, 40
  lea rcx, [share_lock]
  call TryAcquireSRWLockExclusive
  test al, al
  jz .out
  and dword [news], 0
  mov rbx, [g_shares_ptr]
  mov esi, SHARES
.share:
  cmp dword [rbx + sh_t.news], 0
  je .next
  lea rcx, [s_head]
  call log_str
  lea rcx, [rbx + sh_t.name]
  call log_str
  mov eax, [rbx + sh_t.news]
  and dword [rbx + sh_t.news], 0
  cmp eax, SN_OLD
  je .old
  lea rcx, [s_is]
  call log_str
  mov rcx, [rbx + sh_t.shown]
  call log_wide
  cmp dword [rbx + sh_t.ro], 0
  je .said
  lea rcx, [s_ro]
  call log_str
  jmp .said
.old:
  lea rcx, [s_was]
  call log_str
  mov rcx, rbx
  call path_free
.said:
  call log_nl
.next:
  add rbx, sh_t_size
  dec esi
  jnz .share
  cmp dword [g_mounted], 1
  jne .leave
  mov dword [g_mounted], 2
  lea rcx, [s_mounted]
  call log_str
  call log_nl
.leave:
  call share_leave
.out:
  BACK 40, rbx, rsi
