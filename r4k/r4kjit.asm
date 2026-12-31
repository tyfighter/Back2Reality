;
; r4kjit.asm - the R4000 core's page JIT (r4k.inc section 14)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Ty (2026-11-13): "Implement an r4k JIT just as you have for r3k."  The page JIT that the R3000's
;  fast core then had was the model (docs/fast-core.md "The page JIT"); since 2026-12-23 the R3000 has
;  this one.  The run loop (r4k.asm) runs decoded records and pays for dispatch, operand decode and
;  data translation on every instruction; a block is a hot run of a decoded page's records turned
;  into host code, with the operands, offsets and pc arithmetic built in and the data translation
;  cache probed inline.
;
;  Blocks.  A block starts at a pc that k_fetch has come to jhot times (r4k.asm k_cold) and runs
;  on through the page: straight-line instructions, up to and including a branch and its delay
;  slot, or until an instruction it can't translate (kj_cls), the page's end or KJ_MAXN.  It is
;  keyed by the page (the block table, R4K_PG_BLK) and runs with the loop's registers (r4k.asm's
;  header):
;      rbp  r4k_t *      r15  now      r14  the check limit      rbx  the delay state (0 at entry)
;      r13  the page's va, all the way through (2026-12-19; until then the block's first pc): an
;           instruction's pc is r13 + its byte offset in the page, so a block is right at whatever va
;           maps the page, and going on to another block of the page changes nothing
;      r12  nothing at entry; then the block's translation (TR)
;      rdi  the guest's registers (2026-12-19): r4k_t.regs + KJ_RB, so that each is a byte's
;           displacement away (three bytes less in every access); k_fetch_in sets it, and whatever
;           goes back to the loop puts the dispatch table there again (kj_fetch, kj_interp, kj_late,
;           kj_exit, kj_after, kj_dmiss)
;      r11  the data translation cache, r4k_t.dtlb (2026-12-19): four bytes less in every probe;
;           k_fetch_in sets it, and the helpers give it back
;  Guest registers stay in r4k_t (no register allocation: the host gives back a word just written
;  without a delay, whatever the way it is addressed - measured 2026-12-19).  r15 is moved on once at
;  the end, and by each stub.
;
;  Exact time (the difference from the R3000's JIT).  The R3000's blocks may run past the check
;  limit by their length.  These may not: the R4000's own timer (Count = Compare, r4k.inc 6) is
;  part of the limit, and the test images check its interrupt to the cycle.  A block starts with
;  t_enter: if r15 + n > r14 (n its instruction count) the loop runs the first instruction
;  instead (t_late, kj_late).  So no instruction in a block would have met a check in the interpreter,
;  and a run with the JIT has the same cycles, instret and state as one without (r4ktest -J).
;  Nothing in a block raises an interrupt request but a device store (below), and that makes the
;  interpreter's check itself.
;
;  Exits.  An instruction whose fast path doesn't hold - a load outside RAM, an address the data
;  translation cache hasn't (kj_dmiss first), an overflow, a division by
;  zero (and DDIV by -1), a 64-bit operation or a COP0 access that isn't allowed, a trap whose
;  condition holds - jumps to its stub: r15 += the instructions before it, r13 += its offset, r12
;  = its record, then kj_exit (r4k.asm) runs it on the interpreter, which raises the exception or
;  does the access exactly as without the JIT.  The instruction hasn't changed anything before
;  it exits; rbx says where a delay slot goes on, as in the interpreter: the branch set it before
;  its slot, or, in the short forms ("ends and exits"), the slot's stub does.  An instruction that
;  can't be translated ends the block the same way.
;
;  Device stores.  A store outside RAM stays in the block: its device stub (JD, K_DEV) puts
;  the data in its host lanes as the interpreter's handlers do and calls kj_bus_write: bus_write
;  at the interpreter's cycle (r15 + the block's instructions so far, the store included), then
;  the interpreter's check after a device store: an interrupt requested, or a stop.  Neither: the
;  stub jumps back into the block (K_BACK).  Either: the block stops after the store (kj_after:
;  the loop goes on at the next instruction, the check first).  SD and SDC1 so since 2026-12-19
;  (kj_bus_write2: the interpreter's two bus writes, one check); until then they left the block, at
;  some 200 host instructions each, and a game on the Onyx, whose GL sends the pipe most of its
;  words by SDC1, spent a tenth of its CPU there.  SWL, SWR, SDL, SDR and device loads exit.
;  A word or a doubleword for the system's posted window (2026-12-19, r4k.inc 12) makes no call: it goes
;  into post_data, and kj_post is called only when the store says so or that is full.  The game's drawing
;  is some 350,000 such words in a frame, by a few loops' stores: those that the interpreter has seen go
;  to the window have a template that looks for it first (p_po), the others do it in their device stub
;  (POST), at twice the instructions and four jumps.
;
;  Stores to RAM test the page's code[] byte as the interpreter does (k_mark_stale): a decoded
;  word goes stale, and a word a block was made from (R4K_PG_COVER) kills every block of its page
;  (kj_kill_page: the table goes back to counts of 0).  The block running goes on, as the R4000's
;  I-cache would run what it holds.  DMA does the same (r4k_written).
;
;  Stores mark the CPU (2026-12-12).  A block that stores sets r4k_t.wrote once, just before its
;  first store (t_wmark, kj_wrop), as each of the loop's stores does (r4k.asm DX): the system's
;  sign that the guest is working, not waiting (sys/ip17.asm ip17_after).  One byte store a block
;  that stores, none in one that doesn't (a polling loop).
;
;  Templates.  Each instruction's code is a template assembled below (section .kjt, never run in
;  place): copied, then its fields patched (FIELD: register displacements, immediates, offsets,
;  the record's address, an exit's rel32, a helper's rel32).  Helpers are called through the
;  table at the start of the JIT's memory (KJ_HTAB), so blocks may be anywhere.
;
;  Memory.  r4k_jit gives the context its memory, less what the translator's own arrays take at its
;  end (R4K_JIT_OWN).  When it is full, kj_compile drops every decoded page and every block
;  (k_flush_pages), and the pc is fetched and counted again.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "hostcpu.inc"
%include "mem.inc"
%include "short.inc"
%include "ptrs.inc"                              ; (sys/: shorter instructions)
%define ARRAYS r4k                                ; (its arrays: r4k_jit lays them out)

default rel
bits 64
%define KC(x) rbp + r4k_t.k + kc_t. %+ x          ; what the three CPUs have different (r4k.inc)
%use smartalign                                   ; (2026-12-17) an align in a template pads with
alignmode p6                                      ; NOPs of up to 8 bytes, which run

; KJ_MT (2026-12-18): code that is patched while it may run - the ways' jumps, the direct calls', a
; soft block's entry (kj_kill_page) - is made for threads (KJ_MT 1): each patched field inside an
; aligned quadword (LPAD, NOPs that run), the entry's first instruction as long as the jump
; that replaces it (two prefixes), a direct call's records a quadword of data apart from its
; jump (DIRECT).  One thread needs none of it, so those templates have a second form, NAME_st,
; assembled with KJ_MT 0, which kj_compile takes while the context has no threads
; (r4k_ctx_t.mt; turning them on drops every block first: r4k_threads).
%define KJ_MT 1
%macro ENDT 1                                     ; edx = the end template %1, or the one after it, which
  mov edx, %1_d                                   ; is its one-thread form, while the context (r14) has no
  cmp dword [r14 + r4k_ctx_t.mt], 1               ; threads
  adc edx, 0
%endmacro

global r4k_jit, kj_compile, kj_kill_page
extern kj_fetch, kj_exit, kj_interp, kj_late, kj_after, kj_bus_write, kj_bus_write2, kj_post, kj_dmiss, k_mark_stale
extern k_flush_pages
extern r4k_decode, k_status_changed, k_core, k_fcc_in

KJ_MAXN      equ 96                               ; instructions in a block, at most (+ a delay slot)
KJ_MAXI      equ 128
KJ_MAXFIX    equ 1280                             ; exit fields in a block, at most (9 per
                                                  ; instruction at most)
KJ_CONST     equ 128                              ; (2026-12-25) constants: r4kopt.asm's KC_*, 16 bytes each
KJ_DEAD      equ 256                              ; the memory starts with the helper table, those, then
KJ_HTAB      equ R4K_JIT_HTAB                     ; dead blocks' ways on (kj_kill_page): their bytes
%if KJ_HTAB != KJ_DEAD + 1024 * 16
  %error "R4K_JIT_HTAB"
%endif
KJ_BLOCK_MAX equ 64 * 1024                        ; a block with its stubs, at most (about 300
                                                  ; bytes an instruction, the stubs included)

%define C(x) rbp + r4k_t. %+ x
%define STATUS_OFF (r4k_t.cp0 + 8*R4K_C0_STATUS)

; ── template fields ─────────────────────────────────────────────────────────────────────────────
; The kinds a FIELD may be.  Most are dwords from kj_val (filled per instruction by kj_compile);
; K_SA and K_SA6 are bytes, K_REC a qword; K_EXIT, K_DEV, K_BACK and the helpers are rel32s.
K_RS         equ 0      ; disp of regs[rs]
K_RT         equ 1      ; disp of regs[rt]
K_RD         equ 2      ; disp of regs[dst] (32 is the sink)
K_IMM        equ 3      ; the record's imm
K_SA         equ 4      ; imm & 31 (a 32-bit shift's count byte)
K_SA6        equ 5      ; imm & 63 (a 64-bit shift's)
K_OFF        equ 6      ; the instruction's byte offset in its page (its pc = r13 + K_OFF)
K_OFF8       equ 7      ; K_OFF + 8 (a link; a likely branch's skip)
K_BT         equ 8      ; K_OFF + 4 + imm (a branch's target)
K_JPAGE      equ 9      ; J / JAL: the target's bits 27:12 (2026-12-19)
K_ACC        equ 10     ; r15's increment (the instructions before it)
K_NEXT       equ 11     ; where the block goes on: a byte offset from the page's start
K_ACC1       equ 12     ; K_ACC + 1 (the instruction itself counted)
K_C0         equ 13     ; disp of cp0[imm] (MFC0 / MTC0)
K_FS32       equ 14     ; COP1 (2026-11-15): disp of fs as an FGR's 32 bits / as a 64-bit FPR, under
K_FS64       equ 15     ;   the FR the block was made for (kj_fdisp; fs is the imm of MFC1, MTC1,
K_FT32       equ 16     ;   DMFC1 and DMTC1, else the record's rs); ft = rt (LWC1 ... SDC1 too);
K_FT64       equ 17     ;   fd = imm[20:16]
K_FD32       equ 18
K_FD64       equ 19
K_FRX        equ 20     ; Status & (CU1 | FR) the block was made for (t_fguard)
K_JTO        equ 21     ; J / JAL: the target's bits 11:0 (2026-12-19)
K_MACC       equ 22     ; a miss stub's access: 0 load, 1 store | the bits that misalign it << 8
                        ;   (kj_dmiss)
K_NB         equ 23     ; the block's instruction count, for the miss stubs
K_JKEY       equ 24     ; (2026-11-25) a JAL's direct call (DIRECT): the disp of its target's
K_JREC       equ 25     ;   data translation cache slot's key, of the slot's records (dtlb_rec), and
K_JTOFF      equ 26     ;   the target's word offset in its page * 8 (its record from the records)
K_TRW        equ 27     ; (2026-12-19) the key a TR load's probe compares (its place in the slot): 0 the
                        ;   key, 24 the store key, in a block that stores through its TR base
K_KPAGE      equ 28     ; (2026-12-19) the kernel's own calls (t_end_callk): the page's va ...
K_KTGT       equ 29     ;   ... and the target's page
K_CCD        equ 30     ; (2026-12-22, to K_FR64: the R10000's) the disp of a condition's byte (fcc)
K_FSP        equ 31     ; a single's store (FSTS, FSTI), as the block's FR wants it: VEX's pp byte ...
K_FSO        equ 32     ;   ... and the opcode; or
K_FSR        equ 33     ;   the REX prefix
K_FR32       equ 34     ; the MADD family's fr = imm[28:24], as K_FS32
K_FR64       equ 35
; the CPU's own (r4k_jit, from kj_own):
K_FGM        equ 36     ; what keeps FP out of a block, of FCR31: t_fguard's mask
K_LLA        equ 37     ; the disp of LLAddr; the R10000 has none: a place nobody reads
K_DSM        equ 38     ; the bits of Status whose change ends a block (t_dev_status)
K_MZB        equ 39     ; the opcode byte of movzx eax, al (ax: K_MZH), or of a NOP: the R3000's
K_MZH        equ 40     ;   bus gets rt's other bytes too (r4k.asm h_sb)
K_MT0        equ 41     ; that of MTC0's and DMTC0's load (.rec_mtc0): movsxd, or mov: all 64 bits
; what a piece of a template takes from the instruction, or from its row (2026-12-29, "templates,
; pieces, rows"):
K_MASK       equ 42     ; (a byte) the bits that misalign the instruction's address (kj_mem): its probe's
K_FOP        equ 43     ; (a byte) the opcode of vadds*, vmuls*, vsubs* or vdivs* (.rec_fpu, .rec_fpux)
K_ARG        equ 44     ; (a byte) the number beside the piece in its row
K_COUNT      equ 45
                        ; the others, each with a way of its own (kj_put .ways, in this order):
K_VIA        equ 45     ; the field whose kind stands beside the piece in its row: K_FS32, K_FT32, K_FD32 or
                        ;   K_FR32; for a double the kind behind it
K_GOX        equ 46     ; rel32 to a place in p_gocold (GOX)
K_REC        equ 47     ; (qword) the address of the instruction's record (t_link: of a way's jump)
K_TREC1      equ 48     ; (qword) the record a way goes to (t_link)
K_EXIT       equ 49     ; rel32 to the instruction's stub
K_DEV        equ 50     ; rel32 to the instruction's device stub (a store)
K_MISSL      equ 51     ; rel32 to the instruction's miss stub (a translation cache miss): a load's
K_MISSS      equ 52     ;   ... a store's (t_miss, kj_dmiss)
K_BACK       equ 53     ; rel32 to the code after the instruction (its device stub's way back)
K_START      equ 54     ; rel32 to the instruction's code (its miss stub's way back)
K_QCELL      equ 55     ; (2026-12-19) rel32 (RIP-relative) to a direct call's records (DIRECT)
K_CELL       equ 56     ; rel32 (RIP-relative) to the instruction's cell (2026-11-16: XLLC, p_wrc)
K_LINK       equ 57     ; rel32 of a way, on at K_NEXT ("ends and exits": CHAIN, kj_way)
K_ENTX       equ 58     ; (2026-12-19) rel32 of the block's entry check, to t_late
K_N          equ 59     ; the block's instruction count (t_enter: filled in at the end)
K_XJ         equ 60     ; (2026-11-16) rel32 of a jump from the block's code to the cold part or back: its
                        ;   placeholder is the target's offset in the template (XJ)
K_CB         equ 61     ; (no bytes) the template's COLD part starts here
K_ALIGN      equ 62     ; (no bytes; 2026-12-17) the template's code is patched later (LPAD):
                        ;   kj_put places it as it lies in .kjt, mod 8, so that each patched field
                        ;   is inside an aligned quadword, one store another thread sees whole
                        ;   (r4k.inc 15).  Before a COLD part only
K_EA         equ 63     ; (no bytes; 2026-12-19) a load's or store's address: kj_put writes it, before
                        ;   the template's first byte (EA)
K_H0         equ 64     ; rel32 to helper n (K_H0 + n) in the table:
H_FETCH      equ 0      ;   k_fetch
H_EXIT       equ 1      ;   kj_exit
H_STALE      equ 2      ;   k_mark_stale
H_BUSW       equ 3      ;   kj_bus_write
H_AFTER      equ 4      ;   kj_after
H_LATE       equ 5      ;   kj_late (2026-12-19; until then kj_interp)
H_STATUS     equ 6      ;   k_status_changed (MTC0 Status / EntryHi, ERET)
H_LINK       equ 7      ;   kj_link
H_DMISS      equ 8      ;   kj_dmiss
H_CLINK      equ 9      ;   kj_clink (2026-11-25: a JAL's direct call, linked the first time)
H_BUSD       equ 10     ;   kj_bus_write2 (2026-12-19)
H_KLINK      equ 11     ;   kj_klink (2026-12-19: the kernel's own calls)
H_POST       equ 12     ;   kj_post (2026-12-19: posted stores)
H_KOMISS     equ 13     ;   ko_miss (2026-12-25: r4kopt.asm's regions)
H_KOEXIT     equ 14     ;   ko_exit
H_KOREMAP    equ 15     ;   ko_remap
H_COUNT      equ 16     ; (at most KJ_CONST / 8, and K_H0 + it at most 128)

PH           equ 0x7FFF0000                       ; a field's placeholder (forces 32-bit forms)
PB           equ 0x7F                             ; ... a byte's

section .kjd$s rdata align=1                      ; the rows (SEQ); the linker puts them behind .kjd
kjs:
section .kjt rdata align=16                       ; the templates' bytes, one behind the other
kjt:
section .kjd rdata align=2                        ; what they are, in the same order
kjd:

; ── templates, pieces, rows ─────────────────────────────────────────────────────────────────────
; TBEG name ... TEND name: a template.  name_d is its number, from 1 on (0: none).  .kjd has a word
; each: its length, 256 when it is the first of two of which kj_alt picks one (PAIR), and from bit 9
; on the number of its fields; then two bytes a field, in the order of their places: how far it is
; from the last one (the first: from the start), and its kind, with 0x80 when it is a byte.  r4k_jit
; makes kj_heads of it.
;   (2026-12-29) Much of what instructions do is the same: 461 templates, each written out, were 43
; KB of the program.  Now most are put together from pieces as they are needed:
;     SEQ name, piece, {piece, number}, OTHER, ...
; is a row, a template that consists of these, one behind the other.  Its name_d is a number from
; KJ_SEQ on and stands wherever another template's does.  A piece (p_*) is a template too.  What it
; has as a field K_ARG or K_VIA is the number that stands beside it in the row.  Behind OTHER the
; row goes on on the other side: in the JIT memory's cold part ("COLD"), or after another OTHER in
; the block's own code again.  .kjd$s has a byte with the row's length, then a byte for each piece
; and each number, 0 for OTHER.
KJ_SEQ       equ 512
%assign KJ_N 0
%assign KJ_S 0
%macro TBEG 1-2 0                                 ; name, 1: the first of two
%assign KJ_N KJ_N + 1
%1_d equ KJ_N
  [section .kjd]
  dw (%1_end - %1) | (%2) << 8 | %1_n << 9
  [section .kjt]
%1:
  %push tmpl
  %assign %$n 0
  %define %$t %1
  %define %$p %1
%endmacro
%macro TEND 1
%1_end:
%1_n equ %$n
  times -((%1_end - %1) >> 8) db 0                ; (an error: longer than 255 bytes)
  %pop
%endmacro
; FIELD kind [, size [, bytes after it]]: the field just assembled (it ends `bytes after` before $);
; size 0: only a mark
%macro FIELD 1-3 4, 0
%%f equ $ - (%3) - (%2)
  [section .kjd]
  db %%f - %$p, (%1) | ((%2) == 1) << 7
  [section .kjt]
  times -((%%f - %$p) >> 63) db 0                 ; (an error: before the last one)
  %xdefine %$p %%f
  %assign %$n %$n + 1
%endmacro

%macro SEQ_IT 1-2                                 ; one place of a row
%ifidn %1, OTHER
  db 0
%else
  db %1_d
%if %0 == 2
  db %2
%endif
%endif
%endmacro
%macro SEQ 2-*
%1_d equ KJ_SEQ + KJ_S
%assign KJ_S KJ_S + 1
  [section .kjd$s]
  db %%e - %%s
%%s:
%rep %0 - 1
  %rotate 1
  SEQ_IT %1
%endrep
%%e:
  [section .kjt]
%endmacro
; PAIR name: two templates one behind the other, made by the macro M_name with s and with d: an FP
; piece for a single and for a double.  kj_alt picks one (kj_put).  PAIR3K name: the same for a
; store's piece, the second with PART = 1 (PARTC): the R3000's bytes and halfwords.
%macro PAIR 1
  TBEG %1, 1
  M_%1 s
  TEND %1
  TBEG %1_2
  M_%1 d
  TEND %1_2
%endmacro
%macro PAIR3K 1
%define PART 0
  TBEG %1, 1
  M_%1
  TEND %1
%define PART 1
  TBEG %1_2
  M_%1
  TEND %1_2
%define PART 0
%endmacro

; JX cc: jcc rel32 to the instruction's exit stub.  JD cc: to its device stub (mp: jmp).
CC_o  equ 0x0
CC_b  equ 0x2
CC_ae equ 0x3
CC_e  equ 0x4
CC_ne equ 0x5
CC_be equ 0x6
CC_a  equ 0x7
CC_p  equ 0xA
CC_z  equ 0x4
CC_nz equ 0x5
CC_s  equ 0x8
CC_ns equ 0x9
CC_l  equ 0xC
CC_ge equ 0xD
CC_le equ 0xE
CC_g  equ 0xF
%macro JX 1
  db 0x0F, 0x80 | CC_%1
  dd 0
  FIELD K_EXIT
%endmacro
%macro JD 1
%ifidn %1, mp
  db 0xE9
%else
  db 0x0F, 0x80 | CC_%1
%endif
  dd 0
  FIELD K_DEV
%endmacro
; JM cc, L / S: to its miss stub (a data translation cache miss: kj_dmiss, a load's or a store's)
%macro JM 2
  db 0x0F, 0x80 | CC_%1
  dd 0
  FIELD K_MISS%2
%endmacro
; HCALL n / HJMP n: through the helper table
%macro HCALL 1
  db 0xFF, 0x15
  dd 0
  FIELD K_H0 + %1
%endmacro
%macro HJMP 1
  db 0xFF, 0x25
  dd 0
  FIELD K_H0 + %1
%endmacro

; COLD (2026-11-16): a template's slow way, from here to its end, out of line - kj_put writes it to
; the JIT memory's cold part (r4k_ctx_t.jit_cold) and the rest of a block's templates together, so a
; block's own code is what it runs (JIT code was 160 bytes a guest instruction, half of it stubs and
; slow ways, and the SPEC load's hot blocks megabytes: half the samples were at the blocks' ends and
; starts).  A jump across it is an XJ.
%macro COLD 0
  FIELD K_CB, 0
%endmacro
; XJ cc, label: jcc rel32 to a label on the other side of COLD (mp: jmp); the placeholder is the
; label's offset in the template.  The template's end is where the cold part goes on, the place
; before COLD where the block's code does.
%macro XJ 2
%ifidn %1, mp
  db 0xE9
%else
  db 0x0F, 0x80 | CC_%1
%endif
  dd %2 - %$t
  FIELD K_XJ
%endmacro

; EA (2026-12-19): r8 = rs + imm, a load's or store's address.  kj_put writes it, as short as rs and
; imm allow (kj_put .ea), before the template's first byte.
%macro EA 0
  FIELD K_EA, 0
%endmacro

; XLEA rax / rdx, label: lea of a label on the other side of COLD (K_XJ, as XJ).
%macro XLEA 2
%ifidn %1, rax
  db 0x48, 0x8D, 0x05
%else
  db 0x48, 0x8D, 0x15
%endif
  dd %2 - %$t
  FIELD K_XJ
%endmacro

; GO: on to the pc in r13 (rbx = 0).  k_fetch's fast path, inline: in the fetch window, a block in
; the table is jumped to from here, with r13 = its page (the header).  Everything else (a misaligned
; pc, a count, what follows) goes to k_fetch.  Each block end has its own indirect jump, which the
; host predicts better than one shared jump (uProf on the R3000's, docs/fast-core.md).
; Another page (2026-11-16): k_fetch_slow's way through the data translation cache's slot inline
; too - the key, the slot's decoded records (dtlb_rec), the window set from them as k_fetch_slow
; sets it, the block in the table - so a call or a return across pages (099.go: one every ~25
; instructions) no longer goes through three helpers to one shared indirect jump.  A slot without
; the key or the records, kseg0 / kseg1 (no key) and a pc that isn't sign-extended in 32-bit mode
; (its key never matches: keys are) go to k_fetch, which decides as before.  The window's table is
; k_table already (r4k_t.table: blocks run with no other).  kseg0 / kseg1 in kernel mode take
; the decoded page from pages[] (2026-11-16).  A pc's two low bits stay in what is compared
; (2026-12-19): neither the window nor a key has them.  rax = the word's offset in its page, which
; kj_interp wants with r12, its record.  Clobbers rcx, rdx.
;   Three pieces (2026-12-29): p_go is the window's way, p_gos the slot's (alone for a target in
; another page), p_gocold everything else.  A row has {p_go, 0}, {p_gos, 0}, OTHER, p_gocold in the
; block's code, with the rest in the cold part, or OTHER, {p_go, 1}, {p_gos, 1}, p_gocold all in the
; cold part.  The three stand one behind the other in .kjt: the placeholder of GOX, their jump to
; p_gocold, is right as it is when they do so in the JIT's memory too (1).
%macro GOX 2                                      ; cc, label
  db 0x0F, 0x80 | CC_%1
  dd %2 - $ - 4
  FIELD K_GOX
%endmacro
%macro GO_AT 0-1                                  ; rcx = the page's records, rax: the block there
  lea r12, [rcx + rax*2]
  mov rdx, [r12 + R4K_REC_BLK]
  cmp rdx, R4K_JCMAX
%if %0
  %1
%else
  GOX b, p_gocold.fetch
%endif
  jmp rdx
%endmacro
TBEG p_go
  mov eax, r13d
  and eax, 0xffc
  and r13, -4096 | 3
  cmp r13, [C(win_va)]
  jne p_gos
  mov rcx, [C(win_rec)]
  GO_AT
TEND p_go
TBEG p_gos                                        ; rax, r13 as p_go leaves them
  rorx rdx, r13, 12 - R4K_DTLB_SHIFT              ; the slot (DSLOT)
  and edx, (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
  mov rcx, r13
  or rcx, [C(dprobe)]                             ; the key
  cmp rcx, [r11 + rdx]
  GOX ne, p_gocold.kseg
  shr edx, R4K_DTLB_SHIFT                         ; (the slot's index)
  mov rcx, [rbp + rdx*8 + r4k_t.dtlb_rec]
  test rcx, rcx
  GOX z, p_gocold.kseg                            ; (kseg0: the slot is a load's or a store's)
  movzx edx, byte [rbp + rdx + r4k_t.dtlb_own]
  mov [C(win_va)], r13                            ; the window, as k_fetch_slow sets it
  mov [C(win_rec)], rcx
  mov [C(win_own)], dl
  GO_AT
TEND p_gos
TBEG p_gocold
.kseg:                                            ; (2026-11-16) kseg0 / kseg1 in kernel mode: the
  mov rcx, r13                                    ; decoded page from pages[], as k_fetch_slow's
  sar rcx, 29                                     ; .xlate (the kernel's calls across its pages)
  add rcx, 4
  cmp rcx, 1
  ja .fetch
  test r13b, 3
  jnz .fetch
  cmp byte [C(dx_inline)], 0
  je .fetch
  mov ecx, r13d
  and ecx, 0x1fffffff
  cmp rcx, [C(ram_kseg)]
  jae .fetch
  shr ecx, 12
  mov rdx, [C(pg_pages)]
  mov rcx, [rdx + rcx*8]
  test rcx, rcx
  jz .fetch
  add rcx, R4K_PG_REC
  mov [C(win_va)], r13
  mov [C(win_rec)], rcx
  mov byte [C(win_own)], 0                        ; (unmapped: no TLB entry)
  GO_AT {jb .fetch}
.fetch:
  or r13, rax                                     ; (the pc again)
  HJMP H_FETCH
TEND p_gocold
%if p_go_d + 1 != p_gos_d || p_gos_d + 1 != p_gocold_d
  %error "p_go, p_gos and p_gocold: one behind the other"
%endif

; ── an address's translation ───────────────────────────────────────────────────────────────────
; (2026-12-19) Every load and store does this, so it is as short as it can be: ten bytes and one test
; fewer in each were worth 5.4% of SPEC CPU95's time.
;   - r11 is the data translation cache's address all through a block (the header).
;   - The bits that make an address misaligned take part when its key is compared.  No key has them
;     (r4k.inc 11), so a misaligned address misses, and kj_dmiss leaves it to the interpreter, which
;     raises the address error.  Until then each access tested them by itself.
;   - A device's page has no key: a load needs no test for one (it misses, and the interpreter loads
;     it), and a store looks for one only when both keys have failed (STSLOW).
; Those bits, the access's size - 1 (0: a byte, or one of the partial forms), are K_MASK's.

; DSLOT: r8 = va -> rdx = its slot's byte offset in the data translation cache:
; (va >> 12) mod R4K_DTLB_N, R4K_DTLB_ESIZE bytes each (r4kmmu.asm's; 2026-11-16: no va >> 22
; term, nine bytes less in every probe).  Clobbers nothing else.
%macro DSLOT 0
  rorx rdx, r8, 12 - R4K_DTLB_SHIFT
  and edx, (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
%endmacro

; AMASK reg: the va in it -> its page's, with the bits that make it misaligned.
%macro AMASK 1
  and %1, -4096
  FIELD K_MASK, 1, 3
%endmacro
; PROBE: r8 = va -> rcx = the key its slot must have.
%macro PROBE 0
  mov rcx, r8
  AMASK rcx
  or rcx, [C(dprobe)]
%endmacro

; (2026-12-20) One way for every address.  A block made in kernel mode had templates of its own until then,
; which looked for kseg0 and kseg1 first and translated those by masking: five instructions more in each
; load and store of a 64-bit kernel, whose addresses are in xkphys and go through the cache; and a 32-bit
; kernel's own accesses took 20 (a load) and more (a store, out of line) where the cache takes 12.  Now
; k_xlate puts kseg0's and kseg1's pages into the cache as well, and kernel blocks run what user blocks do.

; XL kind (1: a store): r8 = va -> rcx = its pa in RAM, or the exit: through the data translation
; cache (r4k.inc 11): a miss goes to the miss stub (kj_dmiss: the TLB, a native refill, then the
; instruction again), an entry without D for a store exits, and the interpreter's k_xlate does the rest (a
; 32-bit address that isn't sign-extended misses: its keys are).  Keeps rax (a store's value) and r8;
; clobbers rdx.
%macro XL 1
  DSLOT
  PROBE
  cmp rcx, [r11 + rdx]
%if %1
  JM ne, S
%else
  JM ne, L
%endif
  mov rcx, [r11 + rdx + 8]
%if %1
  test cl, 1                                      ; D clear: Mod (the interpreter)
  JX ne
%else
  and rcx, -2
%endif
  xor rcx, r8
%endmacro

; XLL (2026-11-15): a load's r8 = va -> rcx = the host addend: the guest byte at va is at
; va + rcx (va ^ 3 for a byte, ^ 2 for a halfword: r4k.inc 2).  Keeps rax and r8; clobbers rdx.
; The access behind it is a piece of its own, with the register that has the addend beside it in the
; row: the byte that says r8 + rcx (HA_C) or r8 + rsi (HA_S).
HA_C equ 0x08
HA_S equ 0x30
%macro XLL 0
  DSLOT
  PROBE
  cmp rcx, [r11 + rdx]
  JM ne, L
  mov rcx, [r11 + rdx + 16]
%endmacro

; XLLC (2026-11-16): XLL with the slot from the instruction's
; own cell - a dword in the JIT memory's last sixteenth (r4k_ctx_t.jit_cell), the slot's byte offset
; the last time this load ran - instead of the hash of the va.  The probe's loads then wait for
; nothing but the cell, not for the address's computation, and the host addend is there before the
; data's load wants it: XLL's hash and its slot's load were on every dependent load's path.  Any
; slot whose key is the address's key is right, so a cell is never wrong, only stale: then the
; hash, the probe and the cell written, out of line.  A cell is a word apart from code (no store
; near the instructions), and a flush starts them again (k_flush_pages).  Keeps rax and r8;
; clobbers rdx.
%macro XLLC 0
  db 0x8B, 0x15                                   ; mov edx, [rip + the cell]
  dd 0
  FIELD K_CELL
  PROBE
  cmp rcx, [r11 + rdx]
  XJ ne, %%cmiss
  mov rcx, [r11 + rdx + 16]
%%cacc:
  COLD
%%cmiss:                                          ; the va's own slot (XLL's), the cell set to it
  DSLOT
  cmp rcx, [r11 + rdx]
  JM ne, L
  db 0x89, 0x15                                   ; mov [rip + the cell], edx
  dd 0
  FIELD K_CELL
  mov rcx, [r11 + rdx + 16]
  XJ mp, %%cacc
%endmacro

; PARTC jump: the R3000's bytes and halfwords go to the bus while r4k_t.partial says so (r4k.asm,
; PARTIAL): then the jump, a braced JD or XJ with ne.  Only in the second of a PAIR3K's two, which
; kj_put takes for those (.emit, kj_alt).  (No template of its own in front of the store, though
; that would do without the pairs: it could only leave the block, to the interpreter, and while a
; 3-way transfer is armed these stores are a loop's: they go to the device stub.)
%macro PARTC 1
%if PART
  cmp dword [C(partial)], 0
  %1
%endif
%endmacro

; ── translation reuse (TR, 2026-11-15) ─────────────────────────────────────────────────────────
; The data translation cache's probe was a fifth of the SPEC load's time in LW alone.  Most of a
; block's loads and stores go through one base register ($sp, $gp, a struct's or an array's
; pointer) to one page.  So kj_compile picks each block's TR base register (kj_trb: the one most
; of its loads and stores use, twice at least), and those accesses keep the last translation in
; two host registers no template otherwise uses:
;     r12   the va page, or -1: none (after kj_dmiss, the miss stub - a refill can take the page's
;           entry out of the TLB - and MTC0 EntryHi, whose ASID change makes it another address
;           space); nothing until the block's first TR access, which sets it
;     rsi   that page's host addend (va + rsi is the byte)
; An access compares its own va's page with r12 - with the bits that make it misaligned, as PROBE
; does - and on a match uses rsi; else the full probe, out of line (COLD), which sets r12 and rsi again
; when it succeeds.  In a block that stores through its TR base, only a page that stores may write
; directly goes into r12 (2026-12-19; until then a bit of r12 said so, at three instructions more in
; each access): its loads compare the slot's store key first too (K_TRW: which of the two keys, by the
; block), and from a page that has none they take the full probe each time.
;   The block's first TR access (2026-11-16: the _ts / _uts variants, kj_trset) is the plain probe
; inline instead, which sets r12 and rsi: r12 started at -1, so the full probe out of line ran in every
; TR block every time it ran (a tenth of 099.go's samples were in the cold part).  The rest of the
; block's accesses keep the plain probe, so a block that works two pages through two pointers doesn't
; make each access miss.
;   Nothing else in a block changes a translation: TLB writes and DMTC0 EntryHi aren't translated (they
; leave the block), an MTC0 Status that changes the mode leaves it, kj_dmiss is the miss stub's, and the helpers keep r12
; and rsi (r4k.asm, Win64 for the bus).  A page that gets decoded can't lose its wkey inside a
; block (k_page runs only in k_fetch_slow), so what r12 says stays right for the block.

; TRSET: the slot at rdx, whose key is rcx, is the block's translation from here on.
%macro TRSET 0
  mov rsi, [r11 + rdx + 16]
  mov r12, rcx
  xor r12, [C(dprobe)]                            ; (the key without the probe's bits: the page)
%endmacro
; XLLT, the access behind it (HA_S), then as its COLD part the full probe, out of line.
; XLLS: the block's first.
%macro XLLT 0
  mov rcx, r8
  AMASK rcx
  cmp rcx, r12
  XJ ne, %%xfull
%%xacc:
  COLD                                            ; (out of line, 2026-11-16)
%%xfull:
  DSLOT
  or rcx, [C(dprobe)]
  cmp rcx, [r11 + rdx + PB]                       ; the key, or the store key (K_TRW)
  FIELD K_TRW, 1
  jne %%slow
  TRSET
  XJ mp, %%xacc
%%slow:                                           ; (stores may not write it directly: not for r12)
  cmp rcx, [r11 + rdx]
  JM ne, L
  or r12, -1
  mov rsi, [r11 + rdx + 16]
  XJ mp, %%xacc
%endmacro
%macro XLLS 0
  DSLOT
  PROBE
  cmp rcx, [r11 + rdx + PB]                       ; (as XLLT's)
  FIELD K_TRW, 1
  XJ ne, %%xslow
  TRSET
%%xacc:
  COLD
%%xslow:
  cmp rcx, [r11 + rdx]
  JM ne, L
  or r12, -1
  mov rsi, [r11 + rdx + 16]
  XJ mp, %%xacc
%endmacro

; ── the block's start ───────────────────────────────────────────────────────────────────────────
; If its n instructions don't all fit before the check limit, the loop runs the first one (t_late, with
; the stubs).
%macro ENTX 1
  db 0x0F, 0x80 | CC_%1
  dd 0
  FIELD K_ENTX
%endmacro
TBEG t_enter
  lea rax, [r15 + PH]
  FIELD K_N
  cmp rax, r14
  ENTX a
TEND t_enter
; Soft block ends (r4k_ctx_t.jit_soft): it runs whenever the check isn't due, and may finish past
; r14 by up to its length; the next block's entry, or the loop, then sees the check.
TBEG t_enter_soft
  db 0x3e, 0x3e                                   ; (null prefixes in 64-bit mode: the first
  cmp r15, r14                                    ; instruction is 5 bytes, what a dying block's jump
  ENTX ae                                         ; covers: kj_kill_page)
TEND t_enter_soft
TBEG t_enter_soft_st                              ; (2026-12-18) one thread's (KJ_MT): the jump
  cmp r15, r14                                    ; covers more than the first instruction, and
  ENTX ae                                         ; nothing else runs the block meanwhile
TEND t_enter_soft_st
TBEG t_late
  add r13, PH
  FIELD K_OFF
  mov r12, 0x7FFF00007FFF0000
  FIELD K_REC, 8
  HJMP H_LATE
TEND t_late
; The guards: what the mode has to allow, in front of an instruction that needs it (.emit), which
; exits else: the interpreter raises RI or CpU.
;   t_x64g, 64-bit operations: x64ok (r4k.inc 9).  (2026-11-16) A block with one checks it once,
; before its first instruction, if it is made in a mode that allows them; then none of them has a
; check of its own. x64ok can't change inside a block (an MTC0 Status that does leaves it; a
; refill's exception puts the mode back).  The SPEC load's LD / SD (n32's 64-bit saves and restores)
; spent a third of their samples on their own check's load.
TBEG t_x64g
  cmp byte [C(x64ok)], 0
  JX e
TEND t_x64g
;   t_x4g, MIPS IV: the same with x4ok (kernel and supervisor mode, or Status.XX)
TBEG t_x4g
  cmp byte [C(x4ok)], 0
  JX e
TEND t_x4g
;   t_cu0, a COP0 instruction: kernel mode, or CU0
TBEG t_cu0
  cmp byte [C(kernel)], 0
  jne .ok
  test dword [rbp + STATUS_OFF], R4K_SR_CU0
  JX e
.ok:
TEND t_cu0

TBEG t_wmark                                      ; (2026-12-12) before the block's first store:
  mov byte [rbp + r4k_t.wrote], 1                 ; r4k_t.wrote (the header's "Stores mark the CPU")
TEND t_wmark

; ── ALU ─────────────────────────────────────────────────────────────────────────────────────────
; The number beside a piece is the operation's byte in its instruction.
%macro OP_A 0-1                                   ; op eax (OP_A 0x48: rax), [rt]
%if %0
  db %1
%endif
  db 0, 0x47, PB
  FIELD K_ARG, 1, 2
  FIELD K_RT, 1
%endmacro
%macro TO_RD 1                                    ; rd = rax or rcx
  mov [rdi + PB], %1
  FIELD K_RD, 1
%endmacro
A_ADD equ 0x03
A_OR  equ 0x0B
A_AND equ 0x23
A_SUB equ 0x2B
A_XOR equ 0x33
TBEG p_rr32                                       ; rd = sx32(rs op rt)
  mov eax, [rdi + PB]
  FIELD K_RS, 1
  OP_A
  cdqe
  TO_RD rax
TEND p_rr32
TBEG p_rr32o                                      ; ADD / SUB: Ov exits
  mov eax, [rdi + PB]
  FIELD K_RS, 1
  OP_A
  JX o
  cdqe
  TO_RD rax
TEND p_rr32o
TBEG p_rr64                                       ; rd = rs op rt
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  OP_A 0x48
  TO_RD rax
TEND p_rr64
TBEG p_rr64o                                      ; DADD / DSUB: Ov exits
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  OP_A 0x48
  JX o
  TO_RD rax
TEND p_rr64o
TBEG p_slt                                        ; (64-bit compares, as the interpreter's)
  xor ecx, ecx
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  cmp rax, [rdi + PB]
  FIELD K_RT, 1
  db 0x0F, 0, 0xC1                                ; setcc cl
  FIELD K_ARG, 1, 1
  TO_RD rcx
TEND p_slt

  SEQ t_addu, {p_rr32, A_ADD}
  SEQ t_subu, {p_rr32, A_SUB}
  SEQ t_add, {p_rr32o, A_ADD}
  SEQ t_sub, {p_rr32o, A_SUB}
  SEQ t_and, {p_rr64, A_AND}
  SEQ t_or, {p_rr64, A_OR}
  SEQ t_xor, {p_rr64, A_XOR}
  SEQ t_daddu, {p_rr64, A_ADD}
  SEQ t_dsubu, {p_rr64, A_SUB}
  SEQ t_dadd, {p_rr64o, A_ADD}
  SEQ t_dsub, {p_rr64o, A_SUB}
  SEQ t_slt, {p_slt, 0x90 | CC_l}
  SEQ t_sltu, {p_slt, 0x90 | CC_b}

; Moves (2026-11-16): ADDU / OR with $zero as one operand, MIPS's `move` - the other operand
; copied (ADDU's sign-extended from 32 bits), without loading regs[0].  _s: from rs, _t: from rt.
TBEG t_mov32_s
  movsxd rax, dword [rdi + PB]
  FIELD K_RS, 1
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_mov32_s
TBEG t_mov32_t
  movsxd rax, dword [rdi + PB]
  FIELD K_RT, 1
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_mov32_t
TBEG t_mov64_s
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_mov64_s
TBEG t_mov64_t
  mov rax, [rdi + PB]
  FIELD K_RT, 1
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_mov64_t

TBEG t_nor
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  or rax, [rdi + PB]
  FIELD K_RT, 1
  not rax
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_nor

; immediates (the record's imm is sign- or zero-extended as the operation wants: r4k.inc 10), and
; behind each the same with an immediate of a byte, sign-extended (2026-12-19: KJ_IB, .rec; two or
; three bytes less, and most are)
TBEG t_addiu
  mov eax, [rdi + PB]
  FIELD K_RS, 1
  add eax, PH
  FIELD K_IMM
  cdqe
  TO_RD rax
TEND t_addiu
TBEG t_addiu_i
  mov eax, [rdi + PB]
  FIELD K_RS, 1
  add eax, byte PB
  FIELD K_IMM, 1
  cdqe
  TO_RD rax
TEND t_addiu_i

TBEG t_addi
  mov eax, [rdi + PB]
  FIELD K_RS, 1
  add eax, PH
  FIELD K_IMM
  JX o
  cdqe
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_addi

TBEG p_ri64                                       ; rt = rs op imm (64 bits)
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  db 0x48, 0
  dd PH
  FIELD K_ARG, 1, 4
  FIELD K_IMM
  TO_RD rax
TEND p_ri64
TBEG p_ri64i
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  db 0x48, 0x83, 0, PB
  FIELD K_ARG, 1, 1
  FIELD K_IMM, 1
  TO_RD rax
TEND p_ri64i
TBEG p_slti
  xor ecx, ecx
  cmp qword [rdi + PB], PH
  FIELD K_RS, 1, 4
  FIELD K_IMM
  db 0x0F, 0, 0xC1                                ; setcc cl
  FIELD K_ARG, 1, 1
  TO_RD rcx
TEND p_slti
TBEG p_sltii
  xor ecx, ecx
  cmp qword [rdi + PB], byte PB
  FIELD K_RS, 1, 1
  FIELD K_IMM, 1
  db 0x0F, 0, 0xC1
  FIELD K_ARG, 1, 1
  TO_RD rcx
TEND p_sltii

  SEQ t_andi, {p_ri64, 0x25}
  SEQ t_andi_i, {p_ri64i, 0xE0}
  SEQ t_ori, {p_ri64, 0x0D}
  SEQ t_ori_i, {p_ri64i, 0xC8}
  SEQ t_xori, {p_ri64, 0x35}
  SEQ t_xori_i, {p_ri64i, 0xF0}
  SEQ t_daddiu, {p_ri64, 0x05}
  SEQ t_daddiu_i, {p_ri64i, 0xC0}
  SEQ t_slti, {p_slti, 0x90 | CC_l}
  SEQ t_slti_i, {p_sltii, 0x90 | CC_l}
  SEQ t_sltiu, {p_slti, 0x90 | CC_b}
  SEQ t_sltiu_i, {p_sltii, 0x90 | CC_b}

TBEG t_daddi
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  add rax, PH
  FIELD K_IMM
  JX o
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_daddi

TBEG t_lui                                        ; (and ADDIU, DADDIU, ORI from $zero: .rec)
  mov qword [rdi + PB], PH
  FIELD K_RD, 1, 4
  FIELD K_IMM
TEND t_lui

; ── shifts ──────────────────────────────────────────────────────────────────────────────────────
SH_L equ 0xE0                                     ; shl, shr, sar eax or rax
SH_R equ 0xE8
SH_A equ 0xF8
TBEG p_sh32                                       ; rd = sx32(rt shift sa)
  mov eax, [rdi + PB]
  FIELD K_RT, 1
  db 0xC1, 0, 31
  FIELD K_ARG, 1, 1
  FIELD K_SA, 1
  cdqe
  TO_RD rax
TEND p_sh32
TBEG p_shv32                                      ; rd = sx32(rt shift rs[4:0]) (x86 masks cl)
  mov ecx, [rdi + PB]
  FIELD K_RS, 1
  mov eax, [rdi + PB]
  FIELD K_RT, 1
  db 0xD3, 0
  FIELD K_ARG, 1
  cdqe
  TO_RD rax
TEND p_shv32
TBEG p_sh64                                       ; DSLL / DSRL / DSRA and the 32 forms (imm 0..63)
  mov rax, [rdi + PB]
  FIELD K_RT, 1
  db 0x48, 0xC1, 0, 63
  FIELD K_ARG, 1, 1
  FIELD K_SA6, 1
  TO_RD rax
TEND p_sh64
TBEG p_shv64                                      ; rd = rt shift rs[5:0]
  mov rcx, [rdi + PB]
  FIELD K_RS, 1
  mov rax, [rdi + PB]
  FIELD K_RT, 1
  db 0x48, 0xD3, 0
  FIELD K_ARG, 1
  TO_RD rax
TEND p_shv64

  SEQ t_sll, {p_sh32, SH_L}
  SEQ t_srl, {p_sh32, SH_R}
  SEQ t_sra, {p_sh32, SH_A}
  SEQ t_sllv, {p_shv32, SH_L}
  SEQ t_srlv, {p_shv32, SH_R}
  SEQ t_srav, {p_shv32, SH_A}
  SEQ t_dsll, {p_sh64, SH_L}
  SEQ t_dsrl, {p_sh64, SH_R}
  SEQ t_dsra, {p_sh64, SH_A}
  SEQ t_dsllv, {p_shv64, SH_L}
  SEQ t_dsrlv, {p_shv64, SH_R}
  SEQ t_dsrav, {p_shv64, SH_A}
; ── HI / LO, multiply and divide (the interpreter's results; r4k.inc 9) ────────────────────────
TBEG t_mfhi
  mov rax, [C(hi)]
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_mfhi
TBEG t_mflo
  mov rax, [C(lo)]
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_mflo
TBEG t_mthi
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  mov [C(hi)], rax
TEND t_mthi
TBEG t_mtlo
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  mov [C(lo)], rax
TEND t_mtlo

TBEG p_mult                                       ; LO, HI = the product's halves, sign-extended
  movsxd rax, dword [rdi + PB]
  FIELD K_RS, 1
  movsxd rcx, dword [rdi + PB]
  FIELD K_RT, 1
TEND p_mult
TBEG p_multu
  mov eax, [rdi + PB]
  FIELD K_RS, 1
  mov ecx, [rdi + PB]
  FIELD K_RT, 1
TEND p_multu
TBEG p_mulhl
  imul rax, rcx                                   ; (unsigned: both < 2^32, the low 64 bits are exact)
  movsxd rdx, eax
  mov [C(lo)], rdx
  sar rax, 32
  mov [C(hi)], rax
TEND p_mulhl

TBEG p_div                                        ; by zero: the interpreter's rule (exit)
  mov ecx, [rdi + PB]
  FIELD K_RT, 1
  test ecx, ecx
  JX e
  movsxd rax, dword [rdi + PB]
  FIELD K_RS, 1
  cqo
  movsxd rcx, ecx
  idiv rcx                                        ; (64-bit: 0x80000000 / -1 doesn't fault, and
TEND p_div
TBEG p_divu
  mov ecx, [rdi + PB]
  FIELD K_RT, 1
  test ecx, ecx
  JX e
  mov eax, [rdi + PB]
  FIELD K_RS, 1
  xor edx, edx
  div ecx
TEND p_divu
TBEG p_hilow                                      ; (its low words are the interpreter's)
  cdqe
  movsxd rdx, edx
  mov [C(lo)], rax
  mov [C(hi)], rdx
TEND p_hilow

TBEG p_dmult
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  imul qword [rdi + PB]
  FIELD K_RT, 1
TEND p_dmult
TBEG p_dmultu
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  mul qword [rdi + PB]
  FIELD K_RT, 1
TEND p_dmultu
TBEG p_ddiv                                       ; by 0 or -1 (2^63 / -1 faults on the host): the
                                                  ; interpreter
  mov rcx, [rdi + PB]
  FIELD K_RT, 1
  lea rax, [rcx + 1]
  cmp rax, 1
  JX be
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  cqo
  idiv rcx
TEND p_ddiv
TBEG p_ddivu
  mov rcx, [rdi + PB]
  FIELD K_RT, 1
  test rcx, rcx
  JX e
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  xor edx, edx
  div rcx
TEND p_ddivu
TBEG p_hilo
  mov [C(lo)], rax
  mov [C(hi)], rdx
TEND p_hilo

  SEQ t_mult, p_mult, p_mulhl
  SEQ t_multu, p_multu, p_mulhl
  SEQ t_div, p_div, p_hilow
  SEQ t_divu, p_divu, p_hilow
  SEQ t_dmult, p_dmult, p_hilo
  SEQ t_dmultu, p_dmultu, p_hilo
  SEQ t_ddiv, p_ddiv, p_hilo
  SEQ t_ddivu, p_ddivu, p_hilo

; ── traps: the condition holds → the interpreter raises Tr ─────────────────────────────────────
TBEG t_c2                                         ; (two registers: the branches' too)
  mov rax, [rdi + PB]
  FIELD K_RS, 1
  cmp rax, [rdi + PB]
  FIELD K_RT, 1
TEND t_c2
TBEG p_ci                                         ; (the sign-extended immediate; the U forms
  cmp qword [rdi + PB], PH                        ; compare unsigned against it)
  FIELD K_RS, 1, 4
  FIELD K_IMM
TEND p_ci
TBEG p_jxc                                        ; JX, its condition beside it
  db 0x0F, 0
  dd 0
  FIELD K_ARG, 1, 4
  FIELD K_EXIT
TEND p_jxc
  SEQ t_tge, t_c2, {p_jxc, 0x80 | CC_ge}
  SEQ t_tgeu, t_c2, {p_jxc, 0x80 | CC_ae}
  SEQ t_tlt, t_c2, {p_jxc, 0x80 | CC_l}
  SEQ t_tltu, t_c2, {p_jxc, 0x80 | CC_b}
  SEQ t_teq, t_c2, {p_jxc, 0x80 | CC_e}
  SEQ t_tne, t_c2, {p_jxc, 0x80 | CC_ne}
  SEQ t_tgei, p_ci, {p_jxc, 0x80 | CC_ge}
  SEQ t_tgeiu, p_ci, {p_jxc, 0x80 | CC_ae}
  SEQ t_tlti, p_ci, {p_jxc, 0x80 | CC_l}
  SEQ t_tltiu, p_ci, {p_jxc, 0x80 | CC_b}
  SEQ t_teqi, p_ci, {p_jxc, 0x80 | CC_e}
  SEQ t_tnei, p_ci, {p_jxc, 0x80 | CC_ne}

; ── loads ───────────────────────────────────────────────────────────────────────────────────────
; The address's translation (XLL and its kin), then the access.
TBEG p_rd
  EA
  XLL
TEND p_rd
TBEG p_rdt
  EA
  XLLT
TEND p_rdt
TBEG p_rds
  EA
  XLLS
TEND p_rds
; RAM is host-native words (r4k.inc 2): byte k of the word at pa & ~3 is at pa ^ 3, halfword k at
; pa ^ 2, a doubleword the host qword with its words swapped.  r8 = va, rcx or rsi the host addend
; (HA_C, HA_S) -> rax, and rd.  They may change r8.
%macro LDK 1+                                     ; the load, its address [r8 + rcx] last
  %1
  FIELD K_ARG, 1
  TO_RD rax
%endmacro
TBEG p_lb
  xor r8, 3
  LDK movsx rax, byte [r8 + rcx]
TEND p_lb
TBEG p_lbu
  xor r8, 3
  LDK movzx eax, byte [r8 + rcx]
TEND p_lbu
TBEG p_lh
  xor r8, 2
  LDK movsx rax, word [r8 + rcx]
TEND p_lh
TBEG p_lhu
  xor r8, 2
  LDK movzx eax, word [r8 + rcx]
TEND p_lhu
TBEG p_lw
  LDK movsxd rax, dword [r8 + rcx]
TEND p_lw
TBEG p_lwu
  LDK mov eax, [r8 + rcx]
TEND p_lwu
TBEG p_ld
  rorx rax, [r8 + rcx], 32
  FIELD K_ARG, 1, 1
  TO_RD rax
TEND p_ld
TBEG p_lwl                                        ; rt = sx32((W << 8k) | (rt & ((1 << 8k) - 1)))
  mov rdx, r8
  and rdx, ~3
  mov eax, [rdx + rcx]                            ; (HA_C + 2, HA_S + 2: rdx is the base)
  FIELD K_ARG, 1
  mov ecx, r8d
  and ecx, 3
  shl ecx, 3
  shlx eax, eax, ecx
  mov edx, [rdi + PB]
  FIELD K_RT, 1
  bzhi edx, edx, ecx
  or eax, edx
  cdqe
  TO_RD rax
TEND p_lwl
TBEG p_lwr                                        ; rt = sx32((W >> 8(3-k)) | (rt & ~(~0 >> 8(3-k))))
  mov rdx, r8
  and rdx, ~3
  mov eax, [rdx + rcx]
  FIELD K_ARG, 1
  mov ecx, r8d
  not ecx
  and ecx, 3
  shl ecx, 3
  shrx eax, eax, ecx
  mov edx, -1
  shrx edx, edx, ecx
  andn edx, edx, [rdi + PB]
  FIELD K_RT, 1
  or eax, edx
  cdqe
  TO_RD rax
TEND p_lwr
; Three of each (KJ_TR), one behind the other: t_X, t_X_t for the accesses through the block's TR
; base (kj_trb), t_X_ts for the block's first of those.
%macro T_LD 1-2 0                                 ; name, what the access's register byte is besides HA_*
  SEQ t_%1, p_rd, {p_%1, HA_C + %2}
  SEQ t_%1_t, p_rdt, {p_%1, HA_S + %2}
  SEQ t_%1_ts, p_rds, {p_%1, HA_S + %2}
%endmacro
  T_LD lb
  T_LD lbu
  T_LD lh
  T_LD lhu
  T_LD lw
  T_LD lwu
  T_LD ld
  T_LD lwl, 2
  T_LD lwr, 2
; ── stores ──────────────────────────────────────────────────────────────────────────────────────
; (2026-11-15) The value (p_v*), the page's translation (p_wr*), the store straight through host
; (p_f*): so when the slot's store key matches (no D test, no RAM test, no code[] test: the fill
; made it only for pages that allow it). Everything else is out of line (2026-11-16), behind OTHER:
; p_slow, then the store by its pa (p_k*), what the page's code[] byte wants (p_code, p_coded), and
; back (p_jb).  rax = the value (B / H / W, or D: the doubleword; X: SDC1's is xmm1), r8 = the va.
; Clobbers rax, rcx, rdx, r8, r9.
TBEG p_vrt
  EA
  mov rax, [rdi + PB]                             ; (the device stub wants it in rax)
  FIELD K_RT, 1
TEND p_vrt

; p_wr: the slot of the va's hash -> rcx = the host addend (HA_C).
%macro M_p_wr 0
  DSLOT
  PROBE
  cmp rcx, [r11 + rdx + 24]
  XJ ne, %$end
  PARTC {XJ ne, %$end}
  mov rcx, [r11 + rdx + 16]
%$end:
%endmacro
; p_wrs: TR's first access, which sets the block's translation (rsi: HA_S).
%macro M_p_wrs 0
  DSLOT
  PROBE
  cmp rcx, [r11 + rdx + 24]
  XJ ne, %$slow
  PARTC {XJ ne, %$slow}
  TRSET
  COLD
%$slow:
  or r12, -1                                      ; (no translation: r12 is whatever a region left there,
%endmacro                                         ; 2026-12-25)
; p_wrt: the block's translation; the full probe out of line (2026-11-16).
%macro M_p_wrt 0
  mov rcx, r8
  AMASK rcx
  cmp rcx, r12
  XJ ne, %$full
  PARTC {XJ ne, %$full}
%$fast:
  COLD
%$full:
  DSLOT
  or rcx, [C(dprobe)]
  cmp rcx, [r11 + rdx + 24]
  jne %$slow
  PARTC {jne %$slow}
  TRSET
  XJ mp, %$fast
%$slow:
%endmacro
; p_slow: the slot's store key isn't rcx, the probe.  A page whose key is rcx is in RAM but not for
; stores straight to it: D clear exits (Mod), and a decoded page has the word marked stale (rcx =
; the pa, rdx = RAM, for what follows).  A device page has its key | 1 where a RAM page has its host
; addend (r4k.inc 11): the device stub with rcx = the pa.  Neither: the miss stub.
%macro M_p_slow 0
  cmp rcx, [r11 + rdx]
  je %$ram
  test r8b, PB
  FIELD K_MASK, 1
  JX ne
  or rcx, 1
  cmp rcx, [r11 + rdx + 16]
  JM ne, S
  mov rcx, [r11 + rdx + 8]
  test cl, 1                                      ; D clear: Mod (the interpreter)
  JX ne
  xor rcx, r8
  JD mp
%$ram:
  mov rcx, [r11 + rdx + 8]
  test cl, 1                                      ; D clear: Mod (the interpreter)
  JX ne
  xor rcx, r8
  PARTC {JD ne}
  mov rdx, [C(ram)]
%endmacro
PAIR3K p_wr
PAIR3K p_wrs
PAIR3K p_wrt
PAIR3K p_slow

; p_wrc (2026-11-16): p_wr with the slot from the instruction's cell (XLLC's); the hash and the
; cell's write out of line.
TBEG p_wrc
  db 0x8B, 0x15                                   ; mov edx, [rip + the cell]
  dd 0
  FIELD K_CELL
  PROBE
  cmp rcx, [r11 + rdx + 24]
  XJ ne, .other
  mov rcx, [r11 + rdx + 16]
.fast:
  COLD
.other:                                           ; the va's own slot, the cell set to it
  DSLOT
  db 0x89, 0x15
  dd 0
  FIELD K_CELL
  cmp rcx, [r11 + rdx + 24]
  jne .slow
  mov rcx, [r11 + rdx + 16]
  XJ mp, .fast
.slow:
TEND p_wrc

; p_f*: straight through host.  They may change r8.
TBEG p_fb
  xor r8, 3
  mov [r8 + rcx], al
  FIELD K_ARG, 1
TEND p_fb
TBEG p_fh
  xor r8, 2
  mov [r8 + rcx], ax
  FIELD K_ARG, 1
TEND p_fh
TBEG p_fw
  mov [r8 + rcx], eax
  FIELD K_ARG, 1
TEND p_fw
TBEG p_fd
  rol rax, 32
  mov [r8 + rcx], rax
  FIELD K_ARG, 1
TEND p_fd
; (2026-11-16) SDC1's doubleword from xmm1 (words already in RAM's order: T_C1MEM): the FPU's
; registers stay in the FP domain, loaded and stored with SSE (no forward from an integer store to
; the next FP operation's load)
TBEG p_fx
  vmovq [r8 + rcx], xmm1
  FIELD K_ARG, 1
TEND p_fx

; p_k*: to RAM (rdx) at the pa (rcx).
TBEG p_kb
  mov r9, rcx
  xor r9, 3
  mov [rdx + r9], al
TEND p_kb
TBEG p_kh
  mov r9, rcx
  xor r9, 2
  mov [rdx + r9], ax
TEND p_kh
TBEG p_kw
  mov [rdx + rcx], eax
TEND p_kw
TBEG p_kd
  rol rax, 32
  mov [rdx + rcx], rax
TEND p_kd
TBEG p_kx
  vmovq [rdx + rcx], xmm1
TEND p_kx

; STORE_CODE: after a store to RAM at pa rcx: the page's code[] byte, as the interpreter's STALE.
; 2: a doubleword's (both words: one page)
%macro STORE_CODE 0-1
  mov rax, rcx
  shr rax, 12
  mov rdx, [C(pg_code)]
  cmp byte [rdx + rax], 0
  je %%done
  HCALL H_STALE                                   ; (rax = pa >> 12, rcx = pa: keeps rcx)
%if %0
  add rcx, 4
  mov rax, rcx
  shr rax, 12
  HCALL H_STALE
%endif
%%done:
%endmacro
TBEG p_code
  STORE_CODE
TEND p_code
TBEG p_coded
  STORE_CODE 2
TEND p_coded
TBEG p_jb                                         ; on, on the other side
  XJ mp, .end
.end:
TEND p_jb

; Three of each (KJ_TR), as the loads'.
%macro T_ST 2
  SEQ t_s%1, p_vrt, p_wr, {p_f%1, HA_C}, OTHER, p_slow, p_k%1, %2, p_jb
  SEQ t_s%1_t, p_vrt, p_wrt, {p_f%1, HA_S}, OTHER, p_slow, p_k%1, %2, p_jb
  SEQ t_s%1_ts, p_vrt, p_wrs, {p_f%1, HA_S}, OTHER, p_slow, p_k%1, %2, p_jb
%endmacro
  T_ST b, p_code
  T_ST h, p_code
  T_ST w, p_code
  T_ST d, p_coded

; ── stores for the posted window (2026-12-19) ───────────────────────────────────────────────────
; The pieces of t_sw_p, t_sd_p, t_swc1_p and t_sdc1_p (below, with COP1's): a store that has gone to
; the window when the block was made (r4k.inc 12; R4K_PG_POST).  Its slot's store key is the next
; page's then, the key of va + 4096, which no ordinary store makes there; a misaligned va has bits
; no key has (PROBE). The slot's xor gives the pa, whose low 16 bits are the offset.  The word, or
; the two, into post_data; and kj_post when that is full, or (K) behind a "send what you have" - a
; block made in user mode doesn't look for one: a program's waits for more words, or the end of the
; turn (sys/ip19.asm wg_flush). Anything else is an ordinary store (STX), out of line.  TR isn't
; used: the window's pages are never its. Two of each: made in kernel mode, in user mode (kj_user).
TBEG p_po                                         ; its key; ecx = the offset, noted, edx = post_n
  DSLOT
  lea rcx, [r8 + 4096]
  AMASK rcx
  or rcx, [C(dprobe)]
  cmp rcx, [r11 + rdx + 24]
  XJ ne, .end + PO_GIVE                           ; (behind OTHER)
  mov ecx, [r11 + rdx + 8]
  xor ecx, r8d
  movzx ecx, cx
  mov edx, [C(post_n)]
  mov [rbp + rdx*8 + r4k_t.post_data], ecx
.end:
TEND p_po
TBEG p_pow
  mov [rbp + rdx*8 + r4k_t.post_data + 4], eax
  inc edx
  mov [C(post_n)], edx
TEND p_pow
TBEG p_pod
  rorx r9, rax, 32
  mov [rbp + rdx*8 + r4k_t.post_data + 4], r9d
  add ecx, 4
  mov [rbp + rdx*8 + r4k_t.post_data + 8], ecx
  mov [rbp + rdx*8 + r4k_t.post_data + 12], eax
  add edx, 2
  mov [C(post_n)], edx
TEND p_pod
TBEG p_pok                                        ; (kernel mode: "send what you have")
  and ecx, [C(post_mask)]
  cmp ecx, [C(post_key)]
  XJ e, .end                                      ; (p_potail's .give)
.end:
TEND p_pok
TBEG p_potail
  cmp edx, [C(post_max)]
  XJ ae, .give
.done:
  COLD
.give:
  HCALL H_POST
  XJ mp, .done
TEND p_potail
PO_GIVE      equ p_potail_end - p_potail.give
%macro T_PO 1-2                                   ; an ordinary store, the one or two instructions: where
  PROBE
  cmp rcx, [r11 + rdx + 24]
  jne %$slow
  mov rcx, [r11 + rdx + 16]                       ; the slot's key is its
  %1
%if %0 == 2
  %2
%endif
  XJ mp, %$slow                                   ; (done: on, on the other side)
%$slow:
%endmacro
TBEG p_ow
  T_PO {mov [r8 + rcx], eax}
TEND p_ow
TBEG p_od
  T_PO {rol rax, 32}, {mov [r8 + rcx], rax}
TEND p_od
; ── COP0 (the system control coprocessor's plain registers: r4kmmu.asm's write masks) ──────────
TBEG t_mfc0                                       ; (not Random or Count: they read the cycle)
  movsxd rax, dword [rbp + PH]
  FIELD K_C0
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_mfc0
TBEG t_dmfc0
  mov rax, [rbp + PH]
  FIELD K_C0
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_dmfc0
TBEG t_dmfc0_w                                    ; the R10000's of a 32-bit register: zero-extended
  mov eax, [rbp + PH]
  FIELD K_C0
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_dmfc0_w

; what MTC0 or DMTC0 writes to a 64-bit register, into rax or rdx: MTC0's word sign-extended, or on
; the R10000 all of it (r10k.inc 6; K_MT0)
%macro MTC0_RT 1
%ifidn %1, rax
  db 0x48, 0x63, 0x47, 0                          ; movsxd / mov rax, [rdi + disp8]
%else
  db 0x48, 0x63, 0x57, 0
%endif
  FIELD K_MT0, 1, 2
  FIELD K_RT, 1
%endmacro
; Index, EntryLo0 / 1, Context, PageMask, EPC, ErrorEPC: the bits that software can write
; (r4k_t.c0w)
TBEG t_mtc0
  MTC0_RT rax
  lea r8, [rbp + PH]
  FIELD K_C0
  xor rax, [r8]
  and rax, [r8 + r4k_t.c0w - r4k_t.cp0]
  xor [r8], rax
TEND t_mtc0

; ── branches and jumps ──────────────────────────────────────────────────────────────────────────
; The ordinary forms: each leaves rbx and ds_target as r4k.asm's k_taken / k_untaken do (R4K_DS_TAKEN
; with the target in ds_target, or R4K_DS_SLOT; ds_target is written either way - it is read only when
; taken); the delay slot follows, then the block's end.  A branch-likely not taken skips its slot
; there and then (k_likely_skip): the branch counted, on at pc + 8.  Most branches and jumps are in a
; short form ("ends and exits") and have these only in their delay slot's stubs.
; The number beside a piece is the condition's byte: of the cmov when the branch is taken, of the
; jcc when it isn't.
TBEG p_brn
  lea rcx, [r13 + PH]
  FIELD K_BT
  mov [C(ds_target)], rcx
  mov ecx, R4K_DS_TAKEN
  mov ebx, R4K_DS_SLOT
  db 0x0F, 0, 0xD9                                ; cmovcc ebx, ecx
  FIELD K_ARG, 1, 1
TEND p_brn
TBEG p_bal                                        ; BLTZAL / BGEZAL: r31 = pc + 8 either way
  mov rax, [rdi + PB]                             ; (rs before the link: rs may be r31)
  FIELD K_RS, 1
  lea rdx, [r13 + PH]
  FIELD K_OFF8
  mov [rdi + 31*8 - KJ_RB], rdx
  test rax, rax
TEND p_bal
; a branch-likely: not taken (rbx is still 0), on at pc + 8, out of line; and taken
TBEG p_skip
  db 0x0F, 0
  dd .skip - p_skip
  FIELD K_ARG, 1, 4
  FIELD K_XJ
  COLD
.skip:
  add r15, PB
  FIELD K_ACC1, 1
  add r13, PH
  FIELD K_OFF8
TEND p_skip
TBEG p_bt
  lea rcx, [r13 + PH]
  FIELD K_BT
TEND p_bt
TBEG p_tk
  mov [C(ds_target)], rcx
  mov ebx, R4K_DS_TAKEN
TEND p_tk
%macro T_B 3                                      ; name, the compare, taken: the branch, and the likely one
  SEQ t_%1, %2, {p_brn, 0x40 | CC_%3}
%endmacro
%macro T_BL 3                                     ; ... not taken
  SEQ t_%1, %2, {p_skip, 0x80 | CC_%3}, p_bt, p_tk, OTHER, {p_go, 1}, {p_gos, 1}, p_gocold
%endmacro
  T_B beq, t_c2, e
  T_B bne, t_c2, ne
  T_B blez, t_cs, le
  T_B bgtz, t_cs, g
  T_B bltz, t_cs, l
  T_B bgez, t_cs, ge
  T_B bltzal, p_bal, s
  T_B bgezal, p_bal, ns
  T_BL beql, t_c2, ne
  T_BL bnel, t_c2, e
  T_BL blezl, t_cs, g
  T_BL bgtzl, t_cs, le
  T_BL bltzl, t_cs, ge
  T_BL bgezl, t_cs, l
  T_BL bltzall, p_bal, ns
  T_BL bgezall, p_bal, s

TBEG p_jt                                         ; (the delay slot's 256 MiB region: it is in the
  mov rcx, r13                                    ; page)
  and rcx, -0x10000000
  or rcx, PH
  FIELD K_IMM
TEND p_jt
  SEQ t_j, p_jt, p_tk
  SEQ t_jal, t_lnk, p_jt, p_tk
  SEQ t_jr, t_tgt_rs, p_tk                        ; (a misaligned target: AdEL at its fetch)
  SEQ t_jalr, t_tgt_rs, t_lnk, p_tk               ; rd = pc + 8, after reading rs
; ── COP1 (2026-11-15) ───────────────────────────────────────────────────────────────────────────
; Until now every COP1 instruction ended a block, so floating-point code ran a few integer
; instructions at a time between trips to the interpreter.  These are the common cases on the
; host's SSE, with the interpreter (r4kfpu.asm) for everything else:
;
;   t_fguard   at a block's first COP1 instruction: Status's CU1 and FR as when the block was made
;              (the operands' places in fpr[] depend on FR: kj_fdisp), and no trap enabled in
;              FCR31.  Else the instruction exits (CpU, or the interpreter with the right FR).
;              FCR31 can't change inside a block (CTC1 ends one), and after an MTC0 the next COP1
;              instruction has the guard again (.emit), so one check covers the rest.
;   operations ADD SUB MUL DIV SQRT, the CVTs, the to-integer conversions: an operand that isn't
;              normal or zero (a denormal, an infinity, a NaN) exits before the operation (E / V,
;              r4k.inc 8); a result that isn't normal exits before it is written (tiny: E; an
;              overflow, a NaN; zero only where it is exact).  So what runs here can raise only
;              Inexact, and that is left in MXCSR.PE: FOLD_I (r4k.inc) moves it into Flags.I when
;              FCR31 is read.  Cause is not written (GUESS: read only by the handlers of enabled
;              traps, and with a trap enabled t_fguard exits).  (2026-11-25: ADD SUB MUL DIV SQRT
;              no longer check their operands, only their result: kj_compile .rec_fsd.)
;   MOV ABS NEG, the moves, loads and stores, C.cond (unordered exits), BC1x: as the interpreter.

;   (2026-12-29) The pieces come in pairs, for a single and for a double: the operation's format
;   picks (.emit, kj_alt).
D_s equ 0                                         ; K_FS32 + D_s = K_FS32, K_FS32 + D_d = K_FS64
D_d equ 1

; FCHK_D reg: the double in reg is normal or ±0, else exit.  Clobbers rcx.
%macro FCHK_D 1
  mov rcx, %1
  add rcx, rcx                                    ; (the sign out)
  jz %%ok
  shr rcx, 53                                     ; the exponent
  dec ecx
  cmp ecx, 0x7fd                                  ; 1..0x7fe
  JX a
%%ok:
%endmacro
; FCHK_S reg32: the same for a single.
%macro FCHK_S 1
  mov ecx, %1
  add ecx, ecx
  jz %%ok
  shr ecx, 24
  dec ecx
  cmp ecx, 0xfd                                   ; 1..0xfe
  JX a
%%ok:
%endmacro
; FRES reg, width, rule: a result in reg (d: 64 bits, s: 32) is normal and away from both ends of
; the range, else exit; a zero is kept when it is exact: rule 0 always (ADD, SUB: normal operands
; give a zero only exactly), 1 when fs or ft is zero (MUL), 2 when fs is zero (DIV, SQRT); %4 the
; width of fs and ft (d / s) for the zero rules.  (A zero from nonzero operands is an underflow:
; tiny, E.)  The exponent must be 2 .. max - 2: in RZ, RP and RM an overflow gives the largest
; finite number, not an infinity (Flags.O was lost: the fuzz images, 2026-11-15), and a result at
; the smallest normal exponent may have been tiny before rounding to it.  (2026-11-25) The zero
; rules of MUL, DIV and SQRT are out of line, in the template's COLD part (FRES_TAIL at its end):
; a normal result runs straight through, where it had jumped over them every time - and ADD and
; SUB, which have none, had jumped to the next instruction.  Clobbers %1 (and rcx in the tail).
%macro FRES 4
%ifidn %2, d
  add %1, %1
 %if %3 == 0
  jz %%ok
 %else
  XJ z, %$fzero
 %endif
  shr %1, 53
  sub %1, 2
  cmp %1, 0x7fb                                   ; 2 .. 0x7fd
%else
  add %1, %1
 %if %3 == 0
  jz %%ok
 %else
  XJ z, %$fzero
 %endif
  shr %1, 24
  sub %1, 2
  cmp %1, 0xfb                                    ; 2 .. 0xfd
%endif
  JX a
%%ok:
%if %3 >= 1
%$fok:
%endif
%endmacro
; FRESN d / s (2026-11-25, r4k_t.fp_ieee): the result in xmm0 is anything but a NaN, else exit.  Under
; IRIX an infinity, a denormal or a zero from SSE is the result the R4000 and IRIX's emulation of its E
; exception give (MXCSR folds ZE / OE / UE / PE into FCR31's flags, FOLD_I; FTZ and DAZ follow FS, and
; t_fguard leaves FS with RP / RM to the interpreter: the R4000 flushes to the smallest normal there);
; a NaN's encoding is x86's, not the R4000's, so the interpreter makes it.  Clobbers the flags.
%macro FRESN 1
  vucomis%1 xmm0, xmm0
  JX p
%endmacro
; FRES_TAIL rule, d / s (the width of fs and ft): FRES's zero rules, out of line, behind it: the
; template's COLD part.  Nothing for rule 0.
%macro FRES_TAIL 2
%if %1 >= 1
  COLD
%$fzero:
 %ifidn %2, d
  mov rcx, [rbp + PH]
  FIELD K_FS64
  add rcx, rcx
 %else
  mov ecx, [rbp + PH]
  FIELD K_FS32
  add ecx, ecx
 %endif
 %if %1 == 1
  XJ z, %$fok
  %ifidn %2, d
  mov rcx, [rbp + PH]
  FIELD K_FT64
  add rcx, rcx
  %else
  mov ecx, [rbp + PH]
  FIELD K_FT32
  add ecx, ecx
  %endif
 %endif
  JX nz
  XJ mp, %$fok
%endif
%endmacro

; FSTS xmm0 / xmm1, kind and FSTI kind (from eax): a single, or a word, into an FPR's 32 bits.  The R10000
; clears the high half with it when FR = 1 (r10k/r10k.inc 8): there kj_put makes the store 64 bits wide
; (K_FSP, K_FSO: vmovss or vmovq, of one length; K_FSR: an empty REX prefix or REX.W), from a register
; whose bits 63:32 are 0.  An SSE operation on a single copies them from its first source: FZ is that
; source where the operation has none of its own (FZERO before it).
%macro FSTS 2
  db 0xC5, 0xFA
  FIELD K_FSP, 1
  db 0x11
  FIELD K_FSO, 1
%ifidn %1, xmm0
  db 0x85                                         ; ([rbp + disp32], xmm0)
%else
  db 0x8D
%endif
  dd PH
  FIELD %2
%endmacro
%macro FSTI 1
  db 0x40
  FIELD K_FSR, 1
  mov [rbp + PH], eax
  FIELD %1
%endmacro
%macro FZERO 0
  vxorps xmm1, xmm1, xmm1
%endmacro
%define FZ xmm1

TBEG t_fguard
  mov eax, [rbp + STATUS_OFF]
  and eax, R4K_SR_CU1 | R4K_SR_FR
  cmp eax, PH
  FIELD K_FRX
  JX ne
  test dword [C(fcr31)], PH                       ; (an Enable bit; the R3000's Cause.E too, whose
  FIELD K_FGM                                     ; interrupt the next operation ends)
  JX nz
TEND t_fguard
TBEG t_fguard2                                    ; (2026-11-25: FS with RP / RM under fp_ieee - FRESN's
  cmp byte [C(fp_nojit)], 0                       ; flush would be FTZ's, not the R4000's.  The R10000
  JX ne                                           ; flushes as FTZ does, in every mode)
TEND t_fguard2

; An operand's check, t_fchk (fs), t_fchk_t (ft), t_fchk_r (fr): .emit puts those that kj_chk says
; before the operation.  An operand the block knows is normal or zero needs none (kj_compile's
; .fstate, 2026-11-16).
%macro M_p_a 1                                    ; rax = a register's bits
%ifidn %1, d
  mov rax, [rbp + PH]
%else
  mov eax, [rbp + PH]
%endif
  FIELD K_VIA
%endmacro
PAIR p_a
%macro M_p_chk 1
%ifidn %1, d
  FCHK_D rax
%else
  FCHK_S eax
%endif
%endmacro
PAIR p_chk
  SEQ t_fchk, {p_a, K_FS32}, p_chk
  SEQ t_fchk_t, {p_a, K_FT32}, p_chk
  SEQ t_fchk_r, {p_a, K_FR32}, p_chk

; ADD SUB MUL DIV (K_FOP).  The first four take both operands from fpr[].  (2026-11-16) The next
; four have fs in xmm0 already, the last four ft: the result of the operation just before in the
; block (kj_x0, .fstate), not loaded back from where it was stored (the dependent chain's link was a
; store and a load).  Of each four, one for each of FRES's zero rules, and the fourth (2026-11-25)
; under r4k_t.fp_ieee: no operand checked, the result only not a NaN.
%macro M_p_ld0 1
  vmovs%1 xmm0, [rbp + PH]
  FIELD K_FS32 + D_%1
%endmacro
PAIR p_ld0
%macro M_p_ld1 1
  vmovs%1 xmm1, [rbp + PH]
  FIELD K_FS32 + D_%1
%endmacro
PAIR p_ld1
%macro M_p_op 1                                   ; xmm0 op= a register
  vadds%1 xmm0, xmm0, [rbp + PH]
  FIELD K_FOP, 1, 5
  FIELD K_VIA
%endmacro
PAIR p_op
%macro M_p_opr 1                                  ; xmm0 = xmm1 op xmm0
  vadds%1 xmm0, xmm1, xmm0
  FIELD K_FOP, 1, 1
%endmacro
PAIR p_opr
%macro M_p_res 2                                  ; the result, by a zero rule
%ifidn %1, d
  vmovq rax, xmm0
  FRES rax, d, %2, d
%else
  vmovd eax, xmm0
  FRES eax, s, %2, s
%endif
  FRES_TAIL %2, %1
%endmacro
%macro M_p_res0 1
  M_p_res %1, 0
%endmacro
%macro M_p_res1 1
  M_p_res %1, 1
%endmacro
%macro M_p_res2 1
  M_p_res %1, 2
%endmacro
PAIR p_res0
PAIR p_res1
PAIR p_res2
%macro M_p_resn 1
  FRESN %1
%endmacro
PAIR p_resn
%macro M_p_stf 1                                  ; fd = xmm0 (the next FP operation loads it there: no
%ifidn %1, d                                      ; forward from an integer store)
  vmovsd [rbp + PH], xmm0
  FIELD K_FD64
%else
  FSTS xmm0, K_FD32
%endif
%endmacro
PAIR p_stf
  SEQ t_fbin0_as, p_ld0, {p_op, K_FT32}, p_res0, p_stf
  SEQ t_fbin0_m, p_ld0, {p_op, K_FT32}, p_res1, p_stf
  SEQ t_fbin0_dv, p_ld0, {p_op, K_FT32}, p_res2, p_stf
  SEQ t_fbin0_n, p_ld0, {p_op, K_FT32}, p_resn, p_stf
  SEQ t_fbin1_as, {p_op, K_FT32}, p_res0, p_stf
  SEQ t_fbin1_m, {p_op, K_FT32}, p_res1, p_stf
  SEQ t_fbin1_dv, {p_op, K_FT32}, p_res2, p_stf
  SEQ t_fbin1_n, {p_op, K_FT32}, p_resn, p_stf
  SEQ t_fbin2_as, p_ld1, p_opr, p_res0, p_stf
  SEQ t_fbin2_m, p_ld1, p_opr, p_res1, p_stf
  SEQ t_fbin2_dv, p_ld1, p_opr, p_res2, p_stf
  SEQ t_fbin2_n, p_ld1, p_opr, p_resn, p_stf

; one behind the other as their functs are: SQRT ABS MOV NEG, ROUND TRUNC CEIL FLOOR to L and to W,
; CVT.W CVT.L (.rec_fpu)
%macro M_p_sqrt 1
%ifidn %1, d
  vsqrtsd xmm0, xmm0, [rbp + PH]
%else
  FZERO
  vsqrtss xmm0, FZ, [rbp + PH]
%endif
  FIELD K_FS32 + D_%1
%endmacro
PAIR p_sqrt
; MOV ABS NEG: bits, never an exception (r4k.inc 8)
%macro M_p_bit 1                                  ; btr, btc of the sign
%ifidn %1, d
  btr rax, 63
%else
  btr eax, 31
%endif
  FIELD K_ARG, 1, 1
%endmacro
PAIR p_bit
%macro M_p_sta 1                                  ; fd = rax
%ifidn %1, d
  mov [rbp + PH], rax
  FIELD K_FD64
%else
  FSTI K_FD32
%endif
%endmacro
PAIR p_sta
; to W / L: ROUND (0), FLOOR (1), CEIL (2), TRUNC, CVT (FCR31.RM, in MXCSR).  The host's
; "integer indefinite" (the most negative value) means a NaN, an infinity or out of range: the
; interpreter (E, table 7-2) - and so does that value itself, as it can't be told apart.
%macro M_p_rnd 1
  vrounds%1 xmm0, xmm0, [rbp + PH], 0
  FIELD K_FS32 + D_%1, 4, 1
  FIELD K_ARG, 1
%endmacro
PAIR p_rnd
%macro M_p_ti0w 1
  vcvtts%{1}2si eax, xmm0
%endmacro
PAIR p_ti0w
%macro M_p_ti0l 1
  vcvtts%{1}2si rax, xmm0
%endmacro
PAIR p_ti0l
FI_T equ 0x2C                                     ; vcvtts*2si, vcvts*2si
FI_R equ 0x2D
%macro M_p_timw 1
  vcvtts%{1}2si eax, [rbp + PH]
  FIELD K_ARG, 1, 5
  FIELD K_FS32 + D_%1
%endmacro
PAIR p_timw
%macro M_p_timl 1
  vcvtts%{1}2si rax, [rbp + PH]
  FIELD K_ARG, 1, 5
  FIELD K_FS32 + D_%1
%endmacro
PAIR p_timl
TBEG p_iw
  cmp eax, 0x80000000
  JX e
  FSTI K_FD32
TEND p_iw
TBEG p_il
  mov rcx, rax
  btc rcx, 63
  test rcx, rcx
  JX z
  mov [rbp + PH], rax
  FIELD K_FD64
TEND p_il
  SEQ t_fsqrt, p_sqrt, p_res2, p_stf              ; (a negative operand: a NaN, exits)
  SEQ t_fabs, {p_a, K_FS32}, {p_bit, 0xF0}, p_sta
  SEQ t_fmov, {p_a, K_FS32}, p_sta
  SEQ t_fneg, {p_a, K_FS32}, {p_bit, 0xF8}, p_sta
  SEQ t_fround_l, {p_rnd, 0}, p_ti0l, p_il
  SEQ t_ftrunc_l, {p_timl, FI_T}, p_il
  SEQ t_fceil_l, {p_rnd, 2}, p_ti0l, p_il
  SEQ t_ffloor_l, {p_rnd, 1}, p_ti0l, p_il
  SEQ t_fround_w, {p_rnd, 0}, p_ti0w, p_iw
  SEQ t_ftrunc_w, {p_timw, FI_T}, p_iw
  SEQ t_fceil_w, {p_rnd, 2}, p_ti0w, p_iw
  SEQ t_ffloor_w, {p_rnd, 1}, p_ti0w, p_iw
  SEQ t_fcvt_w, {p_timw, FI_R}, p_iw
  SEQ t_fcvt_l, {p_timl, FI_R}, p_il
%if t_fsqrt_d != t_fbin2_n_d + 1 || t_fcvt_l_d != t_fsqrt_d + 13 || t_fbin2_n_d != t_fbin0_as_d + 11
  %error "FP templates in another order than .rec_fpu wants"
%endif
  SEQ t_fsqrt_n, p_sqrt, p_resn, p_stf            ; (2026-11-25: fp_ieee)

; conversions between the formats, one behind the other (.rec_fpu, kj_fcvt)
TBEG p_ds                                         ; CVT.D.S: exact
  vcvtss2sd xmm0, xmm0, [rbp + PH]
  FIELD K_FS32
TEND p_ds
TBEG p_sd                                         ; CVT.S.D, rounded: tiny or overflowing exits
  FZERO
  vcvtsd2ss xmm0, FZ, [rbp + PH]
  FIELD K_FS64
  vmovd eax, xmm0
  FRES eax, s, 2, d
  FSTS xmm0, K_FD32
  FRES_TAIL 2, d
TEND p_sd
TBEG p_sw                                         ; maybe inexact
  FZERO
  vcvtsi2ss xmm0, FZ, dword [rbp + PH]
  FIELD K_FS32
  FSTS xmm0, K_FD32
TEND p_sw
TBEG p_dw                                         ; exact
  vcvtsi2sd xmm0, xmm0, dword [rbp + PH]
  FIELD K_FS32
TEND p_dw
TBEG p_sl
  FZERO
  vcvtsi2ss xmm0, FZ, qword [rbp + PH]
  FIELD K_FS64
  FSTS xmm0, K_FD32
TEND p_sl
TBEG p_dl
  vcvtsi2sd xmm0, xmm0, qword [rbp + PH]
  FIELD K_FS64
TEND p_dl
  SEQ t_fcvt_d_s, p_ds, p_stf_2
  SEQ t_fcvt_s_d, p_sd
  SEQ t_fcvt_s_w, p_sw
  SEQ t_fcvt_d_w, p_dw, p_stf_2
  SEQ t_fcvt_s_l, p_sl
  SEQ t_fcvt_d_l, p_dl, p_stf_2

; C.cond: ordered operands only (a NaN exits: V / unordered, the interpreter).  Ordered, the
; condition is (E and equal) or (L and less): cond bits 2:1 pick sete / setb / setbe / false.  It goes
; into its byte of fcc (r4k.inc section 8; the R10000 has eight: K_CCD).
;
; The compare is exact, denormals too (2026-12-22), but to DAZ (MXCSR under IRIX while FS is set:
; k_fcr31_out) every denormal is 0, and two of them are equal.  So what DAZ may have got wrong is
; compared again out of line, as integers: a number's bits with the sign made an order (KEY: x +
; 2^63, or -x if it is negative: both zeros are 2^63): when it said equal and the bits aren't the
; same, which are zeros of two signs or denormals.  That is asked without a branch on the compare's
; result, which data like 104.hydro2d's make unpredictable (a jump on every "equal" took 40% more
; time for the whole benchmark).
%macro FCKEY 4                                    ; register, scratch, d / s, field kind
%ifidn %3, d
  mov %1, [rbp + PH]
  FIELD %4
  mov %2, %1
  neg %2
  btc %1, 63
%else
  mov %1, [rbp + PH]
  FIELD %4
  mov %2, %1
  neg %2
  btc %1, 31
%endif
  cmovc %1, %2
%endmacro
%macro M_p_ucom 1
  vucomis%1 xmm0, [rbp + PH]
  FIELD K_FT32 + D_%1
  JX p
%endmacro
PAIR p_ucom
TBEG p_fcf
  mov byte [rbp + PH], 0
  FIELD K_CCD, 4, 1
TEND p_fcf
%macro FCSETA 0                                   ; setcc into the condition's byte
  sete [rbp + PH]
  FIELD K_ARG, 1, 5
  FIELD K_CCD
%endmacro
%macro M_p_fcs 1
  FCSETA
%ifidn %1, d
  mov rcx, [rbp + PH]
  FIELD K_FT64
  cmove rcx, [rbp + PH]                           ; (equal: the other one's bits)
  FIELD K_FS64
  cmp rcx, [rbp + PH]
  FIELD K_FT64
%else
  mov ecx, [rbp + PH]
  FIELD K_FT32
  cmove ecx, [rbp + PH]
  FIELD K_FS32
  cmp ecx, [rbp + PH]
  FIELD K_FT32
%endif
  XJ ne, %$again
%$ord:
  COLD
%$again:
%ifidn %1, d
  FCKEY rcx, rax, d, K_FS64
  FCKEY rdx, rax, d, K_FT64
  cmp rcx, rdx
%else
  FCKEY ecx, eax, s, K_FS32
  FCKEY edx, eax, s, K_FT32
  cmp ecx, edx
%endif
  FCSETA
  XJ mp, %$ord
%endmacro
PAIR p_fcs
  SEQ t_fc_f, p_ld0, p_ucom, p_fcf                ; (in the order of cond's bits 2:1)
  SEQ t_fc_eq, p_ld0, p_ucom, {p_fcs, 0x90 | CC_e}
  SEQ t_fc_lt, p_ld0, p_ucom, {p_fcs, 0x90 | CC_b}
  SEQ t_fc_le, p_ld0, p_ucom, {p_fcs, 0x90 | CC_be}

; moves (MFC1's dst is the GPR; MTC1's rt)
TBEG t_mfc1
  movsxd rax, dword [rbp + PH]
  FIELD K_FS32
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_mfc1
TBEG t_dmfc1
  mov rax, [rbp + PH]
  FIELD K_FS64
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_dmfc1
TBEG t_mtc1
  mov eax, [rdi + PB]
  FIELD K_RT, 1
  FSTI K_FS32
TEND t_mtc1
TBEG t_dmtc1
  mov rax, [rdi + PB]
  FIELD K_RT, 1
  mov [rbp + PH], rax
  FIELD K_FS64
TEND t_dmtc1

; loads and stores (ft = rt): as LW / LD / SW / SD; the plain ones have a cell
TBEG p_ea
  EA
TEND p_ea
TBEG p_eax                                        ; (LWXC1 ...: rs + rt)
  mov r8, [rdi + PB]
  FIELD K_RS, 1
  add r8, [rdi + PB]
  FIELD K_RT, 1
TEND p_eax
TBEG p_rdc
  XLLC
TEND p_rdc
TBEG p_lfw
  vmovd xmm1, [r8 + rcx]                          ; (through xmm1: the FP domain, 2026-11-16)
  FIELD K_ARG, 1
  FSTS xmm1, K_FT32
TEND p_lfw
TBEG p_lfd
  vmovq xmm1, [r8 + rcx]                          ; (through xmm1, the words swapped: RAM holds
  FIELD K_ARG, 1                                  ; them host-native)
  vpshufd xmm1, xmm1, 0xE1
  vmovsd [rbp + PH], xmm1
  FIELD K_FT64
TEND p_lfd
TBEG p_vfw
  mov eax, [rbp + PH]                             ; (the device stub wants it in rax)
  FIELD K_FT32
TEND p_vfw
TBEG p_vfd
  vmovsd xmm1, [rbp + PH]                         ; (through xmm1, the words swapped for RAM)
  FIELD K_FT64
  vpshufd xmm1, xmm1, 0xE1
TEND p_vfd
%macro T_LDF 2
  SEQ t_%1, p_ea, p_rdc, {%2, HA_C}
  SEQ t_%1_t, p_rdt, {%2, HA_S}
  SEQ t_%1_ts, p_rds, {%2, HA_S}
%endmacro
  T_LDF lwc1, p_lfw
  T_LDF ldc1, p_lfd
%macro T_STF 6
  SEQ t_%1, p_ea, %2, p_wrc, {%3, HA_C}, OTHER, p_slow, %4, %5, p_jb
  SEQ t_%1_t, p_ea, %2, p_wrt, {%3, HA_S}, OTHER, p_slow, %4, %5, p_jb
  SEQ t_%1_ts, p_ea, %2, p_wrs, {%3, HA_S}, OTHER, p_slow, %4, %5, p_jb
  SEQ t_%6, p_eax, %2, p_wrc, {%3, HA_C}, OTHER, p_slow, %4, %5, p_jb
%endmacro
  T_STF swc1, p_vfw, p_fw, p_kw, p_code, swxc1    ; (MIPS IV's at rs + rt, the FPR the imm: .cop1)
  T_STF sdc1, p_vfd, p_fx, p_kx, p_coded, sdxc1
  SEQ t_lwxc1, p_eax, p_rdc, {p_lfw, HA_C}
  SEQ t_ldxc1, p_eax, p_rdc, {p_lfd, HA_C}
; the posted window's (p_po): t_sw_p, t_sw_up, and so on in this order (.rec_p)
TBEG p_vfdi
  mov rax, [rbp + PH]
  FIELD K_FT64
TEND p_vfdi
TBEG p_x1                                         ; (SDC1's device stub wants xmm1: T_DEV)
  vmovq xmm1, rax
  vpshufd xmm1, xmm1, 0xE1
TEND p_x1
  SEQ t_sw_p, p_vrt, p_po, p_pow, p_pok, p_potail, OTHER, p_ow, p_slow, p_kw, p_code, p_jb
  SEQ t_sw_up, p_vrt, p_po, p_pow, p_potail, OTHER, p_ow, p_slow, p_kw, p_code, p_jb
  SEQ t_sd_p, p_vrt, p_po, p_pod, p_pok, p_potail, OTHER, p_od, p_slow, p_kd, p_coded, p_jb
  SEQ t_sd_up, p_vrt, p_po, p_pod, p_potail, OTHER, p_od, p_slow, p_kd, p_coded, p_jb
  SEQ t_swc1_p, p_ea, p_vfw, p_po, p_pow, p_pok, p_potail, OTHER, p_ow, p_slow, p_kw, p_code, p_jb
  SEQ t_swc1_up, p_ea, p_vfw, p_po, p_pow, p_potail, OTHER, p_ow, p_slow, p_kw, p_code, p_jb
  SEQ t_sdc1_p, p_ea, p_vfdi, p_po, p_pod, p_pok, p_potail, OTHER, p_x1, p_od, p_slow, p_kd, p_coded, p_jb
  SEQ t_sdc1_up, p_ea, p_vfdi, p_po, p_pod, p_potail, OTHER, p_x1, p_od, p_slow, p_kd, p_coded, p_jb
KJ_POST_N    equ t_sdc1_up_d + 1 - t_sw_p_d       ; (r4k_t.stat_post counts them: .emit)

; BC1F / BC1T (and the likely forms): FCR31.C, as the integer branches
  T_B bc1f, t_cf, e
  T_B bc1t, t_cf, ne
  T_BL bc1fl, t_cf, ne
  T_BL bc1tl, t_cf, e

; ── MIPS IV (2026-12-22, r10k/r10k.inc 8-10) ────────────────────────────────────────────────────
; The block's t_x4g has asked for the permission.  PREF has no code (C_NOP), PREFX the COP1 guard's.
TBEG p_mrd                                        ; MOVZ, MOVN, MOVF, MOVT
  mov rax, [rdi + PB]
  FIELD K_RD, 1
TEND p_mrd
TBEG p_cmrs                                       ; (the cmov's byte)
  cmove rax, [rdi + PB]
  FIELD K_ARG, 1, 2
  FIELD K_RS, 1
  TO_RD rax
TEND p_cmrs
  SEQ t_movz, p_mrd, t_ct, {p_cmrs, 0x40 | CC_e}
  SEQ t_movn, p_mrd, t_ct, {p_cmrs, 0x40 | CC_ne}
  SEQ t_movf, p_mrd, t_cf, {p_cmrs, 0x40 | CC_e}
  SEQ t_movt, p_mrd, t_cf, {p_cmrs, 0x40 | CC_ne}

; MOVF.fmt, MOVT.fmt (the condition), MOVZ.fmt, MOVN.fmt (the register rt).  A single that
; doesn't move clears its high half too (FSTI; cmov clears rax's either way).
%macro M_p_cmw 1
%ifidn %1, d
  cmove rax, [rbp + PH]
%else
  cmove eax, [rbp + PH]
%endif
  FIELD K_ARG, 1, 5
  FIELD K_FS32 + D_%1
%endmacro
PAIR p_cmw
  SEQ t_fmovf, {p_a, K_FD32}, t_cf, {p_cmw, 0x40 | CC_e}, p_sta
  SEQ t_fmovt, {p_a, K_FD32}, t_cf, {p_cmw, 0x40 | CC_ne}, p_sta
  SEQ t_fmovz, {p_a, K_FD32}, t_ct, {p_cmw, 0x40 | CC_e}, p_sta
  SEQ t_fmovn, {p_a, K_FD32}, t_ct, {p_cmw, 0x40 | CC_ne}, p_sta

; MADD, MSUB, NMADD, NMSUB: fs * ft, rounded, then + or - fr (K_FOP), rounded; the N forms' sign
; changed after that.  _x: as the tests want it (fp_ieee = 0): the operands, the product and the sum
; checked as MUL's and ADD's (FCHK, FRES); else under fp_ieee, FRESN's rule for the sum alone (a
; product that isn't a number makes the sum none), with _r = the operands from fpr[], _a / _s / _t =
; fr / fs / ft in xmm0 already (kj_x0)
%macro M_p_mul 1
  vmuls%1 xmm0, xmm0, [rbp + PH]
  FIELD K_VIA
%endmacro
PAIR p_mul
%macro M_p_mul1 1
  vmuls%1 xmm1, xmm1, [rbp + PH]
  FIELD K_FT32 + D_%1
%endmacro
PAIR p_mul1
%macro M_p_neg 1
%ifidn %1, d
  vpcmpeqd xmm1, xmm1, xmm1
  vpsllq xmm1, xmm1, 63
  vxorpd xmm0, xmm0, xmm1
%else
  mov eax, 0x80000000                             ; (the low lane's sign alone: FSTS stores 64 bits)
  vmovd xmm1, eax
  vxorps xmm0, xmm0, xmm1
%endif
%endmacro
PAIR p_neg
  SEQ t_fma_x, p_ld0, {p_mul, K_FT32}, p_res1, {p_op, K_FR32}, p_res0, p_stf
  SEQ t_fma_r, p_ld0, {p_mul, K_FT32}, {p_op, K_FR32}, p_resn, p_stf
  SEQ t_fma_a, p_ld1, p_mul1, p_opr, p_resn, p_stf
  SEQ t_fma_s, {p_mul, K_FT32}, {p_op, K_FR32}, p_resn, p_stf
  SEQ t_fma_t, {p_mul, K_FS32}, {p_op, K_FR32}, p_resn, p_stf
  SEQ t_fman_x, p_ld0, {p_mul, K_FT32}, p_res1, {p_op, K_FR32}, p_res0, p_neg, p_stf
  SEQ t_fman_r, p_ld0, {p_mul, K_FT32}, {p_op, K_FR32}, p_resn, p_neg, p_stf
  SEQ t_fman_a, p_ld1, p_mul1, p_opr, p_resn, p_neg, p_stf
  SEQ t_fman_s, {p_mul, K_FT32}, {p_op, K_FR32}, p_resn, p_neg, p_stf
  SEQ t_fman_t, {p_mul, K_FS32}, {p_op, K_FR32}, p_resn, p_neg, p_stf

; RECIP = 1 / fs, RSQRT = 1 / sqrt(fs) (K_FOP: vdiv's), each step rounded; _n under fp_ieee.  (The
; quotient is no zero for an operand that is a number, so FRES's rule 0 does: 1 / 0 is an infinity,
; which it leaves to the interpreter.)
%macro M_p_one 1
%ifidn %1, d
  mov rax, 0x3ff0000000000000
  vmovq xmm1, rax
%else
  mov eax, 0x3f800000
  vmovd xmm1, eax
%endif
%endmacro
PAIR p_one
%macro M_p_rcp 1
  vdivs%1 xmm0, xmm1, [rbp + PH]
  FIELD K_FS32 + D_%1
%endmacro
PAIR p_rcp
%macro M_p_sq1 1
  vsqrts%1 xmm0, xmm1, [rbp + PH]
  FIELD K_FS32 + D_%1
%endmacro
PAIR p_sq1
  SEQ t_frecip, p_one, p_rcp, p_res0, p_stf
  SEQ t_frecip_n, p_one, p_rcp, p_resn, p_stf
  SEQ t_frsqrt, p_one, p_sq1, p_opr, p_res0, p_stf
  SEQ t_frsqrt_n, p_one, p_sq1, p_opr, p_resn, p_stf
; ── partial stores, the doubleword partial loads, LL / SC (2026-11-15) ──────────────────────────
; Until now these ended blocks.  libc's string and memory routines are full of LWL / LWR / SWL /
; SWR, and n32 code of their doubleword forms.  The same rules as the interpreter's (r4k.asm
; h_swl ... h_sdr, h_ldl / h_ldr, h_ll / h_sc): the bytes stored of the word or doubleword at pa &
; ~3 (~7), in RAM, and only they are written (2026-12-19, as the interpreter's k_st_lanes: until
; then the whole was read, changed and written back); a device exits (the interpreter's byte
; enables).
TBEG p_xls                                        ; rcx = the pa of a store
  EA
  XL 1
TEND p_xls
TBEG p_xll                                        ; ... of a load
  EA
  XL 0
TEND p_xll
TBEG p_swrt
  mov eax, [rdi + PB]
  FIELD K_RT, 1
  mov r9d, r8d
TEND p_swrt
%macro M_p_swram 0                                ; rdx = RAM (PARTC: the interpreter's)
  and rcx, ~3
  PARTC {JX ne}
  mov rdx, [C(ram)]
%endmacro
PAIR3K p_swram
;   Those bytes with one store: AVX-512's masked one ...
TBEG p_swl
  mov r10d, 0xf
  and r9d, 3
  shrx r10d, r10d, r9d                            ; bytes b..3, as host bytes: a bit each
  shl r9d, 3                                      ; 8b
  shrx eax, eax, r9d                              ; rt >> 8b
TEND p_swl
TBEG p_swr
  mov r10d, 0xf
  not r9d
  and r9d, 3
  shlx r10d, r10d, r9d                            ; bytes 0..b
  and r10d, 0xf
  shl r9d, 3                                      ; 8(3 - b)
  shlx eax, eax, r9d                              ; rt << 8(3 - b)
TEND p_swr
TBEG p_swput
  V4_ONLY
  kmovd k1, r10d
  vmovd xmm1, eax
  vmovdqu8 [rdx + rcx]{k1}, xmm1
  V4_ONLY_END
TEND p_swput
TBEG p_sdl
  mov rax, [rdi + PB]
  FIELD K_RT, 1
  mov r10d, r8d
  mov r9d, 0xff
  and r10d, 7
  shrx r9d, r9d, r10d                             ; bytes b..7: a bit each, the last byte's bit 0
  shl r10d, 3                                     ; 8b
  shrx rax, rax, r10                              ; rt >> 8b
TEND p_sdl
TBEG p_sdr
  mov rax, [rdi + PB]
  FIELD K_RT, 1
  mov r10d, r8d
  mov r9d, 0xff
  not r10d
  and r10d, 7
  shlx r9d, r9d, r10d                             ; bytes 0..b
  shl r10d, 3                                     ; 8(7 - b)
  shlx rax, rax, r10
TEND p_sdr
TBEG p_sdput
  and rcx, ~7
  mov rdx, [C(ram)]
  rorx rax, rax, 32                               ; (in memory the doubleword's halves are the
  rol r9b, 4                                      ; other way round: its bytes' bits too)
  movzx r9d, r9b
  V4_ONLY
  kmovd k1, r9d
  vmovq xmm1, rax
  vmovdqu8 [rdx + rcx]{k1}, xmm1
  V4_ONLY_END
TEND p_sdput
;   ... or (CPU_V3: a CPU without it) stores of
; the sizes that fit, the low bytes of a register from an address on: r4k_jit puts those rows, t_X3,
; in the others' place.
%macro ST_LOW 1                                   ; 4 - n of the bytes of eax from rdx on, n = r9d / 8 (r: from rdx + n on)
%ifidn %1, l
  %define %%at 0
%else
  %define %%at r9
  shr r9d, 3
%endif
%ifidn %1, l
  test r9d, r9d
  jnz %%part
  mov [rdx], eax
  jmp %%done
%%part:
  test r9d, 8                                     ; three or one
  jz %%two
  mov [rdx], al
  test r9d, 16
  jnz %%done
  shr eax, 8
  mov [rdx + 1], ax
  jmp %%done
%%two:
  mov [rdx], ax
%%done:
%else
  test r9d, r9d
  jnz %%part
  mov [rdx], eax
  jmp %%done
%%part:
  add rdx, r9
  test r9d, 1
  jz %%two
  mov [rdx], al
  test r9d, 2
  jnz %%done
  shr eax, 8
  mov [rdx + 1], ax
  jmp %%done
%%two:
  mov [rdx], ax
%%done:
%endif
%endmacro
TBEG p_swl3
  and r9d, 3
  shl r9d, 3                                      ; 8b
  shrx eax, eax, r9d                              ; rt >> 8b: the low 4 - b bytes from the word's start on
TEND p_swl3
TBEG p_swr3
  not r9d
  and r9d, 3
  shl r9d, 3                                      ; 8(3 - b): rt's low b + 1 from its byte 3 - b on
TEND p_swr3
TBEG p_lowl
  add rdx, rcx
  ST_LOW l
TEND p_lowl
TBEG p_lowr
  add rdx, rcx
  ST_LOW r
TEND p_lowr
TBEG p_sdl3                                       ; a whole word and a part of the other, or a part of one
  mov rax, [rdi + PB]
  FIELD K_RT, 1
  mov r9d, r8d
  mov rdx, [C(ram)]
  and rcx, ~7
  and r9d, 7
  shl r9d, 3                                      ; 8b
  shrx rax, rax, r9                               ; rt >> 8b
  test r9d, 32
  jnz .part                                       ; (b > 3: the second word's part)
  mov [rdx + rcx + 4], eax                        ; the second word, and the first one's part
  shr rax, 32
  sub rdx, 4
.part:
  add rdx, 4
  and r9d, 31
TEND p_sdl3
TBEG p_sdr3
  mov rax, [rdi + PB]
  FIELD K_RT, 1
  mov r9d, r8d
  mov rdx, [C(ram)]
  and rcx, ~7
  not r9d
  and r9d, 7
  shl r9d, 3                                      ; 8(7 - b)
  test r9d, 32
  jnz .part                                       ; (b < 4: the first word's part)
  mov r10d, 32                                    ; the first word: rt >> 8(b - 3), and the second one's part
  sub r10d, r9d
  shrx r10, rax, r10
  mov [rdx + rcx], r10d
  add rdx, 4
.part:
  and r9d, 31
TEND p_sdr3
  SEQ t_swl, p_xls, p_swrt, p_swl, p_swram, p_swput, p_code
  SEQ t_swr, p_xls, p_swrt, p_swr, p_swram, p_swput, p_code
  SEQ t_sdl, p_xls, p_sdl, p_sdput, p_coded
  SEQ t_sdr, p_xls, p_sdr, p_sdput, p_coded
  SEQ t_swl3, p_xls, p_swrt, p_swl3, p_swram, p_lowl, p_code
  SEQ t_swr3, p_xls, p_swrt, p_swr3, p_swram, p_lowr, p_code
  SEQ t_sdl3, p_xls, p_sdl3, p_lowl, p_coded
  SEQ t_sdr3, p_xls, p_sdr3, p_lowr, p_coded
%if t_swl3_d - t_swl_d != 4 || t_sdr3_d - t_sdr_d != 4
  %error "r4k_jit .v3"
%endif

TBEG p_lddw                                       ; LDL, LDR: the doubleword
  and rcx, ~7
  mov rdx, [C(ram)]
  mov rax, [rdx + rcx]
  rorx rax, rax, 32                               ; the doubleword
  mov ecx, r8d
TEND p_lddw
TBEG p_ldl
  and ecx, 7
  shl ecx, 3                                      ; 8b
  shlx rax, rax, rcx                              ; D << 8b
  mov rdx, [rdi + PB]
  FIELD K_RT, 1
  bzhi rdx, rdx, rcx                              ; rt's low 8b bits
  or rax, rdx
  TO_RD rax
TEND p_ldl
TBEG p_ldr
  not ecx
  and ecx, 7
  shl ecx, 3                                      ; 8(7 - b)
  shrx rax, rax, rcx                              ; D >> 8(7 - b)
  mov rdx, -1
  shrx rdx, rdx, rcx
  andn rdx, rdx, [rdi + PB]                       ; rt above them
  FIELD K_RT, 1
  or rax, rdx
  TO_RD rax
TEND p_ldr
  SEQ t_ldl, p_xll, p_lddw, p_ldl
  SEQ t_ldr, p_xll, p_lddw, p_ldr

TBEG p_lla                                        ; LLAddr = pa >> 4 (the R10000 leaves it alone),
  mov rax, rcx                                    ; the LL bit set
  shr rax, 4
  mov [rbp + PH], rax
  FIELD K_LLA
  mov dword [C(llbit)], 1
  mov rdx, [C(ram)]
TEND p_lla
TBEG p_ll
  movsxd rax, dword [rdx + rcx]
  mov [C(ll_val)], rax                            ; (SC's compare under threads: r4k.inc 15)
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND p_ll
TBEG p_lld                                        ; (2026-12-20: LLD and SCD, a 64-bit kernel's
                                                  ; counters)
  mov rax, [rdx + rcx]
  mov [C(ll_val)], rax                            ; (as RAM holds it)
  rorx rax, rax, 32
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND p_lld
TBEG p_sc                                         ; translated as a store either way (r4k.inc 9)
  mov r9d, [rdi + PB]                             ; (the data first: rt is also the result)
  FIELD K_RT, 1
  xor edx, edx
  cmp dword [C(llbit)], 0
  je .fail
  mov rdx, [C(ram)]
  cmp byte [C(mt)], 0
  jne .mt
  cmp [rdx + rcx], r9d                            ; the word that is there already: no decoded word goes
  je .same                                        ; stale.  (IRIX's cacheflush() on the IP25 writes a word
                                                  ; of each 128 bytes back so, 128 a page, to have the
                                                  ; line exclusive: 6.5.5)
  mov [rdx + rcx], r9d
.code:
  STORE_CODE
.same:
  mov edx, 1
  jmp .fail
.mt:
  mov eax, [C(ll_val)]
  lock cmpxchg [rdx + rcx], r9d
  mov edx, 0
  jne .fail
  cmp eax, r9d
  je .same
  jmp .code
.fail:
  mov [rdi + PB], rdx
  FIELD K_RD, 1
TEND p_sc
TBEG p_scd                                        ; as SC, both words (one page)
  mov r9, [rdi + PB]
  FIELD K_RT, 1
  rorx r9, r9, 32
  xor edx, edx
  cmp dword [C(llbit)], 0
  je .fail
  mov rdx, [C(ram)]
  cmp byte [C(mt)], 0
  jne .mt
  cmp [rdx + rcx], r9                             ; (as t_sc)
  je .same
  mov [rdx + rcx], r9
.code:
  STORE_CODE 2
.same:
  mov edx, 1
  jmp .fail
.mt:
  mov rax, [C(ll_val)]
  lock cmpxchg [rdx + rcx], r9
  mov edx, 0
  jne .fail
  cmp rax, r9
  je .same
  jmp .code
.fail:
  mov [rdi + PB], rdx
  FIELD K_RD, 1
TEND p_scd
  SEQ t_ll, p_xll, p_lla, p_ll
  SEQ t_lld, p_xll, p_lla, p_lld
  SEQ t_sc, p_xls, p_sc
  SEQ t_scd, p_xls, p_scd
TBEG t_sync                                       ; (2026-12-17) under threads a full fence: the
  cmp byte [C(mt)], 0                             ; guest's stores before it are seen before its
  je .n                                           ; loads after it (r4k.inc 9, 15)
  mfence
.n:
TEND t_sync

; CACHE (2026-11-15): outside cache mode (where the JIT runs) every operation but Index Load / Store
; Tag only translates its address, as a load's (r4k.inc 7): one that the data translation cache has is
; done.  So IRIX's flush loops (a D-cache line at a time) stay in the block; until 2026-12-20 only for
; kseg0 and kseg1, while a 64-bit kernel's are in xkphys.  Any other goes to the miss stub (kj_dmiss: the
; TLB, a refill), and what is left to the interpreter's k_cache (the exceptions, a device's page).  Index
; Load / Store Tag are left to it by kj_compile (.rec_cache).
TBEG t_cache
  EA
  DSLOT
  PROBE
  cmp rcx, [r11 + rdx]
  JM ne, L
TEND t_cache

; ── COP0: Count, Status, EntryHi; ERET (2026-11-15) ─────────────────────────────────────────────
; MFC0 Count at an instruction is now - count_base with now the cycles before it: r15 + its
; place in the block (r4kmmu.asm k_cp0_read); or, while the system gives Count a clock of its own
; (count_src, r4k.inc section 6), that clock's value - looked at when the block runs, so a block
; stays right across a switch.
TBEG p_count
  lea rax, [r15 + PB]
  FIELD K_ACC, 1
  mov rcx, [C(count_src)]
  test rcx, rcx
  jz .now
  mov rax, [rcx]
.now:
  sub rax, [C(count_base)]
  mov [C(count_known)], eax                       ; (the guest knows it: r4kmmu.asm w_compare)
TEND p_count
TBEG p_sxrd
  cdqe
  TO_RD rax
TEND p_sxrd
TBEG p_zxrd
  mov eax, eax
  TO_RD rax
TEND p_zxrd
  SEQ t_mfc0_count, p_count, p_sxrd
  SEQ t_dmfc0_count, p_count, p_zxrd

; MTC0 Status: as w_status.  IRIX's locks write it four times for a lock and its release, and change IE
; and IM alone: then only int_req follows from it, and with nothing pending that is 0 (2026-12-20; until
; then every one called k_status_changed and ended its block, and one in JR's delay slot, as
; mutex_spinunlock has it, kept the return off the host's return stack: a seventh of the kernel's time
; in stat()).  Any other bit, or an interrupt that is pending and not masked: its device stub,
; t_dev_status, calls k_status_changed (the mode, the D-TLB probe, the window, int_req) and is back in
; the block if the mode is the same.  If not, the next instruction's fetch may fault, or find another
; page; and an interrupt it enables (or a stop) is taken before that instruction.  So then the block
; stops after it, as after a device store.
TBEG t_mtc0_status
  mov eax, [rdi + PB]
  FIELD K_RT, 1
  mov ecx, [rbp + STATUS_OFF]
  xor eax, ecx
  and eax, [rbp + r4k_t.c0w + 8*R4K_C0_STATUS]    ; the bits that change
  xor ecx, eax
  mov [rbp + STATUS_OFF], rcx
  test eax, ~(R4K_SR_IE | R4K_SR_IM) & 0xffffffff
  JD nz
  mov edx, [rbp + r4k_t.cp0 + 8*R4K_C0_CAUSE]
  and edx, ecx
  test edx, R4K_SR_IM
  JD nz
  mov byte [C(int_req)], 0
TEND t_mtc0_status
; The R3000's: what changes more than IEc, the mask, the older pairs of the stack and the CU bits, and what
; enables an interrupt that is pending, is the interpreter's, and nothing is written before it: the
; instruction after an MTC0 isn't interrupted by it (r3kcore.inc 3).
TBEG t_mtc0_status3k
  mov eax, [rdi + PB]
  FIELD K_RT, 1
  mov ecx, [rbp + STATUS_OFF]
  test eax, R3C_SR_PE                             ; (a 1 clears it)
  JX ne
  xor eax, ecx
  and eax, R3C_SR_WMASK & ~R3C_SR_PE              ; the bits that change
  test eax, ~(R3C_SR_IEC | (R3C_SR_STACK & ~3) | R4K_SR_IM | R4K_SR_CU0 | R4K_SR_CU1 | R4K_SR_CU2 | R4K_SR_CU3) & 0xffffffff
  JX ne
  xor ecx, eax
  mov edx, [rbp + r4k_t.cp0 + 8*R4K_C0_CAUSE]
  and edx, ecx
  test edx, R4K_SR_IM
  jz .none
  test cl, R3C_SR_IEC
  JX ne
.none:
  mov [rbp + STATUS_OFF], rcx
  mov byte [C(int_req)], 0
TEND t_mtc0_status3k
; RFE in a jump's delay slot (.rec_rfe), where kernels have it: the stack popped, the mode set; the block ends
; there, and an interrupt that is due now is taken at the target (r14 = 0: the next block's check).
TBEG t_rfe
  mov eax, [rbp + STATUS_OFF]
  mov ecx, eax
  and eax, ~(R3C_SR_STACK >> 2)
  shr ecx, 2
  and ecx, R3C_SR_STACK >> 2
  or eax, ecx
  mov [rbp + STATUS_OFF], eax
  HCALL H_STATUS
  cmp byte [C(int_req)], 0
  je .nochk
  xor r14d, r14d
.nochk:
TEND t_rfe
TBEG t_dev_status                                 ; eax = the bits that changed
  mov r8d, [C(kernel)]                            ; (the mode's four bytes)
  mov r9d, eax
  HCALL H_STATUS
  xor r8d, [C(kernel)]
  and r9d, PH
  FIELD K_DSM
  or r8d, r9d
  movzx eax, byte [C(int_req)]
  or al, [C(stopreq)]
  or eax, r8d
  jnz .stop
  db 0xE9                                         ; (jmp rel32) on in the block
  dd 0
  FIELD K_BACK
.stop:                                            ; (t_dev_stop follows)
TEND t_dev_status

TBEG t_mtc0_entryhi                               ; an ASID change: k_status_changed
  MTC0_RT rdx
  and rdx, [rbp + r4k_t.c0w + 8*R4K_C0_ENTRYHI]
  mov rax, [rbp + r4k_t.cp0 + 8*R4K_C0_ENTRYHI]
  mov [rbp + r4k_t.cp0 + 8*R4K_C0_ENTRYHI], rdx
  xor eax, edx
  test eax, [KC(asid)]
  je .same
  HCALL H_STATUS
  or r12, -1                                      ; (TR: another ASID, another address space)
.same:
TEND t_mtc0_entryhi

; ERET (C_TERM: it ends the block itself): as h_eret, then on at the new pc through k_fetch with
; r14 = 0, so that the check (an interrupt it enables) comes before the instruction there.
TBEG t_eret
  mov dword [C(llbit)], 0
  test dword [rbp + STATUS_OFF], R4K_SR_ERL
  jz .exl
  mov r13, [rbp + r4k_t.cp0 + 8*R4K_C0_ERROREPC]
  and dword [rbp + STATUS_OFF], ~R4K_SR_ERL
  jmp .go
.exl:
  mov r13, [rbp + r4k_t.cp0 + 8*R4K_C0_EPC]
  and dword [rbp + STATUS_OFF], ~R4K_SR_EXL
.go:
  HCALL H_STATUS
  add r15, PB
  FIELD K_ACC1, 1
  xor ebx, ebx
  cmp byte [C(int_req)], 0                        ; an interrupt it enables: the check first
  je .nochk                                       ; (2026-11-16: only then - r14 = 0 sent the
  xor r14d, r14d                                  ; next block's entry through the loop's check
.nochk:                                           ; after every ERET)
  HJMP H_FETCH
TEND t_eret

; ── ends and exits ──────────────────────────────────────────────────────────────────────────────
;
; Where a block goes on (2026-11-15: chained ends; 2026-12-19: ways).  An end whose next pc is known
; when the block is made - on in sequence, a conditional branch's target and what follows it - is a
; plain jump, jmp or jcc, whose rel32 kj_compile lists as a way (.way: the jump and where it goes, as
; an offset from the page's start) and sets last (.links):
;   - in the page, a block there already, or this one: straight to it;
;   - in the page, no block yet: to its link stub (t_link), and kj_link points the jump at the block
;     the first time it finds one.  The same physical page whatever va maps it, so no translation is
;     needed, and r13, the page, stays;
;   - another page: to a stub that looks the pc up (t_go).
; When a page's blocks die (kj_kill_page) their entries become a jump to k_fetch, so a jump made
; earlier never runs dead code.  (Until 2026-12-19 a chained end set r12 to the block's record and
; moved r13, the block's first pc then, on to it: about 20 bytes more for each way.)
;
; The end of a conditional branch: t_acc, a compare (t_c*), jcc to where it goes when taken, and then
; what follows the delay slot: the block goes straight on there (kj_compile .ext), or jmp.  When the
; delay slot's instruction may stand there (kj_slok) the branch is in a short form (kj_fbr):
;   1  the slot writes nothing the branch compares: the branch has no code of its own, the compare is
;      made here, after the slot;
;   2  it does: the compare before the slot, the condition in r10b (which the slot's code keeps);
;   3  a likely branch: the compare before the slot, and a jump past it to the skip stub if not taken.
; In the delay slot rbx is 0 then; a stub that leaves the block from there, or asks kj_dmiss, has the
; branch's ordinary template first, which sets rbx and ds_target (kj_compile .sstate: nothing it looks
; at has changed).  The ordinary form (0, every other slot) sets them before the slot, and compares rbx
; here (t_cb).
%macro CHAIN 0                                    ; a template's jump to K_NEXT, as a way
  db 0xE9
  dd 0
  FIELD K_LINK
%endmacro

; LPAD n (KJ_MT): NOPs, so that the rel32 that starts n bytes on is inside an aligned quadword: one
; store that a thread running the jump sees whole.  kj_put places the template as it lies here, mod
; 8 (K_ALIGN).
%macro LPAD 1
%if KJ_MT
%%p equ ($ - $$) + %1
  times ((((%%p & 7) + 3) >> 3) * (8 - (%%p & 7))) nop
  FIELD K_ALIGN, 0
%endif
%endmacro

TBEG t_acc                                        ; the instructions since the last of these
  add r15, PB
  FIELD K_ACC, 1
TEND t_acc

; the compares of a conditional branch (kj_brf: the condition when taken)
TBEG t_cs                                         ; rs with 0
  cmp qword [rdi + PB], 0
  FIELD K_RS, 1, 1
TEND t_cs
TBEG t_ct                                         ; rt with 0
  cmp qword [rdi + PB], 0
  FIELD K_RT, 1, 1
TEND t_ct
; FCC: ZF = 0 when the instruction's condition is set
%macro FCC 0
  cmp byte [rbp + PH], 0
  FIELD K_CCD, 4, 1
%endmacro

TBEG t_cf                                         ; FCR31.C: not zero when set
  FCC
TEND t_cf
TBEG t_cr                                         ; r10b (form 2): not zero when taken
  test r10b, r10b
TEND t_cr
TBEG t_cb                                         ; rbx (form 0): equal when taken; rbx = 0
  cmp ebx, R4K_DS_TAKEN
  mov ebx, 0                                      ; (keeps the flags)
TEND t_cb

TBEG t_nop
  nop
TEND t_nop
TBEG t_ebx0
  xor ebx, ebx
TEND t_ebx0
  SEQ t_btaken, p_bt, p_tk                        ; a likely branch's state in its slot: taken
TBEG t_lnk                                        ; JAL, JALR in the short form: the link
  lea rax, [r13 + PH]
  FIELD K_OFF8
  mov [rdi + PB], rax
  FIELD K_RD, 1
TEND t_lnk

TBEG t_link                                       ; a way's jump, until kj_link sets it
  mov rax, 0x7FFF00007FFF0000
  FIELD K_REC, 8                                  ; (the jump's rel32)
  mov r12, 0x7FFF00007FFF0000
  FIELD K_TREC1, 8                                ; (the record it goes to)
  add r13, PH
  FIELD K_NEXT
  HJMP H_LINK
TEND t_link

TBEG p_gonext                                     ; a way to another page
  add r13, PH
  FIELD K_NEXT
  mov eax, r13d
  and eax, 0xffc
  and r13, -4096 | 3
TEND p_gonext
  SEQ t_go, p_gonext, {p_gos, 1}, p_gocold

; A jump's end: t_acc, then where it goes in rcx (not for JAL and J, whose target is known), then one
; of the ends below.
TBEG t_tgt_rs                                     ; the short form: JR's and JALR's register, after
  mov rcx, [rdi + PB]                             ; the slot
  FIELD K_RS, 1
TEND t_tgt_rs
TBEG t_tgt_ds                                     ; the ordinary one
  mov rcx, [C(ds_target)]
  xor ebx, ebx
TEND t_tgt_ds

TBEG p_tojr                                       ; JR
  mov r13, rcx
TEND p_tojr
  SEQ t_end_jmp, p_tojr, {p_go, 0}, {p_gos, 0}, OTHER, p_gocold

; ── calls and returns on the host's return stack (2026-11-25) ──────────────────────────────────
; A return (JR $ra) went through GO to one indirect jump per return site, which the host predicts
; from where that site went before: a function called from several places mispredicted its
; returns (with the lookup, 3-7% of the SPEC load's integer benchmarks, and the samples at the
; blocks they land on).  So a call's end (JAL, JALR) pushes its page and calls the callee - the
; host's return stack now holds the continuation after the call - and a return's end (t_end_ret)
; takes it with RET when there is one, with the pc it returns to in rcx.  The continuation checks
; that the return went where the call would come back to (its page + K_NEXT): then on to the block
; after the call's delay slot (a way); else GO at wherever it went (longjmp, a context switch, a
; return the interpreter made: the stack's levels then pair with the wrong returns, which only
; costs the prediction).  The host stack's discipline (r4k_t.rs_*): each level is 16 bytes (the
; page, the return address), so it stays aligned for the helpers' calls; at most R4K_RS_MAX levels
; (rs_min: past it a call's end is a plain GO); a RET only above rs_floor (a level pushed since the
; run began, or since k_flush_pages - a flush frees the code the older continuations are in); and
; the run's end (k_exit) puts rsp back to rs_frame.
%macro CALL_BACK 0                                ; the callee has returned, to rcx
%$back:
  pop r13
  lea rax, [r13 + PH]
  FIELD K_NEXT
  cmp rax, rcx
  XJ ne, %$miss                                   ; (not this call's return)
  LPAD 1
  CHAIN
%endmacro
%macro T_ENDS 1                                   ; a macro M_piece: both its forms (KJ_MT), one
                                                  ; behind the other
  TBEG %1
  M_%1
  TEND %1
%define KJ_MT 0
  TBEG %1_st
  M_%1
  TEND %1_st
%define KJ_MT 1
%endmacro
%macro M_p_call 0                                 ; JALR: the callee's pc in rcx
  cmp rsp, [C(rs_min)]
  XJ be, %$deep                                   ; (too deep: a plain jump)
  push r13
  mov r13, rcx
  call %$go
  CALL_BACK
%$go:
  COLD
%$miss:                                           ; GO where it went (the levels under this one are
  mov [C(rs_floor)], rsp                          ; out of step too: no RET to them, or each would
%$deep:                                           ; miss)
  mov r13, rcx
  XJ mp, %$go
%endmacro
  T_ENDS p_call
  SEQ t_end_call, p_call, {p_go, 0}, {p_gos, 0}, OTHER, p_gocold
  SEQ t_end_call_st, p_call_st, {p_go, 0}, {p_gos, 0}, OTHER, p_gocold
TBEG p_ret                                        ; JR $ra: RET if a call's end pushed a level
  cmp rsp, [C(rs_floor)]
  XJ ae, .go
  ret
  COLD
.go:
  mov r13, rcx
TEND p_ret
  SEQ t_end_ret, p_ret, OTHER, {p_go, 1}, {p_gos, 1}, p_gocold

; -- a JAL's direct call (2026-11-25) -------------------------------------------------------------
; A JAL's target is known when its block is made, and so is the data translation cache slot its
; page translates through ((target >> 12) mod N) and its word in the page.  So its call's end
; (t_end_calld) goes straight to the callee's block when that slot holds the target's key and the
; decoded page (dtlb_rec) it was linked with: kj_clink points the jump at the block and notes the
; records the first time (or when the slot has another page's records: a remapped page, another
; program's), and anything else - another key, no records, no block - takes GO.  A killed block's
; entry is a jump to k_fetch, so a link made earlier never runs dead code.  The window isn't set: it
; stays what it was, valid for its own page.  GO's way through the slot, the window's four stores and
; the indirect jump were half of a call's end.  J goes the same way, without a level (t_end_j).
; (2026-12-17) The records it compares are a quadword among the loads' cells (K_QCELL), not the
; jump's own immediate: under threads each of the two is patched by one store (kj_clink), and the
; jump goes to the link again until it is set, should a CPU see the records before it.  With one
; thread (KJ_MT 0, 2026-12-18) they are the immediate.
%macro DIRECT 1                                   ; call / jmp
  and r13, -0x10000000                            ; (the delay slot's 256 MiB region)
  or r13, PH
  FIELD K_JPAGE
  mov rcx, r13
  or rcx, [C(dprobe)]
  cmp rcx, [rbp + PH]                             ; the slot's key
  FIELD K_JKEY
  XJ ne, %$far
  mov rcx, [rbp + PH]                             ; its records
  FIELD K_JREC
%if KJ_MT
  db 0x48, 0x3B, 0x0D                             ; cmp rcx, [rip + the cell] (the records linked
  dd 0                                            ; with, 1: none)
  FIELD K_QCELL
%else
  mov rax, strict qword 1                         ; (the same, the immediate)
%$rec:
  cmp rcx, rax
%endif
  XJ ne, %$link
  LPAD 1
%ifidn %1, call
  db 0xE8
%else
  db 0xE9
%endif
%$rel:                                            ; to the callee's block (kj_clink); till then to
  dd %$link1 - %$t                                ; %$link1
  FIELD K_XJ
%endmacro
%macro DIRECT_COLD 1
%$link:
%ifidn %1, call
  call %$link1
  XJ mp, %$back
%endif
%$link1:
  test rcx, rcx
  jz %$far1
  lea r12, [rcx + PH]                             ; (the callee's record)
  FIELD K_JTOFF
  XLEA rax, %$rel
%if KJ_MT
  db 0x48, 0x8D, 0x15                             ; lea rdx, [rip + the cell]
  dd 0
  FIELD K_QCELL
%else
  XLEA rdx, %$rec - 8                             ; (the immediate)
%endif
  HJMP H_CLINK
%$far:
%ifidn %1, call
  call %$far1
  XJ mp, %$back
%endif
%$far1:
  or r13, PH
  FIELD K_JTO
%$go:                                             ; (GO: the row's)
%endmacro
%macro M_p_calld 0
  cmp rsp, [C(rs_min)]
  XJ be, %$deep
  push r13
  DIRECT call
  CALL_BACK
  COLD
%$miss:                                           ; (as t_end_call's)
  mov [C(rs_floor)], rsp
  mov r13, rcx
  jmp %$go
%$deep:
  and r13, -0x10000000
  or r13, PH
  FIELD K_JPAGE
  jmp %$far1
  DIRECT_COLD call
%endmacro
%macro M_p_j 0                                    ; J: no level
  DIRECT jmp
  COLD
  DIRECT_COLD jmp
%endmacro
; The kernel's own calls (2026-12-19): from kseg0 to kseg0, when the block was made there.  The page
; needs no look at a translation and the target's block none at the records: a link made once is right
; while the block lives (kj_klink).  At another address of the page (K_KPAGE: not where it was made) GO.
%macro M_p_callk 0
  cmp r13, PH
  FIELD K_KPAGE
  XJ ne, %$deep
  cmp rsp, [C(rs_min)]
  XJ be, %$deep
  push r13
  db 0x49, 0xC7, 0xC5                             ; mov r13, imm32, sign-extended: the target's
  dd PH                                           ; page
  FIELD K_KTGT
  LPAD 1
  db 0xE8
%$rel:                                            ; to the callee's block (kj_klink)
  dd %$link1 - %$t
  FIELD K_XJ
  CALL_BACK
  COLD
%$miss:
  mov [C(rs_floor)], rsp
  mov r13, rcx
  jmp %$go
%$link1:
  or r13, PH
  FIELD K_JTO
  XLEA rax, %$rel
  HJMP H_KLINK
%$deep:
  and r13, -0x10000000
  or r13, PH
  FIELD K_JPAGE
  or r13, PH
  FIELD K_JTO
%$go:                                             ; (GO: the row's)
%endmacro
%macro T_ENDC 1                                   ; the ends whose GO is all in the cold part
  T_ENDS p_%1
  SEQ t_end_%1, p_%1, OTHER, {p_go, 1}, {p_gos, 1}, p_gocold
  SEQ t_end_%1_st, p_%1_st, OTHER, {p_go, 1}, {p_gos, 1}, p_gocold
%endmacro
  T_ENDC calld
  T_ENDC j
  T_ENDC callk

TBEG t_stub                                       ; leave the instruction to the loop (kj_exit)
  add r15, PB
  FIELD K_ACC, 1
  add r13, PH
  FIELD K_OFF
  mov r12, 0x7FFF00007FFF0000
  FIELD K_REC, 8
  HJMP H_EXIT
TEND t_stub

; t_miss (2026-11-15): a load or store's data translation cache miss (JM).  kj_dmiss looks the
; address up in the TLB, does a refill there and then if the system's hook can (IRIX's handler),
; and fills the cache: the instruction runs again from its start (nothing has changed yet; r15
; may have moved on by the refill's cycles).  Anything else - an exception to raise, a refill
; left to the vector - is the interpreter's: the instruction's exit stub.  In: r8 = va.  t_miss_back
; follows it, with what a short branch's slot needs between them (kj_compile .mstub).
TBEG t_miss
  mov edx, PH
  FIELD K_MACC
  mov r9d, PH
  FIELD K_OFF
  mov r10d, PH
  FIELD K_ACC
  mov eax, PH
  FIELD K_NB
  HCALL H_DMISS
  JX b                                            ; (CF: the interpreter)
  or r12, -1                                      ; (TR: a refill may have taken its page's entry)
TEND t_miss
TBEG t_miss_back
  db 0xE9                                         ; (jmp rel32) the instruction again
  dd 0
  FIELD K_START
TEND t_miss_back

; t_dev_b / t_dev_h / t_dev_w / t_dev_d / t_dev_x: a store's device stub (the header's "Device
; stores"), after the block with the exit stubs.  In: rax = rt (t_dev_x, SDC1's: xmm1 = ft, its words
; swapped as for RAM), r8 = va, rcx = pa.  The data in its host lanes and the byte enables as r4k.asm's
; h_sb / h_sh / k_sw_pa; kj_bus_write sends it at now = r15 + K_ACC1 with the store's pc (a doubleword:
; kj_bus_write2).  Then back into the block, or, at the template's end, t_dev_stop: stop after the
; store, with r15, r13 and r12 as an exit stub's, the store counted (kj_after runs the loop on from the
; next one).  A word's or a doubleword's begins with POST: one for the system's posted window (r4k.inc
; 12) goes into post_data, and back into the block.

; POST kind (W, D: the store's value in rax): to the posted window, or on below.  Clobbers rcx only when
; it has posted, else r9.
%macro POST 1
  mov r9, rcx
  btr r9, R4K_PA_BUS_BIT
  sub r9, [C(post_pa)]
  cmp r9, R4K_POST_SPAN
  jae %%no
  mov r8d, [C(post_n)]
  mov [rbp + r8*8 + r4k_t.post_data], r9d
%ifidn %1, W
  mov [rbp + r8*8 + r4k_t.post_data + 4], eax
  inc r8d
%else
  rorx rcx, rax, 32
  mov [rbp + r8*8 + r4k_t.post_data + 4], ecx
  add r9d, 4
  mov [rbp + r8*8 + r4k_t.post_data + 8], r9d
  mov [rbp + r8*8 + r4k_t.post_data + 12], eax
  add r8d, 2
%endif
  mov [C(post_n)], r8d
  and r9d, [C(post_mask)]
  cmp r9d, [C(post_key)]
  je %%give
  cmp r8d, [C(post_max)]
  jae %%give
  db 0xE9                                         ; (jmp rel32) on in the block
  dd 0
  FIELD K_BACK
%%give:
  HCALL H_POST
  db 0xE9
  dd 0
  FIELD K_BACK
%%no:
%endmacro

TBEG p_dvb                                        ; byte k: host lane 3 - k
  mov edx, ecx
  and edx, 3
  xor edx, 3
  movzx eax, al                                   ; (K_MZB: not on the R3000)
  FIELD K_MZB, 1, 1
  mov r9d, 1
  shlx r9d, r9d, edx
  shl edx, 3
  shlx edx, eax, edx
TEND p_dvb
TBEG p_dvh                                        ; halfword k: host lanes 2 - k, 3 - k
  mov edx, ecx
  and edx, 2
  xor edx, 2
  movzx eax, ax
  FIELD K_MZH, 1, 1
  mov r9d, 3
  shlx r9d, r9d, edx
  shl edx, 3
  shlx edx, eax, edx
TEND p_dvh
TBEG p_dvw
  POST W
  mov edx, eax
  mov r9d, 15
TEND p_dvw
TBEG p_dvx
  vmovq rax, xmm1
  rorx rax, rax, 32
TEND p_dvx
TBEG p_dvd
  POST D
  mov rdx, rax
TEND p_dvd
%macro T_DVE 1                                    ; the helper
  lea r8, [r13 + PH]
  FIELD K_OFF
  lea rax, [r15 + PB]
  FIELD K_ACC1, 1
  HCALL %1                                        ; CF: stop after the store
  jc %$stop
  db 0xE9                                         ; (jmp rel32) on in the block
  dd 0
  FIELD K_BACK
%$stop:
%endmacro
TBEG p_dve1
  and rcx, ~3
  T_DVE H_BUSW
TEND p_dve1
TBEG p_dve2
  T_DVE H_BUSD
TEND p_dve2
  SEQ t_dev_b, p_dvb, p_dve1
  SEQ t_dev_h, p_dvh, p_dve1
  SEQ t_dev_w, p_dvw, p_dve1
  SEQ t_dev_d, p_dvd, p_dve2
  SEQ t_dev_x, p_dvx, p_dvd, p_dve2
TBEG t_dev_stop
  add r15, PB
  FIELD K_ACC1, 1
  add r13, PH
  FIELD K_OFF
  mov r12, 0x7FFF00007FFF0000
  FIELD K_REC, 8
  HJMP H_AFTER
TEND t_dev_stop

T_ACC_LEN    equ t_acc_end - t_acc

; ── what each operation id becomes ──────────────────────────────────────────────────────────────
; Classes: C_NO can't be translated (the block ends there: the loop runs it); C_NOP no code;
; C_PURE no code when its destination is the sink (nothing else can happen: no exception, no
; check); C_PLAIN its template; C_BR / C_JMP a conditional branch / a jump: its template, then the
; delay slot (which must be one of the above but C_NO), then the end.  r4k_jit fills kj_ops and
; kj_cls from this list (unlisted ids are C_NO); MFC0, DMFC0, MTC0, DMTC0 and STALE are decided
; per record (kj_compile .rec).
C_NO         equ 0
C_NOP        equ 1
C_PURE       equ 2
C_PLAIN      equ 3
C_BR         equ 4
C_JMP        equ 5
C_TERM       equ 6      ; its template, which leaves the block itself (ERET)
; kj_ops: by operation, a word: its template (0: none, or .rec decides), its class from bit 10 on,
; and which other forms stand behind that template: KJ_TR those for the block's TR base (t_X_t,
; t_X_ts), KJ_IB the one with an immediate of a byte (t_X_i).
KJ_TR        equ 1
KJ_IB        equ 2
; kj_attr: by operation, a byte: bits 2:0 the bits that misalign its address (K_MASK), and
AT_S1        equ 0x08   ; it may be in the delay slot of a branch in a short form,
AT_S2        equ 0x18   ; ... in form 2 too, whose condition is in r10b meanwhile
AT_IV        equ 0x20   ; it is MIPS IV's (.isa)
AT_64        equ 0x40   ; a 64-bit one
AT_ST        equ 0x80   ; a store (t_wmark before a block's first)

%macro KJ 3-5 0, 0                                ; operation, class, template (0: none), KJ_*, AT_*
%assign KJ_I R4K_OP_%1
%ifidn %3, 0
  %xdefine KJ_OP%[KJ_I] (%2 << 10)
%else
  %xdefine KJ_OP%[KJ_I] (%3_d | %2 << 10 | %4 << 13)
%endif
  %xdefine KJ_AT%[KJ_I] (%5)
%endmacro
  KJ SLL,     C_PURE,  t_sll,     0, AT_S2
  KJ SRL,     C_PURE,  t_srl,     0, AT_S2
  KJ SRA,     C_PURE,  t_sra,     0, AT_S2
  KJ SLLV,    C_PURE,  t_sllv,    0, AT_S2
  KJ SRLV,    C_PURE,  t_srlv,    0, AT_S2
  KJ SRAV,    C_PURE,  t_srav,    0, AT_S2
  KJ JR,      C_JMP,   t_jr
  KJ JALR,    C_JMP,   t_jalr
  KJ SYNC,    C_PLAIN, t_sync,    0, AT_S1
  KJ MFHI,    C_PURE,  t_mfhi,    0, AT_S2
  KJ MTHI,    C_PLAIN, t_mthi,    0, AT_S1
  KJ MFLO,    C_PURE,  t_mflo,    0, AT_S2
  KJ MTLO,    C_PLAIN, t_mtlo,    0, AT_S1
  KJ DSLLV,   C_PLAIN, t_dsllv,   0, AT_64 | AT_S2
  KJ DSRLV,   C_PLAIN, t_dsrlv,   0, AT_64 | AT_S2
  KJ DSRAV,   C_PLAIN, t_dsrav,   0, AT_64 | AT_S2
  KJ MULT,    C_PLAIN, t_mult,    0, AT_S1
  KJ MULTU,   C_PLAIN, t_multu,   0, AT_S1
  KJ DIV,     C_PLAIN, t_div,     0, AT_S1
  KJ DIVU,    C_PLAIN, t_divu,    0, AT_S1
  KJ DMULT,   C_PLAIN, t_dmult,   0, AT_64 | AT_S1
  KJ DMULTU,  C_PLAIN, t_dmultu,  0, AT_64 | AT_S1
  KJ DDIV,    C_PLAIN, t_ddiv,    0, AT_64 | AT_S1
  KJ DDIVU,   C_PLAIN, t_ddivu,   0, AT_64 | AT_S1
  KJ ADD,     C_PLAIN, t_add,     0, AT_S2
  KJ ADDU,    C_PURE,  t_addu,    0, AT_S2
  KJ SUB,     C_PLAIN, t_sub,     0, AT_S2
  KJ SUBU,    C_PURE,  t_subu,    0, AT_S2
  KJ AND,     C_PURE,  t_and,     0, AT_S2
  KJ OR,      C_PURE,  t_or,      0, AT_S2
  KJ XOR,     C_PURE,  t_xor,     0, AT_S2
  KJ NOR,     C_PURE,  t_nor,     0, AT_S2
  KJ SLT,     C_PURE,  t_slt,     0, AT_S2
  KJ SLTU,    C_PURE,  t_sltu,    0, AT_S2
  KJ DADD,    C_PLAIN, t_dadd,    0, AT_64 | AT_S2
  KJ DADDU,   C_PLAIN, t_daddu,   0, AT_64 | AT_S2
  KJ DSUB,    C_PLAIN, t_dsub,    0, AT_64 | AT_S2
  KJ DSUBU,   C_PLAIN, t_dsubu,   0, AT_64 | AT_S2
  KJ MOVZ,    C_PURE,  t_movz,    0, AT_IV | AT_S2
  KJ MOVN,    C_PURE,  t_movn,    0, AT_IV | AT_S2
  KJ TGE,     C_PLAIN, t_tge
  KJ TGEU,    C_PLAIN, t_tgeu
  KJ TLT,     C_PLAIN, t_tlt
  KJ TLTU,    C_PLAIN, t_tltu
  KJ TEQ,     C_PLAIN, t_teq
  KJ TNE,     C_PLAIN, t_tne
  KJ DSLL,    C_PLAIN, t_dsll,    0, AT_64 | AT_S2
  KJ DSRL,    C_PLAIN, t_dsrl,    0, AT_64 | AT_S2
  KJ DSRA,    C_PLAIN, t_dsra,    0, AT_64 | AT_S2
  KJ BLTZ,    C_BR,    t_bltz
  KJ BGEZ,    C_BR,    t_bgez
  KJ BLTZL,   C_BR,    t_bltzl
  KJ BGEZL,   C_BR,    t_bgezl
  KJ TGEI,    C_PLAIN, t_tgei
  KJ TGEIU,   C_PLAIN, t_tgeiu
  KJ TLTI,    C_PLAIN, t_tlti
  KJ TLTIU,   C_PLAIN, t_tltiu
  KJ TEQI,    C_PLAIN, t_teqi
  KJ TNEI,    C_PLAIN, t_tnei
  KJ BLTZAL,  C_BR,    t_bltzal
  KJ BGEZAL,  C_BR,    t_bgezal
  KJ BLTZALL, C_BR,    t_bltzall
  KJ BGEZALL, C_BR,    t_bgezall
  KJ J,       C_JMP,   t_j
  KJ JAL,     C_JMP,   t_jal
  KJ BEQ,     C_BR,    t_beq
  KJ BNE,     C_BR,    t_bne
  KJ BLEZ,    C_BR,    t_blez
  KJ BGTZ,    C_BR,    t_bgtz
  KJ BEQL,    C_BR,    t_beql
  KJ BNEL,    C_BR,    t_bnel
  KJ BLEZL,   C_BR,    t_blezl
  KJ BGTZL,   C_BR,    t_bgtzl
  KJ ADDI,    C_PLAIN, t_addi,    0, AT_S2
  KJ ADDIU,   C_PURE,  t_addiu,   KJ_IB, AT_S2
  KJ SLTI,    C_PURE,  t_slti,    KJ_IB, AT_S2
  KJ SLTIU,   C_PURE,  t_sltiu,   KJ_IB, AT_S2
  KJ ANDI,    C_PURE,  t_andi,    KJ_IB, AT_S2
  KJ ORI,     C_PURE,  t_ori,     KJ_IB, AT_S2
  KJ XORI,    C_PURE,  t_xori,    KJ_IB, AT_S2
  KJ LUI,     C_PURE,  t_lui,     0, AT_S2
  KJ DADDI,   C_PLAIN, t_daddi,   0, AT_64 | AT_S2
  KJ DADDIU,  C_PLAIN, t_daddiu,  KJ_IB, AT_64 | AT_S2
  KJ LB,      C_PLAIN, t_lb,      KJ_TR, AT_S2
  KJ LH,      C_PLAIN, t_lh,      KJ_TR, 1 | AT_S2
  KJ LWL,     C_PLAIN, t_lwl,     KJ_TR, AT_S2
  KJ LW,      C_PLAIN, t_lw,      KJ_TR, 3 | AT_S2
  KJ LBU,     C_PLAIN, t_lbu,     KJ_TR, AT_S2
  KJ LHU,     C_PLAIN, t_lhu,     KJ_TR, 1 | AT_S2
  KJ LWR,     C_PLAIN, t_lwr,     KJ_TR, AT_S2
  KJ LWU,     C_PLAIN, t_lwu,     KJ_TR, AT_64 | 3 | AT_S2
  KJ LDL,     C_PLAIN, t_ldl,     0, AT_64 | AT_S2
  KJ LDR,     C_PLAIN, t_ldr,     0, AT_64 | AT_S2
  KJ LD,      C_PLAIN, t_ld,      KJ_TR, AT_64 | 7 | AT_S2
  KJ LL,      C_PLAIN, t_ll,      0, 3
  KJ LLD,     C_PLAIN, t_lld,     0, AT_64 | 7
  KJ SB,      C_PLAIN, t_sb,      KJ_TR, AT_ST | AT_S1
  KJ SH,      C_PLAIN, t_sh,      KJ_TR, AT_ST | 1 | AT_S1
  KJ SWL,     C_PLAIN, t_swl,     0, AT_ST | AT_S1
  KJ SW,      C_PLAIN, t_sw,      KJ_TR, AT_ST | 3 | AT_S1
  KJ SWR,     C_PLAIN, t_swr,     0, AT_ST | AT_S1
  KJ SDL,     C_PLAIN, t_sdl,     0, AT_64 | AT_ST | AT_S1
  KJ SDR,     C_PLAIN, t_sdr,     0, AT_64 | AT_ST | AT_S1
  KJ SD,      C_PLAIN, t_sd,      KJ_TR, AT_64 | AT_ST | 7 | AT_S1
  KJ SC,      C_PLAIN, t_sc,      0, AT_ST | 3
  KJ SCD,     C_PLAIN, t_scd,     0, AT_64 | AT_ST | 7
  KJ CACHE,   C_PLAIN, 0
  KJ PREF,    C_NOP,   0,         0, AT_IV | AT_S2
  KJ MFC0,    C_PLAIN, 0
  KJ DMFC0,   C_PLAIN, 0,         0, AT_64
  KJ MTC0,    C_PLAIN, 0,         0, AT_S1
  KJ DMTC0,   C_PLAIN, 0,         0, AT_64
  KJ ERET,    C_TERM,  t_eret,    0, AT_S1
  KJ MFC1,    C_PLAIN, t_mfc1,    0, AT_S2
  KJ DMFC1,   C_PLAIN, t_dmfc1,   0, AT_64 | AT_S2
  KJ MTC1,    C_PLAIN, t_mtc1,    0, AT_S1
  KJ DMTC1,   C_PLAIN, t_dmtc1,   0, AT_64 | AT_S1
  KJ BC1F,    C_BR,    t_bc1f
  KJ BC1T,    C_BR,    t_bc1t
  KJ BC1FL,   C_BR,    t_bc1fl
  KJ BC1TL,   C_BR,    t_bc1tl
  KJ FPU,     C_PLAIN, 0,         0, AT_S1
  KJ FPUX,    C_PLAIN, 0,         0, AT_IV | AT_S1
  KJ MOVF,    C_PLAIN, t_movf,    0, AT_IV | AT_S2
  KJ MOVT,    C_PLAIN, t_movt,    0, AT_IV | AT_S2
  KJ PREFX,   C_PLAIN, t_nop,     0, AT_IV
  KJ LWXC1,   C_PLAIN, t_lwxc1,   0, AT_IV | 3 | AT_S1
  KJ LDXC1,   C_PLAIN, t_ldxc1,   0, AT_IV | 7 | AT_S1
  KJ SWXC1,   C_PLAIN, t_swxc1,   0, AT_IV | AT_ST | 3 | AT_S1
  KJ SDXC1,   C_PLAIN, t_sdxc1,   0, AT_IV | AT_ST | 7 | AT_S1
  KJ LWC1,    C_PLAIN, t_lwc1,    KJ_TR, 3 | AT_S1
  KJ LDC1,    C_PLAIN, t_ldc1,    KJ_TR, 7 | AT_S1
  KJ SWC1,    C_PLAIN, t_swc1,    KJ_TR, AT_ST | 3 | AT_S1
  KJ SDC1,    C_PLAIN, t_sdc1,    KJ_TR, AT_ST | 7 | AT_S1

[section .rdata]
align 2
kj_ops:
%assign KJ_I 0
%rep _op
%ifdef KJ_OP%[KJ_I]
  dw KJ_OP%[KJ_I]
%else
  dw C_NO << 10
%endif
%assign KJ_I KJ_I + 1
%endrep
kj_attr:
%assign KJ_I 0
%rep _op
%ifdef KJ_AT%[KJ_I]
  db KJ_AT%[KJ_I]
%else
  db 0
%endif
%assign KJ_I KJ_I + 1
%endrep

; the conditional branches that have short forms: operation, the condition when taken (CC_*), 1: a
; likely one, what it compares: 0 rs with rt, 1 rs with 0, 2 FCR31.C
%macro KJB 4
  db R4K_OP_%1, CC_%2, %3, %4
%endmacro
kj_brf:
  KJB BEQ, e, 0, 0
  KJB BNE, ne, 0, 0
  KJB BLEZ, le, 0, 1
  KJB BGTZ, g, 0, 1
  KJB BLTZ, l, 0, 1
  KJB BGEZ, ge, 0, 1
  KJB BC1F, z, 0, 2
  KJB BC1T, nz, 0, 2
  KJB BEQL, e, 1, 0
  KJB BNEL, ne, 1, 0
  KJB BLEZL, le, 1, 1
  KJB BGTZL, g, 1, 1
  KJB BLTZL, l, 1, 1
  KJB BGEZL, ge, 1, 1
  KJB BC1FL, z, 1, 2
  KJB BC1TL, nz, 1, 2
  dd -1

align 8
kj_nops:                                          ; (2026-12-17) an n-byte NOP at n * 8 (kj_put's
  db 0, 0, 0, 0, 0, 0, 0, 0                       ; K_ALIGN)
  db 0x90, 0, 0, 0, 0, 0, 0, 0
  db 0x66, 0x90, 0, 0, 0, 0, 0, 0
  db 0x0f, 0x1f, 0x00, 0, 0, 0, 0, 0
  db 0x0f, 0x1f, 0x40, 0x00, 0, 0, 0, 0
  db 0x0f, 0x1f, 0x44, 0x00, 0x00, 0, 0, 0
  db 0x66, 0x0f, 0x1f, 0x44, 0x00, 0x00, 0, 0
  db 0x0f, 0x1f, 0x80, 0x00, 0x00, 0x00, 0x00, 0
align 4
kj_own:                                           ; K_FGM to K_MZH: the R4000's
  dd 0x1f << R4K_FCR31_ENABLE_SHIFT
  dd r4k_t.cp0 + 8*R4K_C0_LLADDR
  dd R4K_SR_ERL                                   ; (no probe of the cache while it is set: dprobe)
  dd 0xB6
  dd 0xB7
__SECT__
kj_helpers: ADDRS kj_fetch, kj_exit, k_mark_stale, kj_bus_write, kj_after, kj_late, k_status_changed, kj_link
  ADDRS kj_dmiss, kj_clink, kj_bus_write2, kj_klink, kj_post, ko_miss, ko_exit, ko_remap ; (by H_*)

struc kj_hd                                       ; a template's head (r4k_jit makes them from .kjd)
.at:         resw 1                               ; its bytes, from kjt on
.fld:        resw 1                               ; its fields, from kjd on
.len:        resb 1                               ; how many bytes
.cb:         resb 1                               ; its COLD part, from here to its end (none: its length)
.n:          resb 1                               ; how many fields
.fl:         resb 1                               ; HD_*
endstruc
HD_ALIGN     equ 1                                ; (K_ALIGN)
HD_EA        equ 2                                ; (K_EA)
HD_ARG       equ 4                                ; a number stands beside it in a row
HD_TWO       equ 8                                ; the first of two, one of which kj_alt picks (PAIR)

section .bss
alignb 8
kj_heads:    resb (KJ_N + 1) * kj_hd_size         ; the templates, by number,
kj_seq:      resw KJ_S                            ; and the rows from KJ_SEQ on: where each is, from kjs on
alignb 8
kj_alt:      resq 1                               ; 0, or kj_hd_size: the second of two (.emit)
kj_chk:      resd 1                               ; an FPU operation's operands to check first
                                                  ; (.rec_fpu): bit 0 fs, 1 ft, 2 fr
alignb 8
kj_val:      resd K_COUNT                         ; this instruction's field values
kj_rec:      resq 1                               ; K_REC, and
kj_trec1:    resq 1                               ; K_TREC1 (kj_put .rec)
kj_out:      resq 1                               ; where the next template goes
kj_hot:      resq 1                               ; (the block's end, while the stubs go cold)
kj_htab:     resq 1                               ; the helper table
kj_naddr:    resq 1                               ; t_enter's K_N field
kj_cur:      resd 1                               ; the instruction being emitted (its index)
kj_acc:      resd 1                               ; instructions not yet added to r15
kj_nfix:     resd 1
kj_fix_ptr:  array KJ_MAXFIX * 8                  ; an exit field: dd its place in the JIT's memory, dd
                                                  ; the stub it goes to, an index into kj_stub
kj_sacc:     resd KJ_MAXI                         ; each instruction's stub K_ACC
alignb 8
kj_stub:     resq KJ_MAXI                         ; each instruction's stub,
kj_dstub:    resq KJ_MAXI                         ; its device stub
kj_mstub:    resq KJ_MAXI                         ; and its miss stub
kj_iend:     resq KJ_MAXI                         ; ... where its code ends (K_BACK)
kj_dtmpl:    resd KJ_MAXI                         ; ... and its device stub's template (by its store)
alignb 8
kj_back:     resq 1                               ; K_BACK, for the stub being emitted,
kj_start:    resq 1                               ; K_START, for the miss stub being emitted, and
kj_qcell:    resq 1                               ; K_QCELL, a direct call's records (kj_put .to)
kj_hasx:     resb KJ_MAXI                         ; bit 0: the instruction has an exit (and a
                                                  ; stub); bit 1: a device field (and a stub);
                                                  ; bit 2 / 3: a load's / a store's miss field
                                                  ; (and a miss stub)
kj_nway:     resd 1                               ; the block's ways ("ends and exits") ...
kj_wayo:     resd KJ_MAXI                         ; ... where each goes: an offset from the page's
alignb 8                                          ; start ...
kj_waya:     resq KJ_MAXI                         ; ... and its jump's rel32
kj_entx:     resq 1                               ; the entry check's rel32 (K_ENTX)
kj_skipa:    resq 1                               ; a likely branch's jump when not taken: its rel32
kj_skipn:    resd 1                               ; ... and the instructions to count there
alignb 8
kj_brent:    resq 1                               ; the branch's entry in kj_brf (.brform)
kj_srec:     resq 1                               ; its delay slot's record
kj_sbr:      resq KJ_MAXI                         ; by a delay slot's index: its branch's record ...
kj_sform:    resb KJ_MAXI                         ; ... and form (0: ordinary, or no delay slot)
alignb 4
kj_jcls:     resd 1                               ; the class of the block's last, or of its branch
alignb 8
kj_htab_g:   resq 1                               ; the JIT's memory (kj_kill_page; r4k_jit)
kj_cpu_g:    resq 1                               ; the CPU (kj_kill_page's count; r4k_jit)
kj_ctx_g:    resq 1                               ; the context (ko_retire's)
kj_fpg:      resb 1                               ; 1: the block has its COP1 guard (t_fguard)
kj_user:     resb 1                               ; 1: the block is made in user mode (.rec_p)
kj_fr:       resb 1                               ; the FR the block is made for (Status.FR then)
kj_fbr:      resb 1                               ; the branch's form (.brform)
alignb 8
kj_cell:     resq 1                               ; the instruction's cell (XLLC) ...
kj_cellcur:  resd 1                               ; ... made for the instruction of this index
alignb 8
kj_emrec:    resq 1                               ; the record .emit is emitting (.fstate)
kj_emtn:     resd 1                               ; ... and its template
kj_fgd:      resd 1                               ; FPRs the block knows hold a normal or zero
kj_fgs:      resd 1                               ; double / FGRs a single (.fstate)
kj_x0:       resd 1                               ; what xmm0 holds (.fxkey's key; -1: nothing
kj_x1:       resd 1                               ; known) / will hold after this instruction
kj_trb:      resb 1                               ; the block's TR base register (0xff: none)
kj_x64n:     resb 1                               ; 1: .trpass saw a 64-bit operation (.isa)
kj_x64g:     resb 1                               ; 1: the block's t_x64g is out (.emit)
kj_x4n:      resb 1                               ; (the R10000) the same for MIPS IV: .trpass saw one,
kj_x4g:      resb 1                               ; the block's t_x4g is out
kj_trset:    resb 1                               ; 1: the block's first TR access is out (.rec)
kj_wmk:      resb 1                               ; 1: the block's t_wmark is out (.emit)
kj_fpe:      resb 1                               ; r4k_t.fp_ieee for this block (.rec_fsd, .fstate)
kj_endoff:   resd 1                               ; the block's end: its code's offset (kj_log)
kj_endkind:  resb 1                               ; ... and which end (kj_log: tools/r4kprof.py)
alignb 8
kj_jrec:     resq 1                               ; the branch or jump: its record (op, rs, rt, imm)
kj_trcnt:    resb 32                              ; (.trpass: accesses by base register)
kj_trst:     resd 1                               ; (... a bit each: a store goes through it)
kj_imem:     resb KJ_MAXI                         ; each instruction's kj_mem
alignb 4
kj_ioff:     resd KJ_MAXI                         ; each instruction's code: its offset in the block
                                                  ; (kj_log, for a profiler)

%include "cold.inc"                               ; (sys/: the compiler)
section .text

;
; void r4k_jit(void *ctx rcx, void *mem rdx, u64 bytes r8, u32 hot r9d) - the context's blocks go
; in mem (executable); its CPU starts a block at a pc fetched hot times (0: no JIT).  (r4k.inc 14)
;
r4k_jit:
  lea rax, [rdx + r8]                             ; the arrays (mem.inc), from the end down
  ARRAY_GROUP %[ARRAYS]
  mov r8, rcx
  lea r10, [FIRST_ARRAY]
.array:
  lea r11, [LAST_ARRAY]
  cmp r10, r11
  je .arrays
  mov ecx, [r10 + marray_t.bytes]
  sub rax, rcx
  mov r11d, [r10 + marray_t.ptr]
  mov ecx, r11d
  shr ecx, MARRAY_PTR
  shr rax, cl
  shl rax, cl
  and r11d, (1 << MARRAY_PTR) - 1
  lea rcx, [__ImageBase]
  mov [rcx + r11], rax
  add r10, marray_t_size
  jmp .array
.arrays:
  mov rcx, r8
  sub rax, rdx
  and rax, -4096
  mov r8, rax                                     ; the rest is the blocks'
  mov [rcx + r4k_ctx_t.jit], rdx
  lea r10, [kj_helpers]                           ; the helper table (KJ_HTAB bytes)
  mov r11d, H_COUNT - 1
.help:
  mov rax, [r10 + r11*8]
  mov [rdx + r11*8], rax
  dec r11d
  jns .help
  or qword [ko_dflush], -1                        ; (what they knew was of another memory)
  mov [kj_htab_g], rdx                            ; (kj_kill_page's)
  mov [kj_ctx_g], rcx
  lea rax, [rdx + KJ_DEAD]                        ; a dead block's way on, by the word it starts at:
  xor r10d, r10d                                  ; add r13, the word's offset; jmp [k_fetch's
.dead:                                            ; helper entry]
  mov dword [rax], 0x00C58149
  mov [rax + 3], r10d
  mov word [rax + 7], 0x25FF
  lea r11, [rdx + 8*H_FETCH - 13]
  sub r11, rax
  mov [rax + 9], r11d
  add rax, 16
  add r10d, 4
  cmp r10d, 4096
  jb .dead
  lea rax, [rdx + KJ_HTAB]
  mov [rcx + r4k_ctx_t.jit_free], rax
  mov r10, r8                                     ; the last sixteenth: the loads' and stores'
  shr r10, 4                                      ; cells (XLLC)
  and r10, -64
  mov rax, rdx
  add rax, r8
  sub rax, r10
  mov [rcx + r4k_ctx_t.jit_cell0], rax
  mov [rcx + r4k_ctx_t.jit_cell], rax
  lea r11, [rax - KJ_BLOCK_MAX]                   ; (2026-11-16) the seven sixteenths below: the
  mov [rcx + r4k_ctx_t.jit_cold_end], r11         ; blocks' stubs (exit, device, miss and link:
  imul r10, r10, 7                                ; kj_compile .stubs), apart from the blocks -
  sub rax, r10                                    ; half of what kj_compile wrote was stubs, in
  and rax, -64                                    ; among the blocks' own code
  mov [rcx + r4k_ctx_t.jit_cold0], rax
  mov [rcx + r4k_ctx_t.jit_cold], rax
  sub rax, KJ_BLOCK_MAX
  mov [rcx + r4k_ctx_t.jit_limit], rax
  lea rax, [rdx + r8 - 4 * KJ_MAXI - 64]          ; (and a direct call's, K_QCELL)
  mov [rcx + r4k_ctx_t.jit_cell_end], rax
  mov rax, [rcx + r4k_ctx_t.cpu]
  mov [kj_cpu_g], rax
  test rax, rax
  jz .tables
  mov [rax + r4k_t.jhot], r9d
.tables:
  push rsi
  push rdi
  vmovdqu ymm0, [ko_consts]                       ; (its constants, beside the helper table)
  vmovdqu ymm1, [ko_consts + 32]
  vmovdqu ymm2, [ko_consts + 64]
  vmovdqu [rdx + KJ_CONST], ymm0
  vmovdqu [rdx + KJ_CONST + 32], ymm1
  vmovdqu [rdx + KJ_CONST + 64], ymm2
  vzeroupper
  call ko_init
  lea rsi, [kj_own]                               ; the CPU's own fields
  lea rdi, [kj_val + K_FGM*4]
  mov ecx, K_MZH + 1 - K_FGM
  rep movsd
  mov cl, [k_core]
  test cl, R4K_CORE_R10000                        ; (the address spaces' bits count in any mode; MIPS IV's)
  jz .own1
  mov dword [kj_val + K_LLA*4], r4k_t.regs + 8*R4K_SINK
  mov dword [kj_val + K_DSM*4], R4K_SR_ERL | R4K_SR_KX | R4K_SR_SX | R4K_SR_UX | R4K_SR_XX
.own1:
  test cl, R4K_CORE_R3000
  jz .own2
  mov dword [kj_val + K_FGM*4], 0x1f << R4K_FCR31_ENABLE_SHIFT | 1 << (R4K_FCR31_CAUSE_SHIFT + 5)
  mov byte [kj_val + K_MZB*4], 0x1F
  mov byte [kj_val + K_MZH*4], 0x1F
.own2:
  lea rsi, [kjd]                                  ; kj_heads
  lea rdi, [kj_heads + kj_hd_size]
  xor edx, edx                                    ; (where its bytes are)
  mov r9d, KJ_N
.head:
  mov ax, [rsi]
  add rsi, 2
  movzx ecx, al
  mov [rdi + kj_hd.at], dx
  add edx, ecx
  mov [rdi + kj_hd.len], cl
  mov [rdi + kj_hd.cb], cl
  movzx ecx, ah                                   ; 1: the first of two, and its fields
  shr ecx, 1
  mov [rdi + kj_hd.n], cl
  sbb r8d, r8d
  and r8d, HD_TWO
  lea rax, [kjd]
  sub rax, rsi
  neg eax
  mov [rdi + kj_hd.fld], ax
  xor r10d, r10d                                  ; (the field's place)
.hd_f:
  dec ecx
  js .hd_next
  add r10b, [rsi]
  mov al, [rsi + 1]
  add rsi, 2
  and al, 0x7f
  cmp al, K_CB
  jne .hd_1
  mov [rdi + kj_hd.cb], r10b
.hd_1:
  cmp al, K_ALIGN
  jne .hd_2
  or r8b, HD_ALIGN
.hd_2:
  cmp al, K_EA
  jne .hd_3
  or r8b, HD_EA
.hd_3:
  sub al, K_ARG                                   ; K_ARG, K_VIA, K_GOX
  cmp al, 3
  jae .hd_f
  or r8b, HD_ARG
  jmp .hd_f
.hd_next:
  mov [rdi + kj_hd.fl], r8b
  add rdi, kj_hd_size
  dec r9d
  jnz .head
  lea rsi, [kjs]                                  ; kj_seq
  lea rdi, [kj_seq]
  xor edx, edx
  mov ecx, KJ_S
.seq:
  mov [rdi], dx
  add rdi, 2
  movzx eax, byte [rsi + rdx]
  lea edx, [rdx + rax + 1]
  dec ecx
  jnz .seq
  V4                                              ; (hostcpu.inc: the partial stores without AVX-512)
  V4_ELSE
  mov rax, [kj_seq + 2 * (t_swl3_d - KJ_SEQ)]     ; (four: SWL SWR SDL SDR)
  mov [kj_seq + 2 * (t_swl_d - KJ_SEQ)], rax
  V4_END
  pop rdi
  pop rsi
  ret

;
; kj_kill_page - every block of the decoded page at rax dies: its block table goes back to counts
; of 0 and nothing is covered.  The blocks' code stays where it is until the next flush (a block
; running now goes on), but each one's entry becomes a jump to its word's way on (KJ_DEAD, r4k_jit:
; r13 is the page at a block's entry, and k_fetch wants the pc; rbx is 0): a block that jumps
; there later (kj_link, kj_clink, kj_klink) looks the pc up again instead of running dead code.
; The jump's 5 bytes go in with the entry's next three in one aligned 8-byte store (2026-12-17:
; blocks start 16-aligned): under threads another CPU entering the block sees the first
; instruction whole or the jump whole (r4k.inc 15).  With threads the caller holds the context's
; lock.  Keeps everything but rax.  A device's DMA comes here too (r4k_written): rbp is no CPU then.
; (2026-12-25) And the regions of other pages with words of this one (R4K_PG_DEP) are undone.
;
kj_kill_page:
  push rax
  call kj_kill1
  pop rax
  cmp dword [rax + R4K_PG_DEP], 0
  jne .deps
  ret
.deps:
  push rcx
  push rdx
  push rbx
  mov ecx, [rax + R4K_PG_DEP]
  and dword [rax + R4K_PG_DEP], 0
  mov rdx, [ko_pgd_ptr]
.d:
  mov ebx, ecx
  shl rbx, 4
  mov rax, [rdx + rbx]
  push rcx
  xor ecx, ecx
  call ko_retire
  pop rcx
  mov eax, [ko_dfree]                             ; (the entry is free)
  mov [ko_dfree], ecx
  mov ecx, [rdx + rbx + 8]
  mov [rdx + rbx + 8], eax
  test ecx, ecx
  jnz .d
  pop rbx
  pop rdx
  pop rcx
  ret
kj_kill1:
  push rcx
  push rdx
  push rsi
  push rdi
  push r8
  push r9
  mov rdx, [kj_cpu_g]                             ; (the run's report counts them)
  test rdx, rdx
  jz .count
  inc qword [rdx + r4k_t.stat_kjkill]
.count:
  lea rdi, [rax + R4K_PG_BLK]
  mov rsi, [kj_htab_g]
  add rsi, KJ_DEAD
  lea r8, [kj_interp]
  mov ecx, 1024
.e:
  mov rdx, [rdi]
  cmp rdx, R4K_JCMAX
  jb .clr                                         ; a count
  cmp rdx, r8
  je .clr                                         ; kj_interp
  mov rax, rsi                                    ; jmp rel32, and bytes 5-7 as they were
  sub rax, rdx
  sub rax, 5
  mov eax, eax
  shl rax, 8
  or rax, 0xe9
  mov r9, [rdx]
  shr r9, 40
  shl r9, 40
  or rax, r9
  mov [rdx], rax
.clr:
  and qword [rdi], 0
  add rdi, 8
  add rsi, 16
  dec ecx
  jnz .e
  xor eax, eax                                    ; the cover bitmap (R4K_PG_POST, before it, stays)
  add rdi, R4K_PG_COVER - R4K_PG_POST
  mov ecx, (R4K_PG_BYTES - R4K_PG_COVER) / 8
  rep stosq
  pop r9
  pop r8
  pop rdi
  pop rsi
  pop rdx
  pop rcx
  ret

;
; kj_link - a way's jump, taken for the first time (its link stub, t_link): rax = its rel32, r12 = the
; record it goes to, r13 = that word's pc, rbx = 0, r15 exact.  If that pc has a block now, the jump
; is pointed at it - from then on it goes straight there - and taken; else k_fetch (which counts the
; pc, k_cold).  (2026-11-25: the record from r12, not from the fetch window, which a call's
; continuation - back from a callee in another page - finds on the callee's page: its jump was never
; linked, and every return went through k_fetch_slow.)
;
kj_link:
  mov rdx, [r12 + R4K_REC_BLK]
  cmp rdx, R4K_JCMAX
  jb .fetch
  lea rcx, [kj_interp]
  cmp rdx, rcx
  je .fetch
  and r13, -4096                                  ; (a block's: the page)
  cmp byte [C(mt)], 0                             ; (threads: only a rel32 inside an aligned
  je .patch                                       ; quadword, as LPAD and .pad place it - else
  mov ecx, eax                                    ; taken unlinked)
  and ecx, 7
  cmp ecx, 4
  ja .go
.patch:
  lea rcx, [rax + 4]
  mov r8, rdx
  sub r8, rcx
  mov [rax], r8d
.go:
  jmp rdx
.fetch:
  jmp kj_fetch

;
; kj_klink (2026-12-19) - a call of the kernel's in kseg0 (t_end_callk), not linked yet: rax = its rel32,
; r13 = the target's pc, rbx = 0.  As kj_link, the target's record found here.
;
kj_klink:
  mov ecx, r13d
  and ecx, 0x1fffffff
  shr ecx, 12
  mov rdx, [C(pg_pages)]
  mov rcx, [rdx + rcx*8]
  test rcx, rcx
  jz kj_link.fetch                                ; (not decoded)
  mov edx, r13d
  and edx, 0xffc
  lea r12, [rcx + R4K_PG_REC + rdx*2]
  jmp kj_link

;
; kj_clink (2026-11-25) - a JAL's direct call (DIRECT) found its target's slot with records other
; than those it was linked with (or none linked yet): rax = its jump's rel32, rdx = the quadword
; holding the records it compares, rcx = the slot's records, r12 = the target's record, r13 its
; page, rbx = 0.  If the target has a block, the jump is pointed at it and the records noted - from
; then on the call goes straight there while the slot holds that page - and taken; else k_fetch
; (which counts the pc).  Under threads (2026-12-17, r4k.inc 15) a call is linked once, under the
; context's lock (not waited for: busy, the call goes unlinked), the jump before the records: a CPU
; that sees the records sees the jump, and a jump not yet linked goes to the link again.  Relinked,
; another CPU could take the old jump with the new records.
;
kj_clink:
  mov r8, [r12 + R4K_REC_BLK]
  cmp r8, R4K_JCMAX
  jb .fetch
  lea r9, [kj_interp]
  cmp r8, r9
  je .fetch
  cmp byte [C(mt)], 0
  jne .mt
  mov [rdx], rcx                                  ; (the records)
  lea r9, [rax + 4]
  mov r10, r8
  sub r10, r9
  mov [rax], r10d                                 ; (the jump)
  jmp r8
.fetch:
  sub r12, rcx                                    ; (the word's offset * 2)
  shr r12d, 1
  or r13, r12
  jmp kj_fetch
.mt:
  cmp qword [rdx], 1
  jne .go                                         ; (linked already)
  mov r9, [C(ctx)]
  mov r10d, 1
  xchg r10d, [r9 + r4k_ctx_t.lock]
  test r10d, r10d
  jnz .go                                         ; (busy)
  cmp qword [rdx], 1
  jne .unlock
  mov r10, r8                                     ; (r11 stays: the header)
  sub r10, rax
  sub r10, 4
  mov [rax], r10d                                 ; the jump, then the records
  mov [rdx], rcx
.unlock:
  mov dword [r9 + r4k_ctx_t.lock], 0
.go:
  jmp r8

;
; kj_put - template or row edx (its number) to kj_out, its fields filled from kj_val, kj_rec and the
; like; stub fields are listed for kj_compile to point at the instruction's stub (kj_cur).
;   clobbers rax, rcx, rdx, r8-r11, xmm0
; (2026-11-16) It is copied in two pieces: [0, cb) to kj_out, [cb, len) - its COLD
; part, if it has one - to the memory's cold part.  An offset in it is at rbx + it in the first
; piece, r12 + it in the cold one; rsi + it in the piece the field r11d is in.  The copies go in
; steps of 16 bytes: what they write too much is written over by what follows, or nobody's.
; (2026-12-29) In a row rbp is the next number, to r15.  (To put templates together from pieces
; makes a block 3.7% dearer to translate, and all translation is under 2% of an Onyx's boot.  What a
; block runs is the same: the pieces are only here.)
kj_put:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push rbp
  push r15
  sub edx, KJ_SEQ
  jae .row
  add edx, KJ_SEQ
  call .one
.out:
  pop r15
  pop rbp
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.row:
  lea rax, [kj_seq]
  movzx ebp, word [rax + rdx*2]
  lea rax, [kjs]
  add rbp, rax
  movzx r15d, byte [rbp]                          ; (its length)
  inc rbp
  add r15, rbp
  call .items
  jmp .out
.items:                                           ; the pieces from rbp on
  movzx edx, byte [rbp]
  inc rbp
  test edx, edx
  jz .side
  call .one
  cmp rbp, r15
  jb .items
  ret
.side:                                            ; OTHER: they go on on the other side
  call .swap
  call .items
.swap:
  mov rax, [kj_out]
  mov rcx, [r14 + r4k_ctx_t.jit_cold]             ; (r14: kj_compile's context)
  mov [r14 + r4k_ctx_t.jit_cold], rax
  mov [kj_out], rcx
  ret

.one:                                             ; template edx (in a row its number, if it takes
                                                  ; one, at rbp)
  lea r10, [kj_heads]
  lea r10, [r10 + rdx*kj_hd_size]                 ; r10 = its head
  mov al, [r10 + kj_hd.fl]
  test al, HD_TWO
  jz .o1
  add r10, [kj_alt]
.o1:
  test al, HD_ARG
  jz .o2
  movzx ecx, byte [rbp]
  inc rbp
  mov [kj_val + K_ARG*4], ecx
.o2:
  movzx esi, word [r10 + kj_hd.at]
  lea rcx, [kjt]
  add rsi, rcx
  mov rdi, [kj_out]
  test al, HD_ALIGN | HD_EA
  jnz .first
.placed:
  mov rbx, rdi
  movzx edx, byte [r10 + kj_hd.cb]
  movzx ecx, byte [r10 + kj_hd.len]
  sub ecx, edx
  mov r9, [r14 + r4k_ctx_t.jit_cold]
  mov r12, r9
  sub r12, rdx
  add [r14 + r4k_ctx_t.jit_cold], rcx
  lea r8, [rsi + rdx]
  add rdx, rdi
  mov [kj_out], rdx
.hot:
  vmovdqu xmm0, [rsi]
  vmovdqu [rdi], xmm0
  add rsi, 16
  add rdi, 16
  cmp rdi, rdx
  jb .hot
  test ecx, ecx
  jz .copied
.cold:
  vmovdqu xmm0, [r8]
  vmovdqu [r9], xmm0
  add r8, 16
  add r9, 16
  sub ecx, 16
  ja .cold
.copied:
  mov rsi, rbx
  xor r11d, r11d
  movzx r9d, word [r10 + kj_hd.fld]               ; r9 = its fields, to r13
  lea rax, [kjd]
  add r9, rax
  movzx r13d, byte [r10 + kj_hd.n]
  lea r13, [r9 + r13*2]
.field:
  cmp r9, r13
  je .done
  movzx eax, byte [r9]
  add r11d, eax
  lea rdi, [rsi + r11]                            ; rdi = the field
  movzx ecx, byte [r9 + 1]
  add r9, 2
  btr ecx, 7
  jc .byte
  cmp ecx, K_COUNT
  jae .other
.val:                                             ; kj_val's ecx
  lea rax, [kj_val]
  mov eax, [rax + rcx*4]
  mov [rdi], eax
  jmp .field
.byte:
  lea rax, [kj_val]
  mov eax, [rax + rcx*4]
  mov [rdi], al
  cmp ecx, K_RD                                   ; (a store to the sink, 48 89 /r disp8: no room for
  jne .field                                      ; its place in a byte - a NOP)
  cmp eax, 8*R4K_SINK - KJ_RB
  jne .field
  mov dword [rdi - 3], 0x00401F0F
  jmp .field
.done:
  ret
.other:
  cmp ecx, K_H0
  jae .helper
  lea rdx, [.ways]
  movzx eax, word [rdx + rcx*2 - 2*K_COUNT]
  lea rdx, [kj_put]
  add rax, rdx
  jmp rax
[section .rdata]
.ways:                                            ; by kind, from K_COUNT on
  dw .via - kj_put, .gox - kj_put
  dw .rec - kj_put, .rec - kj_put, .stub - kj_put, .stub - kj_put, .stub - kj_put, .stub - kj_put
  dw .to - kj_put, .to - kj_put, .to - kj_put, .cell - kj_put, .link - kj_put, .entx - kj_put, .n - kj_put
  dw .xj - kj_put, .cb - kj_put, .field - kj_put, .field - kj_put
%if ($ - .ways) / 2 != K_H0 - K_COUNT
  %error "kj_put .ways"
%endif
__SECT__
.via:                                             ; K_VIA: the kind in the row, or for a double the
                                                  ; one behind it
  mov ecx, [kj_val + K_ARG*4]
  cmp byte [kj_alt], 1
  sbb ecx, -1
  jmp .val
.gox:                                             ; K_GOX: p_gocold, and what the jump goes to in
                                                  ; it, is what the
  cmp byte [kj_val + K_ARG*4], 0                  ; cold part has next (1: it follows here, as in .kjt)
  jne .field
  movzx eax, word [r10 + kj_hd.at]
  add eax, [rdi]
  lea eax, [rax + r11 + 4 - (p_gocold - kjt)]
  add rax, [r14 + r4k_ctx_t.jit_cold]
  jmp .near
.rec:                                             ; K_REC, K_TREC1
  lea rdx, [kj_rec]
  mov rax, [rdx + rcx*8 - 8*K_REC]
  mov [rdi], rax
  jmp .field
.stub:                                            ; K_EXIT, K_DEV, K_MISSL, K_MISSS: listed (kj_compile .fix)
  sub ecx, K_EXIT
  lea edx, [rcx*8]
  mov eax, 0x09050201                             ; (kj_hasx's bits; a miss stub goes on to the exit stub)
  shrx eax, eax, edx
  mov edx, [kj_cur]
  lea r8, [kj_hasx]
  or [r8 + rdx], al
  cmp ecx, 3
  adc ecx, -1                                     ; (one table for the two misses)
  imul ecx, ecx, KJ_MAXI
  add ecx, edx
  mov edx, [kj_nfix]
  inc dword [kj_nfix]
  mov r8, [kj_fix_ptr]
  sub rdi, [kj_htab]
  mov [r8 + rdx*8], edi
  mov [r8 + rdx*8 + 4], ecx
  jmp .field
.cell:                                            ; the instruction's cell (its first: a new one,
  mov eax, [kj_cur]                               ; slot 0 to start - any slot is right when its
  cmp eax, [kj_cellcur]                           ; key matches)
  mov [kj_cellcur], eax
  mov rax, [kj_cell]
  je .near
  mov rax, [r14 + r4k_ctx_t.jit_cell]
  and dword [rax], 0
  mov [kj_cell], rax
  add qword [r14 + r4k_ctx_t.jit_cell], 4
  jmp .near
.xj:                                              ; a jump to the other side: its placeholder's offset in the
  mov eax, [rdi]                                  ; template is there
  mov r8, r12
  cmp rsi, r12
  cmove r8, rbx
  add rax, r8
  jmp .near
.helper:
  lea eax, [rcx*8 - 8*K_H0]
  add rax, [kj_htab]
  jmp .near
.to:                                              ; K_BACK, K_START, K_QCELL
  lea rdx, [kj_back]
  mov rax, [rdx + rcx*8 - 8*K_BACK]
.near:                                            ; the rel32 at rdi to rax
  lea rdx, [rdi + 4]
  sub rax, rdx
  mov [rdi], eax
  jmp .field
.link:                                            ; (a way: kj_compile .links)
  mov rax, rdi
  mov edx, [kj_val + K_NEXT*4]
  call kj_way
  jmp .field
.entx:
  mov [kj_entx], rdi
  jmp .field
.n:                                               ; (t_enter's count: filled in at the end)
  mov [kj_naddr], rdi
  jmp .field
.cb:                                              ; COLD
  mov rsi, r12
  jmp .field
.first:                                           ; K_ALIGN, or an EA
  test al, HD_EA
  jnz .ea
  mov ecx, esi                                    ; (2026-12-17) the copy starts where it lies in .kjt, mod
  sub ecx, edi                                    ; 8 - one NOP of the bytes between, which runs
  and ecx, 7
  lea rax, [kj_nops]
  mov rax, [rax + rcx*8]
  mov [rdi], rax
  add rdi, rcx
  jmp .placed
.ea:                                              ; r8 = rs + imm
  mov ecx, [kj_val + K_IMM*4]
  mov eax, [kj_val + K_RS*4]
  cmp eax, -KJ_RB
  je .ea_abs
  shl eax, 24                                     ; mov r8, [rdi + disp8]
  or eax, 0x00478B4C
  stosd
  test ecx, ecx
  jz .placed
  movsx eax, cl
  cmp eax, ecx
  jne .ea_32
  shl ecx, 24                                     ; add r8, imm8
  or ecx, 0x00C08349
  mov [rdi], ecx
  add rdi, 4
  jmp .placed
.ea_32:
  mov dword [rdi], 0x00C08149                     ; add r8, imm32
  jmp .ea_imm
.ea_abs:
  mov dword [rdi], 0x00C0C749                     ; mov r8, imm32 ($zero's base)
.ea_imm:
  mov [rdi + 3], ecx
  add rdi, 7
  jmp .placed

;
; kj_way - the jump whose rel32 is at rax is a way of the block's ("ends and exits"), on at edx, an
; offset from the page's start.  Clobbers rcx, rdx, r8.
;
kj_way:
  mov ecx, [kj_nway]
  lea r8, [kj_waya]
  mov [r8 + rcx*8], rax
  lea r8, [kj_wayo]
  mov [r8 + rcx*4], edx
  inc dword [kj_nway]
  ret

;
; kj_compile - from r4k.asm's k_cold: translate the block at pc r13 (rbp = the CPU, r12 = its
; record in the window's page) and write the pc's block table entry: the block, or kj_interp when
; its first instruction can't be translated.
;   out: CF = 0; CF = 1: the JIT's memory was full and k_flush_pages dropped every decoded page and
;        block (the caller fetches again)
;   keeps rbx, rbp, rsi, rdi, r12-r15; clobbers rax, rcx, rdx, r8-r11
;   (entered with rsp = 8 mod 16)
;
kj_compile:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 64                                     ; ([rsp + 32], [rsp + 40]: a few steps' own)
  mov r14, [C(ctx)]
  cmp dword [r14 + r4k_ctx_t.mt], 0               ; (2026-12-17) threads: under the context's
  je .locked                                      ; lock, and only if no other CPU made it while
.lock:                                            ; this one waited (r4k.inc 15)
  mov eax, 1
  xchg eax, [r14 + r4k_ctx_t.lock]
  test eax, eax
  jz .lock_got
.lock_spin:
  pause
  cmp dword [r14 + r4k_ctx_t.lock], 0
  jne .lock_spin
  jmp .lock
.lock_got:
  mov rax, [r12 + R4K_REC_BLK]
  cmp rax, R4K_JCMAX
  jb .locked
  clc                                             ; (made: the table again)
  jmp .out
.locked:
  mov ebx, r13d
  and ebx, 0xffc
  lea rax, [rbx*2]
  sub r12, rax                                    ; r12 = record 0 of the page
  shr ebx, 2                                      ; ebx = the first word
  mov rax, [r14 + r4k_ctx_t.jit_cell]             ; (the cells full: as the code)
  cmp rax, [r14 + r4k_ctx_t.jit_cell_end]
  ja .full
  mov rax, [r14 + r4k_ctx_t.jit_cold]             ; (the stubs' part full: as the code)
  cmp rax, [r14 + r4k_ctx_t.jit_cold_end]
  ja .full
  mov rax, [r14 + r4k_ctx_t.jit_free]
  cmp rax, [r14 + r4k_ctx_t.jit_limit]
  jbe .room
.full:
  cmp dword [r14 + r4k_ctx_t.mt], 0
  jne .full_mt
  mov rsi, r14                                    ; full: every page and block goes
  call k_flush_pages
  stc
  jmp .out
.full_mt:                                         ; (threads: no flush while other CPUs run from
  mov dword [r14 + r4k_ctx_t.flush_req], 1        ; the blocks - the system's, between runs; the
  lea rax, [kj_interp]                            ; pc runs on the loop till then)
  mov ecx, ebx
  mov [r12 + R4K_REC_BLK + rcx*8], rax
  clc
  jmp .out
.room:
  mov [kj_out], rax
  mov r15, rax                                    ; r15 = the block
  mov rax, [r14 + r4k_ctx_t.jit]
  mov [kj_htab], rax
  xor eax, eax
  mov [kj_nfix], eax
  mov [kj_nway], eax
  mov [kj_skipa], rax
  mov [kj_acc], eax
  mov [kj_cur], eax
  mov [kj_jcls], eax                              ; (no jump yet: .rec_rfe)
  lea rdi, [kj_hasx]
  mov ecx, KJ_MAXI
  rep stosb
  lea rdi, [kj_sform]
  mov ecx, KJ_MAXI
  rep stosb
  cmp byte [rbp + r4k_t.kernel], 0                ; (the mode it is made in: .rec_p)
  sete byte [kj_user]
  mov byte [kj_fpg], 0                            ; (COP1: no guard yet; the FR it is made for)
  and qword [kj_fgd], 0                           ; (nothing known of the FPRs: kj_fgd, kj_fgs,
  or qword [kj_x0], -1                            ; kj_x0, kj_x1)
  mov eax, [rbp + STATUS_OFF]
  and eax, R4K_SR_FR
  setnz byte [kj_fr]
  mov ecx, 0x4011FA                               ; (FSTS, FSTI: a single's store: vmovss and an empty REX
  jz .fs                                          ; prefix; the R10000's with FR = 1: vmovq and REX.W.
  UNLESS_R10K .fs                                 ; K_FSP, K_FSO, K_FSR: a byte each)
  mov ecx, 0x48D6F9
.fs:
  mov [kj_val + K_FSP*4], ecx
  shr ecx, 8
  mov [kj_val + K_FSO*4], ecx
  shr ecx, 8
  mov [kj_val + K_FSR*4], ecx
  or eax, R4K_SR_CU1
  mov [kj_val + K_FRX*4], eax
  and qword [kj_naddr], 0                         ; (soft ends: no count to fill in)
  or dword [kj_cellcur], -1                       ; (no cell yet)
  mov byte [kj_x64g], 0                           ; (no t_x64g yet)
  mov byte [kj_trset], 0                          ; (no TR access yet)
  mov byte [kj_wmk], 0                            ; (no t_wmark yet)
  mov al, [rbp + r4k_t.fp_ieee]                   ; (2026-11-25: unchecked FP operands, .rec_fsd)
  mov [kj_fpe], al
  or dword [kj_endoff], -1                        ; (no end yet: an instruction that ends the
  mov byte [kj_endkind], 0                        ; block itself leaves it so, kj_log)
  mov edx, t_enter_d                              ; its count is filled in at the end
  cmp qword [r14 + r4k_ctx_t.jit_soft], 0
  je .enter
  mov edx, t_enter_soft_d
  cmp dword [r14 + r4k_ctx_t.mt], 0               ; (2026-12-18) one thread: no prefixes (KJ_MT)
  jne .enter
  mov edx, t_enter_soft_st_d
.enter:
  call kj_put
  mov byte [kj_x64n], 0                           ; (.trpass: a 64-bit operation ahead)
  mov word [kj_x4n], 0                            ; (kj_x4n, kj_x4g)
  call .trpass                                    ; kj_trb: the block's TR base register
  cmp byte [kj_x64n], 0                           ; x64ok once for the block (t_x64g)
  je .nox64
  mov edx, t_x64g_d
  call kj_put
  mov byte [kj_x64g], 1
.nox64:
  cmp byte [kj_x4n], 0                            ; (MIPS IV: x4ok once, t_x4g)
  je .nox4
  mov edx, t_x4g_d
  call kj_put
  mov byte [kj_x4g], 1
.nox4:
  mov esi, ebx                                    ; esi = the next word

.next:
  cmp esi, 1024
  jae .end_seq
  mov eax, esi
  sub eax, ebx
  cmp eax, KJ_MAXN
  jae .end_seq
  call .rec                                       ; rax = the record, ecx = class, rdx = template
  cmp ecx, C_NO
  je .end_exit
  cmp ecx, C_BR
  jb .plain
  cmp ecx, C_JMP
  jbe .branch
  call .emit                                      ; C_TERM: the block's last
  inc esi
  jmp .stubs
.plain:
  call .emit
  inc esi
  jmp .next

.branch:                                          ; and its delay slot: in the page, translatable,
  mov [kj_jcls], ecx                              ; not a branch.  Each word's record is read once:
  mov [kj_jrec], rax                              ; another CPU may write the word meanwhile, and a
  lea eax, [rsi + 1]                              ; block must not be made of both instructions
  cmp eax, 1024
  jae .end_exit
  mov al, [kj_trset]                              ; (.rec comes twice for the slot: the block's first
  mov [rsp + 32], al                              ; TR access is still to come the second time)
  inc esi
  call .rec
  dec esi
  mov [kj_srec], rax
  mov al, [rsp + 32]
  mov [kj_trset], al
  cmp ecx, C_NO
  je .end_exit
  cmp ecx, C_BR
  jae .end_exit
  call .brform                                    ; kj_fbr, its form, and kj_brent
  mov rax, [kj_jrec]
  call .rec_have                                  ; (its ordinary template)
  movzx r8d, byte [kj_fbr]
  test r8d, r8d
  jz .br_emit
  cmp dword [kj_jcls], C_JMP
  je .br_jmp
  cmp r8d, 1
  je .br_none
  mov r8, [kj_brent]                              ; forms 2 and 3: the compare first
  call .cmpt
  mov ecx, C_BR
  call .emit
  mov r8, [kj_brent]
  mov cl, [r8 + 1]
  mov rax, [kj_out]
  cmp byte [kj_fbr], 2
  jne .br_likely
  or cl, 0x90                                     ; setcc r10b
  mov word [rax], 0x0F41
  mov [rax + 2], cl
  mov byte [rax + 3], 0xC2
  add rax, 4
  mov [kj_out], rax
  jmp .slot
.br_likely:                                       ; not taken: jcc to the skip stub (.stubs)
  xor cl, 0x81
  mov byte [rax], 0x0F
  mov [rax + 1], cl
  add rax, 2
  mov [kj_skipa], rax
  add rax, 4
  mov [kj_out], rax
  mov eax, [kj_acc]
  mov [kj_skipn], eax
  jmp .slot
.br_none:                                         ; form 1: no code; but BC1F and BC1T want the COP1
  mov r8, [kj_brent]                              ; guard before their slot, if the block has none
  cmp byte [r8 + 3], 2
  jne .br_nop
  cmp byte [kj_fpg], 0
  jne .br_nop
  mov edx, t_nop_d
  jmp .br_emit
.br_jmp:                                          ; a jump: its link, if it has one
  mov edx, t_lnk_d
  cmp al, R4K_OP_JAL
  je .br_emit
  cmp al, R4K_OP_JALR
  je .br_emit
.br_nop:
  mov ecx, C_NOP
.br_emit:
  call .emit

.slot:                                            ; the delay slot
  inc esi
  mov rax, [kj_srec]
  call .rec_have
  mov r8d, esi                                    ; (its stubs: .sstate)
  sub r8d, ebx
  mov r9b, [kj_fbr]
  lea r10, [kj_sform]
  mov [r10 + r8], r9b
  mov r9, [kj_jrec]
  lea r10, [kj_sbr]
  mov [r10 + r8*8], r9
  call .emit
  inc esi
  mov rax, [kj_out]                               ; (where the end starts, for kj_log: 2026-11-25)
  sub rax, r15
  mov [kj_endoff], eax
  mov r11d, esi                                   ; the branch's fields again
  sub r11d, ebx
  sub r11d, 2
  mov rax, [kj_jrec]
  call .setf
  cmp dword [kj_jcls], C_BR
  jne .end_jmp

  ; a conditional branch: where it goes when taken, then what follows its slot (ways)
  mov r8, [kj_brent]
  movzx ecx, byte [kj_fbr]
  mov byte [kj_endkind], 34
  cmp ecx, 3                                      ; likely: taken, if it is here
  je .taken
  mov edx, t_cb_d
  mov byte [rsp + 32], CC_e
  mov byte [kj_endkind], 35
  cmp ecx, 1
  jb .cond
  mov edx, t_cr_d
  mov byte [rsp + 32], CC_ne
  mov byte [kj_endkind], 33
  ja .cond
  mov byte [kj_endkind], 36
  cmp al, R4K_OP_BEQ                              ; `b' (BEQ of a register with itself): taken
  jne .cond1
  mov ecx, eax
  shr ecx, 8
  cmp ch, cl
  je .taken
.cond1:
  mov byte [kj_endkind], 32
  mov cl, [r8 + 1]
  mov [rsp + 32], cl
  call .cmpt
.cond:                                            ; t_acc, the compare rdx, jcc
  mov [rsp + 40], rdx
  lea rax, [kj_heads]
  movzx ecx, byte [rax + rdx*kj_hd_size + kj_hd.len]
  add ecx, T_ACC_LEN + 2
  call .pad
  call .acc
  mov rdx, [rsp + 40]
  call kj_put
  mov cl, [rsp + 32]
  mov edx, [kj_val + K_BT*4]
  call .jcc
  mov rax, [kj_jrec]                              ; on in the block past a branch not taken?
  mov edx, esi
  call .ext
  jc .next
  mov ecx, 1
  call .pad
  lea edx, [rsi*4]
  call .jmp
  jmp .stubs
.taken:
  mov ecx, T_ACC_LEN + 1
  call .pad
  call .acc
  mov edx, [kj_val + K_BT*4]
  call .jmp
  jmp .stubs

.end_jmp:                                         ; J JAL JR JALR (the jump's record in rax)
  lea ecx, [rsi*4]
  mov [kj_val + K_NEXT*4], ecx
  call .acc
  movzx eax, byte [kj_jrec]
  cmp al, R4K_OP_J
  je .ej_direct
  cmp al, R4K_OP_JAL
  je .ej_direct
  mov edx, t_tgt_rs_d                             ; where it goes
  mov r8d, t_tgt_ds_d
  cmp byte [kj_fbr], 0
  cmove rdx, r8
  call kj_put
  mov edx, t_end_jmp_d
  mov byte [kj_endkind], 3                        ; (GO)
  ; (2026-11-25) calls and returns on the host's return stack (t_end_call, t_end_ret)
  movzx eax, byte [kj_jrec]
  cmp al, R4K_OP_JR
  jne .ej_call
  cmp byte [kj_jrec + 1], 31                      ; JR $ra: a return
  jne .end
  mov edx, t_end_ret_d
  mov byte [kj_endkind], 4
  jmp .end
.ej_call:
  ENDT t_end_call
  mov byte [kj_endkind], 6
  jmp .end
.ej_direct:                                       ; (2026-11-25) JAL, J: the target's slot, records
  cmp byte [kj_fbr], 0                            ; and page are known (DIRECT; imm = the target's
  jne .ej_d                                       ; bits 27:0)
  mov edx, t_ebx0_d
  call kj_put
.ej_d:
  mov ecx, [kj_jrec + 4]
  mov edx, ecx
  and edx, ~0xfff
  mov [kj_val + K_JPAGE*4], edx
  mov edx, ecx
  and edx, 0xfff
  mov [kj_val + K_JTO*4], edx
  cmp byte [kj_jrec], R4K_OP_JAL
  jne .ej_map
  cmp byte [kj_user], 0                           ; the kernel in kseg0 (t_end_callk): the target is
  jne .ej_map                                     ; in RAM too
  mov rax, r13
  sar rax, 29
  cmp rax, -4
  jne .ej_map
  mov eax, r13d
  and eax, 0xf0000000
  or eax, ecx
  mov edx, eax
  and edx, 0x1fffffff
  cmp rdx, [C(ram_kseg)]
  jae .ej_map
  and eax, -4096
  mov [kj_val + K_KTGT*4], eax
  mov eax, r13d
  and eax, -4096
  mov [kj_val + K_KPAGE*4], eax
  ENDT t_end_callk
  mov byte [kj_endkind], 11
  jmp .end
.ej_map:
  cmp dword [r14 + r4k_ctx_t.mt], 0               ; (threads: the records' quadword, 1: none yet)
  je .ej_m1
  mov rax, [r14 + r4k_ctx_t.jit_cell]
  add rax, 7
  and rax, -8
  mov qword [rax], 1
  mov [kj_qcell], rax
  add rax, 8
  mov [r14 + r4k_ctx_t.jit_cell], rax
.ej_m1:
  mov edx, ecx
  shr edx, 12
  and edx, R4K_DTLB_N - 1
  mov r8d, edx
  shl r8d, R4K_DTLB_SHIFT
  add r8d, r4k_t.dtlb
  mov [kj_val + K_JKEY*4], r8d
  lea r8d, [rdx*8 + r4k_t.dtlb_rec]
  mov [kj_val + K_JREC*4], r8d
  and ecx, 0xffc
  add ecx, ecx
  mov [kj_val + K_JTOFF*4], ecx
  cmp byte [kj_jrec], R4K_OP_JAL
  jne .ej_j
  ENDT t_end_calld
  mov byte [kj_endkind], 8
  jmp .end
.ej_j:
  ENDT t_end_j
  mov byte [kj_endkind], 10

.end:                                             ; edx = the end's last template
  call kj_put
  jmp .stubs

.end_seq:                                         ; in sequence: a way
  mov rax, [kj_out]
  sub rax, r15
  mov [kj_endoff], eax
  mov byte [kj_endkind], 1
  mov ecx, 1
  cmp dword [kj_acc], 0                           ; (nothing since a branch not taken)
  je .es_way
  mov ecx, T_ACC_LEN + 1
  call .pad
  call .acc
  jmp .es_jmp
.es_way:
  call .pad
.es_jmp:
  lea edx, [rsi*4]
  call .jmp
  jmp .stubs

.end_exit:                                        ; word esi can't be translated: the block
  cmp esi, ebx                                    ; leaves it to the loop
  je .none
  mov rax, [kj_out]                               ; (where the end starts, for kj_log)
  sub rax, r15
  mov [kj_endoff], eax
  mov byte [kj_endkind], 5                        ; (an instruction left to the loop: t_stub)
  mov eax, [kj_acc]
  mov [kj_val + K_ACC*4], eax
  lea eax, [rsi*4]
  mov [kj_val + K_OFF*4], eax
  lea rax, [r12 + rsi*8]
  mov [kj_rec], rax
  mov edx, t_stub_d
  jmp .end

.none:                                            ; no block: the loop runs it (kj_interp); the
  lea rdx, [kj_interp]                            ; code written for t_enter is left unused
  mov [r12 + R4K_REC_BLK + rbx*8], rdx
  inc qword [r14 + r4k_ctx_t.jit_nnone]
  clc
  jmp .out

.stubs:                                           ; a stub for each instruction with an exit,
  mov rax, [kj_out]                               ; a device stub for each with JD, a miss stub
  mov [kj_hot], rax                               ; for each with JM - in the memory's cold part
  mov rax, [r14 + r4k_ctx_t.jit_cold]             ; (2026-11-16: they were half of the code,
  mov [kj_out], rax                               ; between the blocks; the block ends at its end)
  mov eax, esi
  sub eax, ebx
  mov [kj_val + K_NB*4], eax
  mov rcx, [kj_entx]                              ; the entry's: the check is due (t_late)
  call .here
  xor ecx, ecx
  call .sfields
  mov edx, t_late_d
  call kj_put
  mov rcx, [kj_skipa]                             ; a likely branch not taken: it counts, and on
  test rcx, rcx                                   ; past its slot, which ended the block
  jz .stub_0
  call .here
  mov ecx, T_ACC_LEN + 1
  call .pad
  mov eax, [kj_skipn]
  mov [kj_acc], eax
  call .acc
  lea edx, [rsi*4]
  call .jmp
.stub_0:
  and dword [rsp + 40], 0
.stub:
  mov ecx, [rsp + 40]
  lea eax, [rbx + rcx]
  cmp eax, esi
  jae .fix
  lea rdx, [kj_hasx]
  movzx edx, byte [rdx + rcx]
  test edx, edx
  jz .stub_next
  call .sfields                                   ; (K_ACC ... K_REC, for all three)
  test byte [rdx + rcx], 1
  jz .dstub
  mov rax, [kj_out]
  lea r8, [kj_stub]
  mov [r8 + rcx*8], rax
  call .sstate
  mov edx, t_stub_d
  call kj_put
.dstub:
  mov ecx, [rsp + 40]
  lea rdx, [kj_hasx]
  test byte [rdx + rcx], 2
  jz .mstub
  mov rax, [kj_out]
  lea r8, [kj_dstub]
  mov [r8 + rcx*8], rax
  lea r8, [kj_iend]
  mov rax, [r8 + rcx*8]
  mov [kj_back], rax
  lea r8, [kj_dtmpl]
  mov edx, [r8 + rcx*4]
  call kj_put
  mov ecx, [rsp + 40]
  call .sstate
  mov edx, t_dev_stop_d
  call kj_put
.mstub:
  mov ecx, [rsp + 40]
  lea rdx, [kj_hasx]
  test byte [rdx + rcx], 4 | 8
  jz .stub_next
  mov rax, [kj_out]
  lea r8, [kj_mstub]
  mov [r8 + rcx*8], rax
  call .sstate
  mov ecx, [rsp + 40]
  lea rdx, [kj_hasx]
  movzx eax, byte [rdx + rcx]
  shr eax, 3                                      ; (bit 3: a store's)
  lea rdx, [kj_imem]
  movzx edx, byte [rdx + rcx]
  and edx, 7
  shl edx, 8
  or eax, edx
  mov [kj_val + K_MACC*4], eax
  mov [kj_cur], ecx                               ; (its exit: the instruction's stub)
  lea rdx, [kj_ioff]                              ; (back to the instruction's code)
  mov eax, [rdx + rcx*4]
  add rax, r15
  mov [kj_start], rax
  mov edx, t_miss_d
  call kj_put
  mov ecx, [rsp + 40]                             ; back in a short branch's slot: rbx = 0, and form
  lea rdx, [kj_sform]                             ; 2's condition again (a refill may have written
  movzx eax, byte [rdx + rcx]                     ; what it compares, kj_dmiss r10)
  test eax, eax
  jz .mstub_back
  mov [rsp + 32], eax
  mov edx, t_ebx0_d
  call kj_put
  cmp dword [rsp + 32], 2
  jne .mstub_back
  mov ecx, [rsp + 40]
  call .sbr
  call .cmpt
  mov cl, [r8 + 1]
  mov [rsp + 32], cl
  call kj_put
  mov rax, [kj_out]
  mov cl, [rsp + 32]
  or cl, 0x90                                     ; setcc r10b
  mov word [rax], 0x0F41
  mov [rax + 2], cl
  mov byte [rax + 3], 0xC2
  add rax, 4
  mov [kj_out], rax
.mstub_back:
  mov edx, t_miss_back_d
  call kj_put
.stub_next:
  inc dword [rsp + 40]
  jmp .stub
.fix:                                             ; point every exit field at its stub, device field at
  mov ecx, [kj_nfix]                              ; its device stub, miss field at its miss stub
.fix1:
  dec ecx
  js .links
  mov rax, [kj_fix_ptr]
  mov rax, [rax + rcx*8]
  mov edx, eax                                    ; (its place)
  shr rax, 32                                     ; (its stub)
  add rdx, [kj_htab]
  lea r8, [kj_stub]
  mov rax, [r8 + rax*8]
  sub rax, rdx
  sub eax, 4
  mov [rdx], eax
  jmp .fix1
.links:                                           ; the ways ("ends and exits"): each one's jump to
  xor ecx, ecx                                    ; the block there, or its link stub, or t_go
.link1:
  cmp ecx, [kj_nway]
  jae .count
  mov [rsp + 40], ecx
  lea rdx, [kj_wayo]
  mov edx, [rdx + rcx*4]
  lea rax, [kj_waya]
  mov rcx, [rax + rcx*8]                          ; the jump's rel32
  cmp edx, 4096
  jae .link_go
  mov eax, edx
  shr eax, 2
  mov r8, r15
  cmp eax, ebx                                    ; (to this block)
  je .link_to
  mov r8, [r12 + R4K_REC_BLK + rax*8]
  cmp r8, R4K_JCMAX
  jb .link_stub
  lea r9, [kj_interp]
  cmp r8, r9
  je .link_stub
.link_to:
  sub r8, rcx
  sub r8, 4
  mov [rcx], r8d
  jmp .link_next
.link_stub:
  mov [kj_rec], rcx
  lea rax, [r12 + rax*8]
  mov [kj_trec1], rax
  mov [kj_val + K_NEXT*4], edx
  call .here
  mov edx, t_link_d
  call kj_put
  jmp .link_next
.link_go:
  mov [kj_val + K_NEXT*4], edx
  call .here
  mov edx, t_go_d
  call kj_put
.link_next:
  mov ecx, [rsp + 40]
  inc ecx
  jmp .link1
.count:                                           ; t_enter's n: the instructions the block runs
  mov rax, [kj_out]                               ; (the stubs written: the cold part's next, and
  add rax, 15                                     ; back to the block's end)
  and rax, ~15
  mov [r14 + r4k_ctx_t.jit_cold], rax
  mov rax, [kj_hot]
  mov [kj_out], rax
  mov eax, esi
  sub eax, ebx
  mov rdx, [kj_naddr]
  test rdx, rdx                                   ; (t_enter_soft has none)
  jz .cover
  mov [rdx], eax
.cover:                                           ; the words it was made from
  mov eax, ebx
.cover1:
  cmp eax, esi
  jae .table
  bts [r12 - R4K_PG_REC + R4K_PG_COVER], eax
  inc eax
  jmp .cover1
.table:
  mov [r12 + R4K_REC_BLK + rbx*8], r15
  cmp dword [r14 + r4k_ctx_t.mt], 0               ; (2026-12-17) threads: published (cover bits,
  je .table_ok                                    ; table entry), fenced, then the records it was
  mfence                                          ; made from again - one a store marked stale
  mov eax, ebx                                    ; meanwhile, having seen no cover bit, kills the
.table_chk:                                       ; page's blocks (k_mark_stale fences between
  cmp eax, esi                                    ; its mark and its look at the cover bit)
  jae .table_ok
  cmp byte [r12 + rax*8], R4K_OP_STALE
  je .table_kill
  inc eax
  jmp .table_chk
.table_kill:
  lea rax, [r12 - R4K_PG_REC]
  call kj_kill_page
.table_ok:
  cmp qword [r14 + r4k_ctx_t.jit_log], 0          ; (a profiler's block log)
  je .nolog
  call kj_log
.nolog:
  mov rax, [kj_out]
  add rax, 15
  and rax, ~15
  mov [r14 + r4k_ctx_t.jit_free], rax
  inc qword [r14 + r4k_ctx_t.jit_nblock]
  clc
.out:
  mov dword [r14 + r4k_ctx_t.lock], 0             ; (threads: the lock goes; without, it was free)
  lea rsp, [rsp + 64]                             ; (keeps CF)
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; .trpass: kj_trb = the base register most of the block's loads and stores use (2 at least: one
; access alone gains nothing), or 0xff.  Looks at the records from the block's first word as
; kj_compile will: plain instructions until one that can't be translated, the delay slot of a branch
; that ends it (.ext), or KJ_MAXN - the block's own end may come sooner (a record decided per record,
; or stale: only the choice is worse).  Clobbers rax, rcx, rdx, r8-r11.
.trpass:
  lea r9, [kj_trcnt]
  xor eax, eax
  mov [r9], rax
  mov [r9 + 8], rax
  mov [r9 + 16], rax
  mov [r9 + 24], rax
  mov [kj_trst], eax
  lea r8, [kj_ops]
  mov r10d, ebx                                   ; the word
  lea r11d, [rbx + KJ_MAXN]
  cmp r11d, 1024
  jbe .tp_next
  mov r11d, 1024
.tp_next:
  cmp r10d, r11d
  jae .tp_pick
  mov rax, [r12 + r10*8]
  movzx ecx, al
  cmp ecx, R4K_OP_COUNT
  jae .tp_pick                                    ; (stale and the like: no further)
  inc r10d
  call .tp_isa                                    ; (a 64-bit operation, a MIPS IV one)
  test byte [r8 + rcx*2 + 1], KJ_TR << 5          ; a load or store TR has a variant of
  jz .tp_cls
  lea edx, [r10 - 1]
  call .tp_base
  jmp .tp_next                                    ; (plain)
.tp_cls:
  movzx edx, word [r8 + rcx*2]
  shr edx, 10
  and edx, 7
  jz .tp_pick                                     ; (C_NO; the ones .rec decides per record go on)
  cmp edx, C_BR
  jb .tp_next
  cmp edx, C_JMP
  ja .tp_pick                                     ; (C_TERM: the end)
  cmp r10d, 1024                                  ; a branch: its delay slot too, and on past it
  jae .tp_pick                                    ; if the block will go on (.ext)
  push rax
  mov rax, [r12 + r10*8]
  movzx ecx, al
  cmp ecx, R4K_OP_COUNT
  jae .tp_slx
  call .tp_isa
  test byte [r8 + rcx*2 + 1], KJ_TR << 5
  jz .tp_sl
  mov edx, r10d
  call .tp_base
.tp_sl:
  pop rax
  inc r10d
  mov edx, r10d
  call .ext
  jc .tp_next
  jmp .tp_pick
.tp_slx:
  pop rax
.tp_pick:
  mov byte [kj_trb], 0xff
  xor ecx, ecx
  mov edx, 1                                      ; (more than one)
.tp_p:
  movzx eax, byte [r9 + rcx]
  cmp eax, edx
  jbe .tp_q
  mov edx, eax
  mov [kj_trb], cl
.tp_q:
  inc ecx
  cmp ecx, 32
  jb .tp_p
  xor eax, eax                                    ; K_TRW: which key its loads compare
  movzx ecx, byte [kj_trb]
  cmp ecx, 0xff
  je .tp_w
  bt [kj_trst], ecx
  jnc .tp_w
  mov eax, 24
.tp_w:
  mov [kj_val + K_TRW*4], eax
  mov al, [C(x4ok)]                               ; (a mode without 64-bit operations, or MIPS IV: the
  and [kj_x4n], al                                ; block may never come to them)
  mov al, [C(x64ok)]
  and [kj_x64n], al
  ret
.tp_isa:                                          ; what the record needs of the mode: kj_x4n, kj_x64n
  call .isa
  test dl, 1
  jz .tp_isa1
  mov byte [kj_x4n], 1
.tp_isa1:
  shr dl, 1
  or [kj_x64n], dl
  ret
; .isa: record rax, its operation ecx -> edx: bit 0: it is MIPS IV's (x4ok), bit 1: a 64-bit operation
; (x64ok).  Of the FPU's operations only the R10000 asks that.  Keeps the rest.
.isa:
  lea rdx, [kj_attr]
  movzx edx, byte [rdx + rcx]
  shr edx, 5
  and edx, 3
  jnz .isa_out
  IF_R10K .isa_look
.isa_0:
  xor edx, edx
.isa_out:
  ret
.isa_look:
  cmp ecx, R4K_OP_BC1F
  jb .isa_0
  cmp ecx, R4K_OP_FPU
  ja .isa_0
  push rax
  push rcx
  je .isa_fpu
  xor edx, edx                                    ; BC1x: a condition other than 0
  cmp ah, R4K_FCR31_C_BIT
  setne dl
  jmp .isa_pop
.isa_fpu:
  shr rax, 32
  mov ecx, eax
  and ecx, 63                                     ; funct
  xor edx, edx
  cmp ecx, 48
  jb .isa_f1
  test eax, 0x1c << 16                            ; C.cond: a condition other than 0 (fd >> 2)
  setnz dl
  jmp .isa_l
.isa_f1:
  push rax
  mov rax, 1 << 17 | 1 << 18 | 1 << 19 | 1 << 21 | 1 << 22 ; MOVF ... MOVN, RECIP, RSQRT
  bt rax, rcx
  setc dl
  mov rax, 1 << 8 | 1 << 9 | 1 << 10 | 1 << 11 | 1 << 37 ; to the L format
  bt rax, rcx
  pop rax
  jnc .isa_l
  or dl, 2
.isa_l:
  shr eax, 8
  and eax, 31
  cmp eax, 21                                     ; from it
  jne .isa_pop
  or dl, 2
.isa_pop:
  pop rcx
  pop rax
  ret
.tp_base:                                         ; a load or store (record rax, operation ecx, word
  bt [r12 - R4K_PG_REC + R4K_PG_POST], edx        ; edx): its base register counted, and noted if it
  jc .tp_b                                        ; stores; not one for the posted window (.rec_p)
  movzx edx, ah
  inc byte [r9 + rdx]
  lea rax, [kj_attr]
  test byte [rax + rcx], AT_ST
  jz .tp_b
  bts [kj_trst], edx
.tp_b:
  ret

; .rec: word esi's record → rax (decoded again if stale, as r4k.asm's h_stale: after the blocks made
; from it have died, and with threads read again after a fence: changed, the record is stale again
; and .table's check kills the block; until 2026-12-19 that mark was lost), ecx = its class, rdx = its
; template.  .rec_have: the last two for the record in rax.  Clobbers r8-r11.
.rec:
  mov rax, [r12 + rsi*8]
  cmp al, R4K_OP_STALE
  jne .rec_have
  bt [r12 - R4K_PG_REC + R4K_PG_COVER], esi       ; (its store waits for the lock to kill them)
  jnc .rec_dead
  lea rax, [r12 - R4K_PG_REC]
  call kj_kill_page                               ; (keeps everything but rax)
.rec_dead:
  mov rax, [r12 - R4K_PG_REC]                     ; the page's pa
  lea rax, [rax + rsi*4]
  add rax, [C(ram)]
  mov ecx, [rax]
  mov [r12 - R4K_PG_REC + R4K_PG_RAW + rsi*4], ecx
  push rax
  push rcx
  call r4k_decode                                 ; rax = the record (clobbers rcx, rdx, r8-r11)
  pop rcx
  pop r10
  mov [r12 + rsi*8], rax
  cmp dword [r14 + r4k_ctx_t.mt], 0
  je .rec_have
  mfence
  cmp ecx, [r10]
  je .rec_have
  mov byte [r12 + rsi*8], R4K_OP_STALE
.rec_have:
  and dword [kj_chk], 0
  movzx ecx, al
  cmp ecx, R4K_OP_COUNT
  jae .rec_no
  cmp ecx, R4K_OP_FPUX
  je .rec_fpux
  cmp ecx, R4K_OP_ERET
  je .rec_eret
  cmp ecx, R4K_OP_MFC0
  je .rec_mfc0
  cmp ecx, R4K_OP_DMFC0
  je .rec_mfc0
  cmp ecx, R4K_OP_MTC0
  je .rec_mtc0
  cmp ecx, R4K_OP_DMTC0
  je .rec_mtc0
  cmp ecx, R4K_OP_FPU
  je .rec_fpu
  cmp ecx, R4K_OP_CACHE
  je .rec_cache
.rec_op:
  lea rdx, [kj_ops]
  movzx edx, word [rdx + rcx*2]
  mov r11d, edx
  shr r11d, 10
  and r11d, 7                                     ; r11d = its class
  and edx, ~(7 << 10)
  bt [r12 - R4K_PG_REC + R4K_PG_POST], esi        ; a store that has gone to the posted window: .rec_p
  jc .rec_p
.rec_np:
  btr edx, 10 + 3                                 ; TR (KJ_TR): a load or store through the block's TR base
  jnc .rec_c                                      ; register: the variant for the block's first, which sets
  cmp ah, [kj_trb]                                ; TR, or for the others
  jne .rec_c
  cmp byte [kj_trset], 1
  mov byte [kj_trset], 1
  adc edx, 1
.rec_c:
  cmp ecx, R4K_OP_ADDU                            ; ADDU / OR with $zero: a move (t_mov*)
  je .rec_mv
  cmp ecx, R4K_OP_OR
  je .rec_mv
  btr edx, 10 + 4                                 ; (2026-12-19, KJ_IB) an immediate of a byte; and one
  jnc .rec_c2                                     ; alone (`li`: rs = 0), which LUI's template
  mov r9, rax                                     ; stores
  sar r9, 32
  movsx r10, r9b
  cmp r9, r10
  jne .rec_c1
  inc edx
.rec_c1:
  test eax, 0xff00
  jnz .rec_c2
  cmp ecx, R4K_OP_ADDIU
  je .rec_li
  cmp ecx, R4K_OP_ORI
  je .rec_li
  cmp ecx, R4K_OP_DADDIU
  jne .rec_c2
  mov r9d, eax
  shr r9d, 24
  cmp r9d, R4K_SINK                               ; (kj_put's NOP for a store to the sink is one of
  je .rec_c2                                      ; the other templates' stores')
.rec_li:
  mov edx, t_lui_d
  jmp .rec_c2
.rec_p:                                           ; (t_sw_p, t_sw_up, t_sd_p ...: by kj_user)
  mov r8d, R4K_OP_SW | R4K_OP_SD << 8 | R4K_OP_SWC1 << 16 | R4K_OP_SDC1 << 24
  mov r9d, t_sw_p_d
.rec_p1:
  cmp r8b, cl
  je .rec_p2
  add r9d, 2
  shr r8d, 8
  jnz .rec_p1
  jmp .rec_np
.rec_p2:
  movzx edx, byte [kj_user]
  add edx, r9d
.rec_c2:
  mov ecx, r11d
  ret
.rec_mv:
  test eax, 0xff00                                ; (rs = 0: from rt)
  jz .rec_mvt
  test eax, 0xff0000                              ; (rt = 0: from rs)
  jnz .rec_c2
  mov edx, t_mov64_s_d
  mov r8d, t_mov32_s_d
  jmp .rec_mv1
.rec_mvt:
  mov edx, t_mov64_t_d
  mov r8d, t_mov32_t_d
.rec_mv1:
  cmp ecx, R4K_OP_ADDU
  cmove edx, r8d
  jmp .rec_c2
.rec_no:
  xor ecx, ecx
  ret
.rec_eret:
  UNLESS_R3K .rec_op
  cmp dword [kj_jcls], C_JMP                      ; RFE: in the delay slot of the jump that ends the block
  jne .rec_no                                     ; (C_JMP: a jump came before), else the loop's
  mov edx, t_rfe_d
  jmp .rec_plain
.rec_mfc0:                                        ; not Random (the cycle, a division), and a register that
  mov rdx, rax                                    ; the CPU has; Count from r15
  shr rdx, 32                                     ; rd
  cmp edx, R4K_C0_RANDOM
  je .rec_no
  bt [KC(c0r)], rdx
  jnc .rec_no
  cmp edx, R4K_C0_COUNT
  je .rec_count
  mov r8d, t_dmfc0_d
  UNLESS_R10K .rec_mf
  mov r10, R4K_C0_WIDE
  bt r10, rdx
  jc .rec_mf
  mov r8d, t_dmfc0_w_d
.rec_mf:
  mov edx, t_mfc0_d
  cmp cl, R4K_OP_DMFC0
  cmove edx, r8d
  jmp .rec_plain
.rec_mtc0:                                        ; MTC0, DMTC0 (Status: only MTC0)
  mov rdx, rax
  shr rdx, 32                                     ; rd
  mov r9d, 0x8B                                   ; (K_MT0)
  cmp ecx, R4K_OP_DMTC0
  je .rec_mt1
  IF_R10K .rec_mt0
  mov r9d, 0x63
.rec_mt0:
  mov r8d, t_mtc0_status_d
  cmp edx, R4K_C0_STATUS
  jne .rec_mt1
  UNLESS_R3K .rec_mt
  mov r8d, t_mtc0_status3k_d
  jmp .rec_mt
.rec_mt1:
  mov [kj_val + K_MT0*4], r9d
  mov r8d, t_mtc0_entryhi_d
  cmp edx, R4K_C0_ENTRYHI
  je .rec_mt
  mov r8d, t_mtc0_d
  mov r9d, 1 << R4K_C0_INDEX | 1 << R4K_C0_ENTRYLO0 | 1 << R4K_C0_ENTRYLO1 | 1 << R4K_C0_CONTEXT | 1 << R4K_C0_PAGEMASK | 1 << R4K_C0_EPC | 1 << R4K_C0_ERROREPC
  bt r9, rdx
  jnc .rec_no
.rec_mt:
  mov edx, r8d
.rec_plain:
  mov ecx, C_PLAIN
  ret
.rec_count:
  mov edx, t_mfc0_count_d
  mov r8d, t_dmfc0_count_d
  cmp cl, R4K_OP_DMFC0
  cmove edx, r8d
  jmp .rec_plain
.rec_cache:                                       ; not Index Load / Store Tag (op 1, 2: rt[4:2])
  mov edx, eax
  shr edx, 18                                     ; (rt = record bits 23:16; the op its bits 4:2)
  and edx, 7
  cmp edx, 1
  je .rec_no
  IF_R10K .rec_c10
  cmp edx, 2
  je .rec_no
.rec_ca:
  mov edx, t_cache_d
  jmp .rec_plain
.rec_c10:                                         ; the R10000: none while the CPU has its caches' arrays (a
  cmp edx, 6                                      ; PROM's tests: r10kcache.asm); else a store of a tag or
  je .rec_no                                      ; data does nothing, and Index Load Data (6) writes
  cmp qword [C(tag_i)], 0                         ; registers
  je .rec_ca
  jmp .rec_no
.rec_fpu:                                         ; by fmt and funct
  mov r11, rax
  shr r11, 32                                     ; imm: funct | fmt << 8 | fd << 16
  mov ecx, r11d
  and ecx, 63
  bt [KC(fpops)], rcx                             ; (a function this CPU's FPU has)
  jnc .rec_no
  shr r11d, 8
  and r11d, 31                                    ; r11d = fmt
  lea edx, [r11 - 16]                             ; edx = 0, 1: S, D; 4, 5: W, L
  mov r9d, 1                                      ; (fs's check, .fchk)
  lea r8d, [rcx - 32]
  cmp r8d, 2
  jae .rfp_sd
  cmp edx, 5                                      ; CVT.S, CVT.D: a hexadecimal digit for each fmt and
  ja .rec_no                                      ; funct, which of the six it is, from 1 on
  lea ecx, [r8 + rdx*2]
  shl ecx, 2
  cmp edx, 5
  jne .rcv_1
  IF_R3K .rec_no                                  ; (without L)
.rcv_1:
  mov r8, 0x654300000210
  shrx r8, r8, rcx
  and r8d, 15
  jz .rec_no
  cmp edx, 2
  jae .rcv_2
  movzx edx, ah
  call .fchk
.rcv_2:
  lea edx, [r8 + t_fcvt_d_s_d - 1]
  jmp .rec_plain
.rfp_sd:
  cmp edx, 1
  ja .rec_no
  sub ecx, 4
  jb .rfp_bin
  je .rfp_sqrt
  cmp ecx, 48 - 4
  jae .rfp_cc
  cmp ecx, 36 - 4
  jae .rfp_cvt
  cmp ecx, 17 - 4                                 ; (MIPS IV's: 17-19, 21, 22)
  jae .rfp_m4
  cmp ecx, 8 - 4
  jae .rfp_ck
.rfp_un:                                          ; SQRT ABS MOV NEG, the conversions to L and W
  lea edx, [rcx + t_fsqrt_d]
  jmp .rec_plain
.rfp_cvt:                                         ; CVT.W, CVT.L (36, 37): behind them
  sub ecx, 36 - 16
.rfp_ck:                                          ; an operand the block knows is normal or zero (kj_fgs /
  movzx edx, ah                                   ; kj_fgd, .fstate) needs no check (2026-11-16)
  call .fchk
  jmp .rfp_un
.rfp_sqrt:
  cmp byte [kj_fpe], 0
  je .rfp_ck
  mov edx, t_fsqrt_n_d
  jmp .rec_plain
.rfp_cc:                                          ; C.cond: cond bits 2:1
  shr ecx, 1
  and ecx, 3
  xor ecx, 2                                      ; (funct - 4)
  lea edx, [rcx + t_fc_f_d]
  jmp .rec_plain
.rfp_m4:
  cmp ecx, 21 - 4
  jae .rfp_rec
  lea edx, [rcx + t_fmovz_d - (18 - 4)]           ; 18, 19: MOVZ.fmt, MOVN.fmt
  cmp ecx, 17 - 4
  jne .rec_plain
  bt eax, 16                                      ; 17: MOVF.fmt, MOVT.fmt by tf, bit 0 of rt
  adc edx, -1
  jmp .rec_plain
.rfp_rec:                                         ; RECIP, RSQRT
  mov byte [kj_val + K_FOP*4], 0x5E               ; (vdiv)
  movzx r8d, byte [kj_fpe]
  lea edx, [r8 + rcx*2 + t_frecip_d - 2 * (21 - 4)]
  xor r8d, 1
  mov [kj_chk], r8d
  jmp .rec_plain
; ADD SUB MUL DIV.  (2026-11-25) Under r4k_t.fp_ieee (IRIX) they and SQRT check no operand, only
; their result (FRESN: not a NaN).  A denormal operand gets SSE's IEEE answer, which is the one the
; R4000's E exception would have had the kernel emulate (MXCSR: no FTZ, no DAZ; Inexact folded as
; before); an infinity or a NaN operand gives an infinity, a NaN, or a zero the zero rules don't
; keep, all of which exit before the result is written, and the interpreter does the operation as
; before.  Those checks were two thirds of an FP operation's code (107.mgrid's loads feed nearly all
; its operations).  The tests see the E exception itself (fpu_e and the fuzz images fail without the
; checks): fp_ieee is 0 there.
.rfp_bin:                                         ; ecx = funct - 4
  lea r8d, [rcx*8 + 32]
  mov edx, 0x5E595C58
  shrx edx, edx, r8d
  mov [kj_val + K_FOP*4], edx
  cmp ecx, 1 - 4                                  ; FRES's zero rule: 0, 0, 1, 2; under fp_ieee none, 3
  adc ecx, 4 - 1
  cmp byte [kj_fpe], 0
  je .rfb_1
  mov ecx, 3
.rfb_1:
  movzx edx, ah                                   ; an operand in xmm0 already?  fs first
  call .fop
  jne .rfb_2
  add ecx, 4
.rfb_2:
  mov edx, eax
  shr edx, 16
  movzx edx, dl                                   ; ft
  inc r9d
  call .fop
  jne .rfb_3
  test cl, 4
  jnz .rfb_3
  add ecx, 8
.rfb_3:
  lea edx, [rcx + t_fbin0_as_d]
  jmp .rec_plain
; .fop: operand edx (an FPR of fmt r11d) of an operation: ZF = 1: xmm0 holds it (kj_x0); else ZF =
; 0, and it is checked as .fchk does it, but not under fp_ieee.  r9d = its bit of kj_chk.  Clobbers
; rdx.
.fop:
  push rdx
  call .fxkey
  cmp edx, [kj_x0]
  pop rdx
  je .fop_out
  cmp byte [kj_fpe], 0
  jne .fop_out
; .fchk: operand edx is checked first (kj_chk's bit r9d) if the block doesn't know that it is good.
; ZF = 0; clobbers rdx.
.fchk:
  call .fgood
  jc .fchk_ok
  or [kj_chk], r9d
.fchk_ok:
  test r9d, r9d
.fop_out:
  ret
; .fxkey: edx = register n of fmt r11d -> edx = its kj_x0 key, fmt << 8 | (n for S; the 64-bit
; register for D, as .fgood).  Clobbers nothing else.
.fxkey:
  cmp r11d, 16
  je .fxk
  cmp byte [kj_fr], 0
  jne .fxk
  and edx, ~1
.fxk:
  shl r11d, 8
  or edx, r11d
  shr r11d, 8
  ret
; MADD, MSUB, NMADD, NMSUB: with an operand from xmm0 if one is there (kj_x0): fr first (a sum goes on)
.rec_fpux:
  mov r10, rax
  shr r10, 32                                     ; imm: funct | fmt << 8 | fd << 16 | fr << 24
  mov r11d, r10d
  shr r11d, 8
  and r11d, 31                                    ; fmt
  lea edx, [r11 - 16]
  cmp edx, 1
  ja .rec_no                                      ; (0: no such function)
  mov ecx, r10d                                   ; funct bit 3: vsub; bit 4: the N forms
  and ecx, 8
  shr ecx, 1
  or ecx, 0x58
  mov [kj_val + K_FOP*4], ecx
  mov ecx, t_fma_x_d
  test r10b, 16
  jz .rfx_1
  mov ecx, t_fman_x_d
.rfx_1:
  cmp byte [kj_fpe], 0
  jne .rfx_2
  mov byte [kj_chk], 7
  jmp .rfx_got
.rfx_2:
  inc ecx
  mov edx, r10d
  shr edx, 24                                     ; fr
  lea r9d, [rcx + 1]
  call .fxkey
  cmp edx, [kj_x0]
  je .rfx_x
  movzx edx, ah                                   ; fs
  inc r9d
  call .fxkey
  cmp edx, [kj_x0]
  je .rfx_x
  mov edx, eax
  shr edx, 16
  movzx edx, dl                                   ; ft
  inc r9d
  call .fxkey
  cmp edx, [kj_x0]
  jne .rfx_got
.rfx_x:
  mov ecx, r9d
.rfx_got:
  mov edx, ecx
  jmp .rec_plain
; .fgood: edx = register n of fmt r11d (16 S, 17 D): CF = the block knows it holds a normal or zero
; value (kj_fgs: FGR n; kj_fgd: the 64-bit register a D operand n is, kj_fdisp's place).  Clobbers
; edx.
.fgood:
  cmp r11d, 16
  jne .fg_d
  bt dword [kj_fgs], edx
  ret
.fg_d:
  cmp byte [kj_fr], 0
  jne .fg_d1
  and edx, ~1
.fg_d1:
  bt dword [kj_fgd], edx
  ret

; .fstate (2026-11-16): after a COP1 instruction is emitted (record kj_emrec), what the block knows
; of its FPRs (kj_fgd: 64-bit registers holding a double that is normal or zero; kj_fgs: FGRs
; holding such a single).  Translated FPU operations exit on an operand that isn't normal or zero
; and on a result that isn't normal or an exact zero, so after one in the block its checked
; operands and its result are known good (2026-11-25: ADD .. SQRT check only their result, so
; only it); MOV / ABS / NEG pass on what their operand was; loads,
; moves and the integer results of the conversions to W / L are unknown.  A 32-bit write makes the
; 64-bit register it is in unknown as a double, a 64-bit write the FGRs in it unknown as singles.
; The operands are marked before the result is written.  Clobbers rax, rcx, rdx, r8-r11.
.fstate:
  mov rax, [kj_emrec]
  movzx ecx, al
  cmp ecx, R4K_OP_FPU
  je .fst_fpu
  mov r8d, eax                                    ; LWC1 / LDC1: ft = rt
  shr r8d, 16
  movzx r8d, r8b
  cmp ecx, R4K_OP_LWC1
  je .fst_w32u
  cmp ecx, R4K_OP_LDC1
  je .fst_w64u
  mov r8, rax                                     ; MTC1 / DMTC1: fs = imm
  shr r8, 32
  and r8d, 31
  cmp ecx, R4K_OP_MTC1
  je .fst_w32u
  cmp ecx, R4K_OP_DMTC1
  je .fst_w64u
  cmp ecx, R4K_OP_LWXC1                           ; LWXC1 / LDXC1: the imm too
  je .fst_w32u
  cmp ecx, R4K_OP_LDXC1
  je .fst_w64u
  cmp ecx, R4K_OP_FPUX
  je .fst_fpux
  ret                                             ; (no FPR written)
.fst_fpux:                                        ; MADD and its like: the result, in xmm0 too
  mov r10, rax
  shr r10, 32
  mov r11d, r10d
  shr r11d, 8
  and r11d, 31                                    ; fmt
  shr r10d, 16
  and r10d, 31                                    ; fd
.fst_rec:                                         ; RECIP, RSQRT
  mov r8d, r10d
  xor r9d, r9d                                    ; (good only where it was checked: .fst_good)
  cmp byte [kj_fpe], 0
  sete r9b
  jmp .fst_g1
.fst_w32u:
  xor r9d, r9d
  jmp .fw32
.fst_w64u:
  xor r9d, r9d
  jmp .fw64
.fst_fpu:
  or dword [kj_x1], -1                            ; (what xmm0 will hold: set below, or nothing)
  mov r10, rax
  shr r10, 32                                     ; imm
  mov ecx, r10d
  and ecx, 63                                     ; funct
  mov r11d, r10d
  shr r11d, 8
  and r11d, 31                                    ; fmt
  shr r10d, 16
  and r10d, 31                                    ; fd
  cmp r11d, 20
  jae .fst_wl                                     ; W / L: CVT.S / CVT.D from an integer
  cmp ecx, 48
  jae .fst_ccond                                  ; C.cond: nothing written, nothing checked
  lea edx, [rcx - 17]
  cmp edx, 5
  ja .fst_m3
  cmp edx, 3
  ja .fst_rec
  mov r8d, r10d                                   ; MOVF.fmt ... MOVN.fmt: fd may be another value now
  xor r9d, r9d
  cmp r11d, 16
  je .fw32
  jmp .fw64
.fst_m3:
  cmp ecx, 5
  jb .fst_check
  cmp ecx, 8
  jb .fst_bits
.fst_check:                                       ; fs checked (or known good)
  cmp byte [kj_fpe], 0                            ; (2026-11-25: under fp_ieee ADD .. SQRT
  je .fst_ck                                      ; check no operand, .rec_fsd - only their
  cmp ecx, 5                                      ; result is known)
  jb .fst_res
.fst_ck:
  mov edx, eax
  shr edx, 8
  movzx r8d, dl
  call .fmark
  cmp ecx, 4
  jae .fst_res
  mov edx, eax                                    ; ft too for ADD SUB MUL DIV
  shr edx, 16
  movzx r8d, dl
  call .fmark
.fst_res:                                         ; the result: by funct
  mov r8d, r10d
  cmp ecx, 8
  jb .fst_good                                    ; ADD .. SQRT: fd in fmt, good
  cmp ecx, 16                                     ; (the conversions to W / L use xmm0 for
  jae .fst_r2                                     ; ROUND / FLOOR / CEIL: kj_x0 says nothing now)
  or dword [kj_x0], -1
.fst_r2:
  cmp ecx, 12
  jb .fst_bad64                                   ; to L: 64 bits, an integer
  cmp ecx, 16
  jb .fst_bad32                                   ; to W: 32 bits
  cmp ecx, 36
  je .fst_bad32                                   ; CVT.W
  cmp ecx, 37
  je .fst_bad64                                   ; CVT.L
  or dword [kj_x0], -1                            ; (xmm0: the converted value, not tracked)
  mov r9d, 1                                      ; CVT.S (32) / CVT.D (33): good, in the other
  cmp ecx, 33                                     ; format
  je .fw64
  jmp .fw32
.fst_good:
  mov r9d, 1
  cmp ecx, 4                                      ; ADD SUB MUL DIV SQRT leave their result in
  ja .fst_g2                                      ; xmm0 (kj_x0, after the write below)
  cmp byte [kj_fpe], 0                            ; (2026-11-25: under fp_ieee FRESN's result may be
  je .fst_g1                                      ; an infinity or a denormal: not known good)
  xor r9d, r9d
.fst_g1:
  mov edx, r8d
  call .fxkey
  mov [kj_x1], edx
.fst_g2:
  cmp r11d, 16
  je .fw32
  jmp .fw64
.fst_bad32:
  xor r9d, r9d
  jmp .fw32
.fst_bad64:
  xor r9d, r9d
  jmp .fw64
.fst_bits:                                        ; ABS MOV NEG: fd good as fs was (fmt)
  mov edx, eax
  shr edx, 8
  movzx edx, dl
  call .fgood
  setc r9b
  movzx r9d, r9b
  mov r8d, r10d
  cmp r11d, 16
  je .fw32
  jmp .fw64
.fst_wl:                                          ; CVT.S / CVT.D from W / L: normal or zero
  or dword [kj_x0], -1                            ; (vcvtsi2sd / ss: xmm0 holds the result, not
  mov r8d, r10d                                   ; tracked)
  mov r9d, 1
  cmp ecx, 33
  je .fw64
  cmp ecx, 32
  je .fw32
.fst_none:
  ret
.fst_ccond:                                       ; (xmm0 = fs now: vmovsd / vmovss)
  mov dword [kj_x0], -1
  ret
; .fmark: register r8d of fmt r11d is good (as .fgood names it).  Clobbers rdx.
.fmark:
  mov edx, r8d
  cmp r11d, 16
  jne .fm_d
  bts dword [kj_fgs], edx
  ret
.fm_d:
  cmp byte [kj_fr], 0
  jne .fm_d1
  and edx, ~1
.fm_d1:
  bts dword [kj_fgd], edx
  ret
; .fw32 / .fw64: FGR r8d / the 64-bit register of r8d written, good when r9d = 1; xmm0 holds
; what kj_x1 says afterwards (a write to the 64-bit register kj_x0 names ends what it said).
; Clobbers rdx.
.fw32:
  mov edx, r8d                                    ; the 64-bit register it is in: no double now
  cmp byte [kj_fr], 0
  jne .fw32a
  and edx, ~1
.fw32a:
  call .fwx0
  btr dword [kj_fgd], edx
  btr dword [kj_fgs], r8d
  test r9d, r9d
  jz .fw_out
  bts dword [kj_fgs], r8d
.fw_out:
  ret
.fw64:
  mov edx, r8d
  cmp byte [kj_fr], 0
  jne .fw64a
  and edx, ~1                                     ; (FR = 0: the even register; FGRs edx, edx + 1)
  call .fwx0
  btr dword [kj_fgs], edx
  inc edx
  btr dword [kj_fgs], edx
  dec edx
  jmp .fw64b
.fw64a:
  call .fwx0
  btr dword [kj_fgs], edx                         ; (FR = 1: FGR n is its low half)
.fw64b:
  btr dword [kj_fgd], edx
  test r9d, r9d
  jz .fw_out
  bts dword [kj_fgd], edx
  ret
; .fwx0: the 64-bit register edx is written: kj_x0 = kj_x1 (what the instruction left in xmm0), or
; nothing if kj_x0 named that register (its 64-bit register: the key's low 8 bits, made even for
; an S key under FR = 0).  Keeps edx.
.fwx0:
  push rax
  mov eax, [kj_x0]
  cmp eax, -1
  je .fwx_set
  movzx eax, al
  cmp byte [kj_fr], 0
  jne .fwx_c
  and eax, ~1
.fwx_c:
  cmp eax, edx
  jne .fwx_set
  or dword [kj_x0], -1
.fwx_set:
  mov eax, [kj_x1]
  cmp eax, -1
  je .fwx_out
  mov [kj_x0], eax
.fwx_out:
  mov dword [kj_x1], -1
  pop rax
  ret

; .emit: word esi (record rax, class ecx, template edx) into the block.  Clobbers rax, rcx, rdx,
; r8-r11.
.emit:
  mov [kj_emrec], rax                             ; (.fstate's)
  mov [kj_emtn], edx
  sub edx, t_sw_p_d                               ; (the posted window's: counted)
  cmp edx, KJ_POST_N
  adc qword [C(stat_post)], 0
  mov r11d, esi
  sub r11d, ebx                                   ; r11d = its index
  mov [kj_cur], r11d
  mov r8, [kj_out]                                ; (where its code starts, for kj_log)
  sub r8, r15
  lea r9, [kj_ioff]
  mov [r9 + r11*4], r8d
  movzx r8d, al                                   ; (its miss stub's K_MACC)
  lea r9, [kj_attr]
  mov r8b, [r9 + r8]
  and r8d, AT_ST | 7
  lea r9, [kj_imem]
  mov [r9 + r11], r8b
  and r8d, 7
  mov [kj_val + K_MASK*4], r8d
  lea r8, [r12 + rsi*8]                           ; K_REC (the stubs set it again)
  mov [kj_rec], r8
  mov r9d, [kj_acc]
  mov [kj_val + K_ACC*4], r9d
  lea r8d, [r9 + 1]
  mov [kj_val + K_ACC1*4], r8d
  lea r8, [kj_sacc]
  mov [r8 + r11*4], r9d                           ; its stub: the instructions before it
  push rcx
  movzx ecx, al                                   ; what it needs of the mode, if the block hasn't asked
  call .isa
  push rdx
  test dl, 1
  jz .em_x64
  cmp byte [kj_x4g], 0
  jne .em_x64
  mov edx, t_x4g_d
  call kj_put
.em_x64:
  pop rdx
  test dl, 2
  jz .em_cu0
  cmp byte [kj_x64g], 0
  jne .em_cu0
  mov edx, t_x64g_d
  call kj_put
.em_cu0:
  pop rcx
  cmp ecx, C_NOP
  je .counted
  mov rax, [kj_emrec]
  cmp ecx, C_PURE
  jne .fields
  mov r8, rax
  shr r8, 24
  cmp r8b, R4K_SINK
  je .counted                                     ; (writes only the sink)
.fields:
  movzx ecx, al                                   ; CACHE, MFC0 ... ERET
  sub ecx, R4K_OP_CACHE
  cmp ecx, R4K_OP_ERET - R4K_OP_CACHE
  ja .em_set
  mov edx, t_cu0_d
  call kj_put
.em_set:
  mov rax, [kj_emrec]
  mov r11d, [kj_cur]
  call .setf
  movzx r8d, al
  popcnt r9d, [kj_val + K_MASK*4]                 ; a store's device stub, if it gets one: t_dev_b,
                                                  ; _h, _w, _d by
  add r9d, t_dev_b_d                              ; its size, _x for SDC1 and SDXC1
  cmp r9d, t_dev_d_d
  jne .dt_1
  cmp r8d, R4K_OP_LWXC1
  cmc
  adc r9d, 0
.dt_1:
  cmp r8d, R4K_OP_MTC0                            ; (Status's: t_dev_status.  CU1 or FR may be new: the
  jne .dt                                         ; next COP1 instruction has the guard again)
  mov r9d, t_dev_status_d
  mov byte [kj_fpg], 0
.dt:
  lea r10, [kj_dtmpl]
  mov [r10 + r11*4], r9d
  xor ecx, ecx                                    ; kj_alt: an FPU operation's fmt, or whether the R3000's
  cmp r8d, R4K_OP_FPU                             ; bytes and halfwords, SWL and SWR may go to the bus (PARTC)
  je .alt_f
  cmp r8d, R4K_OP_FPUX
  je .alt_f
  test byte [k_core], R4K_CORE_R3000
  jz .alt
  lea r9, [kj_imem]
  mov cl, [r9 + r11]
  and cl, AT_ST | 6
  cmp cl, AT_ST
  sete cl
  jmp .alt
.alt_f:
  mov cl, [kj_emrec + 5]                          ; (S 16, D 17)
  and ecx, 1
.alt:
  shl ecx, 3                                      ; (kj_hd_size)
  mov [kj_alt], rcx
  lea r9, [kj_imem]                               ; (2026-12-12) a store: t_wmark before it if the
  cmp byte [r9 + r11], AT_ST                      ; block has none yet (the header's "Stores mark
  jb .wm_out                                      ; the CPU")
  cmp byte [kj_wmk], 0
  jne .wm_out
  mov byte [kj_wmk], 1
  mov edx, t_wmark_d
  call kj_put
.wm_out:
  bsf edx, [kj_chk]                               ; an FPU operation's operands' checks
  jz .em_own
  btr [kj_chk], edx
  add edx, t_fchk_d
  call kj_put
  jmp .wm_out
.em_own:
  mov edx, [kj_emtn]
  call kj_put
  mov eax, [kj_cur]                               ; (where its device stub goes back to)
  mov rcx, [kj_out]
  lea rdx, [kj_iend]
  mov [rdx + rax*8], rcx
  mov rax, [kj_emrec]                             ; COP1: what the block knows of its FPRs now
  cmp al, R4K_OP_MFC1
  jb .counted
  cmp al, R4K_OP_SDC1
  ja .counted
  call .fstate
.counted:
  inc dword [kj_acc]
  ret

; -- the ends' own routines (2026-12-19; the header of "ends and exits") ----------------------------
; .acc: the instructions since the last .acc into r15 (T_ACC_LEN bytes).  Clobbers rax, rcx, rdx,
; r8-r11.
.acc:
  mov eax, [kj_acc]
  mov [kj_val + K_ACC*4], eax
  and dword [kj_acc], 0
  mov edx, t_acc_d
  jmp kj_put
; .pad: with threads, the rel32 that starts ecx bytes from here is to lie inside an aligned quadword:
; a NOP of the bytes it lacks, which runs.  Clobbers rax, rcx, rdx.
.pad:
  cmp dword [r14 + r4k_ctx_t.mt], 0
  je .pad_out
  add ecx, [kj_out]
  and ecx, 7
  cmp ecx, 4
  jbe .pad_out
  neg ecx                                         ; (1-3 bytes)
  add ecx, 8
  lea rax, [kj_nops]
  mov eax, [rax + rcx*8]
  mov rdx, [kj_out]
  mov [rdx], eax
  add [kj_out], rcx
.pad_out:
  ret
; .jcc: jcc rel32 to edx, an offset from the page's start (cl: the condition), as a way.  .jmp: jmp.
;   .way: the rel32 at rax is one.
;   Clobber rax, rcx, rdx, r8.
.jcc:
  mov rax, [kj_out]
  or cl, 0x80
  mov byte [rax], 0x0F
  mov [rax + 1], cl
  add rax, 2
  jmp .way
.jmp:
  mov rax, [kj_out]
  mov byte [rax], 0xE9
  inc rax
.way:
  call kj_way
  and dword [rax], 0
  add rax, 4
  mov [kj_out], rax
  ret
; .here: the jump whose rel32 is at rcx goes to where the next code is written.  Clobbers rdx.
.here:
  mov rdx, [kj_out]
  sub rdx, rcx
  sub rdx, 4
  mov [rcx], edx
  ret

; .brform: the form of the branch or jump kj_jrec (its class kj_jcls) by its delay slot's record,
; kj_srec: kj_fbr (0 the ordinary one), and kj_brent = its entry in kj_brf.  Clobbers rax, rcx, rdx,
; r8-r11.
.brform:
  mov byte [kj_fbr], 0
  mov rax, [kj_jrec]
  mov r9, [kj_srec]
  movzx ecx, r9b
  lea rdx, [kj_attr]
  movzx edx, byte [rdx + rcx]
  shr edx, 3
  and edx, 3
  jz .bf_out                                      ; (not in a short form's slot)
  mov r10, r9
  shr r10, 24                                     ; r10b: the register it writes (never 0)
  mov r11d, eax
  shr r11d, 8                                     ; r11b: rs
  cmp dword [kj_jcls], C_BR
  jne .bf_jmp
  call .bent
  mov [kj_brent], r8
  jz .bf_out                                      ; (BLTZAL and its like)
  cmp byte [r8 + 2], 0
  jne .bf_3
  cmp byte [r8 + 3], 2
  je .bf_fp
  cmp r10b, r11b
  je .bf_2
  shr r11d, 8                                     ; rt
  cmp r10b, r11b
  je .bf_2
.bf_1:
  mov byte [kj_fbr], 1
.bf_out:
  ret
.bf_2:
  test dl, 2                                      ; (its code keeps r10b)
  jz .bf_out
  mov byte [kj_fbr], 2
  ret
.bf_3:
  mov byte [kj_fbr], 3
  ret
.bf_fp:                                           ; BC1F, BC1T: a compare in the slot changes what
  cmp ecx, R4K_OP_FPU                             ; they look at
  jne .bf_1
  shr r9, 32
  and r9d, 63
  cmp r9d, 48
  jb .bf_1
  ret
.bf_jmp:                                          ; J, JAL: nothing to read; JR, JALR: rs, after the
  cmp al, R4K_OP_J                                ; slot, unless it or the link changes it
  je .bf_1
  cmp al, R4K_OP_JAL
  je .bf_1
  cmp r10b, r11b
  je .bf_out
  cmp al, R4K_OP_JALR
  jne .bf_1
  mov r10d, eax
  shr r10d, 24
  cmp r10b, r11b
  jne .bf_1
  ret
; .bent: rax = a branch's record -> r8 = its entry in kj_brf; ZF = 1: it has none.
.bent:
  lea r8, [kj_brf - 4]
.be_l:
  add r8, 4
  cmp byte [r8], 0xff
  je .be_out
  cmp [r8], al
  jne .be_l
  test r8, r8
.be_out:
  ret
; .cmpt: the compare of the branch whose record is rax and entry r8 -> edx = its template.
.cmpt:
  mov edx, t_cf_d
  cmp byte [r8 + 3], 2
  je .cm_out
  mov edx, t_cs_d
  cmp byte [r8 + 3], 1
  je .cm_out
  test eax, 0xff0000                              ; BEQ, BNE with $zero: the other with 0
  jz .cm_out
  mov edx, t_ct_d
  test eax, 0xff00
  jz .cm_out
  mov edx, t_c2_d
.cm_out:
  ret

; .ext: a conditional branch not taken (record rax; edx = the word after its delay slot): CF = 1: the
; block goes straight on there.  Clobbers rax, rcx, rdx.
.ext:
  cmp edx, 1024
  jae .ex_no
  push r8
  call .bent
  cmp byte [r8 + 2], 0                            ; (none of the list, or a likely one)
  pop r8
  jne .ex_no
  cmp al, R4K_OP_BEQ                              ; (`b': always taken)
  jne .ex_1
  mov ecx, eax
  shr ecx, 8
  cmp cl, ch
  je .ex_no
.ex_1:
  cmp qword [r12 + R4K_REC_BLK + rdx*8], 0        ; (a block starts there, or may soon)
  jne .ex_no
  sar rax, 32                                     ; forward only: back is a loop, mostly taken
  test rax, rax
  jle .ex_no
  shr eax, 2
  lea eax, [rax + rdx - 1]                        ; the target's word: how often it was fetched while
  cmp eax, 1024                                   ; this block's start was counted says how often
  jae .ex_yes                                     ; the branch was taken
  mov rcx, [r12 + R4K_REC_BLK + rax*8]
  mov eax, [C(jhot)]
  shr eax, 1
  cmp rcx, rax
  ja .ex_no
.ex_yes:
  stc
  ret
.ex_no:
  clc
  ret

; .sfields: ecx = an instruction's index in the block -> the fields its stubs have: K_ACC, K_ACC1,
; K_OFF, K_REC; rdx = kj_hasx.  Clobbers rax; keeps the rest.
.sfields:
  lea rdx, [kj_sacc]
  mov eax, [rdx + rcx*4]
  mov [kj_val + K_ACC*4], eax
  inc eax
  mov [kj_val + K_ACC1*4], eax
  lea eax, [rbx + rcx]
  lea rdx, [r12 + rax*8]
  mov [kj_rec], rdx
  shl eax, 2
  mov [kj_val + K_OFF*4], eax
  lea rdx, [kj_hasx]
  ret
; .sstate: the instruction of index ecx leaves the block here.  In a short form's delay slot: the
; branch's ordinary template, which sets rbx and ds_target, and the instruction's fields again.
; Clobbers rax, rdx, r8-r11; keeps rcx.
.sstate:
  lea rax, [kj_sform]
  movzx eax, byte [rax + rcx]
  test eax, eax
  jz .ss_out
  push rcx
  push rax
  call .sbr
  pop rcx
  mov edx, t_btaken_d
  cmp ecx, 3
  je .ss_put
  movzx eax, al
  lea rdx, [kj_ops]
  movzx edx, word [rdx + rax*2]
  and edx, 1023
.ss_put:
  call kj_put
  pop rcx
  jmp .sfields
.ss_out:
  ret
; .sbr: ecx = the index of a short form's delay slot -> rax = its branch's record, with the fields set
; for it; r8 = its entry in kj_brf.  Clobbers r9-r11; keeps rcx.
.sbr:
  lea rax, [kj_sbr]
  mov rax, [rax + rcx*8]
  lea r11d, [rcx - 1]
  call .setf
  jmp .bent

; .setf: the fields of the instruction whose record is rax, at index r11d of the block (not K_ACC,
; K_ACC1, K_REC).  Keeps rax, rcx, rdx, r11; clobbers r8-r10.
.setf:
  mov r8, rax
  shr r8, 24
  movzx r8d, r8b                                  ; dst
  lea r9d, [r8*8 - KJ_RB]                         ; (from rdi: a byte)
  mov [kj_val + K_RD*4], r9d
  mov r8d, eax
  shr r8d, 8
  movzx r8d, r8b                                  ; rs
  lea r9d, [r8*8 - KJ_RB]
  mov [kj_val + K_RS*4], r9d
  mov r8, rax
  shr r8, 16
  movzx r8d, r8b                                  ; rt
  lea r9d, [r8*8 - KJ_RB]
  mov [kj_val + K_RT*4], r9d
  mov r10, rax
  sar r10, 32                                     ; imm
  mov [kj_val + K_IMM*4], r10d
  mov r9d, r10d
  and r9d, 31
  mov [kj_val + K_SA*4], r9d
  mov r9d, r10d
  and r9d, 63
  mov [kj_val + K_SA6*4], r9d
  mov r9d, r10d
  and r9d, 63                                     ; (0-31; the R10000: to 35)
  lea r9d, [r9*8 + r4k_t.cp0]
  mov [kj_val + K_C0*4], r9d
  movzx r9d, al                                   ; COP1: its operands' places, and the block's
  cmp r9d, R4K_OP_MFC1                            ; guard before its first COP1 instruction
  jb .nocop1
  cmp r9d, R4K_OP_SDC1
  ja .nocop1
  call .cop1
.nocop1:
  lea r9d, [rbx + r11]                            ; offsets in the page
  shl r9d, 2
  mov [kj_val + K_OFF*4], r9d
  lea r8d, [r9 + 8]
  mov [kj_val + K_OFF8*4], r8d
  lea r8d, [r9 + r10 + 4]
  mov [kj_val + K_BT*4], r8d
  ret

; .cop1 (from .setf): a COP1 record rax (imm r10): K_FS32 ... K_FD64 (kj_fdisp: fs = imm for MFC1 /
; DMFC1 / MTC1 / DMTC1, else rs; ft = rt; fd = imm[20:16]), and t_fguard once per block, before
; this instruction (whose exit stub it shares).  Keeps rax, rcx, rdx (.emit's class and template),
; r10, r11; clobbers r8, r9.
.cop1:
  push rax
  push rcx
  push rdx
  push r10
  push r11
  mov r8, rax
  movzx ecx, ah                                   ; rs
  cmp al, R4K_OP_DMTC1
  ja .c1fs
  mov ecx, r10d                                   ; (the moves: fs in imm)
  and ecx, 31
.c1fs:
  call kj_fdisp
  mov [kj_val + K_FS32*4], eax
  mov [kj_val + K_FS64*4], edx
  mov rcx, r8
  shr rcx, 16
  movzx ecx, cl                                   ; rt
  mov edx, r8d                                    ; (the indexed loads and stores: the FPR in imm)
  sub dl, R4K_OP_LWXC1
  cmp dl, R4K_OP_SDXC1 - R4K_OP_LWXC1
  cmovbe ecx, r10d
  call kj_fdisp
  mov [kj_val + K_FT32*4], eax
  mov [kj_val + K_FT64*4], edx
  mov ecx, r10d
  shr ecx, 16
  and ecx, 31                                     ; fd
  call kj_fdisp
  mov [kj_val + K_FD32*4], eax
  mov [kj_val + K_FD64*4], edx
  mov ecx, r10d                                   ; fr
  shr ecx, 24
  and ecx, 31
  call kj_fdisp
  mov [kj_val + K_FR32*4], eax
  mov [kj_val + K_FR64*4], edx
  mov rdx, r8                                     ; the condition's bit in FCR31: BC1x: rs,
  movzx ecx, dh
  cmp dl, R4K_OP_BC1TL
  jbe .c1cc
  shr rdx, 16
  movzx ecx, dl                                   ; MOVF, MOVT: rt,
  cmp r8b, R4K_OP_FPU
  jne .c1cc
  shr ecx, 2                                      ; MOVF.fmt, MOVT.fmt: cc = rt >> 2,
  mov eax, r10d
  and eax, 63
  cmp eax, 48
  jb .c1n
  mov ecx, r10d                                   ; C.cond: cc = fd >> 2 (the R10000's)
  shr ecx, 18
  and ecx, 7
  IF_R10K .c1n
  xor ecx, ecx
.c1n:
  mov eax, R4K_FCR31_C_BIT                        ; (bit 23, or 24 + cc)
  test ecx, ecx
  lea ecx, [rcx + 24]
  cmovz ecx, eax
.c1cc:
  and ecx, 31
  add ecx, r4k_t.fcc - R4K_FCR31_C_BIT
  mov [kj_val + K_CCD*4], ecx
  cmp byte [kj_fpg], 0
  jne .c1done
  mov byte [kj_fpg], 1
  mov edx, t_fguard_d
  call kj_put                                     ; (clobbers rax, rcx, rdx, r8-r11)
  IF_R10K .c1done
  mov edx, t_fguard2_d
  call kj_put
.c1done:
  pop r11
  pop r10
  pop rdx
  pop rcx
  pop rax
  ret

;
; kj_fdisp - FGR / FPR n (ecx) as the block's FR has it (kj_fr; r4k.inc 8): eax = the disp of its
; 32 bits (FR = 1: fpr[n]; FR = 0: fpr[n & ~1], the high half for an odd n), edx = the disp of the
; 64-bit register (FR = 1: fpr[n]; FR = 0: fpr[n & ~1]).
;
kj_fdisp:
  lea edx, [rcx*8 + r4k_t.fpr]
  mov eax, edx
  cmp byte [kj_fr], 0
  jne .r
  and edx, ~8                                     ; (fpr is 64-byte aligned in r4k_t)
  mov eax, edx
  test cl, 1
  jz .r
  add eax, 4
.r:
  ret

; kj_log - a profiler's record of the block just made (r4k_ctx_t.jit_log, r4k.inc 11), so that a
; sample of the host's rip in the JIT's memory can be named: the block's code [start, end), its
; first pc and that word's pa, the sampler's count when it was made (*jit_log_tick: a later block
; may reuse the memory after a flush), where each of its n instructions' code starts, and each
; one's operation id (2026-11-15: tools/r4kprof.py sums the JIT's samples by operation).
;     dd bytes (this record, a multiple of 8), n;  dq start, end, pc, pa, tick;  dd ioff[n];
;     db op[n];  dd endoff (2026-11-25: where the block's end - t_end_*, t_stub - starts, so
;     that tools/r4kprof.py tells a block's ends and entries from its instructions);  db kind
;     (kj_compile's kj_endkind; tools/r4kprof.py's ENDS names them; 0 none)
; In kj_compile at .table: r15 = the block, [kj_out] its end, r12 = record 0 of the page, ebx /
; esi = its first word / the word after its last, r13 = its pc, r14 = the context.
;   clobbers rax, rcx, rdx, r8, r9
kj_log:
  mov r8, [r14 + r4k_ctx_t.jit_log]
  cmp r8, [r14 + r4k_ctx_t.jit_log_end]
  jae .full                                       ; (the log is full: no more records)
  mov ecx, esi
  sub ecx, ebx                                    ; n
  lea eax, [rcx*4 + 48 + 5 + 7]                   ; (endoff and kind: 5)
  add eax, ecx                                    ; (the operations)
  and eax, ~7
  mov [r8], eax
  mov [r8 + 4], ecx
  mov [r8 + 8], r15
  mov rax, [kj_out]
  mov [r8 + 16], rax
  mov [r8 + 24], r13
  mov rax, [r12 - R4K_PG_REC]                     ; the page's pa
  lea rax, [rax + rbx*4]
  mov [r8 + 32], rax
  mov rax, [r14 + r4k_ctx_t.jit_log_tick]
  mov rax, [rax]
  mov [r8 + 40], rax
  xor edx, edx
  lea r9, [kj_ioff]
.i:
  cmp edx, ecx
  jae .o
  mov eax, [r9 + rdx*4]
  mov [r8 + 48 + rdx*4], eax
  inc edx
  jmp .i
.o:                                               ; the operations, after ioff[n]
  lea r9, [r8 + 48 + rcx*4]
  xor edx, edx
.oi:
  cmp edx, ecx
  jae .d
  lea eax, [rbx + rdx]
  mov al, [r12 + rax*8]                           ; (the record's low byte)
  mov [r9 + rdx], al
  inc edx
  jmp .oi
.d:
  mov eax, [kj_endoff]                            ; (after the operations, 2026-11-25)
  mov [r9 + rcx], eax
  mov al, [kj_endkind]
  mov [r9 + rcx + 4], al
  mov eax, [r8]
  add r8, rax
  mov [r14 + r4k_ctx_t.jit_log], r8
.full:
  ret

%include "r4kopt.asm"
