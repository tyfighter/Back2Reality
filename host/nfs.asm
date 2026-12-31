;
; nfs.asm - B2R's file server: how IRIX gets at the folders that are shared with it.  It is NFS
; version 2 over UDP, which every IRIX has in its kernel, and the two small servers that a mount asks
; first, the portmapper and mountd; all on B2R's own machine on the guest's Ethernet
; (host/link.asm).  What a file is and does is host/share.asm's.  docs/files.md "Shared folders" describes the whole
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A question is one datagram, and so is its answer, both in XDR: words of 32 bits, the high byte
;  first, and strings padded to whole words.  One thread answers them, one after another, in the order
;  they came (link_udp).  IRIX's client asks one at a time anyway: neither 5.3 nor 6.2 starts a biod,
;  so what counts is how long one takes, and that is some 20 us for 8 KB that Windows has in memory.
;
;  Who asks again because no answer came gets the first one's answer, without this module
;  (host/link.asm), so nothing is removed or renamed twice.
;
;  Every length in a question is the guest's word and is checked before it is used.  What doesn't add
;  up is answered with "garbage arguments", and what isn't even a question with nothing.
;
;  Sources: RFC 1057 (RPC, the portmapper), RFC 1094 (NFS version 2, MOUNT version 1), IRIX 6.5.5's
;  client and SGI's small servers for it.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "share.inc"
%include "link.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

global nfs_start, nfs_report, nfs_call, g_nfs_calls

extern link_udp, link_answer                      ; (host/link.asm)
extern share_init, share_enter, share_leave, share_idle, g_shares_ptr, g_st, g_asker ; (share.asm)
extern sh_find, sh_handle, sh_asker, sh_date, sh_stat, sh_lookup, sh_read, sh_write, sh_setattr
extern sh_create, sh_mkdir, sh_remove, sh_rename, sh_link, sh_symlink, sh_readlink, sh_statfs
extern sh_dir, sh_next, sh_mount
extern os_thread                                  ; (sys/osutil.asm)
extern log_str, log_dec, log_nl                   ; (sys/log.asm)

; a number as it lies in a question or an answer
%define BE(x) ((((x) & 0xff) << 24) | (((x) & 0xff00) << 8) | (((x) >> 8) & 0xff00) | (((x) >> 24) & 0xff))

PROG_MAP      equ 100000                          ; the portmapper, NFS, mountd
PROG_NFS      equ 100003
PROG_MOUNT    equ 100005
AUTH_UNIX     equ 1
AUTH_MAX      equ 400                             ; the longest credentials
HEAD          equ 24                              ; an answer's first words, up to what was asked for
ATTR          equ 68                              ; a file's attributes in an answer
BLOCK         equ 512                             ; what IRIX counts a file's blocks in

; nfs_call's: r12 = what comes next in the question, r13 = its end, rdi = where the answer goes on.
; Whoever finds that the question doesn't add up, or has all of the answer, in a procedure or in
; what it called, jumps to one of garbage, answer, done and out (rsp is in `frame`)

; a word of the answer: what a 32-bit register or a variable has, or a number.  Clobbers eax
%macro PUT 1
%ifnidn %1, eax
  mov eax, %1
%endif
  bswap eax
  stosd
%endmacro
%macro PUTN 1
%if %1
  mov eax, BE(%1)
%else
  xor eax, eax
%endif
  stosd
%endmacro

section .rdata
align 8, db 0
nfs_procs:    ADDRS done, n_getattr, n_setattr, done, n_lookup, n_readlink, n_read, done
              ADDRS n_write, n_create, n_remove, n_rename, n_link, n_symlink, n_mkdir, n_remove
              ADDRS n_readdir, n_statfs
nfs_procs_end: ADDRS
NFS_PROCS     equ (nfs_procs_end - nfs_procs) / 8
mount_procs:  ADDRS done, m_mount, nothing, done, done, m_exports, m_exports
mount_procs_end: ADDRS
MOUNT_PROCS   equ (mount_procs_end - mount_procs) / 8
map_procs:    ADDRS done, nothing, nothing, p_port, p_dump, out   ; (the last is asked of every machine at
                                                  ; once: who hasn't got it says nothing)
map_procs_end: ADDRS
MAP_PROCS     equ (map_procs_end - map_procs) / 8
; what is there: program, version, port
served:       dd PROG_MAP, 2, 111, PROG_NFS, 2, 2049, PROG_MOUNT, 1, 2049
SERVED        equ 3

s_report:     db "b2r: shared folders: ", 0
s_calls:      db " questions from IRIX, ", 0
s_read:       db " KB read, ", 0
s_written:    db " KB written", 0

section .bss
alignb 8
g_nfs_calls:  resq 1                              ; how many questions so far,
n_read_b:     resq 1                              ;   and the bytes read and written
n_written_b:  resq 1
wait_ms:      resd 1                              ; share_idle's
flavour:      resd 1                              ; how the one who asks says who he is
sa:           resb sa_t_size
alignb 8
frame:        resq 1                              ; nfs_call's rsp

section .text

; nfs_start(): the server (the main thread, once the machine is there)
nfs_start:
  sub rsp, 40
  call share_init
  test eax, eax
  jz .out
  or dword [wait_ms], -1
  lea rcx, [server]
  xor edx, edx
  xor r8d, r8d
  call os_thread
.out:
  add rsp, 40
  ret

; nfs_report(): what it did, for the log's end, if it was asked anything
nfs_report:
  cmp qword [g_nfs_calls], 0
  jne .go
  ret
.go:
  sub rsp, 40
  lea rcx, [s_report]
  call log_str
  mov rcx, [g_nfs_calls]
  call log_dec
  lea rcx, [s_calls]
  call log_str
  mov rcx, [n_read_b]
  shr rcx, 10
  call log_dec
  lea rcx, [s_read]
  call log_str
  mov rcx, [n_written_b]
  shr rcx, 10
  call log_dec
  lea rcx, [s_written]
  call log_str
  call log_nl
  add rsp, 40
  ret

; DWORD server(): questions, for the rest of the run
server:
  push rbx
  sub rsp, 32
.next:
  mov ecx, [wait_ms]
  call link_udp
  mov rbx, rax
  call share_enter
  test rbx, rbx
  jz .idle
  mov rcx, rbx
  call nfs_call
.idle:
  call share_idle
  mov [wait_ms], eax
  call share_leave
  test rbx, rbx
  jz .next
  call link_answer
  jmp .next

; nfs_call(rcx = a ud_t with a question): its answer is there as well, .alen bytes, 0: there is none to
; be had.  (Between share_enter and share_leave)
nfs_call:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 56
  mov [frame], rsp
  mov rbx, rcx
  lea r12, [rbx + ud_t.data]
  lea rdi, [rbx + ud_t.adata]
  mov eax, [rbx + ud_t.len]
  lea r13, [r12 + rax]
  and dword [rbx + ud_t.alen], 0
  cmp eax, 40                                     ; (RPC's own part is that long, at least)
  jb out
  mov eax, [r12]                                  ; its number,
  cmp dword [r12 + 4], 0                          ;   and that it is a question
  jne out
  inc qword [g_nfs_calls]
  stosd
  PUTN 1                                          ; an answer: taken, no verifier, and done
  xor eax, eax
  stosq
  stosq
  cmp dword [r12 + 8], BE(2)                      ; RPC's version
  jne .version
  movbe r14d, [r12 + 12]                          ; the program, its version, and what it is to do
  movbe r15d, [r12 + 16]
  movbe ebp, [r12 + 20]
  add r12, 24

  call auth                                       ; who asks
  mov [flavour], ecx
  dec ecx                                         ; (AUTH_UNIX)
  jnz .known
  cmp esi, 20
  jb .denied
  movbe eax, [r8 + 4]                             ; his machine's name is of no interest
  cmp eax, 255
  ja .denied
  add eax, 3
  and eax, ~3
  lea edx, [rax + 16]                             ; (his clock, the length before it, user and group)
  cmp edx, esi
  ja .denied
  cmp r14d, PROG_NFS                              ; (only the kernel's word for the time is sure to be
  jne .known                                      ; that)
  movbe ecx, [r8]
  movbe edx, [r8 + rax + 8]
  movbe r8d, [r8 + rax + 12]
  call sh_asker
.known:
  call auth                                       ; (a "verifier", which AUTH_UNIX has no use for)

  mov ecx, 2                                      ; the lowest version there is, and the highest
  mov edx, ecx
  cmp r14d, PROG_NFS
  je .nfs
  cmp r14d, PROG_MOUNT
  je .mount
  cmp r14d, PROG_MAP
  jne .noprogram
  lea r8, [map_procs]
  mov r9d, MAP_PROCS
  jmp .program
.mount:
  dec ecx                                         ; (version 2 is the same but for one procedure)
  lea r8, [mount_procs]
  mov r9d, MOUNT_PROCS
  jmp .program
.nfs:
  lea r8, [nfs_procs]
  mov r9d, NFS_PROCS
  cmp dword [flavour], AUTH_UNIX
  je .program
  test ebp, ebp                                   ; (anybody may ask whether it is there)
  jnz .weak
.program:
  cmp r15d, ecx
  jb .mismatch
  cmp r15d, edx
  ja .mismatch
  cmp ebp, r9d
  jae .noprocedure
  jmp [r8 + rbp*8]

.noprogram:
  mov dword [rdi - 4], BE(1)
  jmp done
.mismatch:
  mov dword [rdi - 4], BE(2)
  PUT ecx
  PUT edx
  jmp done
.noprocedure:
  mov dword [rdi - 4], BE(3)
  jmp done
.version:                                         ; denied: RPC 2 to 2 is spoken here
  mov dword [rdi - 16], BE(1)
  mov eax, BE(2)
  mov [rdi - 8], eax
  mov [rdi - 4], eax
  jmp done
.weak:
  mov edx, 5                                      ; "too weak"
  jmp .deny
.denied:
  mov edx, 1                                      ; "bad credentials"
.deny:
  lea rdi, [rbx + ud_t.adata + 8]
  PUTN 1
  stosd
  PUT edx
  jmp done

; what a procedure ends with.  garbage: the question doesn't add up; nothing: a 0; answer: eax =
; NE_*, and that is all; done: the answer is there, up to rdi; out: there is none
garbage:
  lea rdi, [rbx + ud_t.adata + HEAD]
  mov dword [rdi - 4], BE(4)
  jmp done
nothing:
  PUTN 0
  jmp done
answer:
  call status
done:
  lea rax, [rbx + ud_t.adata]
  sub edi, eax
  mov [rbx + ud_t.alen], edi
out:
  mov rsp, [frame]
  add rsp, 56
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  ret

; ── the question's parts, and the answer's ─────────────────────────────────────────────────────────

; auth(): who asks, or the "verifier" behind it: ecx = its kind, esi = its bytes, r8 = where they
; are.  What can't be one is denied.  Clobbers rax
auth:
  call a_word
  mov ecx, eax
  call a_word
  mov esi, eax
  mov r8, r12
  cmp eax, AUTH_MAX
  ja nfs_call.denied
  add eax, 3
  and eax, ~3
  add r12, rax
  cmp r12, r13
  ja nfs_call.denied
  ret

; eax = a_word(): the next word
a_word:
  add r12, 4
  cmp r12, r13
  ja garbage
  movbe eax, [r12 - 4]
  ret

; rdx, r8d = string(): where the next string is, and its bytes, PATH_MAX at most (string_to: edx).
; Clobbers rax
string:
  mov edx, PATH_MAX
string_to:
  call a_word
  cmp eax, edx
  ja garbage
  mov r8d, eax
  mov rdx, r12
  add eax, 3
  and eax, ~3
  add r12, rax
  cmp r12, r13
  ja garbage
  ret

; rcx = handle(): the next handle's node; if it has none, that is the answer.  Clobbers the volatile
; registers
handle:
  sub rsp, 40
  mov rcx, r12
  add r12, FH_BYTES
  cmp r12, r13
  ja garbage
  call sh_find
  test eax, eax
  jnz answer
  mov rcx, rdx
  add rsp, 40
  ret

; r9 = sattr(): what is to be set, in sa.  Clobbers rax, r10
sattr:
  lea rax, [r12 + sa_t_size]
  cmp rax, r13
  ja garbage
  lea r9, [sa]
  xor r10d, r10d
.word:
  movbe eax, [r12]
  mov [r9 + r10*4], eax
  add r12, 4
  inc r10d
  cmp r10d, sa_t_size / 4
  jb .word
  ret

; status(eax = NE_*): into the answer; if it isn't NE_OK, that is all.  Clobbers eax
status:
  bswap eax
  stosd
  test eax, eax
  jnz done
  ret

; its_handle(eax = NE_*, rdx = a node): status, and the node's handle
its_handle:
  sub rsp, 40
  call status
  mov rcx, rdx
  mov rdx, rdi
  call sh_handle
  add rdi, FH_BYTES
  add rsp, 40
  ret

; pad(esi = the bytes before rdi): zeros up to a whole word.  Clobbers eax, esi
pad:
  xor eax, eax
.next:
  test esi, 3
  jz .out
  stosb
  inc esi
  jmp .next
.out:
  ret

; put_attr(): g_st into the answer, for whoever asks: he is its owner
put_attr:
  push rsi
  sub rsp, 32
  lea rsi, [g_st]
  mov edx, [rsi + st_t.kind]
  PUT edx
  mov eax, 0o100000                               ; IRIX's bits for that kind
  mov ecx, 0o040000
  cmp edx, NF_DIR
  cmove eax, ecx
  mov ecx, 0o120000
  cmp edx, NF_LNK
  cmove eax, ecx
  or eax, [rsi + st_t.mode]
  PUT eax
  PUT [rsi + st_t.links]
  PUT [g_asker]
  PUT [g_asker + 4]
  mov edx, [rsi + st_t.size]
  PUT edx
  PUTN IO_MAX
  PUTN 0                                          ; (a device's number)
  lea eax, [rdx + BLOCK - 1]
  shr eax, 9
  PUT eax
  PUT [rsi + st_t.disk]
  PUT [rsi + st_t.id]
  mov rcx, [rsi + st_t.atime]
  call .date
  mov rcx, [rsi + st_t.mtime]
  call .date
  mov rcx, [rsi + st_t.ctime]
  call .date
  add rsp, 32
  pop rsi
  ret
.date:
  sub rsp, 40
  call sh_date
  PUT eax
  PUT edx
  add rsp, 40
  ret

; ── NFS ────────────────────────────────────────────────────────────────────────────────────────────

n_getattr:
  call handle
  call sh_stat
attributes:                                       ; eax = NE_*, and g_st
  call status
.put:
  call put_attr
  jmp done

n_setattr:
  call handle
  call sattr
  mov rdx, r9
  call sh_setattr
  jmp attributes

n_lookup:
  call handle
  call string
  call sh_lookup
a_file:                                           ; eax = NE_*, rdx = its node, and g_st
  call its_handle
  jmp attributes.put

n_create:
  call handle
  call string
  call sattr
  call sh_create
  jmp a_file

n_mkdir:                                          ; (Windows has no use for what it says of it)
  call handle
  call string
  call sh_mkdir
  jmp a_file

n_readlink:
  call handle
  lea rdx, [rdi + 8]
  call sh_readlink
  mov esi, edx
  call status
bytes:                                            ; esi bytes are at rdi + 4: their number before them,
  PUT esi                                         ; and zeros to a whole word after them
  add rdi, rsi
  call pad
  jmp done

n_read:
  call handle
  call a_word                                     ; from where
  mov edx, eax
  call a_word                                     ; how many
  mov r8d, IO_MAX
  cmp eax, r8d
  cmovb r8d, eax
  lea r9, [rdi + 4 + ATTR + 4]                    ; (where they are to be in the answer)
  call sh_read
  mov esi, edx
  call status
  add [n_read_b], rsi
  call put_attr
  jmp bytes

n_write:
  call handle
  call a_word                                     ; (nothing is made of this one)
  call a_word                                     ; where
  mov ebp, eax
  call a_word                                     ; (nor of this)
  mov edx, UD_ROOM
  call string_to
  add [n_written_b], r8
  mov r9, rdx
  mov edx, ebp
  call sh_write
  jmp attributes

n_remove:                                         ; (and NFS's rmdir: 10 and 15)
  call handle
  call string
  mov r9d, ebp
  and r9d, 1
  call sh_remove
  jmp answer

n_rename:
  call handle
  call string
  mov rbp, rcx
  mov rsi, rdx
  mov r14d, r8d
  call handle
  mov r9, rcx
  call string
  mov [rsp + 32], rdx
  mov [rsp + 40], r8
  mov rcx, rbp
  mov rdx, rsi
  mov r8d, r14d
  call sh_rename
  jmp answer

n_link:
  call handle
  mov rbp, rcx
  call handle
  call string
  mov r9d, r8d
  mov r8, rdx
  mov rdx, rcx
  mov rcx, rbp
  call sh_link
  jmp answer

n_symlink:
  call handle
  call string
  mov rsi, rdx
  mov r14d, r8d
  call string
  mov r9, rdx
  mov [rsp + 32], r8
  mov rdx, rsi
  mov r8d, r14d
  call sh_symlink
  jmp answer

; a folder's files: for each a 1, its number, its name, and the place to go on from; then a 0, and
; whether that was the last.  No more than the caller has room for, in two ways: the words here, and
; what its kernel makes of them, a struct dirent64 of 18 bytes and the name with its 0, in eights
n_readdir:
  call handle
  call a_word                                     ; the place (0: the start)
  mov edx, eax
  call a_word                                     ; the room
  mov r14d, IO_MAX
  cmp eax, r14d
  cmovb r14d, eax
  call sh_dir
  call status
  mov r15d, 4 + 8                                 ; the bytes so far, with those at the end,
  xor ebp, ebp                                    ;   and the kernel's
.file:
  lea rcx, [rdi + 12]
  call sh_next
  test eax, eax
  jz .end
  mov esi, edx
  lea ecx, [rdx + 3]
  and ecx, ~3
  lea r15d, [r15 + rcx + 16]
  cmp r15d, r14d
  ja .full
  lea r9d, [rdx + 18 + 1 + 7]
  and r9d, ~7
  add ebp, r9d
  cmp ebp, r14d
  jae .full
  mov dword [rdi], BE(1)
  movbe [rdi + 4], eax
  movbe [rdi + 8], edx
  lea rdi, [rdi + rsi + 12]
  call pad
  PUT r8d
  jmp .file
.end:
  PUTN 0
  PUTN 1
  jmp done
.full:
  PUTN 0
  jmp nothing

n_statfs:
  call handle
  call sh_statfs
  call status
  PUTN IO_MAX                                     ; the most for one question, and its blocks
  stosd
  PUT edx
  PUT r8d
  PUT r9d
  jmp done

; ── mountd ─────────────────────────────────────────────────────────────────────────────────────────

m_mount:
  call string
  mov rcx, rdx
  mov edx, r8d
  call sh_mount
  call its_handle
  jmp done

m_exports:                                        ; "/", and each of the folders in it, for everybody
  PUTN 1
  stosd
  mov eax, '/'
  stosd
  PUTN 0
  mov r14, [g_shares_ptr]
  mov r15d, SHARES
.share:
  cmp dword [r14 + sh_t.node], 0
  je .next
  lea rax, [rdi + IF_ROOM + 24]                   ; (those that there is room for)
  lea rcx, [rbx + ud_t.ans + UD_ROOM]
  cmp rax, rcx
  ja nothing
  PUTN 1
  mov ecx, [r14 + sh_t.bytes]
  lea ebp, [rcx + 1]
  PUT ebp
  mov al, '/'
  stosb
  lea rsi, [r14 + sh_t.name]
  rep movsb
  mov esi, ebp
  call pad
  PUTN 0
.next:
  add r14, sh_t_size
  dec r15d
  jnz .share
  jmp nothing

; ── the portmapper: nobody else's programs are taken in ────────────────────────────────────────────

p_port:                                           ; the port of a program; 0: there is none.  Of
  call a_word                                     ; whatever version: it says itself which it has
  mov ebp, eax
  call a_word
  call a_word
  xor edx, edx
  cmp eax, 17                                     ; over UDP
  jne .said
  lea r8, [served]
  mov ecx, SERVED
.program:
  cmp [r8], ebp
  cmove edx, [r8 + 8]
  add r8, 12
  dec ecx
  jnz .program
.said:
  PUT edx
  jmp done

p_dump:
  lea rsi, [served]
  mov ecx, SERVED
.program:
  PUTN 1
  lodsd
  PUT eax
  lodsd
  PUT eax
  PUTN 17
  lodsd
  PUT eax
  dec ecx
  jnz .program
  jmp nothing
