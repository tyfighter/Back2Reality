;
; irixfix.asm - IRIX's own bugs, fixed in guest memory as a kernel starts (docs/irix-fixes.md)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Ty, 2026-11-11: no modified SGI files on the disks; the emulator finds the code and fixes it.
;  A fix is one IRIX code sequence, its words as SGI shipped them and as fixed (kf_t), with a mask
;  per word: a jal's target field differs from one link of /unix to the next, so only its opcode
;  is compared, and a word not compared in full is never written (it stays SGI's, as linked).  Where
;  the calls themselves change places (the wake-ups below), a jal among the fixed words says which of
;  SGI's goes there: its target is the same wherever it stands.  A fix
;  that calls another routine of the driver's goes by its distance (bal), so it names that routine's
;  words as well, and is written only where they lie (kf_t.by: gemem-exit).
;
;  When.  irixfix_sniff remembers the headers of every kernel image a SCSI READ returns (sash,
;  /unix).  When the fast core decodes the page of such an image's entry point for a fetch there
;  (the jump from sash), it calls irixfix_page (its page_fn): the image's text is all in RAM and
;  none of it has run.  Each fix is looked for in the whole text:
;    - its words as shipped, exactly once: the fixed words go into RAM, and r3k_fx_written makes
;      any decoded copy decode again;
;    - more than once: nothing is written (the log says how many);
;    - not at all: if the fixed words are there instead, the image needed nothing; else this
;      image doesn't have that code (sash, another kernel).
;  Other cases:
;    - another boot in the same run: irixfix_sniff has the decoded pages dropped when an image is
;      read again, so its entry page is decoded afresh and comes here ("Kernel images");
;    - the switch to the fast core after the jump to the kernel: irixfix_attach looks at the image
;      CPU 0 runs in then, late for code that has already run in that boot;
;    - the accurate core (-a, and the PROM phase before the switch) runs SGI's code as it is.
;  -x turns this off: irixfix_page isn't installed.
;
;  Kernel images.  /unix is never a file to the emulator, and its headers aren't loaded into
;  RAM; sash (or the PROM) reads them from disk, though.  sys/scsidev.asm hands every block a
;  READ returns to irixfix_sniff, which keeps the last KH_MAX MIPS ECOFF or ELF32 big-endian
;  executable headers whose text is in kseg0 (text_start or the executable PT_LOAD's vaddr, its
;  size, the entry); kimg_find gives the image a pc is in, or starts.
;   - Another boot in the same run decodes nothing afresh by itself: the PROM's RAM clear and
;     sash's load only mark words stale, so the entry's page would never reach the page_fn again.
;     So when irixfix_sniff remembers an image whose entry page is decoded (from the boot before),
;     every decoded page is dropped at the next safe point: with -M the CPU threads' barrier
;     (fx_ctx_t.flush_req), on one thread the run loop between rounds (g_kfix_flush,
;     host/b2r.asm).
;   - While IRIX is up a kernel image on a disk is a file like another: the headers read then are
;     not looked at, and those of the last boot are forgotten, so that the next boot's are new
;     ones.  (Until 2026-12-19 reading the raw disk dropped every decoded page at each image it
;     passed.)
;  (A fix is made in the guest's memory, before a CPU has run the code.)
;
;  The R4000 machines have no page_fn and no image ring.  Their fixes are in the RealityEngine's driver,
;  and come in as it finds its board, before any program draws: irixfix_board, when a CPU
;    - of the IP17 (IRIX 6.2) reads the BOARD_ID of a pipe's slot (sys/mpg.asm mpg_read), as
;      venice_edtinit does for each;
;    - of the IP19 or the IP25 (IRIX 6.5, 64-bit) sets the RealityEngine2's interrupt destination
;      (sys/io4.asm).
;  The code for KF_SPAN bytes to either side of that instruction is looked at: nothing to find where,
;  and no relink of /unix matters.  One of the Onyx's is in the kernel itself, graphics or not: it comes
;  in once the kernel's clock runs, before any program does (irixfix_kernel, from host/b2r.asm onyx_mode;
;  the first KF_KERNEL bytes of memory).  Each has its half of this file, assembled with -dBOARD_IP17 and
;  -dBOARD_IP19 (build.ps1): their irixfix_tick is ip17_irixfix_tick and ip19_irixfix_tick, and
;  g_kfix_off is the first half's.  One fix of theirs isn't a bug's but for speed: texture-lists, a
;  search whose time grew with the square of the textures (docs/irix-fixes.md "The search of a board's textures").
;
;  Refills.  (Not those machines: sys/irixr4k.asm.)  irixfix_attach also gives the fast core IRIX's UTLB
;  refill handler (irix_refill): when the vector holds it, the core does a kuseg TLB miss itself,
;  with the effect the handler would have (r3kfast.asm fx_refill, docs/irix-tlb.md).  -x leaves that
;  off too.
;
;  Threads.  irixfix_page runs on whichever CPU's thread came to the page (b2r -M), with no lock held,
;  and never logs.  (Two at once would write the same words, and at worst spoil a record: a kernel's entry
;  is one CPU's to run.)  Each image's outcome is a record in a ring (kr_ring), counted
;  (kr_n) once complete, and irixfix_tick, on the host side, logs the ones it hasn't yet.
;  irixfix_sniff runs on the SCSI side and only writes the ring of headers (kh_slot).  A slot written
;  while irixfix_page reads it would at worst give it a wrong text to look through: a fix goes in only
;  where its words are.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

%ifdef BOARD_PFX                                  ; an R4000 machine's half: ip17_irixfix_tick, ...
%include "r4k.inc"
%define irixfix_tick  BOARD_PFX %+ _irixfix_tick
%define irixfix_board BOARD_PFX %+ _irixfix_board
global irixfix_tick, irixfix_board
%ifdef BOARD_IP19
%define irixfix_kernel BOARD_PFX %+ _irixfix_kernel
global irixfix_kernel
%endif
extern g_kfix_off
extern g_r4k_ctx, r4k_written
%define code_written r4k_written                  ; void (void *ctx, u64 pa, u64 bytes): decoded
%else                                             ; copies of that memory decode again
%include "r4k.inc"
global irixfix_tick, g_kfix_off
global irixfix_attach, irixfix_page, irixfix_sniff, g_kfix_flush
extern g_fx_ctx, r3k_fx_core
%define code_written r3k_fx_written
%endif

extern g_ram, g_ram_size
extern log_str, log_hex32, log_dec, log_nl, log_flush

; a fix
struc kf_t
  .name:    resq 1      ; char *: the log's name for it
  .n:       resq 1      ; words
  .anchor:  resq 1      ; a word compared in full, as shipped and as fixed: the scan's first test
  .old:     resq 1      ; u32[n]: as SGI shipped them (a word not compared in full: the bits it is)
  .new:     resq 1      ; u32[n]: as fixed (likewise)
  .mask:    resq 1      ; u32[n]: the bits compared; only words compared in full are written.  0: none, and
                        ; then a jal is compared by its opcode, every other word in full, and a jal of
                        ; .new's whose target field is k is SGI's k'th word, from 1 (0: it stays as it is)
  .by:      resq 1      ; a routine of IRIX's that the fixed words call by its distance (bal): how many bytes
                        ; from the fix's first word to its first (signed)
  .byn:     resq 1      ; its words, which must be there for the fix to go in (0: no such call)
  .byw:     resq 1      ; u32[byn]: compared in full, a jal by its opcode
endstruc
; KF the fields from .name on: a fix (those left out: 0)
%macro KF 5-9 0, 0, 0, 0
%%e: ADDRS
  ADDRS %1
  NUMS %2, %3
  ADDRS %4, %5, %6
  NUMS %7, %8
  ADDRS %9
  FITS %%e, kf_t_size
%endmacro

%ifdef BOARD_IP19
KF_COUNT    equ 15
KF_VA       equ 0                                 ; addresses are logged as the pa
KF_KERNEL   equ 0x800000                          ; irixfix_kernel: the bytes looked at, from 0 (6.5.22's
                                                  ; kernels end below 0x400000)
%else
%ifdef BOARD_IP17
KF_COUNT    equ 3
%else
KF_COUNT    equ 9
KF_INST     equ 3 << 7                            ; those only an installer's kernel gets (irixfix_page)
%endif
KF_VA       equ 0x80000000                        ; ... as kseg0's
%endif
KF_MAX      equ 16                                ; fixes a record has room for
KF_WORDS    equ 64                                ; a fix's words, at most
KF_SPAN     equ 0x40000                           ; irixfix_board: the bytes of code looked at, before and
                                                  ; after the instruction

; an image's outcome (kr_ring)
KR_PA       equ 0       ; u32: the text's pa
KR_LEN      equ 4       ; u32: its bytes
KR_ST       equ 8       ; u8[KF_MAX]: KS_* per fix
KR_VA       equ 24      ; u32[KF_MAX]: where (pa + KF_VA), or for KS_AMBIG how many times
KR_SHIFT    equ 7
KR_SIZE     equ 1 << KR_SHIFT
KR_MAX      equ 16      ; records kept (a power of 2)
KH_MAX      equ 8       ; kernel images' headers remembered (a power of 2)

KS_NONE     equ 0       ; not in this image
KS_FIXED    equ 1       ; found once and fixed
KS_ALREADY  equ 2       ; the fixed words were there already
KS_AMBIG    equ 3       ; found more than once: left as it is
KS_APART    equ 4       ; found once, but not the routine it calls (kf_t.by): left as it is

section .bss
alignb 64
kr_ring:    resb KR_MAX * KR_SIZE
kr_n:       resd 1                                ; records written (the ring's next: kr_n % KR_MAX)
kr_done:    resd 1                                ; records logged
%ifndef BOARD_PFX
g_kfix_off: resd 1                                ; -x
g_kfix_flush: resd 1                              ; one thread: drop the decoded pages before the
                                                  ; next round (an image is loaded again)
kh_n:       resd 1                                ; headers seen (the ring's next slot: kh_n % KH_MAX)
kh_slot:    resd KH_MAX * 4                       ; text pa, size, entry va, 0
%endif

; The RealityEngine driver's wake-ups (docs/irix-fixes.md): a program that waits for the pipe arms a
; watchdog (timeout, 60 s), notes its id beside the semaphore and sleeps.  The interrupt's handler wakes it
; (vsema), and only then cancels the watchdog whose id is noted (untimeout) and clears the id.  A program woken
; on another CPU can be back by then with its next wait: the handler cancels the new watchdog and clears its id.
; In most cases the old one is left to go off 60 s later, and to reset the pipe if somebody waits at that moment.
; After a "pickfeed" (venice_finish_pickfeed: a glFinish, a texture's format), the handler wakes nobody unless an
; id is noted: the program sleeps for good, and can't be killed.  Fixed: the id taken and cleared, the watchdog
; cancelled, then the wake-up.  Each fix has the name of the pipe's message in SGI's sys/venice.h.
; WAKE name, words, anchor, lists: one of these fixes
%macro WAKE 4
  KF %1, %2, %3, %4 %+ _old, %4 %+ _new
%endmacro

section .rdata
align 8
%ifdef BOARD_PFX
; texture-lists: a routine of venice.o's (INFERRED name: update_subtex_lists, from its neighbours' messages)
; that every bind of textures (the ioctl 0x2718) runs once.  The board has a list of places for each bank of
; texture memory, each with the texture that is or was in it; a context has a list of its own textures, a
; copy of its places as of its last bind, on which the parts loaded since hang (glTexSubImage2D).  Before
; that copy is made anew, the routine gives the board's places the context's lists of parts: for every
; texture of the context it went through the board's places from the first.  With a game's 330 textures that
; was some 54,000 steps a bind, and 2.1 ms of a heavy frame (docs/irix-fixes.md "The search of a board's textures").
; Instead: once through the board's places, and for each of the context's on in the context's list from
; behind the last one found, round to there.  Both lists are in the order of the places, so the next is
; nearly always the one.  Free places (state 0) keep their last texture's name and are passed over: nothing
; reads their parts, while the shipped loop gave a texture's to a free place of its name if that came first.
; What both do, on made-up lists: test/r4k/texlists.py.
%endif
%ifdef BOARD_IP17
kf_table: ADDRS
  KF s_texlists, 59, 23, texlists62_old, texlists62_new, texlists62_mask
  KF s_pipe1, 10, 6, pipe1_old, pipe1_new, pipe1_mask
  KF s_gemem, 20, 19, gemem_old, gemem_new, gemem_mask, -0x880, 25, gemem_unlock

; gemem-exit: a program that ends while pages of its GE memory are on their way to the host.  Programs share
; the GEs' heap a page at a time: the one that needs a page has another's stored in host memory (p.hi 20, by
; the GEs' output DMA), and the GEs' message 8 tells the kernel that a store is complete (docs/re-ge.md "The
; kernel pages the heap").  Its handler raises a semaphore in the record of the program whose pages they were.
; IRIX 6.2's IP17 driver waits for that where the program's pages come back (venice_gemem_act), and nowhere
; else: a program that ends before has its record freed (venice_gemem_destroy, from VENICEdestroyddrn), the
; message finds a null pointer, and the kernel panics in vsema at address 0x1c4; or, if it doesn't, the GEs go
; on writing into pages that are free by then.  SGI's 64-bit drivers never had it so: the one who takes the
; pages waits for the store (IRIX 6.0 on; the later ones wait nowhere else).  Names: 6.5.22's, for the same
; routines.  Fixed: before it frees anything, the routine waits for each of the program's stores, with a
; routine IRIX has for that (venice_gemem_unlock: a psema for each in the list), unless the program has no
; hardware context (the record's + 0x34 is -1): then its whole state was stored when it lost it, and all of
; that waited for.  The room comes from the loop behind, which kept its variables on the stack.  The same 20
; words, 0x880 bytes behind the same 25, in each of the five builds there are: 6.2, patches SG0001442, 1702
; and 2739, 6.3.  docs/irix-fixes.md "GE memory still being stored at a program's end".
gemem_old:
  dd 0x8de901b8                                   ; +00 lw    $t1, 0x1b8($t7)   has it pages at all?
  dd 0x1120002e                                   ; +04 beqz  $t1, +c0          no: done
  dd 0x00000000                                   ; +08 nop
  dd 0x8fab003c                                   ; +0c lw    $t3, 0x3c($sp)    its private record
  dd 0x8d6c01d0                                   ; +10 lw    $t4, 0x1d0($t3)   a list
  dd 0x1180000a                                   ; +14 beqz  $t4, +40
  dd 0xafac0038                                   ; +18 sw    $t4, 0x38($sp)
  dd 0x8fad0038                                   ; +1c lw    $t5, 0x38($sp)
  dd 0xafad0034                                   ; +20 sw    $t5, 0x34($sp)
  dd 0x8dae000c                                   ; +24 lw    $t6, 0xc($t5)
  dd 0x8fa40034                                   ; +28 lw    $a0, 0x34($sp)
  dd 0x0c000000                                   ; +2c jal   kern_free         each of it
  dd 0xafae0038                                   ; +30 sw    $t6, 0x38($sp)
  dd 0x8fb80038                                   ; +34 lw    $t8, 0x38($sp)
  dd 0x1700fff8                                   ; +38 bnez  $t8, +1c
  dd 0x00000000                                   ; +3c nop
  dd 0x8fa8003c                                   ; +40 lw    $t0, 0x3c($sp)
  dd 0x8fa40040                                   ; +44 lw    $a0, 0x40($sp)    the board's record
  dd 0x0c000000                                   ; +48 jal   venice_gemem_free_swapped_list
  dd 0x8d0501ac                                   ; +4c lw    $a1, 0x1ac($t0)   the stores' list
gemem_new:
  dd 0x8de901b8
  dd 0x1120002e
  dd 0x8fa50044                                   ; +08 lw    $a1, 0x44($sp)    the program's record
  dd 0x8df001d0                                   ; +0c lw    $s0, 0x1d0($t7)   the list (s0 is saved, and free here)
  dd 0x84aa0034                                   ; +10 lh    $t2, 0x34($a1)    its hardware context
  dd 0x05400002                                   ; +14 bltz  $t2, +20          none: nothing on its way
  dd 0x8fa40040                                   ; +18 lw    $a0, 0x40($sp)    the board's record
  dd 0x0411fdd8                                   ; +1c bal   venice_gemem_unlock (-880): waits for each store
  dd 0x00000000                                   ; +20 nop
  dd 0x12000006                                   ; +24 beqz  $s0, +40
  dd 0x02002025                                   ; +28 move  $a0, $s0
  dd 0x0c000000                                   ; +2c jal   kern_free         (SGI's word)
  dd 0x8e10000c                                   ; +30 lw    $s0, 0xc($s0)     the next
  dd 0x1000fffb                                   ; +34 b     +24
  dd 0x00000000                                   ; +38 nop
  dd 0x00000000                                   ; +3c nop
  dd 0x8fa8003c, 0x8fa40040
  dd 0x0c000000                                   ; +48 jal   venice_gemem_free_swapped_list  (SGI's word)
  dd 0x8d0501ac
gemem_mask:
  dd -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, 0xfc000000, -1, -1, -1, -1, -1, -1, 0xfc000000, -1
; venice_gemem_unlock(the board's record, the program's), which must lie there as it is:
gemem_unlock:
  dd 0x27bdffe0                                   ; +00 addiu $sp, -0x20
  dd 0xafa50024                                   ; +04 sw    $a1, 0x24($sp)
  dd 0x8fae0024                                   ; +08 lw    $t6, 0x24($sp)
  dd 0xafbf0014                                   ; +0c sw    $ra, 0x14($sp)
  dd 0xafa40020                                   ; +10 sw    $a0, 0x20($sp)
  dd 0x8dcf0048                                   ; +14 lw    $t7, 0x48($t6)    the private record
  dd 0xafaf001c                                   ; +18 sw    $t7, 0x1c($sp)
  dd 0x8df801ac                                   ; +1c lw    $t8, 0x1ac($t7)   the stores' list
  dd 0x1300000c                                   ; +20 beqz  $t8, +54
  dd 0xafb80018                                   ; +24 sw    $t8, 0x18($sp)
  dd 0x8fa4001c                                   ; +28 lw    $a0, 0x1c($sp)
  dd 0x24050019                                   ; +2c li    $a1, 0x19         PZERO: no signal ends the wait
  dd 0x0c000000                                   ; +30 jal   psema             message 8's handler does vsema
  dd 0x248401c4                                   ; +34 addiu $a0, 0x1c4
  dd 0x8fb90018                                   ; +38 lw    $t9, 0x18($sp)
  dd 0x0c000000                                   ; +3c jal   (a walk through its buffer that does nothing)
  dd 0x8f240008                                   ; +40 lw    $a0, 8($t9)
  dd 0x8fa80018                                   ; +44 lw    $t0, 0x18($sp)
  dd 0x8d090010                                   ; +48 lw    $t1, 0x10($t0)    the next
  dd 0x1520fff6                                   ; +4c bnez  $t1, +28
  dd 0xafa90018                                   ; +50 sw    $t1, 0x18($sp)
  dd 0x8fbf0014                                   ; +54 lw    $ra, 0x14($sp)
  dd 0x27bd0020                                   ; +58 addiu $sp, 0x20
  dd 0x03e00008                                   ; +5c jr    $ra
  dd 0x00000000                                   ; +60 nop

; IRIX 6.2's IP17 venice.o (base 6.2 and patches SG0001442, 1702 and 2739 alike; 6.3's too), in
; venice_edtinit: the board's 3-way trigger address (venice_data + 0x510), which the kernel's own
; sends use and VenMapGfx maps into every graphics process, is get_trigger_addr() = 0xb8000000 for
; either pipe.  A go there names its pipe by bit 6 of its count byte.  6.2's X server sets it for
; pipe 1; libGLcore, libgl and the kernel's venice_dmawrite never do (libgl works the mask out and
; its IP17 code doesn't use it), so GL on a Crimson's second pipe drew on the first.  SGI never
; sold a Crimson with two (GUESS), and this can't have worked on one (INFERRED).  Fixed: the
; address from the board's own (t3, 0xb7000000 or 0xb7400000), 16 MiB above it: 0xb8000000 as
; before, or 0xb8400000, which the emulator's RMP takes for pipe 1 (sys/ip17.asm p3way_store: our
; own rule, no hardware's).  The jals are SGI's words; get_trigger_addr (jr ra; lui v0) keeps t3
; and t5.  docs/re-pipes.md "GL on a Crimson's second pipe".
pipe1_old:
  dd 0x8fab006c                                   ; +00 lw    $t3, 0x6c($sp)    the board
  dd 0x8fad0060                                   ; +04 lw    $t5, 0x60($sp)    its venice_data
  dd 0x256c2000                                   ; +08 addiu $t4, $t3, 0x2000
  dd 0x0c000000                                   ; +0c jal   get_trigger_addr
  dd 0xadac0a44                                   ; +10 sw    $t4, 0xa44($t5)   the FIFO
  dd 0x8fb80060                                   ; +14 lw    $t8, 0x60($sp)
  dd 0xaf020510                                   ; +18 sw    $v0, 0x510($t8)   the trigger
  dd 0x8fae0060                                   ; +1c lw    $t6, 0x60($sp)
  dd 0x0c000000                                   ; +20 jal   kvtophys
  dd 0x8dc4093c                                   ; +24 lw    $a0, 0x93c($t6)
pipe1_new:
  dd 0x8fab006c, 0x8fad0060, 0x256c2000
  dd 0x0c000000                                   ; +0c jal   get_trigger_addr  (SGI's word)
  dd 0xadac0a44
  dd 0x3c020100                                   ; +14 lui   $v0, 0x100
  dd 0x004b1021                                   ; +18 addu  $v0, $v0, $t3     the board + 16 MiB
  dd 0xada20510                                   ; +1c sw    $v0, 0x510($t5)   the trigger
  dd 0x0c000000                                   ; +20 jal   kvtophys          (SGI's word)
  dd 0x8da4093c                                   ; +24 lw    $a0, 0x93c($t5)
pipe1_mask:
  dd -1, -1, -1, 0xfc000000, -1, -1, -1, -1, 0xfc000000, -1

; IRIX 6.2's, unix 0x8018bcd8, with the same fields in 32 bits.  Of the registers a call may change the
; caller reads none after it.
texlists62_old:
  dd 0x27bdfff0                                   ; +00 addiu  $sp, -0x10
  dd 0xafa50014                                   ; +04 sw     $a1, 0x14($sp)
  dd 0x8cce0048                                   ; +08 lw     $t6, 0x48($a2)
  dd 0xafa0000c                                   ; +0c sw     $zero, 0xc($sp)
  dd 0xafae0008                                   ; +10 sw     $t6, 0x8($sp)
  dd 0x8c8f0720                                   ; +14 lw     $t7, 0x720($a0)
  dd 0x19e00032                                   ; +18 blez   $t7, +e4
  dd 0x00000000                                   ; +1c nop
  dd 0x8fb9000c                                   ; +20 lw     $t9, 0xc($sp)
  dd 0x8fb80008                                   ; +24 lw     $t8, 0x8($sp)
  dd 0x00194080                                   ; +28 sll    $t0, $t9, 2
  dd 0x03084821                                   ; +2c addu   $t1, $t8, $t0
  dd 0x8d2a0020                                   ; +30 lw     $t2, 0x20($t1)    a, the context's
  dd 0x11400024                                   ; +34 beqz   $t2, +c8
  dd 0xafaa0000                                   ; +38 sw     $t2, 0x0($sp)
  dd 0x8fab000c                                   ; +3c lw     $t3, 0xc($sp)
  dd 0x000b6080                                   ; +40 sll    $t4, $t3, 2
  dd 0x008c6821                                   ; +44 addu   $t5, $a0, $t4
  dd 0x8dae0920                                   ; +48 lw     $t6, 0x920($t5)   b, from the first
  dd 0x11c0001a                                   ; +4c beqz   $t6, +b8
  dd 0xafae0004                                   ; +50 sw     $t6, 0x4($sp)
  dd 0x8faf0000                                   ; +54 lw     $t7, 0x0($sp)
  dd 0x8fb80004                                   ; +58 lw     $t8, 0x4($sp)
  dd 0x8df90014                                   ; +5c lw     $t9, 0x14($t7)    the same context,
  dd 0x8f080014                                   ; +60 lw     $t0, 0x14($t8)
  dd 0x17280010                                   ; +64 bne    $t9, $t0, +a8
  dd 0x00000000                                   ; +68 nop
  dd 0x8de9000c                                   ; +6c lw     $t1, 0xc($t7)     owner,
  dd 0x8f0a000c                                   ; +70 lw     $t2, 0xc($t8)
  dd 0x152a000c                                   ; +74 bne    $t1, $t2, +a8
  dd 0x00000000                                   ; +78 nop
  dd 0x8deb0064                                   ; +7c lw     $t3, 0x64($t7)    texture
  dd 0x8f0c0064                                   ; +80 lw     $t4, 0x64($t8)
  dd 0x156c0008                                   ; +84 bne    $t3, $t4, +a8
  dd 0x00000000                                   ; +88 nop
  dd 0x8ded0068                                   ; +8c lw     $t5, 0x68($t7)    and part?
  dd 0x8f0e0068                                   ; +90 lw     $t6, 0x68($t8)
  dd 0x15ae0004                                   ; +94 bne    $t5, $t6, +a8
  dd 0x00000000                                   ; +98 nop
  dd 0x8df9003c                                   ; +9c lw     $t9, 0x3c($t7)    its loads' list
  dd 0x10000005                                   ; +a0 b      +b8
  dd 0xaf19003c                                   ; +a4 sw     $t9, 0x3c($t8)
  dd 0x8fa80004                                   ; +a8 lw     $t0, 0x4($sp)
  dd 0x8d09001c                                   ; +ac lw     $t1, 0x1c($t0)    the next b
  dd 0x1520ffe8                                   ; +b0 bnez   $t1, +54
  dd 0xafa90004                                   ; +b4 sw     $t1, 0x4($sp)
  dd 0x8faa0000                                   ; +b8 lw     $t2, 0x0($sp)
  dd 0x8d4b001c                                   ; +bc lw     $t3, 0x1c($t2)    the next a
  dd 0x1560ffde                                   ; +c0 bnez   $t3, +3c
  dd 0xafab0000                                   ; +c4 sw     $t3, 0x0($sp)
  dd 0x8fac000c                                   ; +c8 lw     $t4, 0xc($sp)
  dd 0x258d0001                                   ; +cc addiu  $t5, $t4, 1
  dd 0xafad000c                                   ; +d0 sw     $t5, 0xc($sp)
  dd 0x8c8e0720                                   ; +d4 lw     $t6, 0x720($a0)
  dd 0x01ae082a                                   ; +d8 slt    $at, $t5, $t6
  dd 0x1420ffd0                                   ; +dc bnez   $at, +20
  dd 0x00000000                                   ; +e0 nop
  dd 0x03e00008                                   ; +e4 jr     $ra
  dd 0x27bd0010                                   ; +e8 addiu  $sp, 0x10
texlists62_new:
  dd 0x8c880720                                   ; +00 lw     $t0, 0x720($a0)   the banks
  dd 0x8ccb0048                                   ; +04 lw     $t3, 0x48($a2)
  dd 0x19000021                                   ; +08 blez   $t0, +90
  dd 0x00804825                                   ; +0c move   $t1, $a0
  dd 0x8d6c0020                                   ; +10 lw     $t4, 0x20($t3)    the context's list
  dd 0x8d270920                                   ; +14 lw     $a3, 0x920($t1)   b, the board's
  dd 0x11800019                                   ; +18 beqz   $t4, +80
  dd 0x01805025                                   ; +1c move   $t2, $t4          where a look begins
  dd 0x10e00017                                   ; +20 beqz   $a3, +80
  dd 0x00000000                                   ; +24 nop
  dd 0x8ce10014                                   ; +28 lw     $at, 0x14($a3)
  dd 0x14260011                                   ; +2c bne    $at, $a2, +74     another context's
  dd 0x8cf90054                                   ; +30 lw     $t9, 0x54($a3)
  dd 0x1320000f                                   ; +34 beqz   $t9, +74          a free place
  dd 0x8cef0064                                   ; +38 lw     $t7, 0x64($a3)
  dd 0x8cf80068                                   ; +3c lw     $t8, 0x68($a3)
  dd 0x8cee000c                                   ; +40 lw     $t6, 0xc($a3)
  dd 0x01406825                                   ; +44 move   $t5, $t2          s
  dd 0x8db90064                                   ; +48 lw     $t9, 0x64($t5)
  dd 0x172f0012                                   ; +4c bne    $t9, $t7, +98
  dd 0x8da20068                                   ; +50 lw     $v0, 0x68($t5)
  dd 0x14580010                                   ; +54 bne    $v0, $t8, +98
  dd 0x8db9000c                                   ; +58 lw     $t9, 0xc($t5)
  dd 0x172e000e                                   ; +5c bne    $t9, $t6, +98
  dd 0x8da2003c                                   ; +60 lw     $v0, 0x3c($t5)
  dd 0x8daa001c                                   ; +64 lw     $t2, 0x1c($t5)    behind the one found
  dd 0xace2003c                                   ; +68 sw     $v0, 0x3c($a3)
  dd 0x51400001                                   ; +6c beqzl  $t2, +74
  dd 0x01805025                                   ; +70 move   $t2, $t4
  dd 0x8ce7001c                                   ; +74 lw     $a3, 0x1c($a3)
  dd 0x14e0ffeb                                   ; +78 bnez   $a3, +28
  dd 0x00000000                                   ; +7c nop
  dd 0x2508ffff                                   ; +80 addiu  $t0, $t0, -1
  dd 0x25290004                                   ; +84 addiu  $t1, $t1, 4
  dd 0x1d00ffe1                                   ; +88 bgtz   $t0, +10
  dd 0x256b0004                                   ; +8c addiu  $t3, $t3, 4
  dd 0x03e00008                                   ; +90 jr     $ra
  dd 0x00000000                                   ; +94 nop
  dd 0x8dad001c                                   ; +98 lw     $t5, 0x1c($t5)    the next s
  dd 0x51a00001                                   ; +9c beqzl  $t5, +a4
  dd 0x01806825                                   ; +a0 move   $t5, $t4          round to the first
  dd 0x55aaffe9                                   ; +a4 bnel   $t5, $t2, +4c     not all the way
  dd 0x8db90064                                   ; +a8 lw     $t9, 0x64($t5)
  dd 0x1000fff2                                   ; +ac b      +78
  dd 0x8ce7001c                                   ; +b0 lw     $a3, 0x1c($a3)
  times 14 dd 0
texlists62_mask:
  times 59 dd -1

s_texlists:   db "texture-lists", 0
s_pipe1:      db "pipe1-3way", 0
s_gemem:      db "gemem-exit", 0
%define S_IMG "irixfix: code "
%elifdef BOARD_IP19
kf_table: ADDRS
  KF s_texlists, 51, 23, texlists65_old, texlists65_new, texlists65_mask
  KF s_imon, 41, 30, imon25_old, imon25_new, imon25_mask
                                                  ; irixfix_kernel's: one or the other
  KF s_imon, 15, 3, imon19_old, imon19_new, imon19_mask
                                                  ; the IP25's driver's, then the IP19's
  WAKE s_wpickfeed, 8, 0, pickfeed25
  WAKE s_widma, 11, 1, idma25
  WAKE s_wdeact, 9, 1, deact25
  WAKE s_wheavy, 7, 4, heavy25
  WAKE s_wpage, 8, 5, page25
  WAKE s_wvcstage, 9, 1, vcstage25
  WAKE s_wpickfeed, 9, 0, pickfeed19
  WAKE s_widma, 11, 0, idma19
  WAKE s_wdeact, 10, 0, deact19
  WAKE s_wheavy, 8, 0, heavy19
  WAKE s_wpage, 9, 1, page19
  WAKE s_wvcstage, 11, 0, vcstage19

; IRIX 6.5.22's: the IP19's unix 0xa8000000002faf24, and in the IP25's the same 51 words, once (at
; 0xa8000000003383c4 as the CD has it).  Its caller reloads what it used, and all it uses is what the shipped
; one does.
texlists65_old:
  dd 0x8c880944                                   ; +00 lw     $a4, 0x944($a0)
  dd 0x1900002a                                   ; +04 blez   $a4, +b0
  dd 0xdccb0070                                   ; +08 ld     $a7, 0x70($a2)
  dd 0x1000002a                                   ; +0c b      +b8
  dd 0x00005025                                   ; +10 move   $a6, $zero
  dd 0x8c880944                                   ; +14 lw     $a4, 0x944($a0)
  dd 0x0148082a                                   ; +18 slt    $at, $a6, $a4
  dd 0x000a48f8                                   ; +1c dsll   $a5, $a6, 3
  dd 0x254a0001                                   ; +20 addiu  $a6, 1
  dd 0x10200022                                   ; +24 beqz   $at, +b0
  dd 0x012b382d                                   ; +28 daddu  $a3, $a5, $a7
  dd 0xdce70038                                   ; +2c ld     $a3, 0x38($a3)    a, the context's
  dd 0x10e0fff9                                   ; +30 beqz   $a3, +18
  dd 0x0124482d                                   ; +34 daddu  $a5, $a0
  dd 0x10000019                                   ; +38 b      +a0
  dd 0xdd260b50                                   ; +3c ld     $a2, 0xB50($a5)   b, from the first
  dd 0xdcc60018                                   ; +40 ld     $a2, 0x18($a2)    the next b
  dd 0x10c00012                                   ; +44 beqz   $a2, +90
  dd 0x00000000                                   ; +48 nop
  dd 0xdccc0010                                   ; +4c ld     $t0, 0x10($a2)    the same context,
  dd 0x1588fffb                                   ; +50 bne    $t0, $a4, +40
  dd 0x00000000                                   ; +54 nop
  dd 0xdcce0008                                   ; +58 ld     $t2, 8($a2)       owner,
  dd 0xdced0008                                   ; +5c ld     $t1, 8($a3)
  dd 0x15aefff7                                   ; +60 bne    $t1, $t2, +40
  dd 0x00000000                                   ; +64 nop
  dd 0x8cd80064                                   ; +68 lw     $t8, 0x64($a2)    texture
  dd 0x8cef0064                                   ; +6c lw     $t3, 0x64($a3)
  dd 0x15f8fff3                                   ; +70 bne    $t3, $t8, +40
  dd 0x00000000                                   ; +74 nop
  dd 0x8cc10068                                   ; +78 lw     $at, 0x68($a2)    and part?
  dd 0x8cf90068                                   ; +7c lw     $t9, 0x68($a3)
  dd 0x1721ffef                                   ; +80 bne    $t9, $at, +40
  dd 0x00000000                                   ; +84 nop
  dd 0xdce20038                                   ; +88 ld     $v0, 0x38($a3)    its loads' list
  dd 0xfcc20038                                   ; +8c sd     $v0, 0x38($a2)
  dd 0xdce70018                                   ; +90 ld     $a3, 0x18($a3)    the next a
  dd 0x10e0ffdf                                   ; +94 beqz   $a3, +14
  dd 0x00000000                                   ; +98 nop
  dd 0xdd260b50                                   ; +9c ld     $a2, 0xB50($a5)
  dd 0x10c0fffb                                   ; +a0 beqz   $a2, +90
  dd 0x00000000                                   ; +a4 nop
  dd 0x1000ffe8                                   ; +a8 b      +4c
  dd 0xdce80010                                   ; +ac ld     $a4, 0x10($a3)
  dd 0x03e00008                                   ; +b0 jr     $ra
  dd 0x00000000                                   ; +b4 nop
  dd 0x000a48f8                                   ; +b8 dsll   $a5, $a6, 3
  dd 0x254a0001                                   ; +bc addiu  $a6, 1
  dd 0x012b382d                                   ; +c0 daddu  $a3, $a5, $a7
  dd 0x1000ffda                                   ; +c4 b      +30
  dd 0xdce70038                                   ; +c8 ld     $a3, 0x38($a3)
texlists65_new:
  dd 0x8c880944                                   ; +00 lw     $a4, 0x944($a0)   the banks
  dd 0xdccb0070                                   ; +04 ld     $a7, 0x70($a2)
  dd 0x19000021                                   ; +08 blez   $a4, +90
  dd 0x00804825                                   ; +0c move   $a5, $a0
  dd 0xdd6c0038                                   ; +10 ld     $t0, 0x38($a7)    the context's list
  dd 0xdd270b50                                   ; +14 ld     $a3, 0xb50($a5)   b, the board's
  dd 0x11800019                                   ; +18 beqz   $t0, +80
  dd 0x01805025                                   ; +1c move   $a6, $t0          where a look begins
  dd 0x10e00017                                   ; +20 beqz   $a3, +80
  dd 0x00000000                                   ; +24 nop
  dd 0xdce10010                                   ; +28 ld     $at, 0x10($a3)
  dd 0x14260011                                   ; +2c bne    $at, $a2, +74     another context's
  dd 0x8cf90054                                   ; +30 lw     $t9, 0x54($a3)
  dd 0x1320000f                                   ; +34 beqz   $t9, +74          a free place
  dd 0x8cef0064                                   ; +38 lw     $t3, 0x64($a3)
  dd 0x8cf80068                                   ; +3c lw     $t8, 0x68($a3)
  dd 0xdcee0008                                   ; +40 ld     $t2, 8($a3)
  dd 0x01406825                                   ; +44 move   $t1, $a6          s
  dd 0x8db90064                                   ; +48 lw     $t9, 0x64($t1)
  dd 0x172f0012                                   ; +4c bne    $t9, $t3, +98
  dd 0x8da20068                                   ; +50 lw     $v0, 0x68($t1)
  dd 0x14580010                                   ; +54 bne    $v0, $t8, +98
  dd 0xddb90008                                   ; +58 ld     $t9, 8($t1)
  dd 0x172e000e                                   ; +5c bne    $t9, $t2, +98
  dd 0xdda20038                                   ; +60 ld     $v0, 0x38($t1)
  dd 0xddaa0018                                   ; +64 ld     $a6, 0x18($t1)    behind the one found
  dd 0xfce20038                                   ; +68 sd     $v0, 0x38($a3)
  dd 0x51400001                                   ; +6c beqzl  $a6, +74
  dd 0x01805025                                   ; +70 move   $a6, $t0
  dd 0xdce70018                                   ; +74 ld     $a3, 0x18($a3)
  dd 0x14e0ffeb                                   ; +78 bnez   $a3, +28
  dd 0x00000000                                   ; +7c nop
  dd 0x2508ffff                                   ; +80 addiu  $a4, $a4, -1
  dd 0x65290008                                   ; +84 daddiu $a5, $a5, 8
  dd 0x1d00ffe1                                   ; +88 bgtz   $a4, +10
  dd 0x656b0008                                   ; +8c daddiu $a7, $a7, 8
  dd 0x03e00008                                   ; +90 jr     $ra
  dd 0x00000000                                   ; +94 nop
  dd 0xddad0018                                   ; +98 ld     $t1, 0x18($t1)    the next s
  dd 0x51a00001                                   ; +9c beqzl  $t1, +a4
  dd 0x01806825                                   ; +a0 move   $t1, $t0          round to the first
  dd 0x55aaffe9                                   ; +a4 bnel   $t1, $a6, +4c     not all the way
  dd 0x8db90064                                   ; +a8 lw     $t9, 0x64($t1)
  dd 0x1000fff2                                   ; +ac b      +78
  dd 0xdce70018                                   ; +b0 ld     $a3, 0x18($a3)
  times 6 dd 0
texlists65_mask:
  times 51 dd -1

; imon-open: imonopen in IRIX 6.5.22's imon.o, the open of the file monitor (/dev/imon: fam's, which
; mediad and the desktop start).  Whoever looks a file up asks the flag imon_enabled and, where it is
; set, calls what the pointer imon_hook has.  The compiler put the flag's store in front of the three
; pointers' (in 5.3 and 6.2 it is the last): until they are there, at the first open since the boot, they
; are 0, and another CPU that looks a file up meanwhile jumps to 0 (PANIC, PC: 0x0: one boot in some 450
; on an IP25 with 4 CPUs; docs/irix-fixes.md).  Fixed: the same stores with the flag's last, in the
; delay slot of the call that unlocks the driver's mutex.  A word compared in part has a piece of an
; address in it, SGI's as linked.  The IP25's (0xa80000000004704c in its kernel):
imon25_old:
  dd 0x24090001                                   ; +00 addiu  $a5, $zero, 1        1
  dd 0xae290000                                   ; +04 sw     $a5, 0($s1)          the flag
  dd 0x3c090000                                   ; +08 lui    $a5, ...
  dd 0x64420000                                   ; +0c daddiu $v0, 0
  dd 0x65290000                                   ; +10 daddiu $a5, ...
  dd 0x0002103c                                   ; +14 dsll32 $v0, 0
  dd 0x0046102c                                   ; +18 dadd   $v0, $a2
  dd 0x3c03a800                                   ; +1c lui    $v1, 0xa800
  dd 0x3c0d0000                                   ; +20 lui    $t1, ...
  dd 0x64630000                                   ; +24 daddiu $v1, 0
  dd 0x65ad0000                                   ; +28 daddiu $t1, ...
  dd 0x0003183c                                   ; +2c dsll32 $v1, 0
  dd 0x0069182c                                   ; +30 dadd   $v1, $a5
  dd 0x3c07a800                                   ; +34 lui    $a3, 0xa800
  dd 0x3c080000                                   ; +38 lui    $a4, ...
  dd 0x64e70000                                   ; +3c daddiu $a3, 0
  dd 0x65080000                                   ; +40 daddiu $a4, ...
  dd 0x0007383c                                   ; +44 dsll32 $a3, 0
  dd 0x00e8382c                                   ; +48 dadd   $a3, $a4
  dd 0x3c0aa800                                   ; +4c lui    $a6, 0xa800
  dd 0x3c0b0000                                   ; +50 lui    $a7, ...
  dd 0x654a0000                                   ; +54 daddiu $a6, 0
  dd 0x656b0000                                   ; +58 daddiu $a7, ...
  dd 0x000a503c                                   ; +5c dsll32 $a6, 0
  dd 0x014b502c                                   ; +60 dadd   $a6, $a7
  dd 0x3c0ba800                                   ; +64 lui    $a7, 0xa800
  dd 0x3c08a800                                   ; +68 lui    $a4, 0xa800
  dd 0x656b0000                                   ; +6c daddiu $a7, 0
  dd 0x65080000                                   ; +70 daddiu $a4, 0
  dd 0x000b583c                                   ; +74 dsll32 $a7, 0
  dd 0xae0c0270                                   ; +78 sw     $t0, 0x270($s0)
  dd 0x016d582c                                   ; +7c dadd   $a7, $t1
  dd 0x3c0d0000                                   ; +80 lui    $t1, ...
  dd 0xfc410000                                   ; +84 sd     $at, 0($v0)          imon_hook
  dd 0x0008403c                                   ; +88 dsll32 $a4, 0
  dd 0x65ad0000                                   ; +8c daddiu $t1, ...
  dd 0xfd6a0000                                   ; +90 sd     $a6, 0($a7)          imon_event
  dd 0x010d402c                                   ; +94 dadd   $a4, $t1
  dd 0x66040220                                   ; +98 daddiu $a0, $s0, 0x220
  dd 0x0060f809                                   ; +9c jalr   $v1                  the mutex's unlocking
  dd 0xfd070000                                   ; +a0 sd     $a3, 0($a4)          imon_broadcast
imon25_new:
  dd 0x24180001                                   ; +00 addiu  $t8, $zero, 1        1
  dd 0x66040220                                   ; +04 daddiu $a0, $s0, 0x220      the unlocking's argument
  dd 0x3c090000, 0x64420000, 0x65290000, 0x0002103c, 0x0046102c, 0x3c03a800
  dd 0x3c0d0000, 0x64630000, 0x65ad0000, 0x0003183c, 0x0069182c, 0x3c07a800
  dd 0x3c080000, 0x64e70000, 0x65080000, 0x0007383c, 0x00e8382c, 0x3c0aa800
  dd 0x3c0b0000, 0x654a0000, 0x656b0000, 0x000a503c, 0x014b502c, 0x3c0ba800
  dd 0x3c08a800, 0x656b0000, 0x65080000, 0x000b583c, 0xae0c0270, 0x016d582c
  dd 0x3c0d0000, 0xfc410000, 0x0008403c, 0x65ad0000, 0xfd6a0000, 0x010d402c
  dd 0xfd070000                                   ; +98 sd     $a3, 0($a4)          imon_broadcast
  dd 0x0060f809
  dd 0xae380000                                   ; +a0 sw     $t8, 0($s1)          the flag, last
imon25_mask:
  dd -1, -1, 0xffff0000, -1, 0xffff0000, -1, -1, -1
  dd 0xffff0000, -1, 0xffff0000, -1, -1, -1, 0xffff0000, -1
  dd 0xffff0000, -1, -1, -1, 0xffff0000, -1, 0xffff0000, -1
  dd -1, -1, -1, -1, -1, -1, -1, -1
  dd 0xffff0000, -1, -1, 0xffff0000, -1, -1, -1, -1
  dd -1
; ... and the IP19's (0xa80000000004b564), which has all its addresses together before the first store:
imon19_old:
  dd 0xae260000                                   ; +00 sw     $a2, 0($s1)          the flag
  dd 0x0179582d                                   ; +04 daddu  $a7, $t9
  dd 0x3c190000                                   ; +08 lui    $t9, ...
  dd 0xae050270                                   ; +0c sw     $a1, 0x270($s0)
  dd 0x0323c82d                                   ; +10 daddu  $t9, $v1
  dd 0x000b583c                                   ; +14 dsll32 $a7, 0
  dd 0xfc410000                                   ; +18 sd     $at, 0($v0)          imon_event
  dd 0x01bf682d                                   ; +1c daddu  $t1, $ra
  dd 0x0179582c                                   ; +20 dadd   $a7, $t9
  dd 0x0009483c                                   ; +24 dsll32 $a5, 0
  dd 0xff0f0000                                   ; +28 sd     $t3, 0($t8)          imon_broadcast
  dd 0x014d502c                                   ; +2c dadd   $a6, $t1
  dd 0x012c482c                                   ; +30 dadd   $a5, $t0
  dd 0x0160f809                                   ; +34 jalr   $a7                  the mutex's unlocking
  dd 0xfd490000                                   ; +38 sd     $a5, 0($a6)          imon_hook
imon19_new:
  dd 0x0009483c                                   ; +00 dsll32 $a5, 0               (+24)
  dd 0x0179582d, 0x3c190000, 0xae050270, 0x0323c82d, 0x000b583c, 0xfc410000
  dd 0x01bf682d, 0x0179582c
  dd 0x012c482c                                   ; +24 dadd   $a5, $t0             (+30)
  dd 0xff0f0000, 0x014d502c
  dd 0xfd490000                                   ; +30 sd     $a5, 0($a6)          imon_hook
  dd 0x0160f809
  dd 0xae260000                                   ; +38 sw     $a2, 0($s1)          the flag, last
imon19_mask:
  dd -1, -1, 0xffff0000, -1, -1, -1, -1, -1
  dd -1, -1, -1, -1, -1, -1, -1

; IRIX 6.5.22's IP25 venice.o: the wake-ups (WAKE, above) of venice_gef_intr's cases.
pickfeed25_old:
  dd 0x8e4a0030, 0x11400006, 0x00408025, 0x0c000000, 0x66440020, 0x0c000000, 0x8e440030, 0xae400030
pickfeed25_new:
  dd 0x8e440030                                   ; +00 lw     $a0, 0x30($s2)   the watchdog's id
  dd 0x10800006                                   ; +04 beqz   $a0, +20          none armed: nobody waits
  dd 0x00408025                                   ; +08 move   $s0, $v0          (the lock's cookie)
  dd 0x0c000006                                   ; +0c jal    untimeout         cancelled
  dd 0xae400030                                   ; +10 sw     $zero, 0x30($s2)  and forgotten
  dd 0x0c000004                                   ; +14 jal    vsema             and only then the wake-up
  dd 0x66440020                                   ; +18 daddiu $a0, $s2, 0x20
  dd 0x00000000                                   ; +1c nop
idma25_old:
  dd 0xde0a0cd8, 0x66040490, 0x0c000000, 0xad400000, 0x8e0404a0, 0x1080ffd2, 0xdfbf0060, 0x0c000000
  dd 0x00000000, 0x1000ffcd, 0xae0004a0
idma25_new:
  dd 0xde0a0cd8                                   ; +00 ld     $a6, 0xcd8($s0)
  dd 0x8e0404a0                                   ; +04 lw     $a0, 0x4a0($s0)
  dd 0xad400000                                   ; +08 sw     $zero, 0($a6)     the message is read
  dd 0x10800003                                   ; +0c beqz   $a0, +1c
  dd 0xae0004a0                                   ; +10 sw     $zero, 0x4a0($s0)
  dd 0x0c000008                                   ; +14 jal    untimeout
  dd 0x00000000                                   ; +18 nop
  dd 0x0c000003                                   ; +1c jal    vsema
  dd 0x66040490                                   ; +20 daddiu $a0, $s0, 0x490
  dd 0x1000ffcd                                   ; +24 b      out
  dd 0x00000000                                   ; +28 nop
deact25_old:
  dd 0x0c000000, 0x662401b0, 0x8e2401c0, 0x1080feee, 0xdfbf0060, 0x0c000000, 0x00000000, 0x1000fee9
  dd 0xae2001c0
deact25_new:
  dd 0x8e2401c0                                   ; +00 lw     $a0, 0x1c0($s1)
  dd 0x10800003                                   ; +04 beqz   $a0, +14
  dd 0xae2001c0                                   ; +08 sw     $zero, 0x1c0($s1)
  dd 0x0c000006                                   ; +0c jal    untimeout
  dd 0x00000000                                   ; +10 nop
  dd 0x0c000001                                   ; +14 jal    vsema
  dd 0x662401b0                                   ; +18 daddiu $a0, $s1, 0x1b0
  dd 0x1000fee9                                   ; +1c b      out
  dd 0x00000000                                   ; +20 nop
heavy25_old:
  dd 0x0c000000, 0x66240178, 0x0c000000, 0x8e240188, 0x1000ff10, 0xae200188, 0x8e280000
heavy25_new:
  dd 0x8e240188                                   ; +00 lw     $a0, 0x188($s1)
  dd 0x0c000003                                   ; +04 jal    untimeout
  dd 0xae200188                                   ; +08 sw     $zero, 0x188($s1)
  dd 0x0c000001                                   ; +0c jal    vsema
  dd 0x66240178                                   ; +10 daddiu $a0, $s1, 0x178
  dd 0x1000ff0f                                   ; +14 b      out
  dd 0x8e280000                                   ; +18 (the next case's first word: it does no harm here)
page25_old:
  dd 0xdfb00040, 0x0c000000, 0x66040250, 0x0c000000, 0x8e040260, 0x1000ff86, 0xae000260, 0x660405d0
page25_new:
  dd 0xdfb00040                                   ; +00 ld     $s0, 0x40($sp)
  dd 0x8e040260                                   ; +04 lw     $a0, 0x260($s0)
  dd 0x0c000004                                   ; +08 jal    untimeout
  dd 0xae000260                                   ; +0c sw     $zero, 0x260($s0)
  dd 0x0c000002                                   ; +10 jal    vsema
  dd 0x66040250                                   ; +14 daddiu $a0, $s0, 0x250
  dd 0x1000ff85                                   ; +18 b      out
  dd 0x660405d0                                   ; +1c (the next case's first word: it does no harm here)
vcstage25_old:
  dd 0x0c000000, 0x64840190, 0xdfb00038, 0x8e0401a0, 0x10800004, 0xdfb10030, 0x0c000000, 0x00000000
  dd 0xae0001a0
vcstage25_new:
  dd 0xdfb00038                                   ; +00 ld     $s0, 0x38($sp)
  dd 0x8e0401a0                                   ; +04 lw     $a0, 0x1a0($s0)
  dd 0x10800003                                   ; +08 beqz   $a0, +18
  dd 0xae0001a0                                   ; +0c sw     $zero, 0x1a0($s0)
  dd 0x0c000007                                   ; +10 jal    untimeout
  dd 0x00000000                                   ; +14 nop
  dd 0x0c000001                                   ; +18 jal    vsema
  dd 0x66040190                                   ; +1c daddiu $a0, $s0, 0x190
  dd 0xdfb10030                                   ; +20 ld     $s1, 0x30($sp)    (the lock's cookie)

; The IP19's: the same, compiled without daddiu (an early R4000's bug).
pickfeed19_old:
  dd 0x8e580030, 0x13000007, 0x00408025, 0x24040020, 0x0c000000, 0x0244202d, 0x0c000000, 0x8e440030
  dd 0xae400030
pickfeed19_new:
  dd 0x8e440030                                   ; +00 lw     $a0, 0x30($s2)
  dd 0x10800007                                   ; +04 beqz   $a0, +24
  dd 0x00408025                                   ; +08 move   $s0, $v0          (the lock's cookie)
  dd 0x0c000007                                   ; +0c jal    untimeout
  dd 0xae400030                                   ; +10 sw     $zero, 0x30($s2)
  dd 0x24040020                                   ; +14 li     $a0, 0x20
  dd 0x0c000005                                   ; +18 jal    vsema
  dd 0x0244202d                                   ; +1c daddu  $a0, $s2, $a0
  dd 0x00000000                                   ; +20 nop
idma19_old:
  dd 0x24040490, 0x0204202d, 0x0c000000, 0xada00000, 0x8e0404a0, 0x1080ffce, 0xdfbf0060, 0x0c000000
  dd 0x00000000, 0x1000ffc9, 0xae0004a0
idma19_new:
  dd 0x8e0404a0                                   ; +00 lw     $a0, 0x4a0($s0)
  dd 0xada00000                                   ; +04 sw     $zero, 0($t5)     the message is read
  dd 0x10800003                                   ; +08 beqz   $a0, +18
  dd 0xae0004a0                                   ; +0c sw     $zero, 0x4a0($s0)
  dd 0x0c000008                                   ; +10 jal    untimeout
  dd 0x00000000                                   ; +14 nop
  dd 0x24040490                                   ; +18 li     $a0, 0x490
  dd 0x0c000003                                   ; +1c jal    vsema
  dd 0x0204202d                                   ; +20 daddu  $a0, $s0, $a0
  dd 0x1000ffc9                                   ; +24 b      out
  dd 0x00000000                                   ; +28 nop
deact19_old:
  dd 0x240401b0, 0x0c000000, 0x0224202d, 0x8e2401c0, 0x1080fedd, 0xdfbf0060, 0x0c000000, 0x00000000
  dd 0x1000fed8, 0xae2001c0
deact19_new:
  dd 0x8e2401c0                                   ; +00 lw     $a0, 0x1c0($s1)
  dd 0x10800003                                   ; +04 beqz   $a0, +14
  dd 0xae2001c0                                   ; +08 sw     $zero, 0x1c0($s1)
  dd 0x0c000007                                   ; +0c jal    untimeout
  dd 0x00000000                                   ; +10 nop
  dd 0x240401b0                                   ; +14 li     $a0, 0x1b0
  dd 0x0c000002                                   ; +18 jal    vsema
  dd 0x0224202d                                   ; +1c daddu  $a0, $s1, $a0
  dd 0x1000fed8                                   ; +20 b      out
  dd 0x00000000                                   ; +24 nop
heavy19_old:
  dd 0x24040178, 0x0c000000, 0x0224202d, 0x0c000000, 0x8e240188, 0x1000ff01, 0xae200188, 0x8e280000
heavy19_new:
  dd 0x8e240188                                   ; +00 lw     $a0, 0x188($s1)
  dd 0x0c000004                                   ; +04 jal    untimeout
  dd 0xae200188                                   ; +08 sw     $zero, 0x188($s1)
  dd 0x24040178                                   ; +0c li     $a0, 0x178
  dd 0x0c000002                                   ; +10 jal    vsema
  dd 0x0224202d                                   ; +14 daddu  $a0, $s1, $a0
  dd 0x1000ff00                                   ; +18 b      out
  dd 0x8e280000                                   ; +1c (the next case's first word: it does no harm here)
page19_old:
  dd 0xdfb00040, 0x24040250, 0x0c000000, 0x0204202d, 0x0c000000, 0x8e040260, 0x1000ff7d, 0xae000260
  dd 0x0204202d
page19_new:
  dd 0xdfb00040                                   ; +00 ld     $s0, 0x40($sp)
  dd 0x8e040260                                   ; +04 lw     $a0, 0x260($s0)
  dd 0x0c000005                                   ; +08 jal    untimeout
  dd 0xae000260                                   ; +0c sw     $zero, 0x260($s0)
  dd 0x24040250                                   ; +10 li     $a0, 0x250
  dd 0x0c000003                                   ; +14 jal    vsema
  dd 0x0204202d                                   ; +18 daddu  $a0, $s0, $a0
  dd 0x1000ff7c                                   ; +1c b      out
  dd 0x0204202d                                   ; +20 (the next case's first word: it does no harm here)
vcstage19_old:
  dd 0x24050190, 0xffa40038, 0x0c000000, 0x0085202d, 0xdfb00038, 0x8e0401a0, 0x10800004, 0xdfb10030
  dd 0x0c000000, 0x00000000, 0xae0001a0
vcstage19_new:
  dd 0x0080802d                                   ; +00 move   $s0, $a0
  dd 0xffa40038                                   ; +04 sd     $a0, 0x38($sp)
  dd 0x8e0401a0                                   ; +08 lw     $a0, 0x1a0($s0)
  dd 0x10800003                                   ; +0c beqz   $a0, +1c
  dd 0xae0001a0                                   ; +10 sw     $zero, 0x1a0($s0)
  dd 0x0c000009                                   ; +14 jal    untimeout
  dd 0x00000000                                   ; +18 nop
  dd 0x24040190                                   ; +1c li     $a0, 0x190
  dd 0x0c000003                                   ; +20 jal    vsema
  dd 0x0204202d                                   ; +24 daddu  $a0, $s0, $a0
  dd 0xdfb10030                                   ; +28 ld     $s1, 0x30($sp)    (the lock's cookie)

s_texlists:   db "texture-lists", 0
s_imon:       db "imon-open", 0
s_wdeact:     db "venice-deact", 0
s_wpickfeed:  db "venice-pickfeed", 0
s_widma:      db "venice-idma", 0
s_wheavy:     db "venice-heavy", 0
s_wpage:      db "venice-page", 0
s_wvcstage:   db "venice-vcstage", 0
%define S_IMG "irixfix: code "
%else
kf_table: ADDRS
  KF s_venice, 16, 9, venice_old, venice_new, venice_mask
  KF s_fastclock, 7, 5, fastclock_old, fastclock_new, fastclock_mask
  WAKE s_wpickfeed, 14, 0, pickfeed53
  WAKE s_widma, 10, 2, idma53
  WAKE s_wheavy, 10, 1, heavy53
  WAKE s_wpage, 10, 0, page53
  WAKE s_wvcstage, 14, 0, vcstage53
  KF s_inst, 7, 4, inst_join_old, inst_join_new                    ; (KF_INST: the last two)
  KF s_inst, 7, 1, inst_kick_old, inst_kick_new

; IRIX 5.3's IP5 venice.o (base 5.3 and patch SG0000918 alike), .text 0xa340: the GEF interrupt's
; DEACT case wakes the context's waiter (vsema, +0c) before it cancels the deactivation's
; watchdog (untimeout of state + 0x174, +2c), so a waiter on another CPU can re-deactivate in
; between and have its new watchdog cancelled (docs/irix-fixes.md "The deactivation in 5.3").  Fixed: the same words
; reordered, the id read, zeroed and untimeout'ed before the vsema.  The two jals are SGI's words.
venice_old:
  dd 0x8fa30070, 0x00000000, 0xac620160, 0x0c000000, 0x24640164, 0x8fa30070, 0x00000000, 0x8c640174
  dd 0x00000000, 0x108000af, 0x8fbf001c, 0x0c000000, 0xafa30070, 0x8fa30070, 0x100000a9, 0xac600174
venice_new:
  dd 0x8fa30070                                   ; +00 lw    $v1, 0x70($sp)    the context's state
  dd 0x10000005                                   ; +04 b     +1c
  dd 0x00000000                                   ; +08 nop
  dd 0x0c000000                                   ; +0c jal   vsema             (SGI's word)
  dd 0x24640164                                   ; +10 addiu $a0, $v1, 0x164   the waiter's semaphore
  dd 0x100000b2                                   ; +14 b     out               (SGI's: +2e0)
  dd 0x00000000                                   ; +18 nop
  dd 0x8c640174                                   ; +1c lw    $a0, 0x174($v1)   the watchdog's id...
  dd 0xac620160                                   ; +20 sw    $v0, 0x160($v1)   (SGI's store, in the delay slot)
  dd 0x1080fff9                                   ; +24 beqz  $a0, +0c          (none armed: straight to the wakeup)
  dd 0xac600174                                   ; +28 sw    $zero, 0x174($v1) ...forgotten...
  dd 0x0c000000                                   ; +2c jal   untimeout         ...cancelled (SGI's word)
  dd 0x00000000                                   ; +30 nop
  dd 0x8fa30070                                   ; +34 lw    $v1, 0x70($sp)
  dd 0x1000fff4                                   ; +38 b     +0c               ...and only then the wakeup
  dd 0x00000000                                   ; +3c nop
venice_mask:
  dd -1, -1, -1, 0xfc000000, -1, -1, -1, -1, -1, -1, -1, 0xfc000000, -1, -1, -1, -1

; IRIX 5.3's IP5 kernel.o (patch SG0002185, and base 5.3), .text 0x18160 = initmasterpda + 0xb8:
; the master CPU's PDA flags get PDAF_FASTCLOCK only if fastclock is set (beqz $t9, +0c), and on
; an IO3 board it isn't, so the fast clock starts at the first fast_timeout(), which can come
; inside GangGetq's locked section and deadlock (docs/irix-fixes.md).  Fixed: the
; branch a nop, so the fast clock starts at boot on CPU 0, as on an IO2 board.
fastclock_old:
  dd 0xac18a04c                                   ; +00 sw    $t8, -0x5fb4($zero)  pda flags = 7
  dd 0xac00a064                                   ; +04 sw    $zero, -0x5f9c($zero)
  dd 0xac0ea028                                   ; +08 sw    $t6, -0x5fd8($zero)
  dd 0x13200003                                   ; +0c beqz  $t9, +1c             fastclock 0: no flag
  dd 0xac0fa020                                   ; +10 sw    $t7, -0x5fe0($zero)  (the delay slot)
  dd 0x37090008                                   ; +14 ori   $t1, $t8, 8
  dd 0xac09a04c                                   ; +18 sw    $t1, -0x5fb4($zero)  pda flags = 7 | PDAF_FASTCLOCK
fastclock_new:
  dd 0xac18a04c, 0xac00a064, 0xac0ea028
  dd 0x00000000                                   ; +0c nop: the flag on any board
  dd 0xac0fa020, 0x37090008, 0xac09a04c
fastclock_mask:
  dd -1, -1, -1, -1, -1, -1, -1

; IRIX 5.3's IP5 venice.o: the wake-ups (WAKE, above) of venice_gef_intr's cases, but for its DEACT
; (venice-deact, above), and of the texture DMA's own interrupt, venice_idma_intr.
pickfeed53_old:
  dd 0x8c790024, 0x24640014, 0x1320000b, 0x00000000, 0x0c000000, 0xafa3004c, 0x8fa3004c, 0x00000000
  dd 0x8c640024, 0x0c000000, 0x00000000, 0x8fa3004c, 0x00000000, 0xac600024
pickfeed53_new:
  dd 0x8c640024                                   ; +00 lw    $a0, 0x24($v1)    the watchdog's id
  dd 0x00000000                                   ; +04 nop
  dd 0x1080000b                                   ; +08 beqz  $a0, +38           none armed: nobody waits
  dd 0xac600024                                   ; +0c sw    $zero, 0x24($v1)  forgotten
  dd 0x0c00000a                                   ; +10 jal   untimeout          cancelled
  dd 0xafa3004c                                   ; +14 sw    $v1, 0x4c($sp)
  dd 0x8fa3004c                                   ; +18 lw    $v1, 0x4c($sp)
  dd 0x00000000                                   ; +1c nop
  dd 0x0c000005                                   ; +20 jal   vsema              and only then the wake-up
  dd 0x24640014                                   ; +24 addiu $a0, $v1, 0x14
  dd 0x00000000                                   ; +28 nop
  dd 0x00000000                                   ; +2c nop
  dd 0x00000000                                   ; +30 nop
  dd 0x00000000                                   ; +34 nop
idma53_old:
  dd 0x0c000000, 0x2604041c, 0x8e04042c, 0x00000000, 0x10800005, 0x8fbf001c, 0x0c000000, 0x00000000
  dd 0xae00042c, 0x8fbf001c
idma53_new:
  dd 0x8e04042c                                   ; +00 lw    $a0, 0x42c($s0)
  dd 0x00000000                                   ; +04 nop
  dd 0x10800003                                   ; +08 beqz  $a0, +18
  dd 0xae00042c                                   ; +0c sw    $zero, 0x42c($s0)
  dd 0x0c000007                                   ; +10 jal   untimeout
  dd 0x00000000                                   ; +14 nop
  dd 0x0c000001                                   ; +18 jal   vsema
  dd 0x2604041c                                   ; +1c addiu $a0, $s0, 0x41c
  dd 0x00000000                                   ; +20 nop
  dd 0x8fbf001c                                   ; +24 lw    $ra, 0x1c($sp)
heavy53_old:
  dd 0x0c000000, 0x24640138, 0x8fa30060, 0x00000000, 0x8c640148, 0x0c000000, 0x00000000, 0x8fa30060
  dd 0x1000008d, 0xac600148
heavy53_new:
  dd 0x8c640148                                   ; +00 lw    $a0, 0x148($v1)
  dd 0xac600148                                   ; +04 sw    $zero, 0x148($v1)
  dd 0x0c000006                                   ; +08 jal   untimeout
  dd 0x00000000                                   ; +0c nop
  dd 0x8fa30060                                   ; +10 lw    $v1, 0x60($sp)
  dd 0x00000000                                   ; +14 nop
  dd 0x0c000001                                   ; +18 jal   vsema
  dd 0x24640138                                   ; +1c addiu $a0, $v1, 0x138
  dd 0x1000008d                                   ; +20 b     out
  dd 0x00000000                                   ; +24 nop
page53_old:
  dd 0x246401d4, 0x0c000000, 0xafa30050, 0x8fb00050, 0x00000000, 0x8e0401e4, 0x0c000000, 0x00000000
  dd 0x1000007d, 0xae0001e4
page53_new:
  dd 0x00608021                                   ; +00 move  $s0, $v1
  dd 0x8e0401e4                                   ; +04 lw    $a0, 0x1e4($s0)
  dd 0xae0001e4                                   ; +08 sw    $zero, 0x1e4($s0)
  dd 0x0c000007                                   ; +0c jal   untimeout
  dd 0x00000000                                   ; +10 nop
  dd 0x0c000002                                   ; +14 jal   vsema
  dd 0x260401d4                                   ; +18 addiu $a0, $s0, 0x1d4
  dd 0x00000000                                   ; +1c nop
  dd 0x1000007d                                   ; +20 b     out
  dd 0x00000000                                   ; +24 nop
vcstage53_old:
  dd 0x24a4014c, 0x0c000000, 0xafa50040, 0x8fa50040, 0x00000000, 0x8ca4015c, 0x00000000, 0x10800006
  dd 0x00000000, 0x0c000000, 0xafa50040, 0x8fa50040, 0x00000000, 0xaca0015c
vcstage53_new:
  dd 0x8ca4015c                                   ; +00 lw    $a0, 0x15c($a1)
  dd 0x00000000                                   ; +04 nop
  dd 0x10800005                                   ; +08 beqz  $a0, +20
  dd 0xaca0015c                                   ; +0c sw    $zero, 0x15c($a1)
  dd 0x0c00000a                                   ; +10 jal   untimeout
  dd 0xafa50040                                   ; +14 sw    $a1, 0x40($sp)
  dd 0x8fa50040                                   ; +18 lw    $a1, 0x40($sp)
  dd 0x00000000                                   ; +1c nop
  dd 0x0c000002                                   ; +20 jal   vsema
  dd 0x24a4014c                                   ; +24 addiu $a0, $a1, 0x14c
  dd 0x00000000                                   ; +28 nop
  dd 0x00000000                                   ; +2c nop
  dd 0x00000000                                   ; +30 nop
  dd 0x00000000                                   ; +34 nop

; IRIX 5.3's installer, inst, on several CPUs (docs/irix-fixes.md "The installer's lost signal").  A
; package's commands run in a child whose output inst reads through a pipe.  The child's exit closes the pipe,
; which wakes inst on another CPU, and posts SIGCLD some milliseconds later, wherever inst is by then.  Its
; handler allocates memory: when that finds inst in its own allocator (a page fault ends there with the
; signal's delivery), the note that a child has ended is lost, and inst waits for it for good, at 78%, in one
; of three installations with 8 CPUs.  On one CPU the signal is there before inst runs again.  So the
; installer's programs get CPU 0: the others come up, are counted, and take interrupts and what is bound to
; them, but no other process, as after mpadmin -r.  The system it installs is still one for all of them
; (with one CPU alone, IRIX makes its kernel for one).
; joinRunq, as a CPU comes up: its bit in the set of those that take any process.
inst_join_old:
  dd 0x8e2c001c                                   ; +00 lw    $t4, 0x1c($s1)     the CPU's number
  dd 0x240d0001                                   ; +04 li    $t5, 1
  dd 0x8c6a0008                                   ; +08 lw    $t2, 8($v1)        the set
  dd 0x8c6b000c                                   ; +0c lw    $t3, 0xc($v1)
  dd 0x018d7004                                   ; +10 sllv  $t6, $t5, $t4      its bit
  dd 0x000ec7c3                                   ; +14 sra   $t8, $t6, 31
  dd 0x01584025                                   ; +18 or    $t0, $t2, $t8
inst_join_new:
  dd 0x8e2c001c, 0x240d0001, 0x8c6a0008, 0x8c6b000c
  dd 0x2d8e0001                                   ; +10 sltiu $t6, $t4, 1        CPU 0's, or none
  dd 0x000ec7c3, 0x01584025
; kickidleRunq, which looks for an idle CPU for a process: it goes round from the one after rotor, the CPU
; kicked last, and leaves rotor itself out.  With CPU 0 alone to take work, one wake-up of eight would wait
; for its next clock tick (the files took 32 s, not 16).  So it goes round from the last CPU: CPU 0 is first.
inst_kick_old:
  dd 0x00006025                                   ; +00 move  $t4, $zero
  dd 0x0128082a                                   ; +04 slt   $at, $t1, $t0      t1 = the last CPU, t0 = rotor
  dd 0x10200002                                   ; +08 beqz  $at, +14
  dd 0x240aa000                                   ; +0c li    $t2, -0x6000
  dd 0x00004025                                   ; +10 move  $t0, $zero
  dd 0x25050001                                   ; +14 addiu $a1, $t0, 1        the first to look at
  dd 0x0125082a                                   ; +18 slt   $at, $t1, $a1      (past the last: 0)
inst_kick_new:
  dd 0x00006025
  dd 0x01204025                                   ; +04 move  $t0, $t1
  dd 0x10200002, 0x240aa000
  dd 0x00000000                                   ; +10 nop
  dd 0x25050001, 0x0125082a

; IRIX 5.3's UTLB refill vector, for the fast core's own refills (fx_ctx_t.refill,
; r3kfast.asm fx_refill, docs/irix-tlb.md): fx_refill_t entries, r3k.inc section 14.  _hook_exceptions copies
; utlbmiss_prolog_mp and utlbmiss to 0x80000000 on a multiprocessor, utlbmiss_prolog_up and
; utlbmiss on a uniprocessor.  Both are the standard refill (k0 = the PTE at Context, TLBWR, back
; to EPC).  Only the default handler is listed.  A share group's (utlbmiss2) patches the MP
; vector's first word to jump through the PDA; the vector then matches neither, and the guest
; runs it.
align 64                                          ; (a handler a cache line: r3kfast.asm fx_refill)
irix_refill:
  dd 11, 8, 2, 0                                  ; MP: 11 words, the TLBWR the 8th run, two more
  dd 0x10000002                                   ; b     0x8000000c
  dd 0x401a2000                                   ; mfc0  $k0, Context   (the delay slot)
  dd 0x03600008                                   ; jr    $k1            (the patch's way: not run)
  dd 0x401b7000                                   ; mfc0  $k1, EPC
  dd 0x8f5a0000                                   ; lw    $k0, 0($k0)
  dd 0x00000000                                   ; nop
  dd 0x409a1000                                   ; mtc0  $k0, EntryLo
  dd 0x00000000                                   ; nop
  dd 0x42000006                                   ; tlbwr
  dd 0x03600008                                   ; jr    $k1
  dd 0x42000010                                   ; rfe
  dd 0
  dd 9, 7, 2, 0                                   ; UP: 9 words, the TLBWR the 7th run, two more
  dd 0x401a2000, 0x401b7000, 0x8f5a0000, 0x00000000, 0x409a1000, 0x00000000, 0x42000006
  dd 0x03600008, 0x42000010, 0, 0, 0
  dd 0

s_venice:     db "venice-deact", 0
s_wpickfeed:  db "venice-pickfeed", 0
s_widma:      db "venice-idma", 0
s_wheavy:     db "venice-heavy", 0
s_wpage:      db "venice-page", 0
s_wvcstage:   db "venice-vcstage", 0
s_fastclock:  db "fastclock-boot", 0
s_inst:       db "installer-cpus", 0
%define S_IMG "irixfix: image "
%endif
s_colon:      db ": ", 0
s_semi:       db "; ", 0
s_fixed:      db " fixed at ", 0
s_already:    db " already fixed at ", 0
s_apart:      db " found, but not the routine it calls: left as it is, at ", 0

section .text

%ifdef BOARD_PFX
;
; void irixfix_board(node_t *rcx, u32 pipe edx): an R4000 machine's way in (above), from a bus callback
; (r4k_t.pc is the instruction's, or the next's).  The IP17's fixes go with a pipe each: texture-lists
; and gemem-exit with the first's BOARD_ID, pipe1-3way with the second's.  Nothing is looked for unless
; the instruction is a kernel's in RAM (kseg0; the IP19's in cached xkphys): the PROM's isn't.  Where
; nothing is found (another kernel, a diagnostic, a driver that sets its board up again) there is no
; record.
;
irixfix_board:
  cmp dword [g_kfix_off], 0
  jne .ret
  mov rax, [rcx + node_t.cpu]
%ifdef BOARD_IP17
  mov r9d, 5                                      ; r9d = the fixes to look for
  mov r8d, 2
  test edx, edx
  cmovnz r9d, r8d
  mov edx, [rax + r4k_t.pc]
  sub edx, 0x80000000                             ; its pa
%else
  mov r9d, ~6 & (1 << KF_COUNT) - 1               ; (imon-open's: irixfix_kernel)
  mov rdx, [rax + r4k_t.pc]
  mov rax, rdx
  shr rax, 56
  cmp eax, 0xa8
  jne .ret
  shl rdx, 8
  shr rdx, 8
%endif
  cmp rdx, [g_ram_size]
  jae .ret
  mov eax, 0xfffffff0                             ; (apply's addresses have 32 bits)
  cmp rdx, rax
  jae .ret
  and edx, ~3
  lea r8, [rdx + KF_SPAN]
  cmp r8, [g_ram_size]
  cmova r8, [g_ram_size]
  sub edx, KF_SPAN
  jnc .from
  xor edx, edx
.from:
  sub r8, rdx
  mov rcx, [g_r4k_ctx]
  jmp apply
.ret:
  ret

%ifdef BOARD_IP19
;
; void irixfix_kernel(): the Onyx's kernel runs (its clock does: ip19_os), and no program yet, nor a CPU on
; a thread of its own (host/b2r.asm onyx_mode, once a boot): the fixes in the kernel's own code.
; Clobbers the Win64 volatile registers.
;
irixfix_kernel:
  cmp dword [g_kfix_off], 0
  jne .ret
  xor edx, edx
  mov r8d, KF_KERNEL
  cmp r8, [g_ram_size]
  cmova r8, [g_ram_size]
  mov r9d, 6                                      ; imon-open's two forms
  mov rcx, [g_r4k_ctx]
  jmp apply
.ret:
  ret
%endif
%else
;
; void irixfix_attach(void *ctx rcx, u32 pc edx): the switch to the fast core (host/b2r.asm
; fast_switch), after the L2s are written back and before any CPU runs; pc = CPU 0's.  Unless -x:
; irixfix_page becomes the context's page_fn, and the kernel image CPU 0 already runs in, if any, is
; looked at now.
;
irixfix_attach:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx                                    ; rbx = the context
  mov esi, edx                                    ; esi = CPU 0's pc
  cmp dword [g_kfix_off], 0
  jne .off
  lea rax, [irixfix_page]
  mov [rbx + fx_ctx_t.page_fn], rax
  lea rax, [irix_refill]                          ; and IRIX's refill handler, which the fast core
  mov [rbx + fx_ctx_t.refill], rax                ; does itself (docs/irix-tlb.md)
  LOG "irixfix: on: IRIX's own bugs are fixed in memory as a kernel starts, and its TLB ", \
      "refills are done natively (-x: off; docs/irix-fixes.md, docs/irix-tlb.md)", NL
  mov ecx, esi
  mov edx, 1                                      ; the image whose text holds the pc
  call kimg_find
  jc .tick
  mov r8d, edx
  mov edx, ecx
  mov rcx, rbx
  mov r9d, ~KF_INST                               ; (its arguments aren't there to be read any more)
  call apply
.tick:
  call irixfix_tick
  jmp .out
.off:
  LOG "irixfix: off (-x): kernels run as loaded, and refill their own TLB", NL
.out:
  BACK 40, rbx, rsi

;
; void irixfix_page(void *ctx rcx, void *page rdx, u32 pc r8d): the fast core's page_fn (r3k.inc 14;
; no lock is held): a fetch at pc came to a page without a decoded copy.  At a remembered kernel image's
; entry that image's text is looked at.  Is it the installer's?  What the PROM's "Install System Software"
; starts has tapedevice=... among its arguments ($a1: the strings' addresses, 0 the last).
;
irixfix_page:
  push rbx
  sub rsp, 32
  mov rbx, rcx                                    ; rbx = the context
  mov ecx, r8d
  xor edx, edx                                    ; the image whose entry is the pc
  call kimg_find
  jc .out
  mov r8d, edx
  mov edx, ecx
  mov rcx, rbx
  call r3k_fx_core                                ; (it changes nothing but rax)
  mov rax, [rax + r4k_ctx_t.cpu]                  ; the CPU (one runs: this one)
  mov r10d, [rax + r4k_t.regs + 5*8]              ; r10 = the pa of the next string's address
  mov r11, [g_ram]
.var:
  mov r9d, ~KF_INST
  and r10d, 0x1ffffffc
  cmp r10, [g_ram_size]
  jae .is
  mov ecx, [r11 + r10]                            ; rcx = the string's pa
  add r10d, 4
  and ecx, 0x1fffffff
  jz .is
  lea eax, [rcx + 3]
  cmp rax, [g_ram_size]
  jae .is
  mov r9d, 1                                      ; (the 1 falls out at the fourth letter)
.c:
  mov eax, ecx
  xor eax, 3                                      ; (the guest's byte a is the host's a ^ 3)
  shl r9d, 8
  mov r9b, [r11 + rax]
  inc ecx
  jnc .c
  cmp r9d, 'epat'                                 ; "tape"
  jne .var
  or r9d, -1
.is:
  mov rcx, rbx
  call apply
.out:
  BACK 32, rbx

;
; void irixfix_sniff(u8 *data rcx, u32 bytes edx): a SCSI READ's data (sys/scsidev.asm), the
; guest's bytes in disk order.  Each 512-byte block that starts with a kernel image's headers is
; remembered (the header ring, newest last).  A new one whose entry page the fast core has decoded
; (another boot in this run), with irixfix_page waiting for entries, has the decoded pages dropped
; at the next safe point (the header above).  Any stack alignment (calls nothing).  Not on the
; R4000 machines, whose fixes come in otherwise.  Nothing is looked at while IRIX is up: CPU 0's 8254
; is on the host's time then, until the boot PROM runs again (i8254.asm "The two times"; with the
; devices on cycle time it never is, and every read is looked at).
;
irixfix_sniff:
  cmp dword [g_family], FAMILY_IP17               ; (and from there up)
  jae .ip17
  mov rax, [g_node]
  cmp dword [rax + node_t.pit + pit_t.host], 0
  jne .up
  push rbx
  push rsi
  push rdi
  mov rsi, rcx
  mov edi, edx
.blk:
  cmp edi, 512
  jb .out
  call kimg_head
  jc .next
  mov eax, [kh_n]                                 ; the same as the newest (sash and IRIX read
  test eax, eax                                   ; /unix's headers more than once)?
  jz .add
  dec eax
  and eax, KH_MAX - 1
  shl eax, 4
  lea rcx, [kh_slot]
  cmp [rcx + rax], r8d
  jne .add
  cmp [rcx + rax + 4], r9d
  jne .add
  cmp [rcx + rax + 8], r10d
  je .next
.add:
  mov eax, [kh_n]
  and eax, KH_MAX - 1
  shl eax, 4
  lea rcx, [kh_slot]
  mov [rcx + rax], r8d
  mov [rcx + rax + 4], r9d
  mov [rcx + rax + 8], r10d
  inc dword [kh_n]                                ; (after the slot: x86 keeps the order)
  mov rcx, [g_fx_ctx]                             ; its entry's page decoded already, and a
  test rcx, rcx                                   ; page_fn waiting for entries?
  jz .next
  cmp qword [rcx + fx_ctx_t.page_fn], 0
  je .next
  mov eax, r10d
  sub eax, 0x80000000
  shr eax, 12
  cmp rax, [rcx + fx_ctx_t.npages]
  jae .next
  mov rdx, [rcx + fx_ctx_t.pages]
  cmp qword [rdx + rax*8], 0
  je .next
  cmp dword [rcx + fx_ctx_t.mt], 0
  je .one
  mov dword [rcx + fx_ctx_t.flush_req], 1         ; -M: the CPU threads' barrier drops them
  jmp .next
.one:
  mov dword [g_kfix_flush], 1                     ; one thread: the run loop, before the next round
.next:
  add rsi, 512
  sub edi, 512
  jmp .blk
.out:
  pop rdi
  pop rsi
  pop rbx
.ip17:
  ret
.up:
  mov dword [kh_n], 0
  ret

; BE16 / BE32: big-endian loads into a 32-bit register
%macro BE16 2
  movzx %1, word %2
  bswap %1
  shr %1, 16
%endmacro
%macro BE32 2
  mov %1, %2
  bswap %1
%endmacro

; kimg_head(rsi = a 512-byte block) → CF clear: r8d = the text's pa, r9d = its size (a multiple of
; 4), r10d = the entry (kseg0); CF set: not a kernel image's headers.  Clobbers rax, rcx, rdx.
;   ECOFF (aouthdr.h): filehdr f_magic 0x0160 / 0x0162 (MIPSEB), f_opthdr 56; aouthdr magic 0407
;     / 0410 / 0413, tsize at 24, entry at 36, text_start at 40.
;   ELF32 MSB, ET_EXEC, EM_MIPS: the PT_LOAD with PF_X that holds e_entry (its vaddr, filesz).
kimg_head:
  BE16 eax, [rsi]
  cmp eax, 0x0160
  je .ecoff
  cmp eax, 0x0162
  je .ecoff
  cmp dword [rsi], 0x464C457F                     ; 7f 'E' 'L' 'F'
  je .elf
  stc
  ret
.ecoff:
  BE16 eax, [rsi + 16]
  cmp eax, 56
  jne .no
  BE16 eax, [rsi + 20]
  cmp eax, 0x107
  je .ecoff_ok
  cmp eax, 0x108
  je .ecoff_ok
  cmp eax, 0x10b
  jne .no
.ecoff_ok:
  BE32 r9d, [rsi + 24]
  BE32 r10d, [rsi + 36]
  BE32 r8d, [rsi + 40]
  jmp .check
.elf:
  cmp word [rsi + 4], 0x0201                      ; ELFCLASS32, ELFDATA2MSB
  jne .no
  BE16 eax, [rsi + 16]
  cmp eax, 2                                      ; ET_EXEC
  jne .no
  BE16 eax, [rsi + 18]
  cmp eax, 8                                      ; EM_MIPS
  jne .no
  BE16 eax, [rsi + 42]
  cmp eax, 32                                     ; e_phentsize
  jne .no
  BE32 r10d, [rsi + 24]                           ; e_entry
  BE32 ecx, [rsi + 28]                            ; e_phoff
  BE16 edx, [rsi + 44]                            ; e_phnum
  test edx, edx
  jz .no
  mov eax, edx
  shl eax, 5
  add eax, ecx
  jc .no
  cmp eax, 512
  ja .no
.ph:
  BE32 eax, [rsi + rcx]                           ; p_type
  cmp eax, 1                                      ; PT_LOAD
  jne .ph_next
  BE32 eax, [rsi + rcx + 24]                      ; p_flags
  test eax, 1                                     ; PF_X
  jz .ph_next
  BE32 r8d, [rsi + rcx + 8]                       ; p_vaddr
  BE32 r9d, [rsi + rcx + 16]                      ; p_filesz
  mov eax, r10d
  sub eax, r8d
  cmp eax, r9d
  jb .check
.ph_next:
  add ecx, 32
  dec edx
  jnz .ph
  jmp .no
.check:                                           ; kseg0 text, at most 64 MiB, the entry in it
  mov eax, r8d
  sub eax, 0x80000000
  cmp eax, 0x20000000
  jae .no
  cmp r9d, 4
  jb .no
  cmp r9d, 64 << 20
  ja .no
  mov eax, r10d
  sub eax, r8d
  cmp eax, r9d
  jae .no
  sub r8d, 0x80000000
  and r9d, ~3
  clc
  ret
.no:
  stc
  ret

;
; kimg_find(u32 pc ecx, u32 how edx) → CF clear: ecx = the text's pa and edx = its size, of the newest
; remembered kernel image whose entry is pc (how 0) or whose text holds pc (how 1); CF set: none (or
; pc isn't kseg0).  Clobbers rax, r8-r11.  Any stack alignment (calls nothing).
;
kimg_find:
  mov r10d, ecx
  sub r10d, 0x80000000                            ; r10d = pc's pa
  cmp r10d, 0x20000000
  jae .none
  mov r8d, [kh_n]                                 ; r8d = the slot after the next to look at
  mov r9d, r8d                                    ; r9d = how many are left
  cmp r9d, KH_MAX
  jbe .h
  mov r9d, KH_MAX
.h:
  test r9d, r9d
  jz .none
  dec r8d
  mov eax, r8d
  and eax, KH_MAX - 1
  shl eax, 4
  lea r11, [kh_slot]
  add r11, rax                                    ; r11 = the slot
  test edx, edx
  jnz .text
  cmp [r11 + 8], ecx
  je .found
  jmp .next
.text:
  mov eax, r10d
  sub eax, [r11]
  cmp eax, [r11 + 4]
  jb .found
.next:
  dec r9d
  jmp .h
.found:
  mov ecx, [r11]
  mov edx, [r11 + 4]
  clc
  ret
.none:
  stc
  ret
%endif

;
; apply(void *ctx rcx, u32 text pa edx, u32 bytes r8d, u32 fixes r9d): the fixes whose bit is set
; (kf_table's order) looked for in [pa, pa + bytes) of RAM, the outcome in the ring's next record.  In the
; fast core's page_fn, before the CPUs run, or (the R4000 machines) in a bus callback, with threads under
; the device lock.  Clobbers the Win64 volatile registers.
;
apply:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48 + KF_WORDS * 4                      ; (+48: SGI's words, where the fix goes in)
  mov [rsp + 36], r9d
  mov r12, rcx                                    ; r12 = the context
  mov r13d, edx                                   ; r13d = the text's pa
  and r8d, ~3
  mov r14d, r8d                                   ; r14d = its bytes
  mov eax, r13d
  add rax, r14
  cmp rax, [g_ram_size]
  ja .out                                         ; (not all in RAM: not an image this machine runs)
  mov eax, [kr_n]
  and eax, KR_MAX - 1
  shl eax, KR_SHIFT
  lea rdi, [kr_ring]
  add rdi, rax                                    ; rdi = the record
  mov [rdi + KR_PA], r13d
  mov [rdi + KR_LEN], r14d
  mov rsi, [g_ram]
  add rsi, r13                                    ; rsi = the text (host-native words: the guest's)
  xor r15d, r15d                                  ; r15d = the fix
.fix:
  imul eax, r15d, kf_t_size
  lea rbx, [kf_table]
  add rbx, rax                                    ; rbx = it
  bt [rsp + 36], r15d
  jnc .none
  mov ecx, r14d
  shr ecx, 2
  mov r8, [rbx + kf_t.old]
  call scan
  cmp eax, 1
  je .fixit
  ja .ambig
  mov ecx, r14d                                   ; not there: fixed already?
  shr ecx, 2
  mov r8, [rbx + kf_t.new]
  call scan
  test eax, eax
  jz .none
%ifndef BOARD_PFX                                 ; (the R4000 machines' drivers come by again: no
  mov byte [rdi + KR_ST + r15], KS_ALREADY        ; record of that)
  jmp .where
%endif
.none:
  mov byte [rdi + KR_ST + r15], KS_NONE
  jmp .fnext
.ambig:
  mov byte [rdi + KR_ST + r15], KS_AMBIG
  mov [rdi + KR_VA + r15*4], eax
  jmp .fnext
.apart:
  mov byte [rdi + KR_ST + r15], KS_APART
  jmp .where
.fixit:
  mov [rsp + 32], edx                             ; (its first word's index)
  mov ecx, [rbx + kf_t.byn]                       ; the routine its words call by distance: there?
  test ecx, ecx
  jz .there
  lea eax, [r13 + rdx*4]
  add eax, [rbx + kf_t.by]                        ; eax = the pa it must be at
  lea r8, [rax + rcx*4]
  cmp r8, [g_ram_size]
  ja .apart
  mov r10, [g_ram]
  add r10, rax
  mov r8, [rbx + kf_t.byw]
  xor r11d, r11d
.by:
  mov eax, [r8 + r11*4]
  mov r9d, eax
  xor eax, [r10 + r11*4]
  shr r9d, 26
  cmp r9d, 3                                      ; (a jal: its opcode)
  jne .full
  shr eax, 26
.full:
  test eax, eax
  jnz .apart
  inc r11d
  cmp r11d, ecx
  jb .by
.there:
  mov ecx, [rbx + kf_t.n]
  mov r8, [rbx + kf_t.new]
  mov r9, [rbx + kf_t.mask]
  lea r10, [rsi + rdx*4]                          ; r10 = its words in RAM
  xor r11d, r11d
.was:
  mov eax, [r10 + r11*4]
  mov [rsp + 48 + r11*4], eax
  inc r11d
  cmp r11d, ecx
  jb .was
  xor r11d, r11d
.w:
  mov eax, [r8 + r11*4]
  test r9, r9
  jz .jals
  cmp dword [r9 + r11*4], -1                      ; (a word not compared in full stays SGI's)
  jne .keep
  jmp .put
.jals:
  mov edx, eax
  shr edx, 26
  cmp edx, 3
  jne .put
  and eax, 0x3ffffff                              ; a jal: SGI's, from there
  jz .keep
  mov eax, [rsp + 44 + rax*4]
.put:
  mov [r10 + r11*4], eax
.keep:
  inc r11d
  cmp r11d, ecx
  jb .w
  mov rcx, r12                                    ; decoded copies decode again (takes no lock)
  mov edx, [rsp + 32]
  lea edx, [r13 + rdx*4]
  mov r8d, [rbx + kf_t.n]
  shl r8d, 2
  call code_written
  mov edx, [rsp + 32]
  mov byte [rdi + KR_ST + r15], KS_FIXED
.where:
  lea eax, [r13 + rdx*4]
  add eax, KF_VA
  mov [rdi + KR_VA + r15*4], eax
.fnext:
  inc r15d
  cmp r15d, KF_COUNT
  jb .fix
%ifdef BOARD_PFX
  mov rax, [rdi + KR_ST]                          ; (KS_NONE: other code at the board, no record)
  or rax, [rdi + KR_ST + 8]
  jz .out
%endif
  inc dword [kr_n]                                ; (after the record: x86 keeps the order)
.out:
  add rsp, 48 + KF_WORDS * 4
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

;
; scan(rsi = the text, ecx = its words, rbx = a fix, r8 = its words to find: old or new) → eax =
; how many places hold them, edx = the first's word index (-1: none).  Clobbers rcx and r9-r11.
;
scan:
  push rdi
  push r12
  push r13
  push r14
  push r15
  xor eax, eax
  or edx, -1
  mov r14d, [rbx + kf_t.n]                        ; r14d = the fix's words
  cmp ecx, r14d
  jb .done
  mov r10d, ecx
  sub r10d, r14d                                  ; r10d = the last place one can start
  mov r15d, [rbx + kf_t.anchor]                   ; r15d = the anchor's index ...
  mov r12d, [r8 + r15*4]                          ; ... r12d = its word
  mov r13, [rbx + kf_t.mask]                      ; r13 = the masks (0: none)
  xor edi, edi                                    ; edi = the place
.i:
  lea r9d, [rdi + r15]
  cmp [rsi + r9*4], r12d
  jne .next
  xor r11d, r11d                                  ; r11d = the word in it
.k:
  lea r9d, [rdi + r11]
  mov r9d, [rsi + r9*4]
  mov ecx, [r8 + r11*4]
  xor r9d, ecx
  test r13, r13
  jnz .masked
  shr ecx, 26                                     ; no masks: a jal by its opcode, the others in full
  cmp ecx, 3
  jne .full
  shr r9d, 26
  jmp .full
.masked:
  and r9d, [r13 + r11*4]
.full:
  test r9d, r9d
  jnz .next
  inc r11d
  cmp r11d, r14d
  jb .k
  test eax, eax
  jnz .counted
  mov edx, edi
.counted:
  inc eax
.next:
  inc edi
  cmp edi, r10d
  jbe .i
.done:
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  ret

;
; void irixfix_tick(): the host side (host/b2r.asm, both run loops), and irixfix_attach: a log
; line for each image looked at since the last call:
;     irixfix: image 80003000-80241010: venice-deact fixed at 8013f68c; fastclock-boot fixed at ...
;
irixfix_tick:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  xor edi, edi                                    ; edi = lines written
.rec:
  mov eax, [kr_done]
  mov ecx, [kr_n]
  cmp eax, ecx
  je .flush
  sub ecx, eax
  cmp ecx, KR_MAX                                 ; (fell behind by more than the ring: the
  jbe .ok                                         ; oldest kept)
  mov eax, [kr_n]
  sub eax, KR_MAX
  mov [kr_done], eax
.ok:
  and eax, KR_MAX - 1
  shl eax, KR_SHIFT
  lea rbx, [kr_ring]
  add rbx, rax                                    ; rbx = the record
  mov ecx, [rbx + KR_PA]
  add ecx, KF_VA
  mov r8d, [rbx + KR_PA]
  add r8d, [rbx + KR_LEN]
  add r8d, KF_VA
  LOG S_IMG, HEX32 ecx, "-", HEX32 r8d
  xor esi, esi                                    ; esi = the fix
  xor r12d, r12d                                  ; r12d = fixes named on this line
.f:
  movzx eax, byte [rbx + KR_ST + rsi]
  test eax, eax
  jz .fnext
  lea rcx, [s_colon]
  test r12d, r12d
  jz .sep
  lea rcx, [s_semi]
.sep:
  call log_str
  inc r12d
  imul eax, esi, kf_t_size
  lea rcx, [kf_table]
  mov rcx, [rcx + rax + kf_t.name]
  call log_str
  movzx eax, byte [rbx + KR_ST + rsi]
  cmp eax, KS_AMBIG
  je .ambig
  lea rcx, [s_fixed]
  cmp eax, KS_FIXED
  je .at
  lea rcx, [s_apart]
  cmp eax, KS_APART
  je .at
  lea rcx, [s_already]
.at:
  call log_str
  mov ecx, [rbx + KR_VA + rsi*4]
  call log_hex32
  jmp .fnext
.ambig:
  mov ecx, [rbx + KR_VA + rsi*4]
  LOG " found ", DEC ecx, " times: left as it is"
.fnext:
  inc esi
  cmp esi, KF_COUNT
  jb .f
  test r12d, r12d
  jnz .eol
  LOG ": nothing to fix"
.eol:
  call log_nl
  inc edi
  inc dword [kr_done]
  jmp .rec
.flush:
  test edi, edi
  jz .out
  call log_flush
.out:
  BACK 40, rbx, rsi, rdi, r12
