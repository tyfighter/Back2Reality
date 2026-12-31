;
; r4kopt.asm - the page JIT's second tier (2026-12-25): regions, for the code that runs most
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Included at the end of r4kjit.asm, whose blocks are the first tier.  A block there is a row of
;  templates: every guest register is in memory between two instructions, every load and store looks its
;  page up by itself.  A region is what the guest runs from one pc on: up to KO_MAXI instructions in basic
;  blocks, with the branches and loops among them and the small functions it calls.  Its code keeps guest
;  registers in the host's, checks one address for all the accesses near it, and stores nothing that is
;  written again before it is read.  docs/r4k.md "The second tier" has the reasons and the figures.
;
;  When.  A run of the CPU ends at a block's entry (r4k.asm kj_late), so where runs end is a sample of
;  where the time goes: each such end counts for its pc (R4K_PG_HOT, a byte a word), and at ko_hot the
;  region from that pc is made (ko_compile).  It takes the block's place in the page's table, and the
;  block's entry becomes a jump to it.
;
;  What.  The basic blocks reached from the pc by branches and jumps, those only that have run (ko_warm), on
;  ko_pgmax pages at most ("its pages" below).  A function that it calls is a part of it, with what that
;  calls in its turn, if it is small (ko_smax instructions with all of it, ko_depmax calls deep) and
;  returns: a copy of its own for each call, so that a return goes on inside.  An instruction without a
;  handler here (ko_list), a jump that isn't known, a call too large and what hasn't run end a region: all
;  state goes back to memory, and the ordinary ends and ways of r4kjit.asm go on from there.  So a region is
;  entered and left as a block is (r4kjit.asm's header): in r15 now, r14 the limit, r13 the page, rbx 0, rdi
;  and r11 the CPU's registers and translation cache.  Inside it those but r15, rbp and rsp are registers
;  like any other (ko_amask says which).  A region that would be too large is tried again at half its size.
;
;  Registers.  What a guest register holds is described while the code is made (ko_t, "the state"): the
;  host register it is in, if any, and what is known of it there:
;     KF_DIRTY  its home in r4k_t is older
;     KF_S32    the value is a sign-extended 32-bit one
;     KF_ZEXT   the host register's upper half is 0 (the low half counts: a 32-bit result, not extended)
;     KF_CANON  the host register holds all 64 bits as the guest has them
;     KF_CONST  known when the code is made: no host register, its home older
;  A 32-bit operation leaves KF_S32 | KF_ZEXT; the extension is made where all 64 bits are needed, which in
;  a program with 32-bit addresses is seldom.  (An address of the kernel's needs it: its upper bits are
;  set.)  Each basic block begins with the state its first way in had (a snapshot); every other
;  way in makes its state the same (ko_conform).  Before a loop, what the loop uses is loaded.  A loop that
;  has a second way in, past its head, knows nothing there but what every way in can give.
;
;  Precise state.  An instruction that faults (a miss that is no refill, a NaN, a device's page) hasn't
;  changed anything: its stub, in the memory's cold part, writes the registers back and leaves it to the
;  interpreter, as t_stub does.  In a delay slot it is the branch that is left to it: a branch evaluated
;  twice does no harm, and what the branch reads lives as long as its slot.  In a user program a register
;  that every way on writes before it reads it is not written back then (ko_t.exact = 0): a signal's handler
;  that looks at it finds an older value of it.  The kernel's code, whose handlers may go on somewhere
;  else, has every register written back, and so has everything with exact block ends (the tests: -S has
;  the programs' way).
;
;  Addresses.  Accesses through one value of a base register, close to each other, share one check (a
;  group): the first looks the page up, and that all of them are inside it; the page's host address stays
;  in a register for the others.  A check that fails for more than a missing translation (the accesses
;  span two pages, or one of them stores where the page can't be written directly) leaves the region, and
;  a word where that happens often is marked: first no check there covers more than its own bytes, then it
;  isn't a part of regions at all, and the region is undone each time, to be made again (ko_exit).
;
;  Its pages.  The code goes from one page to another without a look at the translation, so it rests on
;  what those pages were translated to: "What a region rests on".  A page whose words change ends the
;  regions that have words of it (r4kjit.asm kj_kill_page: ko_retire).
;
;  Is it right?  ko_vfy (b2r --regions check) has the interpreter do again what each region did, and
;  compares ("the check of the regions against the loop").  The test programs run with a region from every
;  block (test/ko.inc: -K).  What it can't see: a fault in how a region is left when an access faults.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

KO_MAXI      equ 640                              ; instructions in a region, at most
KO_MAXB      equ 160                              ; basic blocks
KO_MAXFX     equ 2048                             ; jumps whose target isn't made yet
KO_MINTRY    equ 24                               ; a region too large is tried again at half its size, down to this
KO_COLDMAX   equ KJ_BLOCK_MAX - 8192              ; a region's stubs, at most (bytes)
KO_NG        equ 10                               ; groups known at once

; virtual registers: what a host register can hold
KV_HI        equ 32
KV_LO        equ 33
KO_NP        equ 8                                ; its pages at most, and its contexts (itself and
KO_NCX       equ 16                               ; the calls taken in)
KO_MAXSM     equ 64                               ; (ko_small) block starts
KV_FCC       equ 34                               ; 34-41: the FPU's conditions, a byte 0 or 1 each
KV_COND      equ 42                               ; a branch's condition over its delay slot (r4k_t.ko_cond)
KV_GRP       equ 43                               ; 43-52: the groups' host addends (r4k_t.ko_grp)
KV_GDL       equ KV_GRP + KO_NG                   ; 53-62: minus the address of their pages
KV_N         equ KV_GDL + KO_NG
%if KV_N > 64
  %error "KV_N"
%endif
KV_ALL       equ ((1 << KV_COND) - 1) & ~1        ; the guest's: live where a region is left
KV_NONE      equ 0xff                             ; (hv: a free host register; vloc: in memory)
KV_KEEP      equ 0xfe                             ; (hv: not one of the region's)

KF_DIRTY     equ 1
KF_S32       equ 2
KF_ZEXT      equ 4
KF_CANON     equ 8
KF_CONST     equ 16
KF_Z         equ KF_S32 | KF_ZEXT                 ; a 32-bit result
KF_X         equ KF_S32 | KF_CANON                ; ... sign-extended
KF_SMALL     equ KF_S32 | KF_ZEXT | KF_CANON      ; 0 .. 2^31 - 1
; an FPR's: KF_DIRTY and
KF_SGL       equ 32                               ; only the low 32 bits are in the host register: the
                                                  ; upper half is at home
KF_HZ        equ 64                               ; the host register's bits 63:32 are 0

; the host's registers by number
HAX equ 0
HCX equ 1
HDX equ 2
HBX equ 3
HSP equ 4
HBP equ 5
HSI equ 6
HDI equ 7

; an instruction of the region
struc ko_ins
  .rec:            resq 1                         ; the decoded record
  .live:           resq 1                         ; the virtual registers live after it
  .flive:          resq 1                         ; the FPRs' halves live after it: low 31:0, high 63:32
  .use:            resq 1
  .def:            resq 1
  .fuse:           resq 1
  .fdef:           resq 1
  .w:              resw 1                         ; its place: its page in the region << 10 | its word there
  .op:             resb 1
  .cls:            resb 1                         ; KU_*
  .br:             resd 1                         ; a delay slot's: its branch in ko_i, else -1
endstruc
%if ko_ins_size != 64
  %error "ko_ins"
%endif

; a basic block
KT_FALL      equ 0                                ; goes on to s1
KT_COND      equ 1                                ; a branch and its slot, the last two: s0 taken, s1 not
KT_LIKELY    equ 2                                ; a likely branch, the last: s0 (its slot is a block of its
                                                  ; own there) taken, s1 not
KT_GOTO      equ 3                                ; J or `b' and its slot: on to s0
KT_JAL       equ 4                                ; a call to a known pc and its slot
KT_JALR      equ 5
KT_JR        equ 6
KT_JX        equ 7                                ; J to a page that isn't in the region, and its slot
KT_CALL      equ 8                                ; a call that is in the region: s0 the callee's first block
KT_RETC      equ 9                                ; its return (JR $ra: nothing there writes $ra): on to s0
KT_RET       equ 10                               ; ... the same, if $ra is what the call left there
KT_ICALL     equ 11                               ; a JALR, if it goes where the region has it: s0
struc ko_bb
  .first:          resd 1                         ; its instructions in ko_i
  .n:              resd 1
  .s0:             resd 1                         ; where it goes on: a block's number; KO_OUT | an
  .s1:             resd 1                         ; offset from the page's start (which may be outside)
  .term:           resb 1
  .seen:           resb 1                         ; (the walk's) 1 on the way, 2 done
  .hdr:            resb 1                         ; 1: a way back leads here
  .has:            resb 1                         ; 1: its snapshot is there
  .npred:          resd 1                         ; ways in ...
  .nfwd:           resd 1                         ; ... that aren't a loop's way back (2 where a loop has another
                                                  ; way in than its head)
                   resd 1
  .use:            resq 1                         ; read before written
  .def:            resq 1                         ; written
  .fuse:           resq 1
  .fdef:           resq 1
  .in:             resq 1                         ; live at its start
  .out:            resq 1                         ; ... and at its end
  .fin:            resq 1
  .fout:           resq 1
  .code:           resq 1                         ; its code, when made
  .late:           resq 1                         ; (a header's) the stub for a check that is due
  .s32:            resq 1                         ; K(s32) at its start
  .w:              resd 1                         ; its first word's key (ko_walk)
  .ord:            resd 1                         ; its place in the order (ko_ord)
  .loop:           resd 1                         ; the innermost loop's header, -1: none
  .coff:           resd 1
  .eoff:           resq 1                         ; (the profiler's log) where its end's code starts, and stops
  .cend:           resq 1
endstruc
KO_OUT       equ 0x40000000
KO_NJ        equ 2 * KO_NP + 2                    ; jumps to one stub (the most: ko_pchk's)

; the state while the code is made
struc ko_t
  ; the state proper: what a snapshot keeps
  .vloc:           resb 64                        ; a virtual register's host register, KV_NONE in memory
  .vfl:            resb 64                        ; KF_*
  .vcon:           resd 64                        ; KF_CONST's value
  .hv:             resb 16                        ; a host register's virtual one, KV_NONE, KV_KEEP
  .floc:           resb 32                        ; an FPR's xmm register
  .ffl:            resb 32
  .hx:             resb 16                        ; an xmm register's FPR
  .gbase:          resb KO_NG                     ; a group's base register, KV_NONE: no group
  .gst:            resb KO_NG                     ; 1: its check was a store's
  .galn:           resb KO_NG                     ; its base is so much above a multiple of gmask + 1
  .gmask:          resb KO_NG                     ; 0: not known, 1, 3, 7
  .glo:            resd KO_NG                     ; the displacements from the base's value now that were
  .ghi:            resd KO_NG                     ; checked: [glo, ghi)
  .gz:             resb KO_NG                     ; 1: when the base's host register had 0 above its 32 bits
                   alignb 4
  .pend:           resd 1                         ; the instructions done and not yet in r15
  .wmk:            resb 1                         ; r4k_t.wrote is set
                   alignb 8
  .ks_end:
  ; one instruction's
  .lvb:            resq 1                         ; what is live before it ...
  .flvb:           resq 1                         ; ... of the FPRs' halves
  .lw:             resd 1                         ; the word a fault leaves the region at (a delay slot's:
  .lp:             resd 1                         ; its branch's), the instructions before that one
  .lock:           resd 1                         ; host registers its code uses: not to be given away
  .lockx:          resd 1
  .lockz:          resd 1                         ; those of them that hold $zero for this instruction
  .d:              resd 1                         ; operands' host registers
  .s:              resd 1
  .t:              resd 1
  .u:              resd 1
  .a:              resd 1                         ; an access: [a + x + ad]
  .x:              resd 1                         ; (-1: none)
  .ad:             resd 1
  .sz:             resd 1                         ; its bytes
  .st:             resd 1                         ; 1: a store
  .bdisp:          resd 1                         ; its displacement from the base
  .bvr:            resd 1                         ; the base's virtual register
  .lane:           resd 1                         ; what its host address is xored with (3 a byte, 2 a half)
  .g:              resd 1                         ; its group, -1: none
  .gh:             resd 1                         ; ... the host registers of its addend
  .gd:             resd 1                         ; ... and minus its page's address (-1: not wanted)
  .rlo:            resd 1                         ; what a check is for (ko_range): [rlo, rhi) from the base,
  .rhi:            resd 1
  .rst:            resd 1                         ; 1: a store is among it
  .rm:             resd 1                         ; base + rma is a multiple of rm + 1
  .rma:            resd 1
  .own:            resd 1                         ; the instruction's own access, from K(p)
  .rn:             resd 1                         ; the accesses that come later in the block
  .back:           resq 1                         ; (a check's slow way back)
  .p:              resd 1                         ; the base's host register
  .cc:             resd 1                         ; a compare: its condition (CC_*) ...
  .cw:             resd 1                         ; ... and width (XW, 0)
  .v:              resd 1                         ; a virtual register of the handler's
  .eb:             resd 1                         ; (ko_edge) the block it goes to
  .loc_end:
  .xn:             resd 1                         ; the block's end, in instructions from r15
  .retry:          resq 1                         ; where a miss tries again
  .after:          resq 1                         ; what follows its compare
  .nj:             resd 1                         ; the jumps to the stub ...
                   resd 1
  .j:              resq KO_NJ                     ; ... their rel32s
  ; the region's
  .hot:            resq 1                         ; (the write pointer's other part's)
  .iscold:         resd 1
  .amask:          resd 1                         ; the host registers it may use
  .page:           resq 1                         ; the page's va
  .user:           resb 1                         ; made in user mode
  .eager:          resb 1                         ; an address is extended first (not a program's)
  .exact:          resb 1                         ; everything written back at a fault
  .xend:           resb 1                         ; exact ends (r4k_ctx_t.jit_soft = 0)
  .fr:             resb 1                         ; Status.FR
  .daz:            resb 1                         ; FCR31.FS: denormals are 0 to a compare
  .hasfp:          resb 1                         ; it has operations of the FPU,
  .has64:          resb 1                         ; ... 64-bit ones,
  .hasx4:          resb 1                         ; ... MIPS IV's,
  .hassub:         resb 1                         ; ... bytes' or halfwords' stores,
  .needva:         resb 1                         ; ... code that is for this va of its page alone
  .fail:           resb 1                         ; the region can't be made
  .fpok:           resb 1                         ; the FPU is as a region wants it now
  .all:            resb 1                         ; (tests) take in what has never run, too
  .nloops:         resb 1
                   resb 1
  .nins:           resd 1
  .nbb:            resd 1
  .nfx:            resd 1
  .cb:             resd 1                         ; the block being made
  .ci:             resd 1                         ; the instruction
  .nord:           resd 1
  .cend:           resd 1                         ; the instruction after the block's last
  .entry:          resd 1                         ; the first word
  .b0:             resd 1                         ; its block
  .nfirst:         resd 1                         ; the blocks that have a first word of their own
  .qh:             resd 1                         ; (ko_walk's queue)
  .qt:             resd 1
  .gnext:          resd 1                         ; the group to go next
                   resd 1
  .brec:           resq 1                         ; the branch's record
  .bsp:            resq 1                         ; (ko_build's stack)
  .s32:            resq 1                         ; the virtual registers whose value is a sign-extended
                                                  ; 32-bit one here
  .s32g:           resq 1                         ; ... those the entry looks at
  .old:            resq 1                         ; the block the region takes the place of ...
  .oldn:           resd 1                         ; ... its instructions (exact ends), the length of its
  .oldk:           resd 1                         ; entry check
  .start:          resq 1                         ; the region
  .nway:           resd 1                         ; its ways out
  .naddr:          resq 1                         ; exact ends: where its entry's count is
  .entx:           resq 1                         ; its entry check's jump (rel32)
  .cord:           resd 1                         ; the block being made: its place in the order
  .cc2:            resd 1                         ; (ko_brcmp)
  .bcond:          resb 1                         ; (kt_cond) 0: the compare is still to come; 1, 2: not
                                                  ; taken, taken; 3: the condition is in KV_COND
                   resb 3
  .ngj:            resd 1                         ; the entry's guards: their jumps (ko_gj)
  .cbody:          resd 1                         ; the first instruction of the block's end
  .maxi:           resd 1                         ; how many instructions the walk takes
  .gmap:           resb KO_NG                     ; (ko_conform) a group's number + 1 in the state now
                   alignb 8
  .ebp:            resq 1                         ; (ko_way) block K(eb)
  .endp:           resq 1                         ; (the profiler's log) where the block's end starts
  .lu:             resq 1                         ; a loop's (ko_lmask): the registers it reads, writes,
  .ld:             resq 1
  .ldx:            resq 1                         ; ... writes by a load
  .fu:             resq 1                         ; ... the FPRs' halves
  .fd:             resq 1
  .lst:            resd 1                         ; ... 1: it stores
  .cap:            resd 1
  .hch:            resq 1                         ; (ko_header) those that are held,
  .hkc:            resq 1                         ; ... that stay constants
  .fhi:            resd 1                         ; ... the FPRs whose upper half it uses,
  .fwr:            resd 1                         ; ... that it writes
  .sth:            resd 1                         ; (ko_stubh) the helper
  .mvx:            resd 1                         ; (ko_moves) 1: xmm registers
  .nmade:          resd 1                         ; instructions made (the log)
                   resd 1
  .fr10:           resb 1                         ; 1: a single's upper half is cleared (R10000, FR = 1)
                   resb 3
  .lcp:            resq 1                         ; the counts of the loop around (ko_lc)
  .hsn:            resq 1                         ; its header's snapshot, 0: none
  .cbase:          resq 1                         ; the region's first stub byte
  ; its pages (the first is the entry's) and calls
  .pva:            resq KO_NP                     ; a page's va,
  .prec:           resq KO_NP                     ; ... its record 0,
  .pmap:           resb KO_NP                     ; ... 1: it comes from the translation cache (the entry looks)
  .npg:            resd 1
  .pused:          resd 1                         ; the pages the blocks made are in
  .curp:           resd 1                         ; the page of the code being made
  .ncx:            resd 1                         ; contexts
  .nlead:          resd 1
  .pgmax:          resd 1                         ; how many it may have
  .pgadd:          resd 1                         ; 1: ko_page may take one in
  .smn:            resd 1                         ; (ko_small) block starts, instructions, calls, 1: it returns
  .smc:            resd 1
  .smk:            resd 1
  .smr:            resd 1
  .smq:            resd 1
  .dep:            resd 1                         ; (ko_call) how deep, where to, the pages before,
  .cnpg:           resd 1
  .cret:           resd 1                         ; ... where it returns to, where it starts
  .cent:           resd 1
                   resd 1
  .tgt:            resq 1
  .tail:           resq 1                         ; the last instructions of its exits (ko_entry)
  .pchk:           resq 1                         ; its check of its own pages after a miss (ko_pchk), 0: none
  .pset:           resq 1                         ; ... the set of them there (KS_*), ...
  .num:            resd 1                         ; ... its number (r4k_t.ko_stamps), ...
  .salt:           resd 1                         ; ... how many had it before, ...
  .nset:           resd 1                         ; ... how many pages it has, ...
  .shared:         resd 1                         ; ... and whether another region gave it the number
  .nowat:          resq 1                         ; where the r15 of the CPU is, which waits meanwhile (ko_bring)
  .owner:          resq 1                         ; the last region made with the entry's word: its start (-1: none)
endstruc

; In front of a region's start, for ko_retire:
KH_REC       equ 0                                ; its entry's record
KH_OLD       equ 8                                ; the block it replaced ...
KH_WAS       equ 16                               ; ... and that one's first bytes, a jump here now
KH_HOT       equ 24                               ; its entry's count in the page (R4K_PG_HOT)
KO_HEAD      equ 32

; A place in a region: its key: context << 13 | page << 10 | word.  A call taken in has a context of its own,
; so a function called from two places is there twice, and its return knows where to.
KO_KCX       equ 13                               ; (the context's first bit)
KO_KPG       equ KO_NP * 1024 - 1                 ; (a key's page and word)
struc ko_nd                                       ; what the walk knows of it
  .gen:            resd 1                         ; ko_ngen's value then
  .blk:            resw 1                         ; the block that starts there + 1
  .fl:             resb 1                         ; KL_*
  .cx:             resb 1                         ; a call: its callee's context, 0: not in the region
endstruc
struc ko_cx                                       ; a context
  .ent:            resd 1                         ; its first word's key
  .ret:            resd 1                         ; where it returns to: a key
  .par:            resd 1                         ; the caller's
  .dep:            resd 1                         ; how deep
  .pc:             resq 1                         ; its first pc
  .rpc:            resq 1                         ; the pc it returns to
  .wra:            resd 1                         ; 1: it writes $ra
                   resd 1
endstruc
KS_BYTES     equ (ko_t.ks_end + 7) / 8 * 8

section .bss
alignb 64
ko_g:        resb ko_t_size
alignb 64
ko_i_ptr:    array KO_MAXI * ko_ins_size
ko_b_ptr:    array KO_MAXB * ko_bb_size
ko_snap_ptr: array KO_MAXB * KS_BYTES
ko_tmpks:    resb KS_BYTES                        ; (a second way out's state)
ko_fxa_ptr:  array KO_MAXFX * 8                   ; jumps to blocks not made yet: the rel32
ko_fxb_ptr:  array KO_MAXFX * 4                   ; ... the block
ko_ord:      resd KO_MAXB
ko_stk:      resd 1024
ko_lead:     resd KO_MAXB                         ; the keys of the words blocks start at, as they were found
ko_cxs:      resb KO_NCX * ko_cx_size
ko_sm:       resd KO_MAXSM                        ; (ko_small) a block's start | its depth << 16
ko_node_ptr: array KO_NCX * KO_NP * 1024 * ko_nd_size
KO_NDEP      equ 0x40000
ko_pgd_ptr:  array 2 * KO_NDEP * 8                ; (R4K_PG_DEP) a region with its words; the next
ko_dflush:   resq 1                               ; r4k_ctx_t.nflush when the list was empty last
ko_ndep:     resd 1                               ; entries used, those given back
ko_dfree:    resd 1
ko_ngen:     resd 1
ko_rid:      resd 1                               ; the last region's number (R4K_PG_OWN)
ko_rstart_ptr: array 0x10000 * 8                  ; where each one starts
ko_sown_ptr: array R4K_KO_NST * 8                 ; each number's set of pages (KS_*), 0: none
ko_ssalt_ptr: array R4K_KO_NST * 2                ; ... and how many it has stood for
             alignb 16
ko_set:      resq 2 * KO_NP                       ; the set of the region being made
ko_snum:     resd 1                               ; which of four numbers is the next to stand for another set
ko_onepg:    resd 1                               ; the region being made: 1, 2: one page only, for want of a number
ko_h:        resq 256                             ; an operation's handler (ko_list), 0: none
ko_c:        resb 256                             ; its KU_* class
ko_spare:    resb ko_ins_size
ko_made:     resq 1                               ; regions made
ko_many:     resq 1                               ; ... with code of five pages or more
ko_failed:   resq 1                               ; ... given up
             alignb 8
ko_dbg:      resq 8                               ; the last one: its code, its stubs, page, instructions
ko_all:      resd 1                               ; (tests) 1: every block gets its region at once
section .data
align 4
ko_hot:      dd 32                                ; ends at a pc that make its region (ko_compile), 0: none
  db 'KOTUNE1:'
ko_pgmax:    dd KO_NP                             ; a region's pages at most
ko_depmax:   dd 3                                 ; calls taken in: how deep, and how large a function (with all
ko_smax:     dd 128                               ; it calls), in instructions
ko_hmin:     dd 0                                 ; a way out of a branch is followed if the late checks have
                                                  ; found its first word so often (R4K_PG_HOT)
ko_big:      dd 0                                 ; from so many instructions on, rdi and r11 stay what they
                                                  ; are in a block: shorter code
ko_size:     dd KO_MAXI - 2                       ; a region's instructions, at most
ko_regn:     dd 3                                 ; (large ones) how many registers it takes that a block uses
ko_maxi:     dd 0                                 ; (debugging) the last one of ko_max: of so many instructions
ko_max:      dq 0                                 ; (debugging) at most so many regions, 0: no limit
ko_pclo:     dd 0                                 ; (debugging) only those whose entry's low 32 bits are in here
ko_pcn:      dd 0                                 ; [pclo, pclo + pcn), 0: all
ko_mpc:      dd 0                                 ; (debugging) maxi is for the region that starts here
ko_vfy:      dd 0                                 ; (debugging) 1: the loop does again what a region did, and the
                                                  ; two are compared (ko_vent)
ko_chk:      dd 0                                 ; (testing) 1: no address check passes: every load and store
                                                  ; that has one goes to its stub, and leaves the region
ko_old:      dd 0                                 ; (testing) 1: what a register has before an instruction that
                                                  ; may take an exception writes it lives till then: for a
                                                  ; handler that goes on behind the instruction; and all that a
                                                  ; jump whose slot took one would have had for the words behind
section .text
global ko_exit, ko_remap, ko_undone                ; (names for the debugger)
global ko_compile, ko_hot, ko_all, ko_max, ko_maxi, ko_made, ko_many, ko_failed, ko_dbg, ko_chk, ko_old, ko_vfy
section .text

%define K(x) r13 + ko_t. %+ x

; ── the encoder ─────────────────────────────────────────────────────────────────────────────────
; An operation's descriptor: its opcode byte, map (0 none, 1 0F, 2 0F38, 3 0F3A), mandatory prefix (1 66,
; 2 F3, 3 F2), W, and whether its registers are byte registers (sil and the others want a REX prefix).
%define XO(opc, map, pp) ((opc) | (map) << 8 | (pp) << 12)
XW           equ 1 << 15                          ; 64 bits
XB_R         equ 1 << 16                          ; the reg operand is a byte
XB_M         equ 1 << 17                          ; the r/m operand is a byte register
XVL           equ 1 << 18                          ; (VEX.L)

XADD_         equ XO(0x03, 0, 0)                   ; op reg, r/m
XOR_         equ XO(0x0B, 0, 0)
XAND         equ XO(0x23, 0, 0)
XSUB         equ XO(0x2B, 0, 0)
XXOR         equ XO(0x33, 0, 0)
XCMP         equ XO(0x3B, 0, 0)
XTEST_        equ XO(0x85, 0, 0)
XMOV         equ XO(0x8B, 0, 0)                   ; mov reg, r/m
XMOVS        equ XO(0x89, 0, 0)                   ; mov r/m, reg
XMOVSB       equ XO(0x88, 0, 0) | XB_R            ; mov r/m8, reg8
XMOVSW       equ XO(0x89, 0, 1)                   ; mov r/m16, reg16
XLEA_        equ XO(0x8D, 0, 0)
XMOVSXD      equ XO(0x63, 0, 0) | XW
XMOVSX8      equ XO(0xBE, 1, 0) | XW
XMOVSX16     equ XO(0xBF, 1, 0) | XW
XMOVZX8      equ XO(0xB6, 1, 0)
XMOVZX16     equ XO(0xB7, 1, 0)
XIMUL        equ XO(0xAF, 1, 0)
XCMOV        equ XO(0x40, 1, 0)                   ; + the condition
XSETCC       equ XO(0x90, 1, 0) | XB_M            ; + the condition (reg 0)
XGRP3        equ XO(0xF7, 0, 0)                   ; /2 not, /3 neg, /4 mul, /5 imul, /6 div, /7 idiv
XGRP5D       equ XO(0xFF, 0, 0)                   ; /2 call, /4 jmp
XSHI         equ XO(0xC1, 0, 0)                   ; /4 shl, /5 shr, /7 sar, imm8
XRORX        equ XO(0xF0, 3, 3)                   ; (VEX) rorx reg, r/m, imm8
XSHLX        equ XO(0xF7, 2, 1)                   ; (VEX) reg, r/m, vvvv
XSARX        equ XO(0xF7, 2, 2)
XSHRX        equ XO(0xF7, 2, 3)
XMOVBE       equ XO(0xF0, 2, 0)
; the FPU's (VEX, map 1): pp 0 ps, 1 pd, 2 ss, 3 sd
XVMOVLS      equ XO(0x10, 1, 2)                   ; vmovss xmm, m32
XVMOVSS_     equ XO(0x11, 1, 2)                   ; vmovss m32, xmm
XVMOVLD      equ XO(0x10, 1, 3)                   ; vmovsd xmm, m64
XVMOVSD_     equ XO(0x11, 1, 3)
XVMOVAPS     equ XO(0x28, 1, 0)
XVMOVD       equ XO(0x6E, 1, 1)                   ; vmovd xmm, r/m32 (W: vmovq)
XVMOVD_      equ XO(0x7E, 1, 1)                   ; vmovd r/m32, xmm (W: vmovq)
XVPSHUFD     equ XO(0x70, 1, 1)
XVUCOMI      equ XO(0x2E, 1, 0)                   ; (pp 0: ss, 1: sd)
XVXORPS      equ XO(0x57, 1, 0)
XVANDPS      equ XO(0x54, 1, 0)
XVPINSRD     equ XO(0x22, 3, 1)                   ; vpinsrd xmm, vvvv, r/m32, imm8
XVPEXTRD     equ XO(0x16, 3, 1)                   ; vpextrd r/m32, xmm, imm8
XVINSERTPS   equ XO(0x21, 3, 1)
XVCVTDQ2PD   equ XO(0xE6, 1, 2)
XBZHI        equ XO(0xF5, 2, 0)                   ; (VEX) bzhi reg, r/m, vvvv
XANDN        equ XO(0xF2, 2, 0)                   ; (VEX) andn reg, vvvv, r/m
XXCHG        equ XO(0x87, 0, 0)
XIMULI       equ XO(0x69, 0, 0)                   ; imul reg, r/m, imm32
XTESTB       equ XO(0x84, 0, 0) | XB_R

align 16
x_pp:        db 0, 0x66, 0xF3, 0xF2

; x_rr: eax = operation, ecx = reg, edx = r/m, a register.  x_rm: r/m is [edx + r8d].  x_rmx: [edx + r9d +
; r8d].  x_vrr, x_vrm, x_vrmx: the VEX forms, r10d = vvvv.  All write at rdi.  Clobber rax, r10, r11.
x_rr:
  mov r11d, edx
  shr r11d, 3
  and r11d, 1
  bt ecx, 3
  jnc .r
  or r11d, 4
.r:
  call x_pre
x_mrr:                                            ; the ModRM byte: registers
  mov eax, ecx
  and eax, 7
  shl eax, 3
  mov r11d, edx
  and r11d, 7
  lea eax, [rax + r11 + 0xC0]
  stosb
  ret
x_rm:
  or r9d, -1
x_rmx:
  call x_rxb
  call x_pre
  jmp x_mem
x_vrr:
  mov r11d, edx
  shr r11d, 3
  and r11d, 1
  bt ecx, 3
  jnc .r
  or r11d, 4
.r:
  call x_vex
  jmp x_mrr
x_vrm:
  or r9d, -1
x_vrmx:
  call x_rxb
  call x_vex
  jmp x_mem

x_rxb:                                            ; r11d = R << 2 | X << 1 | B
  mov r11d, edx
  shr r11d, 3
  and r11d, 1
  bt ecx, 3
  jnc .r
  or r11d, 4
.r:
  cmp r9d, 8
  jl .x
  or r11d, 2
.x:
  ret

x_pre:                                            ; prefix, REX (r11d: RXB), map, opcode
  push rax
  mov r10d, eax
  shr r10d, 12
  and r10d, 3
  jz .np
  lea rax, [x_pp]
  mov al, [rax + r10]
  stosb
  mov rax, [rsp]
.np:
  test eax, XW
  jz .nw
  or r11d, 8
.nw:
  test r11d, r11d
  jnz .rex
  test eax, XB_R
  jz .nbr
  cmp ecx, 4
  jae .rex                                        ; (sil, dil: not dh, bh)
.nbr:
  test eax, XB_M
  jz .nrex
  cmp edx, 4
  jb .nrex
.rex:
  lea eax, [r11 + 0x40]
  stosb
  mov rax, [rsp]
.nrex:
  mov r10d, eax
  shr r10d, 8
  and r10d, 3
  jz .op
  mov al, 0x0F
  stosb
  cmp r10d, 2
  jb .op
  mov al, 0x38
  je .m
  mov al, 0x3A
.m:
  stosb
.op:
  pop rax
  stosb
  ret

x_vex:                                            ; the VEX prefix (r11d: RXB, r10d: vvvv), opcode
  push rax
  push rbx
  mov ebx, r10d
  not ebx
  and ebx, 15
  shl ebx, 3                                      ; ~vvvv
  mov r10d, eax
  shr r10d, 12
  and r10d, 3
  or ebx, r10d                                    ; | pp
  test eax, XVL
  jz .nl
  or ebx, 4
.nl:
  mov r10d, eax
  shr r10d, 8
  and r10d, 3                                     ; the map
  cmp r10d, 1
  jne .long
  test r11d, 3
  jnz .long
  test eax, XW
  jnz .long
  mov al, 0xC5                                    ; two bytes
  stosb
  mov eax, r11d
  shl eax, 5                                      ; (R << 7)
  xor eax, 0x80
  and eax, 0x80
  or eax, ebx
  stosb
  jmp .op
.long:
  test eax, XW
  jz .nw
  or ebx, 0x80
.nw:
  mov al, 0xC4
  stosb
  mov eax, r11d
  shl eax, 5
  xor eax, 0xE0
  or eax, r10d
  stosb
  mov eax, ebx
  stosb
.op:
  pop rbx
  pop rax
  stosb
  ret

x_mem:                                            ; ModRM, SIB, displacement: ecx, [edx + r9d + r8d]
  mov r10d, ecx
  and r10d, 7
  shl r10d, 3                                     ; reg
  mov r11d, edx
  and r11d, 7
  mov eax, 0x80                                   ; mod: a dword, a byte, none
  push rcx
  movsx ecx, r8b
  cmp ecx, r8d
  pop rcx
  jne .mod
  mov eax, 0x40
  test r8d, r8d
  jnz .mod
  cmp r11d, 5                                     ; (rbp, r13 want one)
  je .mod
  xor eax, eax
.mod:
  or r10d, eax
  test r9d, r9d
  jns .sib
  cmp r11d, 4                                     ; (rsp, r12: a SIB byte)
  je .sib0
  lea eax, [r10 + r11]
  stosb
  jmp .disp
.sib0:
  lea eax, [r10 + 4]
  stosb
  mov al, 0x24
  stosb
  jmp .disp
.sib:
  lea eax, [r10 + 4]
  stosb
  mov eax, r9d
  and eax, 7
  shl eax, 3
  or eax, r11d
  stosb
.disp:
  test r10d, 0x80
  jnz .d32
  test r10d, 0x40
  jz .out
  mov eax, r8d
  stosb
.out:
  ret
.d32:
  mov eax, r8d
  stosd
  ret

; The calls' shorthand: an operand is a register's number or a field of ko_t ([K(d)]).
%macro ERR 3                                      ; operation, reg, r/m
  mov ecx, %2
  mov edx, %3
  mov eax, %1
  call x_rr
%endmacro
%macro ERM 4                                      ; operation, reg, base, disp
  mov ecx, %2
  mov edx, %3
  mov r8d, %4
  mov eax, %1
  call x_rm
%endmacro
%macro ERX 5                                      ; operation, reg, base, index (-1: none), disp
  mov ecx, %2
  mov edx, %3
  mov r9d, %4
  mov r8d, %5
  mov eax, %1
  call x_rmx
%endmacro
%macro EVR 4                                      ; operation, reg, vvvv, r/m
  mov ecx, %2
  mov r10d, %3
  mov edx, %4
  mov eax, %1
  call x_vrr
%endmacro
%macro EVM 5                                      ; operation, reg, vvvv, base, disp
  mov ecx, %2
  mov r10d, %3
  mov edx, %4
  mov r8d, %5
  mov eax, %1
  call x_vrm
%endmacro
%macro EVX 6                                      ; operation, reg, vvvv, base, index, disp
  mov ecx, %2
  mov r10d, %3
  mov edx, %4
  mov r9d, %5
  mov r8d, %6
  mov eax, %1
  call x_vrmx
%endmacro
%macro EB 1                                       ; a byte
  mov al, %1
  stosb
%endmacro
%macro ED 1                                       ; a dword
  mov eax, %1
  stosd
%endmacro

; x_ri: an ALU operation (ecx: 0 add, 1 or, 4 and, 5 sub, 6 xor, 7 cmp) on register edx with the signed
; immediate r8d; eax = XW or 0.  Clobbers rax, r10, r11.
x_ri:
  push r8
  movsx r10d, r8b
  cmp r10d, r8d
  je .b
  or eax, XO(0x81, 0, 0)
  call x_rr
  pop rax
  stosd
  ret
.b:
  or eax, XO(0x83, 0, 0)
  call x_rr
  pop rax
  stosb
  ret
%macro ERI 4                                      ; /n, register, immediate, XW or 0
  mov ecx, %1
  mov edx, %2
  mov r8d, %3
  mov eax, %4
  call x_ri
%endmacro

; x_movi: register ecx = the sign-extended r8d, flags kept.  x_movz: ... the zero-extended one.
; Clobber rax, r10, r11.
x_movi:
  test r8d, r8d
  js .neg
x_movz:                                           ; (mov r32, imm32)
  bt ecx, 3
  jnc .r
  mov al, 0x41
  stosb
.r:
  mov eax, ecx
  and eax, 7
  or eax, 0xB8
  stosb
  mov eax, r8d
  stosd
  ret
x_movi.neg:                                       ; mov r64, imm32
  push rdx
  mov edx, ecx
  xor ecx, ecx
  mov eax, XO(0xC7, 0, 0) | XW
  call x_rr
  mov ecx, edx
  pop rdx
  mov eax, r8d
  stosd
  ret
; x_movq: register ecx = rax.  Clobbers rax, r8, r10, r11.
x_movq:
  movsxd r8, eax
  cmp r8, rax
  je x_movi
  mov r8d, eax
  cmp r8, rax
  je .z32
  push rax
  mov eax, ecx
  shr eax, 3
  or eax, 0x48
  stosb
  mov eax, ecx
  and eax, 7
  or eax, 0xB8
  stosb
  pop rax
  stosq
  ret
.z32:
  bt ecx, 3
  jnc .r
  mov al, 0x41
  stosb
.r:
  mov eax, ecx
  and eax, 7
  or eax, 0xB8
  stosb
  mov eax, r8d
  stosd
  ret

; x_jcc: jcc rel32 (cl: the condition) -> rax = its rel32's address.  x_jmp: jmp rel32.  x_bind: the rel32
; at rax goes to rdi, here.  x_to: ... to rdx.
x_jcc:
  mov al, 0x0F
  stosb
  mov al, cl
  or al, 0x80
  stosb
  mov rax, rdi
  add rdi, 4
  ret
x_jmp:
  mov al, 0xE9
  stosb
  mov rax, rdi
  add rdi, 4
  ret
x_bind:
  mov rdx, rdi
x_to:
  sub rdx, rax
  sub rdx, 4
  mov [rax], edx
  ret

; x_help: call (ecx = 0) or jmp (1) through the JIT's helper table, entry edx.
x_help:
  mov al, 0xFF
  stosb
  mov eax, 0x15
  test ecx, ecx
  jz .c
  mov eax, 0x25
.c:
  stosb
  mov rax, [kj_htab]
  lea rax, [rax + rdx*8]
  lea rdx, [rdi + 4]
  sub rax, rdx
  stosd
  ret

; ko_cold / ko_hotp: the write pointer to the stubs' part, and back.
ko_cold:
  mov [K(hot)], rdi
  mov rdi, [r14 + r4k_ctx_t.jit_cold]
  mov dword [K(iscold)], 1
  mov rax, rdi                                    ; (too many of them: the region is given up)
  sub rax, [K(cbase)]
  cmp rax, KO_COLDMAX
  jb .ok
  mov byte [K(fail)], 1
  mov rdi, [K(cbase)]
.ok:
  ret
ko_hotp:
  mov [r14 + r4k_ctx_t.jit_cold], rdi
  mov rdi, [K(hot)]
  mov dword [K(iscold)], 0
  ret

; ko_put: r4kjit.asm's template edx here (kj_val, kj_rec set by the caller).  Clobbers rax, rcx,
; rdx, r8-r11.  In the cold part its own COLD part would go to the same place: only templates
; without one.
ko_put:
  mov [kj_out], rdi
  call kj_put
  mov rdi, [kj_out]
  ret

; ── the state ───────────────────────────────────────────────────────────────────────────────────

; ko_home: ecx = a virtual register -> edx = the base, r8d = the displacement of its home.  A condition's
; is a byte.  Clobbers nothing else.
ko_home:
  mov edx, HBP
  cmp ecx, 32
  jae .o
  bt dword [K(amask)], HDI                        ; (rdi still the registers' address: a byte's
  jc .rbp                                         ; displacement)
  mov edx, HDI
  lea r8d, [rcx*8 - KJ_RB]
  ret
.rbp:
  lea r8d, [rcx*8 + r4k_t.regs]
  ret
.o:
  cmp ecx, KV_FCC
  jae .f
  lea r8d, [(rcx - 32)*8 + r4k_t.hi]
  ret
.f:
  cmp ecx, KV_COND
  jae .c
  lea r8d, [rcx - KV_FCC + r4k_t.fcc]
  cmp ecx, KV_FCC + 1                             ; (the first is FCR31's bit 23, the second bit 25)
  sbb r8d, -1
  ret
.c:
  lea r8d, [(rcx - KV_COND)*8 + r4k_t.ko_cond]
  ret
%if r4k_t.lo != r4k_t.hi + 8 || r4k_t.ko_grp != r4k_t.ko_cond + 8
  %error "ko_home"
%endif

; ko_store: virtual register ecx, in host register eax with flags r9d, to its home; extended first, in the
; register itself, if it isn't: r9d = its flags then.  Clobbers rax, rdx, r8, r10, r11.
ko_store:
  push rcx
  cmp ecx, KV_FCC
  jb .q
  cmp ecx, KV_COND
  jae .q
  push r9
  push rax                                        ; (a condition: a byte)
  call ko_home
  pop rcx
  mov eax, XMOVSB
  call x_rm
  pop r9
  pop rcx
  ret
.q:
  test r9d, KF_CANON
  jnz .canon
  push rax
  mov ecx, eax                                    ; movsxd it, it
  mov edx, eax
  mov eax, XMOVSXD
  call x_rr
  pop rax
  mov ecx, [rsp]
  or r9d, KF_CANON
  and r9d, ~KF_ZEXT
.canon:
  push r9
  push rax
  call ko_home
  pop rcx
  mov eax, XMOVS | XW
  call x_rm
  pop r9
  pop rcx
  ret

; ko_load: virtual register ecx from its home into host register eax; r9d = its flags: with KF_ZEXT and
; not KF_CANON the low half alone.  Clobbers rax, rdx, r8-r11.
ko_load:
  push rcx
  push r9
  push rax
  call ko_home
  cmp ecx, KV_FCC
  jb .q
  cmp ecx, KV_COND
  jb .b
.q:
  pop rcx
  pop r9
  mov eax, XMOV | XW
  test r9d, KF_ZEXT
  jz .go
  mov eax, XMOV
.go:
  call x_rm
  pop rcx
  ret
.b:
  pop rcx
  pop r9
  mov eax, XMOVZX8
  call x_rm
  pop rcx
  ret

; ko_wcon: a constant (virtual register ecx, value r9d) to its home: mov qword [home], simm32.
; Clobbers rax, rdx, r8, r10, r11.
ko_wcon:
  push rcx
  push r9
  call ko_home
  xor ecx, ecx
  mov eax, XO(0xC7, 0, 0) | XW
  call x_rm
  pop rax
  stosd
  pop rcx
  ret

; ko_fhome: ecx = an FPR's number (its 64-bit register) -> edx, r8d: its home.
ko_fhome:
  mov edx, HBP
  lea r8d, [rcx*8 + r4k_t.fpr]
  ret

; ko_fstore: FPR ecx, in xmm eax with flags r9d, to its home.  A single: its 32 bits (on the R10000 with
; FR = 1 none is dirty: a result there has zeros above it).  Clobbers rax, rdx, r8-r11.
ko_fstore:
  push rcx
  call ko_fhome
  mov ecx, eax
  test r9d, KF_SGL
  jnz .s
  mov eax, XVMOVSD_
  xor r10d, r10d
  call x_vrm
  pop rcx
  ret
.s:
  mov eax, XVMOVSS_
  xor r10d, r10d
  call x_vrm
  pop rcx
  ret
; ko_fload: FPR ecx into xmm eax, all of it or (r9d: KF_SGL) its low 32 bits.  Clobbers rax, rdx, r8-r11.
ko_fload:
  push rcx
  push r9
  call ko_fhome
  pop r9
  mov ecx, eax
  mov eax, XVMOVLD
  test r9d, KF_SGL
  jz .d
  mov eax, XVMOVLS
.d:
  xor r10d, r10d
  call x_vrm
  pop rcx
  ret

; ko_live: ecx = a virtual register -> ZF = 0: it must survive what the current instruction may leave the
; region for (live before it; the pseudo registers while they are bound).  Clobbers rax, rdx.
ko_live:
  cmp ecx, KV_COND
  jae .yes
  mov rax, [K(lvb)]
  bt rax, rcx
  sbb eax, eax
  test eax, eax
  ret
.yes:
  or eax, 1
  ret

; ko_wball: code that writes every dirty register back which is live before the current instruction; the
; state stays as it is (a stub's; the host's registers may be extended by it).  Clobbers rax, rcx, rdx,
; r8-r11.
ko_wball:
  push rbx
  push rsi
  mov ebx, 1
.i:
  mov al, [K(vfl) + rbx]
  test al, KF_DIRTY
  jz .n
  mov ecx, ebx
  call ko_live
  jz .n
  movzx r9d, byte [K(vfl) + rbx]
  test r9d, KF_CONST
  jnz .con
  movzx eax, byte [K(vloc) + rbx]
  cmp eax, KV_NONE
  je .n
  mov ecx, ebx
  call ko_store
  jmp .n
.con:
  mov ecx, ebx
  mov r9d, [K(vcon) + rbx*4]
  call ko_wcon
.n:
  inc ebx
  cmp ebx, KV_N
  jb .i
  xor ebx, ebx
.f:
  movzx r9d, byte [K(ffl) + rbx]
  test r9d, KF_DIRTY
  jz .fn
  mov rax, [K(flvb)]                              ; live: either half
  bt rax, rbx
  jc .fw
  lea ecx, [rbx + 32]
  bt rax, rcx
  jnc .fn
.fw:
  movzx eax, byte [K(floc) + rbx]
  mov ecx, ebx
  call ko_fstore
.fn:
  inc ebx
  cmp ebx, 32
  jb .f
  pop rsi
  pop rbx
  ret

; ko_reload: code that loads every host register the state has again (after a call that used them).
; Clobbers rax, rcx, rdx, r8-r11.
ko_reload:
  push rbx
  mov ebx, [K(lockz)]                             ; ($zero's: ko_need)
.z:
  tzcnt ecx, ebx
  jc .z0
  btr ebx, ecx
  mov edx, ecx
  mov eax, XXOR
  call x_rr
  jmp .z
.z0:
  xor ebx, ebx
.i:
  movzx ecx, byte [K(hv) + rbx]
  cmp ecx, KV_N
  jae .n
  call ko_live
  jz .n
  mov eax, ebx
  movzx r9d, byte [K(vfl) + rcx]
  call ko_load
.n:
  inc ebx
  cmp ebx, 16
  jb .i
  xor ebx, ebx
.f:
  movzx ecx, byte [K(hx) + rbx]
  cmp ecx, 32
  jae .fn
  mov eax, ebx
  movzx r9d, byte [K(ffl) + rcx]
  call ko_fload
.fn:
  inc ebx
  cmp ebx, 16
  jb .f
  pop rbx
  ret

; ko_contract: code that puts back what the ordinary blocks keep in the host's registers and the region
; has used: rbx, rdi, r11, r14, r13.  Clobbers rax, rcx, rdx, r8-r11.
ko_contract:
  bt dword [K(amask)], HBX
  jnc .di
  ERR XXOR, HBX, HBX
.di:
  bt dword [K(amask)], HDI
  jnc .r11
  ERM XLEA_ | XW, HDI, HBP, r4k_t.regs + KJ_RB
.r11:
  bt dword [K(amask)], 11
  jnc .r14
  ERM XLEA_ | XW, 11, HBP, r4k_t.dtlb
.r14:
  bt dword [K(amask)], 14
  jnc .r13
  ERM XMOV | XW, 14, HBP, r4k_t.ko_lim
.r13:
  cmp dword [K(pused)], 1                         ; (code of more than one page, or a guest's register)
  jne .va
  bt dword [K(amask)], 13
  jnc .out
.va:
  mov ecx, 13
  mov eax, [K(curp)]
  mov rax, [K(pva) + rax*8]
  call x_movq
.out:
  ret

; ── host registers for guest ones ───────────────────────────────────────────────────────────────
; While an instruction's code is made, r15 is its ko_i entry.  Its handler first asks for the registers
; it reads (ko_need...), then for one to write (ko_dst, ko_alloc), each of which it then holds
; till its end (K(lock)): what these give away in between goes home.  rax, rcx and rdx in the code are
; the handler's own, but only after the last of these calls.  What may fault or leave comes before
; anything changes.

align 16
ko_pref:     db HSI, 8, 9, 10, 12, HBX, HDI, 11, 14, 13, 0xff  ; the order they are taken in

; ko_alloc: -> eax = a host register that holds nothing, locked.  Clobbers rcx, rdx, r8-r11.
; ko_allocv: the same for virtual register ecx: the one the loop's head has it in, if that is free.
ko_allocv:
  mov r8, [K(hsn)]
  test r8, r8
  jz ko_alloc
  movzx eax, byte [r8 + rcx + ko_t.vloc]
  cmp eax, 16
  jae ko_alloc
  bt dword [K(lock)], eax
  jc ko_alloc
  cmp byte [K(hv) + rax], KV_NONE
  jne ko_alloc
  bts dword [K(lock)], eax
  ret
ko_alloc:
  lea r8, [ko_pref]
.f:
  movzx eax, byte [r8]
  inc r8
  cmp eax, 0xff
  je .evict
  cmp byte [K(hv) + rax], KV_NONE                 ; (KV_KEEP: not the region's)
  jne .f
  bt dword [K(lock)], eax
  jc .f
  bts dword [K(lock)], eax
  ret
.evict:
  call ko_victim
  bts dword [K(lock)], eax
  push rax
  call ko_evict
  pop rax
  ret

; ko_victim: -> eax = the host register to give away: of those not locked one whose value this
; instruction doesn't use, wanted last in the block; of several the one the loop uses least, clean before
; dirty.  Clobbers rcx, rdx, r8-r11.
ko_victim:
  push rbx
  push rsi
  xor edx, edx                                    ; a bit for each virtual register there is
  xor ecx, ecx
.c:
  movzx eax, byte [K(hv) + rcx]
  cmp eax, KV_N
  jae .cn
  bt dword [K(lock)], ecx
  jc .cn
  bts rdx, rax
.cn:
  inc ecx
  cmp ecx, 16
  jb .c
  test rdx, rdx
  jnz .some
  mov byte [K(fail)], 1                           ; (all locked: no handler asks for so many)
  mov eax, HSI
  jmp .out
.some:
  mov rax, [r15 + ko_ins.use]
  andn rcx, rax, rdx
  cmovnz rdx, rcx
  mov r8d, [K(ci)]                                ; on through the block
  mov r9d, [K(cend)]
.n:
  inc r8d
  cmp r8d, r9d
  jge .pick
  mov eax, r8d
  shl eax, 6
  mov r10, [ko_i_ptr]
  add r10, rax
  movzx eax, byte [r10 + ko_ins.op]
  lea rcx, [ko_sz]
  cmp byte [rcx + rax], 0
  mov rax, [r10 + ko_ins.use]
  je .u
  mov cl, [r10 + ko_ins.rec + 1]                  ; (an access: its group's addend, too)
  xor r11d, r11d
.ug:
  cmp [K(gbase) + r11], cl
  jne .un
  lea r10d, [r11 + KV_GRP]
  bts rax, r10
.un:
  inc r11d
  cmp r11d, KO_NG
  jb .ug
.u:
  andn rcx, rax, rdx
  jz .pick
  mov rdx, rcx
  jmp .n
.pick:
  mov r8, [K(lcp)]                                ; the loop's counts
  mov ebx, 0x7fffffff
  mov esi, KV_NONE
.p:
  tzcnt rcx, rdx
  jc .got
  blsr rdx, rdx
  movzx eax, byte [r8 + rcx]
  lea eax, [rax*2]
  test byte [K(vfl) + rcx], KF_DIRTY
  jz .p1
  inc eax
.p1:
  cmp eax, ebx
  jae .p
  mov ebx, eax
  mov esi, ecx
  jmp .p
.got:
  movzx eax, byte [K(vloc) + rsi]
.out:
  pop rsi
  pop rbx
  ret

; ko_evict: host register eax is given up: what it holds goes home, if it is live.  ko_drop: virtual
; register ecx has no host register any more, and its home is right.  Clobber rax, rcx, rdx, r8-r11.
ko_evict:
  movzx ecx, byte [K(hv) + rax]
  cmp ecx, KV_N
  jae ko_drop.out
  movzx r9d, byte [K(vfl) + rcx]
  test r9d, KF_DIRTY
  jz ko_drop
  mov r8d, eax
  call ko_live
  jz ko_drop
  mov eax, r8d
  call ko_store
ko_drop:
  movzx eax, byte [K(vloc) + rcx]
  mov byte [K(vloc) + rcx], KV_NONE
  mov byte [K(vfl) + rcx], 0
  cmp eax, 16
  jae .out
  mov byte [K(hv) + rax], KV_NONE
.out:
  ret

; ko_need: ecx = a virtual register -> eax = the host register it is in now (loaded, or a constant put
; there), locked: its low 32 bits are the guest's whatever its flags.  ko_need64: all 64 are.  ko_needa:
; as an address's base: a program's 32-bit result as it is (0 above: right for every address it may
; use; ko_miss sees to the others).  Keep rcx; clobber rdx, r8-r11.
ko_need:
  movzx eax, byte [K(vloc) + rcx]
  cmp eax, 16
  jb .have
  push rcx
  call ko_allocv
  pop rcx
  test byte [K(vfl) + rcx], KF_CONST
  jnz .con
  push rax
  mov r9d, KF_CANON
  call ko_load
  mov rax, [K(s32)]
  mov edx, KF_CANON
  bt rax, rcx
  pop rax
  jnc .cc
  or edx, KF_S32
.cc:
  cmp ecx, KV_FCC
  jb .bind
  cmp ecx, KV_COND
  jae .bind
  mov dl, KF_SMALL
.bind:
  mov [K(vfl) + rcx], dl
.bind1:
  mov [K(vloc) + rcx], al
  mov [K(hv) + rax], cl
.have:
  bts dword [K(lock)], eax
  ret
.con:
  push rcx
  push rax
  mov r8d, [K(vcon) + rcx*4]
  mov ecx, eax
  test r8d, r8d
  jz .zero
  call x_movi
  jmp .con1
.zero:
  mov edx, ecx
  mov eax, XXOR
  call x_rr
.con1:
  pop rax
  pop rcx
  test ecx, ecx
  jnz .con2
  bts dword [K(lockz)], eax                       ; ($zero: a register for this instruction alone)
  jmp .have
.con2:
  and byte [K(vfl) + rcx], ~KF_CONST
  jmp .bind1

ko_need64:
  call ko_need
  test byte [K(vfl) + rcx], KF_CANON
  jnz ko_canon.ok
ko_canon:                                         ; (virtual register ecx in eax: extended there)
  push rcx
  push rax
  mov ecx, eax
  mov edx, eax
  mov eax, XMOVSXD
  call x_rr
  pop rax
  pop rcx
  and byte [K(vfl) + rcx], ~KF_ZEXT
  or byte [K(vfl) + rcx], KF_CANON | KF_S32
.ok:
  ret
ko_needa:
  call ko_need
  test byte [K(vfl) + rcx], KF_CANON
  jnz ko_canon.ok
  test byte [K(vfl) + rcx], KF_ZEXT
  jz ko_canon
  cmp byte [K(eager)], 0
  jne ko_canon
  ret

%macro RS 0                                       ; ecx = the instruction's rs, rt, dst
  movzx ecx, byte [r15 + ko_ins.rec + 1]
%endmacro
%macro RT 0
  movzx ecx, byte [r15 + ko_ins.rec + 2]
%endmacro
%macro RD 0
  movzx ecx, byte [r15 + ko_ins.rec + 3]
%endmacro

; ko_dst: -> eax = a host register for the instruction's result (its dst), locked: the one dst is in, one
; of a source that nothing reads any more, or another; also K(d).  Not for an instruction that may still
; leave the region (ko_dstf).  ko_dstv: for virtual register ecx, without a source's.  Clobber rcx, rdx,
; r8-r11.
ko_dst:
  RD
  movzx eax, byte [K(vloc) + rcx]
  cmp eax, 16
  jb ko_dstv.have
  mov rdx, [r15 + ko_ins.live]
  movzx r8d, byte [r15 + ko_ins.rec + 1]
  call .src
  jc .take
  movzx r8d, byte [r15 + ko_ins.rec + 2]
  call .src
  jnc ko_dstv.new
.take:
  mov byte [K(vloc) + r8], KV_NONE
  mov byte [K(vfl) + r8], 0
  mov byte [K(hv) + rax], KV_NONE
  jmp ko_dstv.have
.src:                                             ; r8d: CF = 1: in eax, and dead after this
  movzx eax, byte [K(vloc) + r8]
  cmp eax, 16
  jae .no
  bt rdx, r8
  cmc
  ret
.no:
  clc
  ret
ko_dstf:
  RD
ko_dstv:
  movzx eax, byte [K(vloc) + rcx]
  cmp eax, 16
  jb .have
.new:
  call ko_allocv
.have:
  bts dword [K(lock)], eax
  mov [K(d)], eax
  ret
; ko_bind: virtual register ecx is what host register eax holds from here on, flags edx (KF_DIRTY too);
; the groups of addresses through it end (ko_bindg: they don't).  ko_bindd: the instruction's dst, in K(d).
; ko_set32: ... a 32-bit result there, its upper half 0.  Clobber rax, rcx, rdx, r8-r11.
ko_set32:
  mov edx, KF_Z
ko_bindd:
  RD
  mov eax, [K(d)]
ko_bind:
  call ko_gkill
ko_bindg:
  movzx r8d, byte [K(vloc) + rcx]
  cmp r8d, 16
  jae .n
  mov byte [K(hv) + r8], KV_NONE
.n:
  movzx r8d, byte [K(hv) + rax]                   ; (a source's, taken over)
  cmp r8d, KV_N
  jae .f
  mov byte [K(vloc) + r8], KV_NONE
  mov byte [K(vfl) + r8], 0
.f:
  or edx, KF_DIRTY
  mov [K(vloc) + rcx], al
  mov [K(vfl) + rcx], dl
  mov [K(hv) + rax], cl
  bts dword [K(lock)], eax
  ret

; ko_const: CF = 1: virtual register ecx is known: r8d.  Clobbers nothing else.
; ko_setcon: it is r8d from here on.  Clobbers rax, rdx, r9.
ko_const:
  test byte [K(vfl) + rcx], KF_CONST              ; ($zero is one always)
  jz .no
  mov r8d, [K(vcon) + rcx*4]
  stc
  ret
.no:
  clc
  ret
ko_setcon:
  push r8
  call ko_gkill
  pop r8
  movzx eax, byte [K(vloc) + rcx]
  cmp eax, 16
  jae .n
  mov byte [K(hv) + rax], KV_NONE
.n:
  mov byte [K(vloc) + rcx], KV_NONE
  mov [K(vcon) + rcx*4], r8d
  mov al, KF_CONST | KF_DIRTY | KF_X
  test r8d, r8d
  js .f
  or al, KF_ZEXT
.f:
  mov [K(vfl) + rcx], al
  ret

; ko_gkill: the groups through virtual register ecx: its value changes.  Clobbers r8, r9.
ko_gkill:
  xor r8d, r8d
.g:
  cmp [K(gbase) + r8], cl
  jne .n
  call ko_gend
.n:
  inc r8d
  cmp r8d, KO_NG
  jb .g
  ret
; ko_gend: group r8d ends.  Clobbers r9.
ko_gend:
  mov byte [K(gbase) + r8], KV_NONE
  movzx r9d, byte [K(vloc) + r8 + KV_GRP]
  mov byte [K(vloc) + r8 + KV_GRP], KV_NONE
  mov byte [K(vfl) + r8 + KV_GRP], 0
  cmp r9d, 16
  jae .d
  mov byte [K(hv) + r9], KV_NONE
.d:
  movzx r9d, byte [K(vloc) + r8 + KV_GDL]
  mov byte [K(vloc) + r8 + KV_GDL], KV_NONE
  mov byte [K(vfl) + r8 + KV_GDL], 0
  cmp r9d, 16
  jae .out
  mov byte [K(hv) + r9], KV_NONE
.out:
  ret

; ko_sweep: after an instruction: the registers nothing reads any more are free.
ko_sweep:
  mov rdx, [r15 + ko_ins.live]
  xor ecx, ecx
.r:
  movzx eax, byte [K(hv) + rcx]
  cmp eax, KV_COND
  jae .n
  bt rdx, rax
  jc .n
  mov byte [K(hv) + rcx], KV_NONE
  mov byte [K(vloc) + rax], KV_NONE
  mov byte [K(vfl) + rax], 0
.n:
  inc ecx
  cmp ecx, 16
  jb .r
  ; (constants too: nothing is written for a dead one)
  mov r8, [r15 + ko_ins.def]
  andn r8, rdx, r8
.c:
  tzcnt rax, r8
  jc .fp
  blsr r8, r8
  mov byte [K(vloc) + rax], KV_NONE
  mov byte [K(vfl) + rax], 0
  jmp .c
.fp:
  xor r8d, r8d                                    ; a group through a register nothing reads any more
.g:
  movzx eax, byte [K(gbase) + r8]
  cmp eax, 32
  jae .gn
  bt rdx, rax
  jc .gn
  call ko_gend
.gn:
  inc r8d
  cmp r8d, KO_NG
  jb .g
  mov rdx, [r15 + ko_ins.flive]
  mov rax, rdx
  shr rax, 32
  or edx, eax                                     ; (either half)
  xor ecx, ecx
.f:
  movzx eax, byte [K(hx) + rcx]
  cmp eax, 32
  jae .fn
  bt edx, eax
  jc .fn
  mov byte [K(hx) + rcx], KV_NONE
  mov byte [K(floc) + rax], KV_NONE
  mov byte [K(ffl) + rax], 0
.fn:
  inc ecx
  cmp ecx, 16
  jb .f
  ret

; ── the FPU's registers ─────────────────────────────────────────────────────────────────────────
; By their 64-bit registers (FR = 0: the even ones).  xmm0 and xmm1 are the handlers' own.

; ko_falloc: -> eax = an xmm register that holds nothing, locked.  Clobbers rcx, rdx, r8-r11.
ko_falloc:
  mov r8, [K(hsn)]
  mov eax, 2
.f:
  cmp byte [K(hx) + rax], KV_NONE
  jne .n
  bt dword [K(lockx)], eax
  jc .n
  bts dword [K(lockx)], eax
  ret
.n:
  inc eax
  cmp eax, 16
  jb .f
  push rbx
  push rsi
  xor edx, edx                                    ; the one wanted last in the block, as ko_victim
  mov ecx, 2
.c:
  bt dword [K(lockx)], ecx
  jc .cn
  movzx eax, byte [K(hx) + rcx]
  bts edx, eax
.cn:
  inc ecx
  cmp ecx, 16
  jb .c
  test edx, edx
  jnz .some
  mov byte [K(fail)], 1
  mov eax, 2
  jmp .out
.some:
  mov rax, [r15 + ko_ins.fuse]
  mov rcx, rax
  shr rcx, 32
  or eax, ecx
  andn ecx, eax, edx
  cmovnz edx, ecx
  mov r8d, [K(ci)]
  mov r9d, [K(cend)]
.l:
  inc r8d
  cmp r8d, r9d
  jge .pick
  mov eax, r8d
  shl eax, 6
  mov r10, [ko_i_ptr]
  mov rax, [r10 + rax + ko_ins.fuse]
  mov rcx, rax
  shr rcx, 32
  or eax, ecx
  andn ecx, eax, edx
  jz .pick
  mov edx, ecx
  jmp .l
.pick:
  mov r8, [K(lcp)]
  mov ebx, 0x7fffffff
  xor esi, esi
.p:
  tzcnt ecx, edx
  jc .got
  blsr edx, edx
  movzx eax, byte [r8 + rcx + 64]
  lea eax, [rax*2]
  test byte [K(ffl) + rcx], KF_DIRTY
  jz .p1
  inc eax
.p1:
  cmp eax, ebx
  jae .p
  mov ebx, eax
  mov esi, ecx
  jmp .p
.got:
  movzx eax, byte [K(floc) + rsi]
  bts dword [K(lockx)], eax
  push rax
  mov ecx, esi
  call ko_fevict
  pop rax
.out:
  pop rsi
  pop rbx
  ret

; ko_fevict: FPR ecx leaves its xmm register, for its home if it is live.  Clobbers rax, rdx, r8-r11.
ko_fevict:
  call ko_fhomeit
ko_fdrop:
  movzx eax, byte [K(floc) + rcx]
  mov byte [K(floc) + rcx], KV_NONE
  mov byte [K(ffl) + rcx], 0
  cmp eax, 16
  jae .out
  mov byte [K(hx) + rax], KV_NONE
.out:
  ret
; ko_fhomeit: ... and stays there, clean.
ko_fhomeit:
  movzx r9d, byte [K(ffl) + rcx]
  test r9d, KF_DIRTY
  jz .out
  and byte [K(ffl) + rcx], ~KF_DIRTY
  mov rax, [K(flvb)]
  bt rax, rcx
  jc .st
  shr rax, 32
  bt rax, rcx
  jnc .out
.st:
  movzx eax, byte [K(floc) + rcx]
  jmp ko_fstore
.out:
  ret

; ko_fneed: FPR ecx, all 64 bits (r9d = 0) or its low 32 (KF_SGL) -> eax = its xmm register, locked.
; Keeps rcx; clobbers rdx, r8-r11.
ko_fneed:
  movzx eax, byte [K(floc) + rcx]
  cmp eax, 16
  jae .load
  bts dword [K(lockx)], eax
  test r9d, r9d
  jnz .out
  test byte [K(ffl) + rcx], KF_SGL                ; a double of a register that holds a single: the
  jz .out                                         ; upper half from home (vpinsrd it, it, [home + 4], 1)
  and byte [K(ffl) + rcx], ~(KF_SGL | KF_HZ)
  push rax
  push rcx
  call ko_fhome
  add r8d, 4
  mov ecx, eax
  mov r10d, eax
  mov eax, XVPINSRD
  call x_vrm
  EB 1
  pop rcx
  pop rax
.out:
  ret
.load:
  push rcx
  push r9
  call ko_falloc
  pop r9
  pop rcx
  push rax
  push r9
  call ko_fload
  pop r9
  pop rax
  test r9d, r9d
  jz .bind
  or r9d, KF_HZ                                   ; (vmovss clears the rest)
.bind:
  mov [K(floc) + rcx], al
  mov [K(ffl) + rcx], r9b
  mov [K(hx) + rax], cl
  ret

; ko_fdst: -> eax = K(d) = an xmm register for a result in FPR ecx (r9d: KF_SGL: a single), locked: its own,
; unless the instruction reads it, too, or its old value may still be wanted (the instruction left to the
; interpreter).  A single leaves the register's other half as it is where that matters: a double there
; goes home first.  Clobbers rdx, r8-r11; keeps rcx, r9.
ko_fdst:
  test r9d, r9d
  jz .d
  cmp byte [K(fr10)], 0                           ; (the R10000 clears it)
  jne .d
  mov al, [K(ffl) + rcx]
  and al, KF_DIRTY | KF_SGL
  cmp al, KF_DIRTY
  jne .d
  push rcx
  push r9
  call ko_fhomeit
  pop r9
  pop rcx
.d:
  movzx eax, byte [K(floc) + rcx]
  cmp eax, 16
  jae .new
  bt dword [K(lockx)], eax                        ; (locked: one of the sources)
  jc .new
  test byte [K(ffl) + rcx], KF_DIRTY
  jz .have
  mov rdx, [K(flvb)]
  bt rdx, rcx
  jc .new
  shr rdx, 32
  bt rdx, rcx
  jnc .have
.new:
  push rcx
  push r9
  call ko_falloc
  pop r9
  pop rcx
.have:
  bts dword [K(lockx)], eax
  mov [K(d)], eax
  ret
; ko_fbind: FPR ecx is what xmm register eax holds from here on (r9d: KF_SGL or 0).
; Clobbers r8, r9.
ko_fbind:
  movzx r8d, byte [K(floc) + rcx]
  cmp r8d, 16
  jae .n
  mov byte [K(hx) + r8], KV_NONE
.n:
  or r9d, KF_DIRTY
  mov [K(floc) + rcx], al
  mov [K(ffl) + rcx], r9b
  mov [K(hx) + rax], cl
  ret

; ── the operations ──────────────────────────────────────────────────────────────────────────────
; ko_list: what a region can hold: the operation's class, what it reads and writes, the routine that writes
; its code (with ebx = the last argument).  What isn't here ends a region.
KU_NO        equ 0
KU_OP        equ 1
KU_PURE      equ 2                                ; ... only gives results: no code if nobody reads them
KU_BR        equ 3                                ; a conditional branch
KU_BRL       equ 4                                ; ... a likely one
KU_J         equ 5
KU_JAL       equ 6
KU_JR        equ 7
KU_JALR      equ 8

OF_RS        equ 1                                ; reads rs
OF_RT        equ 2                                ; ... rt
OF_RD        equ 4                                ; writes dst
OF_OLD       equ 8                                ; ... and reads it
OF_UHI       equ 16                               ; reads, writes HI, LO
OF_ULO       equ 32
OF_DHI       equ 64
OF_DLO       equ 128
OF_FP        equ 256                              ; the FPU's: ko_fpdef, the region's FP guard
OF_MEM       equ 512                              ; a load or store at rs + imm
OF_ST        equ 1024                             ; ... a store
OF_X64       equ 2048                             ; wants x64ok
OF_X4        equ 4096                             ; wants x4ok (MIPS IV)
OF_SUB       equ 8192                             ; a byte's or halfword's store (r4k_t.partial)
OF_IDX       equ 16384                            ; a load or store at rs + rt
OF_S32       equ 32768                            ; its results are sign-extended 32-bit values
OF_SIF       equ 65536                            ; ... if what it reads is
OF_R3        equ OF_RS | OF_RT | OF_RD | OF_S32
OF_I3        equ OF_RS | OF_RD | OF_S32
OF_T3        equ OF_RT | OF_RD | OF_S32
OF_MD        equ OF_RS | OF_RT | OF_DHI | OF_DLO
OF_RR        equ OF_RS | OF_RT | OF_RD
OF_RI        equ OF_RS | OF_RD
OF_TI        equ OF_RT | OF_RD

; A record: the routine's distance to __ImageBase (0: none) | the operation << 24, and
; what it reads and writes | the class << 20 | the argument << 24
%macro KO 4-5 0                                   ; operation, class, what it reads and writes, code, argument
  %ifidn %4, 0
  dd R4K_OP_%1 << 24
  %else
  dd %4 + (R4K_OP_%1 << 24) wrt ..imagebase
  %endif
  dd %3 | KU_%2 << 20 | %5 << 24
%endmacro

section .kol rdata align=4
ko_list:
  KO ADDU,   PURE, OF_R3, kh_addu
  KO SUBU,   PURE, OF_R3, kh_subu
  KO AND,    PURE, OF_RR | OF_SIF, kh_logic, 0
  KO OR,     PURE, OF_RR | OF_SIF, kh_logic, 1
  KO XOR,    PURE, OF_RR | OF_SIF, kh_logic, 2
  KO NOR,    PURE, OF_RR | OF_SIF, kh_logic, 3
  KO SLT,    PURE, OF_R3, kh_slt, 0
  KO SLTU,   PURE, OF_R3, kh_slt, 1
  KO ADDIU,  PURE, OF_I3, kh_addiu
  KO SLTI,   PURE, OF_I3, kh_slti, 0
  KO SLTIU,  PURE, OF_I3, kh_slti, 1
  KO ANDI,   PURE, OF_I3, kh_andi
  KO ORI,    PURE, OF_RI | OF_SIF, kh_ori, 1
  KO XORI,   PURE, OF_RI | OF_SIF, kh_ori, 6
  KO LUI,    PURE, OF_RD | OF_S32, kh_lui
  KO SLL,    PURE, OF_T3, kh_shi, 4
  KO SRL,    PURE, OF_T3, kh_shi, 5
  KO SRA,    PURE, OF_T3, kh_shi, 7
  KO SLLV,   PURE, OF_R3, kh_shv, 4
  KO SRLV,   PURE, OF_R3, kh_shv, 5
  KO SRAV,   PURE, OF_R3, kh_shv, 7
  KO DSLL,   PURE, OF_TI | OF_X64, kh_dshi, 4
  KO DSRL,   PURE, OF_TI | OF_X64, kh_dshi, 5
  KO DSRA,   PURE, OF_TI | OF_X64, kh_dshi, 7
  KO DSLLV,  PURE, OF_RR | OF_X64, kh_dshv, 4
  KO DSRLV,  PURE, OF_RR | OF_X64, kh_dshv, 5
  KO DSRAV,  PURE, OF_RR | OF_X64, kh_dshv, 7
  KO DADDU,  PURE, OF_RR | OF_X64, kh_daddu
  KO DSUBU,  PURE, OF_RR | OF_X64, kh_dsubu
  KO DADDIU, PURE, OF_RI | OF_X64, kh_daddiu
  KO ADD,    OP,   OF_R3, kh_addo, 0
  KO SUB,    OP,   OF_R3, kh_addo, 1
  KO DADD,   OP,   OF_RR | OF_X64, kh_addo, 2
  KO DSUB,   OP,   OF_RR | OF_X64, kh_addo, 3
  KO ADDI,   OP,   OF_I3, kh_addio, 0
  KO DADDI,  OP,   OF_RI | OF_X64, kh_addio, 2
  KO MULT,   PURE, OF_MD | OF_S32, kh_mult, 0
  KO MULTU,  PURE, OF_MD | OF_S32, kh_mult, 1
  KO DMULT,  PURE, OF_MD | OF_X64, kh_dmult, 5
  KO DMULTU, PURE, OF_MD | OF_X64, kh_dmult, 4
  KO DIV,    OP,   OF_MD | OF_S32, kh_div, 0
  KO DIVU,   OP,   OF_MD | OF_S32, kh_div, 1
  KO DDIV,   OP,   OF_MD | OF_X64, kh_div, 2
  KO DDIVU,  OP,   OF_MD | OF_X64, kh_div, 3
  KO MFHI,   PURE, OF_UHI | OF_RD | OF_SIF, kh_mfhl, KV_HI
  KO MFLO,   PURE, OF_ULO | OF_RD | OF_SIF, kh_mfhl, KV_LO
  KO MTHI,   PURE, OF_RS | OF_DHI | OF_SIF, kh_mthl, KV_HI
  KO MTLO,   PURE, OF_RS | OF_DLO | OF_SIF, kh_mthl, KV_LO
  KO TGE,    OP,   OF_RS | OF_RT, kh_trap, CC_ge
  KO TGEU,   OP,   OF_RS | OF_RT, kh_trap, CC_ae
  KO TLT,    OP,   OF_RS | OF_RT, kh_trap, CC_l
  KO TLTU,   OP,   OF_RS | OF_RT, kh_trap, CC_b
  KO TEQ,    OP,   OF_RS | OF_RT, kh_trap, CC_e
  KO TNE,    OP,   OF_RS | OF_RT, kh_trap, CC_ne
  KO TGEI,   OP,   OF_RS, kh_trapi, CC_ge
  KO TGEIU,  OP,   OF_RS, kh_trapi, CC_ae
  KO TLTI,   OP,   OF_RS, kh_trapi, CC_l
  KO TLTIU,  OP,   OF_RS, kh_trapi, CC_b
  KO TEQI,   OP,   OF_RS, kh_trapi, CC_e
  KO TNEI,   OP,   OF_RS, kh_trapi, CC_ne
  KO LB,     OP,   OF_I3 | OF_MEM, kh_load, 0
  KO LBU,    OP,   OF_I3 | OF_MEM, kh_load, 1
  KO LH,     OP,   OF_I3 | OF_MEM, kh_load, 2
  KO LHU,    OP,   OF_I3 | OF_MEM, kh_load, 3
  KO LW,     OP,   OF_I3 | OF_MEM, kh_load, 4
  KO LWU,    OP,   OF_RI | OF_MEM | OF_X64, kh_load, 5
  KO LD,     OP,   OF_RI | OF_MEM | OF_X64, kh_load, 6
  KO SB,     OP,   OF_RS | OF_RT | OF_MEM | OF_ST | OF_SUB, kh_store, 0
  KO SH,     OP,   OF_RS | OF_RT | OF_MEM | OF_ST | OF_SUB, kh_store, 1
  KO SW,     OP,   OF_RS | OF_RT | OF_MEM | OF_ST, kh_store, 2
  KO SD,     OP,   OF_RS | OF_RT | OF_MEM | OF_ST | OF_X64, kh_store, 3
  KO LWL,    OP,   OF_R3 | OF_MEM, kh_lwlr, 0
  KO LWR,    OP,   OF_R3 | OF_MEM, kh_lwlr, 1
  KO LDL,    OP,   OF_RR | OF_MEM | OF_X64, kh_ldlr, 0
  KO LDR,    OP,   OF_RR | OF_MEM | OF_X64, kh_ldlr, 1
  KO MFC1,   PURE, OF_RD | OF_FP | OF_S32, kh_mfc1
  KO DMFC1,  PURE, OF_RD | OF_FP | OF_X64, kh_dmfc1
  KO MTC1,   PURE, OF_RT | OF_FP, kh_mtc1
  KO DMTC1,  PURE, OF_RT | OF_FP | OF_X64, kh_dmtc1
  KO LWC1,   OP,   OF_RS | OF_MEM | OF_FP, kh_lwc1, 0
  KO LDC1,   OP,   OF_RS | OF_MEM | OF_FP, kh_ldc1, 0
  KO SWC1,   OP,   OF_RS | OF_MEM | OF_ST | OF_FP, kh_swc1, 0
  KO SDC1,   OP,   OF_RS | OF_MEM | OF_ST | OF_FP, kh_sdc1, 0
  KO FPU,    OP,   OF_FP, kh_fpu
  KO MOVZ,   PURE, OF_RR | OF_OLD | OF_X4 | OF_SIF, kh_movzn, CC_e
  KO MOVN,   PURE, OF_RR | OF_OLD | OF_X4 | OF_SIF, kh_movzn, CC_ne
  KO MOVF,   PURE, OF_RI | OF_OLD | OF_X4 | OF_FP | OF_SIF, kh_movft, CC_e
  KO MOVT,   PURE, OF_RI | OF_OLD | OF_X4 | OF_FP | OF_SIF, kh_movft, CC_ne
  KO PREF,   PURE, OF_X4, kh_none
  KO PREFX,  PURE, OF_X4 | OF_FP, kh_none
  KO LWXC1,  OP,   OF_RS | OF_RT | OF_IDX | OF_FP | OF_X4, kh_lwc1, 1
  KO LDXC1,  OP,   OF_RS | OF_RT | OF_IDX | OF_FP | OF_X4, kh_ldc1, 1
  KO SWXC1,  OP,   OF_RS | OF_RT | OF_IDX | OF_ST | OF_FP | OF_X4, kh_swc1, 1
  KO SDXC1,  OP,   OF_RS | OF_RT | OF_IDX | OF_ST | OF_FP | OF_X4, kh_sdc1, 1
  KO FPUX,   OP,   OF_FP | OF_X4, kh_fpux
  ; the branches: the argument is the condition it is taken on
  KO BEQ,    BR,   OF_RS | OF_RT, 0, CC_e
  KO BNE,    BR,   OF_RS | OF_RT, 0, CC_ne
  KO BLEZ,   BR,   OF_RS, 0, CC_le
  KO BGTZ,   BR,   OF_RS, 0, CC_g
  KO BLTZ,   BR,   OF_RS, 0, CC_s
  KO BGEZ,   BR,   OF_RS, 0, CC_ns
  KO BC1F,   BR,   OF_FP, 0, CC_e
  KO BC1T,   BR,   OF_FP, 0, CC_ne
  KO BEQL,   BRL,  OF_RS | OF_RT, 0, CC_e
  KO BNEL,   BRL,  OF_RS | OF_RT, 0, CC_ne
  KO BLEZL,  BRL,  OF_RS, 0, CC_le
  KO BGTZL,  BRL,  OF_RS, 0, CC_g
  KO BLTZL,  BRL,  OF_RS, 0, CC_s
  KO BGEZL,  BRL,  OF_RS, 0, CC_ns
  KO BC1FL,  BRL,  OF_FP, 0, CC_e
  KO BC1TL,  BRL,  OF_FP, 0, CC_ne
  KO J,      J,    0, 0
  KO JAL,    JAL,  0, 0
  KO JR,     JR,   OF_RS, 0
  KO JALR,   JALR, OF_RS, 0
ko_list_end:

; the FPU's functs: how each uses its registers, and the formats it is translated for (bit 0 S, 1 D, 2 W,
; 3 L)
FF_BIN       equ 0x10                             ; fd = fs op ft
FF_UN        equ 0x20                             ; fd = op fs
FF_TOD       equ 0x30                             ; ... a double or a 64-bit integer, whatever fs is
FF_TOS       equ 0x40                             ; ... a single or a 32-bit integer
FF_MCF       equ 0x50                             ; MOVF.fmt, MOVT.fmt
FF_MZN       equ 0x60                             ; MOVZ.fmt, MOVN.fmt
FF_CMP       equ 0x70                             ; C.cond
ko_ff:
  times 4 db FF_BIN | 3                           ; ADD SUB MUL DIV
  db FF_UN | 3                                    ; SQRT
  times 3 db FF_UN | 3                            ; ABS MOV NEG
  times 4 db FF_TOD | 3                           ; ROUND TRUNC CEIL FLOOR .L
  times 4 db FF_TOS | 3                           ; ... .W
  db 0
  db FF_MCF | 3, FF_MZN | 3, FF_MZN | 3, 0, FF_UN | 3, FF_UN | 3, 0
  times 8 db 0
  db FF_TOS | 14, FF_TOD | 13, 0, 0, FF_TOS | 3, FF_TOD | 3, 0, 0
  times 8 db 0
  times 16 db FF_CMP | 3

section .bss
alignb 8
ko_fl:       resd 256                             ; an operation's OF_* bits
ko_a:        resb 256                             ; its argument
ko_lb_ptr:   array KO_MAXB * KO_MAXB              ; [a loop's header][a block]: 1: in the loop
ko_dep:      resb KO_MAXB                         ; the loops a block is in
ko_lc_ptr:   array (KO_MAXB + 1) * 128            ; how often a loop uses each register: by header,
                                                  ; the last the region's: the virtual ones, at 64
                                                  ; the FPRs, at 96 the accesses by their base
section .text

; ko_init: the tables from ko_list (r4k_jit).  Keeps everything but rax, rcx, rdx, r8-r11.
ko_init:
  lea r8, [ko_list]
  lea r9, [ko_h]
  lea r10, [ko_c]
  lea r11, [ko_fl]
.l:
  mov ecx, [r8]
  mov eax, ecx
  shr eax, 24
  and ecx, 0xffffff
  jz .none
  lea rdx, [__ImageBase]
  add rcx, rdx
.none:
  mov [r9 + rax*8], rcx
  mov ecx, [r8 + 4]
  mov [r11 + rax*4], ecx
  and dword [r11 + rax*4], 0xfffff
  shr ecx, 20
  mov edx, ecx
  and cl, 15
  mov [r10 + rax], cl
  shr edx, 4
  lea rcx, [ko_a]
  mov [rcx + rax], dl
  add r8, 8
  lea rcx, [ko_list_end]
  cmp r8, rcx
  jb .l
  lea r8, [ko_szl]
  lea r9, [ko_sz]
.sz:
  movzx eax, word [r8]
  cmp eax, 0xffff
  je .done
  mov cl, [r8 + 2]
  mov [r9 + rax], cl
  add r8, 4
  jmp .sz
.done:
  ret

; ko_cls: rax = the record of key edx -> ecx = its class: KU_NO if a region can't hold it, as the CPU
; is now or because it left one too often (R4K_PG_SITE).  Keeps rax and rdx; clobbers r8-r11.
ko_cls:
  movzx r8d, al
  lea r9, [ko_c]
  movzx ecx, byte [r9 + r8]
  test ecx, ecx
  jz .out
  mov r10d, edx
  shr r10d, 10
  and r10d, KO_NP - 1
  mov r10, [K(prec) + r10*8]
  mov r11d, edx
  and r11d, 1023
  cmp byte [r10 + r11 - R4K_PG_REC + R4K_PG_SITE], 2
  jae .no
  lea r9, [ko_fl]
  mov r9d, [r9 + r8*4]
  test r9d, OF_ST
  jz .nst
  bt [r10 - R4K_PG_REC + R4K_PG_POST], r11d       ; (it goes to the posted window: a block's work)
  jc .no
.nst:
  test r9d, OF_X64
  jz .n64
  cmp byte [C(x64ok)], 0
  je .no
.n64:
  test r9d, OF_X4
  jz .n4
  cmp byte [C(x4ok)], 0
  je .no
.n4:
  test r9d, OF_SUB
  jz .nsub
  cmp dword [C(partial)], 0                       ; (0 but on the R3000)
  jne .no
.nsub:
  test r9d, OF_FP
  jz .out
  cmp byte [K(fpok)], 0
  je .no
  cmp ecx, KU_BR                                  ; (a branch on another condition than the first)
  jb .nbc
  cmp ah, R4K_FCR31_C_BIT
  je .out
  cmp byte [C(x4ok)], 0
  je .no
  ret
.nbc:
  cmp r8d, R4K_OP_FPU
  je .fpu
  cmp r8d, R4K_OP_FPUX
  je .fpux
  cmp byte [K(fr)], 0                             ; FR = 0: no doubles in odd registers
  jne .out
  mov r10, rax
  shr r10, 32                                     ; (the FPR: imm, or rt)
  cmp r8d, R4K_OP_DMFC1
  je .odd
  cmp r8d, R4K_OP_DMTC1
  je .odd
  cmp r8d, R4K_OP_LDXC1
  je .odd
  cmp r8d, R4K_OP_SDXC1
  je .odd
  mov r10d, eax
  shr r10d, 16
  cmp r8d, R4K_OP_LDC1
  je .odd
  cmp r8d, R4K_OP_SDC1
  jne .out
.odd:
  test r10b, 1
  jnz .no
.out:
  ret
.no:
  xor ecx, ecx
  ret
.fpu:
  mov r10, rax
  shr r10, 32                                     ; funct | fmt << 8 | fd << 16
  mov r9d, r10d
  and r9d, 63
  bt [KC(fpops)], r9                              ; (what this CPU's FPU has: r4kjit.asm .rec_fpu)
  jnc .no
  lea r11, [ko_ff]
  movzx r9d, byte [r11 + r9]
  test r9d, r9d
  jz .no
  mov r11d, r10d
  shr r11d, 8
  and r11d, 31
  sub r11d, 16                                    ; S 0, D 1, W 4, L 5
  cmp r11d, 5
  ja .no
  cmp r11d, 2
  jb .fmt
  cmp r11d, 4
  jb .no
  sub r11d, 2
.fmt:
  bt r9d, r11d
  jnc .no
  cmp r11d, 3
  jne .nl
  IF_R3K .no                                      ; (no L format)
.nl:
  UNLESS_R10K .f64
  call ko_fisa
  test r11d, 1
  jz .f4
  cmp byte [C(x4ok)], 0
  je .no
.f4:
  test r11d, 2
  jz .f64
  cmp byte [C(x64ok)], 0
  je .no
.f64:
  cmp byte [K(fr)], 0
  jne .out
  mov r11d, r9d                                   ; FR = 0: the even ones only (ft, fd where they are FPRs)
  and r11d, 0xf0
  test ah, 1
  jnz .no
  cmp r11d, FF_BIN
  je .ft
  cmp r11d, FF_CMP
  jne .fd
.ft:
  test eax, 1 << 16
  jnz .no
  cmp r11d, FF_CMP
  je .out
.fd:
  test r10d, 1 << 16
  jnz .no
  ret
.fpux:                                            ; funct | fmt << 8 | fd << 16 | fr << 24
  mov r10, rax
  shr r10, 32
  mov r11d, r10d
  shr r11d, 8
  and r11d, 31
  sub r11d, 16
  cmp r11d, 1
  ja .no
  cmp byte [K(fr)], 0
  jne .out
  test r10d, 1 << 16 | 1 << 24
  jnz .no
  test eax, 1 << 8 | 1 << 16
  jnz .no
  ret

; ko_fisa: r10d = an FPU record's imm -> r11d: bit 0: MIPS IV's (x4ok), bit 1: to or from the L format (x64ok).
; Keeps the rest.
ko_fisa:
  push rax
  mov r11d, r10d
  and r11d, 63
  xor eax, eax
  cmp r11d, 48
  jb .n
  test r10d, 0x1c << 16                           ; C.cond: a condition other than 0
  setnz al
  jmp .l
.n:
  push rcx
  mov rcx, 1 << 17 | 1 << 18 | 1 << 19 | 1 << 21 | 1 << 22
  bt rcx, r11
  setc al
  mov rcx, 1 << 8 | 1 << 9 | 1 << 10 | 1 << 11 | 1 << 37
  bt rcx, r11
  pop rcx
  jnc .l
  or eax, 2
.l:
  mov r11d, r10d
  shr r11d, 8
  and r11d, 31
  cmp r11d, 21
  jne .out
  or eax, 2
.out:
  mov r11d, eax
  pop rax
  ret

; ko_fm: ecx = an FPR's number, edx = 0: a single (or 32-bit integer), 1: a double -> rax = the halves it
; is (ko_ins.fuse's bits).  ko_fmd: those a result there writes.  Clobber rcx.
ko_fmd:
  cmp byte [K(fr10)], 0                           ; (the R10000 clears the other half)
  jne ko_fm.d
ko_fm:
  mov eax, 1
  test edx, edx
  jnz .d
  cmp byte [K(fr)], 0
  jne .s
  test ecx, 1
  jz .s
  add ecx, 31                                     ; (FR = 0: an odd register is the upper half of the even
.s:                                               ; one before it)
  shl rax, cl
  ret
.d:
  mov rax, 0x100000001
  shl rax, cl
  ret

; ko_usedef: ko_i entry r15 (its rec and op there): use, def, fuse, fdef; and what the region needs
; checked at its entry.  Clobbers rax, rcx, rdx, r8-r11.
ko_usedef:
  mov r8, [r15 + ko_ins.rec]
  movzx eax, r8b
  lea r9, [ko_fl]
  mov r9d, [r9 + rax*4]
  xor r10d, r10d                                  ; use
  xor r11d, r11d                                  ; def
  mov [r15 + ko_ins.fuse], r10
  mov [r15 + ko_ins.fdef], r10
  test r9d, OF_RS
  jz .rt
  mov ecx, r8d
  shr ecx, 8
  and ecx, 31
  bts r10, rcx
.rt:
  test r9d, OF_RT
  jz .rd
  mov ecx, r8d
  shr ecx, 16
  and ecx, 31
  bts r10, rcx
.rd:
  test r9d, OF_RD
  jz .hl
  mov ecx, r8d
  shr ecx, 24
  cmp ecx, 32                                     ; (the sink)
  jae .hl
  bts r11, rcx
  test r9d, OF_OLD
  jz .hl
  bts r10, rcx
.hl:
  test r9d, OF_UHI | OF_ULO | OF_DHI | OF_DLO
  jz .need
  test r9d, OF_UHI
  jz .hl1
  bts r10, KV_HI
.hl1:
  test r9d, OF_ULO
  jz .hl2
  bts r10, KV_LO
.hl2:
  test r9d, OF_DHI
  jz .hl3
  bts r11, KV_HI
.hl3:
  test r9d, OF_DLO
  jz .need
  bts r11, KV_LO
.need:
  test r9d, OF_X64
  jz .n1
  mov byte [K(has64)], 1
.n1:
  test r9d, OF_X4
  jz .n2
  mov byte [K(hasx4)], 1
.n2:
  test r9d, OF_SUB
  jz .n3
  mov byte [K(hassub)], 1
.n3:
  test r9d, OF_FP
  jz .done
  mov byte [K(hasfp)], 1
  UNLESS_R10K .n7
  cmp r8b, R4K_OP_FPU
  jne .n4
  mov rcx, r8
  shr rcx, 32
  push r10
  push r11
  mov r10d, ecx
  call ko_fisa
  test r11d, 1
  jz .n5
  mov byte [K(hasx4)], 1
.n5:
  test r11d, 2
  jz .n6
  mov byte [K(has64)], 1
.n6:
  pop r11
  pop r10
  jmp .n7
.n4:
  cmp byte [r15 + ko_ins.cls], KU_BR              ; (a BC1x on another condition)
  jb .n7
  mov ecx, r8d
  cmp ch, R4K_FCR31_C_BIT
  je .n7
  mov byte [K(hasx4)], 1
.n7:
  call ko_fpdef
.done:
  and r10, ~1                                     ; ($zero)
  and r11, ~1
  mov [r15 + ko_ins.use], r10
  mov [r15 + ko_ins.def], r11
  ret

; ko_fpdef: the FPU's part of ko_usedef: r8 = the record; r10, r11 = use, def so far.  Clobbers rax, rcx,
; rdx, r9.
ko_fpdef:
  movzx eax, r8b
  mov r9, r8
  shr r9, 32                                      ; imm
  mov ecx, r9d
  and ecx, 31
  xor edx, edx
  cmp eax, R4K_OP_MFC1
  je .use
  cmp eax, R4K_OP_MTC1
  je .def
  mov edx, 1
  cmp eax, R4K_OP_DMFC1
  je .use
  cmp eax, R4K_OP_DMTC1
  je .def
  cmp eax, R4K_OP_LDXC1
  je .def
  cmp eax, R4K_OP_SDXC1
  je .use
  xor edx, edx
  cmp eax, R4K_OP_LWXC1
  je .def
  cmp eax, R4K_OP_SWXC1
  je .use
  cmp eax, R4K_OP_FPUX
  je .fpux
  cmp eax, R4K_OP_PREFX
  je .out
  cmp eax, R4K_OP_FPU
  je .fpu
  mov ecx, r8d
  shr ecx, 16
  and ecx, 31                                     ; rt: an FPR, or (MOVF, MOVT) FCR31's bit
  mov edx, 1
  cmp eax, R4K_OP_LDC1
  je .def
  cmp eax, R4K_OP_SDC1
  je .use
  xor edx, edx
  cmp eax, R4K_OP_LWC1
  je .def
  cmp eax, R4K_OP_SWC1
  je .use
  cmp eax, R4K_OP_MOVF
  je .fcc
  cmp eax, R4K_OP_MOVT
  je .fcc
  mov ecx, r8d                                    ; the branches: rs
  shr ecx, 8
  and ecx, 31
.fcc:                                             ; FCR31's bit ecx: 23, 25 .. 31
  call ko_ccbit
  bts r10, rcx
.out:
  ret
.use:
  call ko_fm
  or [r15 + ko_ins.fuse], rax
  ret
.def:
  call ko_fmd
  or [r15 + ko_ins.fdef], rax
  ret
.fpux:
  mov edx, r9d
  shr edx, 8
  and edx, 1                                      ; (S 16, D 17)
  mov ecx, r9d
  shr ecx, 24
  and ecx, 31
  call .use
  call .fs
  call .ft
  jmp .fd
.fs:
  mov ecx, r8d
  shr ecx, 8
  and ecx, 31
  jmp .use
.ft:
  mov ecx, r8d
  shr ecx, 16
  and ecx, 31
  jmp .use
.fd:
  mov ecx, r9d
  shr ecx, 16
  and ecx, 31
  jmp .def
.fpu:
  mov edx, r9d
  shr edx, 8
  and edx, 1                                      ; S 16, D 17, W 20, L 21: bit 0 a doubleword
  call .fs
  mov ecx, r9d
  and ecx, 63
  lea rax, [ko_ff]
  movzx eax, byte [rax + rcx]
  and eax, 0xf0
  cmp eax, FF_UN
  je .fd
  cmp eax, FF_BIN
  jne .f1
  call .ft
  jmp .fd
.f1:
  cmp eax, FF_CMP
  jne .f2
  call .ft
  mov ecx, r9d
  call ko_ccv
  bts r11, rcx
  ret
.f2:
  mov edx, 1
  cmp eax, FF_TOD
  je .fd
  xor edx, edx
  cmp eax, FF_TOS
  je .fd
  mov edx, 1                                      ; the conditional moves: fd whole, read too
  cmp eax, FF_MZN
  je .mzn
  mov ecx, r8d                                    ; (cc: rt >> 2)
  shr ecx, 18
  and ecx, 7
  add ecx, KV_FCC
  bts r10, rcx
  jmp .old
.mzn:
  mov ecx, r8d
  shr ecx, 16
  and ecx, 31
  bts r10, rcx
.old:
  mov ecx, r9d
  shr ecx, 16
  and ecx, 31
  call .use
  jmp .fd

; ko_ccbit: ecx = a condition's bit in FCR31 (23, 25 .. 31) -> ecx = its virtual register.
ko_ccbit:
  sub ecx, 24
  jns .n
  xor ecx, ecx
.n:
  add ecx, KV_FCC
  ret

%macro BBP 2                                      ; %1 = the address of block %2 (which it multiplies)
%ifidn %1 %2, r9 r8
  call ko_bbp
%else
  BBP_AT %1, %2
%endif
%endmacro
%macro BBP_AT 2
  imul %2, %2, ko_bb_size
  mov %1, [ko_b_ptr]
  add %1, %2
%endmacro
ko_bbp:
  BBP_AT r9, r8
  ret

; ── its pages ───────────────────────────────────────────────────────────────────────────────────
; A region goes on over a page's border, and into small functions it calls (2026-12-25): its code is for the
; addresses it was made at then, and rests on what these pages were translated to ("What a region rests on",
; below).  A page whose words change kills the regions it is a part of (R4K_PG_DEP, kj_kill_page).

; ko_pgrec: rax = a page's va -> r8 = its record 0, r9d = 1: from the TLB, 0: kseg0's or xkphys's; CF = 1: it isn't
; decoded, or not mapped.  Clobbers r10.
ko_pgrec:
  mov r8, rax
  sar r8, 29
  add r8, 4
  cmp r8, 1
  jbe .kseg
  mov r8, rax                                     ; (a 64-bit kernel's: va[61:59] = 3 .. 6, cached)
  shr r8, 59
  sub r8d, 0x13
  cmp r8d, 3
  jbe .xkphys
  xor r10d, r10d                                  ; (not brought yet)
.probe:
  mov r8, rax
  shr r8, 12
  and r8d, R4K_DTLB_N - 1
  mov r9, rax
  or r9, [C(dprobe)]
  push r8
  shl r8d, R4K_DTLB_SHIFT
  cmp r9, [C(dtlb) + r8]
  mov r9, [C(dtlb) + r8 + 8]
  pop r8
  jne .bring
  push r9
  mov r9, [C(dtlb_rec) + r8*8]
  test r9, r9
  jnz .rec
  pop r9
  test byte [C(dtlb_own) + r8], 0x80              ; (kept for loads and stores: the TLB has lost it)
  jnz .bring
  xor r9, rax                                     ; not fetched from since it is in its slot: is it decoded?
  and r9, -4096
  cmp r9, [C(ram_size)]
  jae .no
  shr r9, 12
  mov r8, [C(pg_pages)]
  mov r8, [r8 + r9*8]
  test r8, r8
  jz .no
  add r8, R4K_PG_REC
.have:
  mov r9d, 1
  clc
  ret
.rec:
  mov r8, r9
  pop r9
  jmp .have
.bring:
  test r10d, r10d
  jnz .no
  inc r10d
  push rdx
  mov edx, 2
  call ko_bring
  pop rdx
  jnc .probe
  jmp .no
.xkphys:                                          ; (as k_xlate's)
  test byte [rbp + STATUS_OFF], R4K_SR_KX
  jz .no
  cmp byte [C(dx_inline)], 0
  je .no
  mov r8, rax
  shl r8, 5
  shr r8, 5
  cmp r8, [C(ram_size)]
  jae .no
  jmp .pa
.kseg:                                            ; (as k_fetch_slow's)
  cmp byte [C(dx_inline)], 0
  je .no
  mov r8d, eax
  and r8d, 0x1fffffff
  cmp r8, [C(ram_kseg)]
  jae .no
.pa:
  shr r8, 12
  mov r9, [C(pg_pages)]
  mov r8, [r9 + r8*8]
  test r8, r8
  jz .no
  add r8, R4K_PG_REC
  xor r9d, r9d
  ret
.no:
  stc
  ret

; ko_page: rax = a page's va -> ecx = its number in the region; CF = 1: it isn't in it.  While the walk
; goes on (K(pgadd)) one that isn't yet is taken in, if it can be.  Clobbers r8-r11.
ko_page:
  xor ecx, ecx
.f:
  cmp ecx, [K(npg)]
  jae .new
  cmp rax, [K(pva) + rcx*8]
  je .ok
  inc ecx
  jmp .f
.new:
  cmp dword [K(pgadd)], 0
  je .no
  cmp ecx, [K(pgmax)]
  jae .no
  call ko_pgrec
  jc .no
  test r9d, r9d
  jz .add
  xor r10d, r10d                                  ; (two of its pages in one slot: they would take turns)
.s:
  mov r11, [K(pva) + r10*8]
  xor r11, rax
  test r11d, (R4K_DTLB_N - 1) << 12
  jz .no
  inc r10d
  cmp r10d, ecx
  jb .s
.add:
  mov [K(pva) + rcx*8], rax
  mov [K(prec) + rcx*8], r8
  mov [K(pmap) + rcx], r9b
  inc dword [K(npg)]
.ok:
  clc
  ret
.no:
  stc
  ret

; ── the walk ────────────────────────────────────────────────────────────────────────────────────
; ko_nodep: ecx = a key -> r8 = what the walk knows of it.  ko_recp: ... r11 = its record.  Clobber nothing else.
ko_nodep:
  push rax
  mov r8, [ko_node_ptr]
  lea r8, [r8 + rcx*8]
  mov eax, [ko_ngen]
  cmp [r8 + ko_nd.gen], eax
  je .ok
  mov [r8 + ko_nd.gen], eax
  mov dword [r8 + ko_nd.blk], 0                   ; (its flags, too)
.ok:
  pop rax
  ret
ko_recp:
  push rcx
  mov r11d, ecx
  shr r11d, 10
  and r11d, KO_NP - 1
  mov r11, [K(prec) + r11*8]
  and ecx, 1023
  lea r11, [r11 + rcx*8]
  pop rcx
  ret

; ko_warm: ecx = a key -> CF = 1: its word hasn't run: it has no block, wasn't counted for one, and isn't in
; one.  Clobbers rax, r11.
KO_WARM      equ 4                                ; (fetches: r4kjit.asm's threshold is 8)
ko_warm:
  cmp byte [K(all)], 0
  jne .yes
  call ko_recp
  mov rax, [r11 + R4K_REC_BLK]
  cmp rax, KO_WARM
  jae .yes
  push rcx
  mov eax, ecx
  and eax, 1023
  lea rcx, [rax*8]
  sub r11, rcx
  bt [r11 - R4K_PG_REC + R4K_PG_COVER], eax
  cmc
  pop rcx
  ret
.yes:
  clc
  ret

; ko_hotway: CF = 1: key ecx's word has been found by fewer late checks than ko_hmin.  Clobbers rax, r8-r11.
ko_hotway:
  cmp byte [K(all)], 0
  jne .yes
  call ko_recp
  mov eax, ecx
  and eax, 1023
  lea r8, [rax*8]
  sub r11, r8
  movzx eax, byte [r11 - R4K_PG_REC + R4K_PG_HOT + rax]
  cmp eax, [ko_hmin]
  ret
.yes:
  clc
  ret

; ko_at: eax = a word, counted from the start of key esi's page (it may be outside) -> ecx = its key in esi's
; context; CF = 1: it isn't in a page of the region.  ko_key: ... of the pc rax.  Clobber rax, r8-r11.
ko_at:
  cmp eax, 1024
  jae .far
  mov ecx, esi
  and ecx, -1024
  or ecx, eax
  ret
.far:
  movsxd rax, eax
  shl rax, 2
  mov ecx, esi
  shr ecx, 10
  and ecx, KO_NP - 1
  add rax, [K(pva) + rcx*8]
ko_key:
  push rax
  and rax, -4096
  call ko_page
  pop rax
  jc .out
  shl ecx, 10
  shr eax, 2
  and eax, 1023
  or ecx, eax
  mov eax, esi
  and eax, ~KO_KPG
  or ecx, eax
.out:
  ret

; ko_jpc: rax = the record of a J or JAL at key esi -> rax = where it goes.  Clobbers rcx, r8.
ko_jpc:
  shr rax, 32
  call ko_slotpc
  and r8, -0x10000000
  or rax, r8
  ret
; ko_slotpc: key esi -> r8 = the pc of the word after it.  Clobbers rcx.
ko_slotpc:
  mov ecx, esi
  shr ecx, 10
  and ecx, KO_NP - 1
  mov r8, [K(pva) + rcx*8]
  mov ecx, esi
  and ecx, 1023
  lea r8, [r8 + rcx*4 + 4]
  ret

; ko_walk: from word [K(entry)] on, breadth first: which words the region has (KL_IN) and where a basic block
; starts (KL_LEAD: ko_lead lists them, as the walk's queue).  KL_NOT: looked at, and not in it.
; Clobbers all but rbp, r12-r14.
KL_LEAD      equ 1
KL_IN        equ 2
KL_NOT       equ 8
ko_walk:
  inc dword [ko_ngen]
  jnz .fresh
  mov rdi, [ko_node_ptr]                          ; (once in 2^32 regions)
  xor eax, eax
  mov ecx, KO_NCX * KO_NP * 1024
  rep stosq
  inc dword [ko_ngen]
.fresh:
  mov dword [K(pgadd)], 1
  mov dword [K(ncx)], 1
  lea rdx, [ko_cxs]
  xor eax, eax
  mov [rdx + ko_cx.dep], eax
  mov [K(nins)], eax
  mov [K(qh)], eax
  mov ecx, [K(entry)]
  call ko_nodep
  call .lead
.pop:
  mov eax, [K(qh)]
  cmp eax, [K(nlead)]
  jae .done
  inc dword [K(qh)]
  lea rdx, [ko_lead]
  mov esi, [rdx + rax*4]                          ; esi = a key
.word:
  mov ecx, esi
  call ko_nodep
  mov rdi, r8                                     ; rdi = what is known of it
  test byte [rdi + ko_nd.fl], KL_IN | KL_NOT
  jnz .pop
  mov eax, [K(nins)]
  cmp eax, [K(maxi)]
  jae .done
  call ko_recp
  test esi, ~KO_KPG                               ; another region's entry, and that one has this one's: on in
  jnz .mine                                       ; there (what follows a call in a loop, a way back into a
  mov rax, [r11 + R4K_REC_BLK]                    ; loop: each had the whole loop again, 2026-12-25)
  cmp rax, [K(owner)]
  je .not
.mine:
  mov rax, [r11]
  mov edx, esi
  call ko_cls
  test ecx, ecx
  jz .not
  cmp ecx, KU_BR
  jae .br
  or byte [rdi + ko_nd.fl], KL_IN
  inc dword [K(nins)]
  inc esi
  test esi, 1023
  jnz .word
  dec esi                                         ; (a block is in one page)
  mov eax, 1024
  call ko_at
  jc .pop
  call .push
  jmp .pop
.not:
  mov byte [rdi + ko_nd.fl], KL_NOT               ; (no block starts here: a way out)
  jmp .pop
.br:                                              ; a branch and its delay slot
  mov ebx, ecx
  mov r15, rax
  mov eax, esi
  and eax, 1023
  cmp eax, 1023
  je .not
  mov ecx, esi
  call ko_recp
  mov rax, [r11 + 8]
  lea edx, [rsi + 1]
  call ko_cls
  test ecx, ecx
  jz .not
  cmp ecx, KU_BR
  jae .not
  call ko_slotok
  jc .not
  or byte [rdi + ko_nd.fl], KL_IN
  add dword [K(nins)], 2
  cmp ebx, KU_JR
  je .jr
  cmp ebx, KU_JAL
  jae .call
  mov rax, r15
  cmp ebx, KU_J
  je .j
  mov rcx, r15                                    ; BEQ of a register with itself: always
  call ko_always
  je .to
  mov eax, esi                                    ; what follows it, then where it goes
  and eax, 1023
  add eax, 2
  call ko_at
  jc .to
  call .pushb
.to:
  mov rcx, r15
  sar rcx, 34                                     ; imm / 4
  mov eax, esi
  and eax, 1023
  lea eax, [rax + rcx + 1]
  call ko_at
  jc .pop
  call .pushb
  jmp .pop
.j:
  call ko_jpc
  call ko_key
  jc .pop
  mov byte [K(needva)], 1
  call .push
  jmp .pop
.call:                                            ; a call: the region has the function, or ends
  call ko_call
  jc .pop
  call .push
  jmp .pop
.jr:                                              ; a return from one it has
  mov eax, r15d
  shr eax, 8
  and eax, 31
  cmp eax, 31
  jne .pop
  mov eax, esi
  shr eax, KO_KCX
  jz .pop
  imul eax, eax, ko_cx_size
  lea rdx, [ko_cxs]
  mov ecx, [rdx + rax + ko_cx.ret]
  call .push
  jmp .pop
.done:
  mov dword [K(pgadd)], 0
  ret
.pushb:                                           ; ... for a branch's ways: if it runs often enough
  call ko_hotway
  jc .ret
.push:                                            ; key ecx starts a block, if its word is one that has run
  call ko_nodep
  test byte [r8 + ko_nd.fl], KL_NOT | KL_LEAD
  jnz .ret
  call ko_warm
  jc .ret
.lead:
  mov eax, [K(nlead)]
  cmp eax, KO_MAXB - KO_MAXB / 5                  ; (likely branches' slots are blocks, too)
  jae .ret
  or byte [r8 + ko_nd.fl], KL_LEAD
  lea rdx, [ko_lead]
  mov [rdx + rax*4], ecx
  inc dword [K(nlead)]
.ret:
  ret

; ko_always: rcx = a branch's record -> ZF = 1: BEQ (BEQL) of a register with itself.  Clobbers rcx, r8.
ko_always:
  cmp cl, R4K_OP_BEQ
  je .b
  cmp cl, R4K_OP_BEQL
  jne .out
.b:
  mov r8d, ecx
  shr r8d, 8
  shr ecx, 16
  cmp cl, r8b
.out:
  ret

; ── calls taken in ──────────────────────────────────────────────────────────────────────────────
; ko_call: the call at key esi (r15 = its record, ebx = KU_JAL or KU_JALR, rdi = its node): CF = 0: the function
; it calls has a context now, ecx = its first word's key.  It is taken in if it is small and returns, with all
; it calls itself (ko_small), if it isn't one it is called from, and if what follows the call has run.
; Keeps rbx, rsi, rdi, r15.
ko_call:
  cmp dword [K(ncx)], KO_NCX
  jae .no
  mov eax, esi
  shr eax, KO_KCX
  imul eax, eax, ko_cx_size
  lea rdx, [ko_cxs]
  mov ecx, [rdx + rax + ko_cx.dep]
  inc ecx
  cmp ecx, [ko_depmax]
  ja .no
  mov [K(dep)], ecx
  call ko_callpc
  jc .no
  mov [K(tgt)], rax
  mov eax, [K(npg)]
  mov [K(cnpg)], eax
  mov eax, esi
  and eax, 1023
  add eax, 2
  call ko_at
  jc .undo
  call ko_warm
  jc .undo
  mov [K(cret)], ecx
  mov rax, [K(tgt)]
  call ko_key
  jc .undo
  call ko_warm
  jc .undo
  and ecx, KO_KPG
  mov [K(cent)], ecx
  cmp ecx, [K(entry)]
  je .undo
  mov eax, esi
.up:
  shr eax, KO_KCX
  jz .top
  imul eax, eax, ko_cx_size
  lea rdx, [ko_cxs]
  add rdx, rax
  mov eax, [rdx + ko_cx.ent]
  and eax, KO_KPG
  cmp eax, ecx
  je .undo
  mov eax, [rdx + ko_cx.ret]                      ; (its caller's context)
  jmp .up
.top:
  call ko_small
  jc .undo
  mov eax, [K(ncx)]
  inc dword [K(ncx)]
  mov [rdi + ko_nd.cx], al
  mov ecx, eax
  shl ecx, KO_KCX
  or ecx, [K(cent)]
  imul eax, eax, ko_cx_size
  lea rdx, [ko_cxs]
  add rdx, rax
  mov [rdx + ko_cx.ent], ecx
  mov eax, [K(cret)]
  mov [rdx + ko_cx.ret], eax
  mov eax, [K(dep)]
  mov [rdx + ko_cx.dep], eax
  mov rax, [K(tgt)]
  mov [rdx + ko_cx.pc], rax
  push rcx
  call ko_slotpc
  pop rcx
  add r8, 4
  mov [rdx + ko_cx.rpc], r8
  mov dword [rdx + ko_cx.wra], 0
  mov byte [K(needva)], 1
  clc
  ret
.undo:                                            ; (the pages it was looked for in aren't the region's)
  mov eax, [K(cnpg)]
  mov [K(npg)], eax
.no:
  stc
  ret

; ko_callpc: the call at key esi (ebx, r15 as above) -> rax = where it goes; CF = 1: not known.  A JALR's register
; is most often loaded from the global offset table a few words before: the table's entry now says where to, and
; the region compares.  Clobbers rcx, rdx, r8-r11.
ko_callpc:
  cmp ebx, KU_JAL
  jne .jalr
  mov rax, r15
  call ko_jpc
  clc
  ret
.jalr:
  mov eax, r15d
  shr eax, 24
  cmp eax, 31
  jne .no
  mov r9d, r15d
  shr r9d, 8
  and r9d, 31                                     ; the register
  mov ecx, esi
  call ko_recp
  mov r10d, esi
  and r10d, 1023                                  ; (the words before it in the page)
  mov ecx, 32
  cmp r10d, ecx
  cmova r10d, ecx
.b:
  dec r10d
  js .no
  sub r11, 8
  mov rax, [r11]
  mov ecx, eax
  shr ecx, 24
  cmp ecx, r9d
  jne .b
  cmp ah, 28                                      ; ... from $gp + a displacement?
  jne .no
  mov rdx, rax
  sar rdx, 32
  add rdx, [C(regs) + 28*8]
  xor r10d, r10d
.host:
  mov r8, rdx                                     ; its host address, if its page is mapped
  shr r8, 12
  and r8d, R4K_DTLB_N - 1
  shl r8d, R4K_DTLB_SHIFT
  mov r9, rdx
  and r9, -4096
  or r9, [C(dprobe)]
  cmp r9, [C(dtlb) + r8]
  je .there
  test r10d, r10d
  jnz .no
  inc r10d
  push rax
  push rdx
  mov rax, rdx
  and rax, -4096
  xor edx, edx
  call ko_bring
  pop rdx
  pop rax
  jnc .host
  jmp .no
.there:
  mov r8, [C(dtlb) + r8 + 16]
  cmp al, R4K_OP_LW
  je .lw
  cmp al, R4K_OP_LD
  jne .no
  test dl, 7
  jnz .no
  mov rax, [r8 + rdx]                             ; (its words in the machine's order: the high one first)
  rol rax, 32
  jmp .got
.lw:
  test dl, 3
  jnz .no
  movsxd rax, dword [r8 + rdx]
.got:
  test al, 3
  jnz .no
  clc
  ret
.no:
  stc
  ret

; ko_small: the function at place ecx, called at depth K(dep): CF = 0: what of it has run, with the functions it calls,
; is ko_smax instructions at most, all of them a region's, and it returns.  Keeps rbx, rsi, rdi, r15.
ko_small:
  push rbx
  push rsi
  push rdi
  push r15
  mov eax, [K(dep)]
  shl eax, 16
  or eax, ecx
  lea rdi, [ko_sm]                                ; rdi = the block starts found
  mov [rdi], eax
  xor eax, eax
  mov [K(smq)], eax
  mov [K(smc)], eax
  mov [K(smr)], eax
  mov eax, [K(ncx)]
  mov [K(smk)], eax
  mov dword [K(smn)], 1
.pop:
  mov eax, [K(smq)]
  cmp eax, [K(smn)]
  jae .done
  inc dword [K(smq)]
  mov esi, [rdi + rax*4]                          ; esi = place | depth << 16
.word:
  inc dword [K(smc)]
  mov eax, [K(smc)]
  cmp eax, [ko_smax]
  ja .no
  mov ecx, esi
  call ko_recp
  mov rax, [r11]
  mov edx, esi
  call ko_cls
  test ecx, ecx
  jz .no
  cmp ecx, KU_BR
  jae .br
  inc esi
  test esi, 1023
  jz .page
  call .seen
  je .pop
  jmp .word
.page:
  dec esi
  mov eax, 1024
  call .push
  jmp .pop
.br:
  mov ebx, ecx
  mov r15, rax
  mov eax, esi
  and eax, 1023
  cmp eax, 1023
  je .no
  inc dword [K(smc)]
  mov ecx, esi
  call ko_recp
  mov rax, [r11 + 8]
  lea edx, [rsi + 1]
  call ko_cls
  test ecx, ecx
  jz .no
  cmp ecx, KU_BR
  jae .no
  call ko_slotok
  jc .no
  cmp ebx, KU_JR
  je .jr
  cmp ebx, KU_JAL
  jae .call
  cmp ebx, KU_J
  je .j
  mov rcx, r15
  call ko_always
  je .to
  mov eax, esi
  and eax, 1023
  add eax, 2
  call .push
.to:
  mov rcx, r15
  sar rcx, 34
  mov eax, esi
  and eax, 1023
  lea eax, [rax + rcx + 1]
  call .push
  jmp .pop
.j:
  mov rax, r15
  call ko_jpc
  call .pushpc
  jmp .pop
.jr:
  mov eax, r15d
  shr eax, 8
  and eax, 31
  cmp eax, 31
  jne .no                                         ; (a switch)
  mov dword [K(smr)], 1
  jmp .pop
.call:
  mov eax, esi
  shr eax, 16
  cmp eax, [ko_depmax]
  jae .no
  inc dword [K(smk)]
  cmp dword [K(smk)], KO_NCX
  jae .no
  call ko_callpc
  jc .no
  add esi, 1 << 16
  call .pushpc
  sub esi, 1 << 16
  mov eax, esi
  and eax, 1023
  add eax, 2
  call .push
  jmp .pop
.done:
  cmp dword [K(smr)], 0
  je .no
  clc
.out:
  pop r15
  pop rdi
  pop rsi
  pop rbx
  ret
.no2:
  pop rax                                         ; (.push's return)
.no:
  stc
  jmp .out
.push:                                            ; a block starts at word eax of esi's page ...
  call ko_at
  jmp .p1
.pushpc:                                          ; ... at the pc rax
  call ko_key
.p1:
  jc .no2
  call ko_warm
  jc .pret                                        ; (not one that has run: left out)
  xchg ecx, esi
  call .seen
  xchg ecx, esi
  je .pret
  mov eax, [K(smn)]
  cmp eax, KO_MAXSM
  jae .no2
  mov [rdi + rax*4], ecx
  inc dword [K(smn)]
.pret:
  ret
.seen:                                            ; ZF = 1: esi is in the list.  Clobbers rax
  mov eax, [K(smn)]
.s1:
  dec eax
  js .s2
  cmp [rdi + rax*4], esi
  jne .s1
  ret
.s2:
  or eax, 1                                       ; (ZF = 0)
  ret

; ko_slotok: r15 = a branch's record, ebx its class, rax its delay slot's -> CF = 1: not in a region: the
; slot writes where a JR goes, or has to do with a call's link.  Clobbers rcx, rdx, r8-r11.
ko_slotok:
  cmp ebx, KU_JAL
  jb .ok
  push rax
  push r15
  mov r10, r15                                    ; the slot's use and def, in ko_spare
  lea r15, [ko_spare]
  mov [r15 + ko_ins.rec], rax
  push r10
  call ko_usedef
  pop r10
  mov r8, [r15 + ko_ins.def]
  mov r9, [r15 + ko_ins.use]
  pop r15
  pop rax
  mov ecx, r10d
  shr ecx, 8
  and ecx, 31                                     ; rs
  mov edx, 31                                     ; the link: JAL's, or JALR's rd
  cmp ebx, KU_JAL
  je .link
  bt r8, rcx
  jc .no
  cmp ebx, KU_JR
  je .ok
  mov edx, r10d
  shr edx, 24
  cmp edx, 32
  jae .ok                                         ; (none)
  cmp edx, ecx
  je .no
.link:
  or r8, r9
  bt r8, rdx
  ret                                             ; (CF)
.ok:
  clc
  ret
.no:
  stc
  ret

; ko_build: the basic blocks (ko_b) and their instructions (ko_i) from what the walk found.  CF = 1: none, or
; too many.  Clobbers all but rbp, r12-r14.
ko_build:
  mov [K(bsp)], rsp
  xor eax, eax
  mov [K(nins)], eax
  xor ebx, ebx                                    ; the blocks
  xor esi, esi
.n:
  cmp esi, [K(nlead)]
  jae .nd
  lea rdx, [ko_lead]
  mov ecx, [rdx + rsi*4]
  inc esi
  call ko_nodep
  mov al, [r8 + ko_nd.fl]
  and al, KL_LEAD | KL_IN
  cmp al, KL_LEAD | KL_IN
  jne .n
  mov eax, ebx
  imul eax, eax, ko_bb_size
  mov rdx, [ko_b_ptr]
  add rdx, rax
  mov [rdx + ko_bb.w], ecx
  inc ebx
  mov [r8 + ko_nd.blk], bx
  jmp .n
.nd:
  mov [K(nbb)], ebx
  mov [K(nfirst)], ebx
  mov ecx, [K(entry)]
  call ko_nodep
  movzx eax, word [r8 + ko_nd.blk]
  dec eax
  js .no                                          ; (its first word can't be in one)
  mov [K(b0)], eax
  xor ebx, ebx
.b:
  mov eax, ebx
  imul eax, eax, ko_bb_size
  mov rdi, [ko_b_ptr]
  add rdi, rax                                    ; rdi = the block
  mov esi, [rdi + ko_bb.w]                        ; esi = a key
  mov eax, [K(nins)]
  mov [rdi + ko_bb.first], eax
.i:
  mov ecx, esi
  call ko_nodep
  test byte [r8 + ko_nd.fl], KL_IN
  jz .seq
  cmp esi, [rdi + ko_bb.w]
  je .i1
  test byte [r8 + ko_nd.fl], KL_LEAD
  jnz .seq
.i1:
  mov edx, esi
  call .ins                                       ; ecx = its class
  cmp ecx, KU_BR
  jae .br
  inc esi
  test esi, 1023
  jnz .i
  mov ecx, 1024                                   ; (on in the next page)
  jmp .on
.seq:                                             ; on in sequence, at esi
  mov ecx, esi
  and ecx, 1023
.on:
  mov byte [rdi + ko_bb.term], KT_FALL
  call .succ
  mov [rdi + ko_bb.s1], eax
  or dword [rdi + ko_bb.s0], -1
  jmp .end
.br:
  push rcx
  mov rax, [r15 + ko_ins.rec]
  mov [K(brec)], rax
  cmp ecx, KU_BRL
  je .likely
  mov eax, [K(nins)]
  dec eax
  push rax
  lea edx, [rsi + 1]                              ; its delay slot
  call .ins
  pop rax
  mov [r15 + ko_ins.br], eax
.likely:
  pop rcx
  or dword [rdi + ko_bb.s0], -1
  or dword [rdi + ko_bb.s1], -1
  cmp ecx, KU_J
  je .j
  jb .cbr
  cmp ecx, KU_JR
  je .jr
  mov byte [rdi + ko_bb.term], KT_JAL             ; a call: is the function in the region?
  mov al, KT_CALL
  cmp ecx, KU_JAL
  je .call
  mov byte [rdi + ko_bb.term], KT_JALR
  mov al, KT_ICALL
.call:
  mov ecx, esi
  call ko_nodep
  movzx ecx, byte [r8 + ko_nd.cx]
  test ecx, ecx
  jz .end
  imul ecx, ecx, ko_cx_size
  lea rdx, [ko_cxs]
  mov ecx, [rdx + rcx + ko_cx.ent]
  call ko_nodep
  movzx edx, word [r8 + ko_nd.blk]
  dec edx
  js .end
  mov [rdi + ko_bb.s0], edx
  mov [rdi + ko_bb.term], al
  bts qword [r15 - ko_ins_size + ko_ins.def], 31  ; (the link)
  jmp .end
.jr:
  mov byte [rdi + ko_bb.term], KT_JR
  mov rax, [K(brec)]
  cmp ah, 31
  jne .end
  mov eax, esi
  shr eax, KO_KCX
  jz .end
  imul eax, eax, ko_cx_size
  lea rdx, [ko_cxs]
  mov ecx, [rdx + rax + ko_cx.ret]
  call ko_nodep
  movzx edx, word [r8 + ko_nd.blk]
  dec edx
  js .end
  mov [rdi + ko_bb.s0], edx
  mov byte [rdi + ko_bb.term], KT_RET
  jmp .end
.cbr:
  mov byte [rdi + ko_bb.term], KT_COND
  cmp ecx, KU_BR
  je .cond
  mov byte [rdi + ko_bb.term], KT_LIKELY
  mov eax, [K(nbb)]                               ; its slot: a block of its own, on the way to the target
  cmp eax, KO_MAXB
  jae .no
  inc dword [K(nbb)]
  mov [rdi + ko_bb.s0], eax
  mov ecx, esi
  and ecx, 1023
  add ecx, 2
  call .succ
  mov [rdi + ko_bb.s1], eax
  mov eax, [K(nins)]
  dec eax                                         ; (the branch)
  push rax
  push rdi
  mov eax, [rdi + ko_bb.s0]
  mov ecx, [K(nins)]
  sub ecx, [rdi + ko_bb.first]                    ; (this one's count: before the slot is added)
  mov [rdi + ko_bb.n], ecx
  imul eax, eax, ko_bb_size
  mov rdi, [ko_b_ptr]
  add rdi, rax
  mov eax, [K(nins)]
  mov [rdi + ko_bb.first], eax
  lea edx, [rsi + 1]
  mov [rdi + ko_bb.w], edx
  call .ins
  mov byte [rdi + ko_bb.term], KT_FALL
  mov dword [rdi + ko_bb.n], 1
  or dword [rdi + ko_bb.s0], -1
  call .target
  mov [rdi + ko_bb.s1], eax
  pop rdi
  pop rax
  mov [r15 + ko_ins.br], eax
  jmp .next
.cond:
  call .target
  mov [rdi + ko_bb.s0], eax
  mov rcx, [K(brec)]
  call ko_always
  je .goto
  mov ecx, esi
  and ecx, 1023
  add ecx, 2
  call .succ
  mov [rdi + ko_bb.s1], eax
  jmp .end
.j:
  mov byte [rdi + ko_bb.term], KT_JX
  mov rax, [K(brec)]
  call ko_jpc
  mov [K(tgt)], rax
  call ko_key
  jc .end
  mov eax, ecx                                    ; in the branch's own page: a jump, or a way out as a
  xor eax, esi                                    ; branch's; in another one only to a block
  and eax, (KO_NP - 1) << 10
  jnz .jfar
  and ecx, 1023
  call .succ
  jmp .jto
.jfar:
  call ko_nodep
  movzx eax, word [r8 + ko_nd.blk]
  dec eax
  js .end
.jto:
  mov [rdi + ko_bb.s0], eax
.goto:
  mov byte [rdi + ko_bb.term], KT_GOTO
.end:
  mov eax, [K(nins)]
  sub eax, [rdi + ko_bb.first]
  mov [rdi + ko_bb.n], eax
.next:
  inc ebx
  cmp ebx, [K(nfirst)]
  jb .b
  jmp ko_rets
.no:
  stc
  ret
.target:                                          ; the branch at esi's: eax = the way there
  mov rcx, [K(brec)]
  sar rcx, 34
  mov eax, esi
  and eax, 1023
  lea ecx, [rax + rcx + 1]
.succ:                                            ; ecx = a word, from the start of block rdi's page (it may be
  push rsi                                        ; outside) -> eax = its block, or a way out: KO_OUT + its
  push rcx                                        ; offset
  mov esi, [rdi + ko_bb.w]
  mov eax, ecx
  call ko_at
  jc .out
  call ko_nodep
  movzx eax, word [r8 + ko_nd.blk]
  dec eax
  js .out
  pop rcx
  pop rsi
  ret
.out:
  pop rcx
  pop rsi
  lea eax, [rcx*4 + KO_OUT]
  ret
.ins:                                             ; key edx's word is the next instruction: r15 = its entry, ecx
  mov eax, [K(nins)]                              ; its class
  inc dword [K(nins)]
  shl eax, 6
  mov r15, [ko_i_ptr]
  add r15, rax
  mov ecx, edx
  call ko_recp
  mov rax, [r11]
  mov [r15 + ko_ins.rec], rax
  mov ecx, edx
  and ecx, KO_KPG
  mov [r15 + ko_ins.w], cx
  mov [r15 + ko_ins.op], al
  or dword [r15 + ko_ins.br], -1
  push rdx
  call ko_cls
  pop rdx
  test ecx, ecx                                   ; (another CPU wrote it since the walk)
  jz .gone
  mov [r15 + ko_ins.cls], cl
  push rcx
  call ko_usedef
  cmp dword [ko_old], 0
  je .new
  cmp byte [r15 + ko_ins.cls], KU_PURE
  je .new
  mov rax, [r15 + ko_ins.def]
  or [r15 + ko_ins.use], rax
  mov rax, [r15 + ko_ins.fdef]
  or [r15 + ko_ins.fuse], rax
.new:
  pop rcx
  ret
.gone:
  mov rsp, [K(bsp)]
  jmp .no

; ko_rets: a function taken in that writes $ra nowhere returns to where it was called from: nothing to look at
; (KT_RETC).  CF = 0.  Clobbers all but rbp, r12-r14.
ko_rets:
  xor ebx, ebx
.b:
  call .bb
  mov r8d, [r9 + ko_bb.n]
  mov eax, [r9 + ko_bb.first]
  shl eax, 6
  mov r15, [ko_i_ptr]
  add r15, rax
.i:
  dec r8d
  js .n
  bt dword [r15 + ko_ins.def], 31
  jc .w
  add r15, ko_ins_size
  jmp .i
.w:
  mov dword [rdx + ko_cx.wra], 1
.n:
  inc ebx
  cmp ebx, [K(nbb)]
  jb .b
  xor ebx, ebx
.c:
  call .bb
  cmp byte [r9 + ko_bb.term], KT_RET
  jne .cn
  cmp dword [rdx + ko_cx.wra], 0
  jne .cn
  mov byte [r9 + ko_bb.term], KT_RETC
.cn:
  inc ebx
  cmp ebx, [K(nbb)]
  jb .c
  clc
  ret
.bb:                                              ; r9 = block ebx, rdx = its context
  mov r8d, ebx
  BBP r9, r8
  mov eax, [r9 + ko_bb.w]
  shr eax, KO_KCX
  imul eax, eax, ko_cx_size
  lea rdx, [ko_cxs]
  add rdx, rax
  ret

; ── order, loops, what is live ──────────────────────────────────────────────────────────────────
; ko_order: ko_ord = the blocks from the entry in reverse postorder, what follows a branch not taken right
; after it; hdr where a way back leads, npred.  Clobbers all but rbp, r12-r14.
ko_order:
  mov ecx, [K(nbb)]
  mov rdx, [ko_b_ptr]
.c:
  mov word [rdx + ko_bb.seen], 0                  ; (hdr too)
  mov byte [rdx + ko_bb.has], 0
  and dword [rdx + ko_bb.npred], 0
  and dword [rdx + ko_bb.nfwd], 0
  or dword [rdx + ko_bb.ord], -1
  or dword [rdx + ko_bb.loop], -1
  and qword [rdx + ko_bb.code], 0
  and qword [rdx + ko_bb.late], 0
  add rdx, ko_bb_size
  dec ecx
  jnz .c
  mov eax, [K(b0)]
  lea rbx, [ko_stk]                               ; pairs: a block, the ways looked at
  xor esi, esi                                    ; how many
  mov edi, KO_MAXB                                ; ko_ord, filled from its end
  call .push
.top:
  test esi, esi
  jz .done
  mov eax, [rbx + rsi*8 - 8]
  mov ecx, [rbx + rsi*8 - 4]
  inc dword [rbx + rsi*8 - 4]
  mov r8d, eax
  BBP r9, r8
  cmp ecx, 1
  ja .post
  mov eax, [r9 + ko_bb.s1]
  je .way
  mov eax, [r9 + ko_bb.s0]
.way:
  cmp eax, KO_MAXB                                ; (-1: none; a way out)
  jae .top
  call .push
  jmp .top
.post:
  mov byte [r9 + ko_bb.seen], 2
  dec edi
  lea rdx, [ko_ord]
  mov [rdx + rdi*4], eax
  dec esi
  jmp .top
.push:                                            ; a way to block eax
  mov r8d, eax
  BBP r9, r8
  inc dword [r9 + ko_bb.npred]
  cmp byte [r9 + ko_bb.seen], 1
  ja .p2
  jb .p0
  mov byte [r9 + ko_bb.hdr], 1                    ; (on the way here: back)
  ret
.p2:
  inc dword [r9 + ko_bb.nfwd]
  ret
.p0:
  inc dword [r9 + ko_bb.nfwd]
  mov byte [r9 + ko_bb.seen], 1
  mov [rbx + rsi*8], eax
  mov dword [rbx + rsi*8 + 4], 0
  inc esi
  ret
.done:
  xor ecx, ecx
  lea rdx, [ko_ord]
.m:
  cmp edi, KO_MAXB
  jae .ord
  mov eax, [rdx + rdi*4]
  mov [rdx + rcx*4], eax
  mov r8d, eax
  BBP r9, r8
  mov [r9 + ko_bb.ord], ecx
  inc ecx
  inc edi
  jmp .m
.ord:
  mov [K(nord)], ecx
  ret

; ko_loops: for each header the blocks of its loop (ko_lb), for each block the loops around it (ko_dep) and
; the innermost one's header (ko_bb.loop); then how often each loop uses each register (ko_lc).
; Clobbers all but rbp, r12-r14.
ko_loops:
  lea rdi, [ko_dep]
  xor eax, eax
  mov ecx, KO_MAXB / 8
  rep stosq
  mov byte [K(nloops)], 0
  xor ebx, ebx                                    ; the headers in order: an outer one first
.h:
  lea rdx, [ko_ord]
  mov eax, [rdx + rbx*4]
  mov r15d, eax
  mov r8d, eax
  BBP r9, r8
  cmp byte [r9 + ko_bb.hdr], 0
  je .hn
  inc byte [K(nloops)]
  mov eax, r15d
  imul eax, eax, KO_MAXB
  mov rsi, [ko_lb_ptr]
  add rsi, rax                                    ; rsi = its row
  mov rdi, rsi
  xor eax, eax
  mov ecx, KO_MAXB / 8
  rep stosq
  mov byte [rsi + r15], 1
.again:                                           ; a block at or after it in the order with a way to one
  xor r10d, r10d                                  ; that is in it, or back to it
  mov r11d, [K(nord)]
.x:
  dec r11d
  cmp r11d, ebx
  jl .xd
  lea rdx, [ko_ord]
  mov ecx, [rdx + r11*4]
  cmp byte [rsi + rcx], 0
  jne .x
  mov r8d, ecx
  BBP r9, r8
  mov eax, [r9 + ko_bb.s0]
  cmp eax, KO_MAXB
  jae .x1
  cmp byte [rsi + rax], 0
  jne .in
.x1:
  mov eax, [r9 + ko_bb.s1]
  cmp eax, KO_MAXB
  jae .x
  cmp byte [rsi + rax], 0
  je .x
.in:
  mov byte [rsi + rcx], 1
  mov r10d, 1
  jmp .x
.xd:
  test r10d, r10d
  jnz .again
  ; A way into the loop past its head (from a block before the head, which is none of its blocks): what the first
  ; way to the head knows, the way back needn't: as with two ways to the head.  (2026-12-25: SPEC's crafty)
  mov r11d, ebx
.e:
  dec r11d
  js .ed
  lea rdx, [ko_ord]
  mov r8d, [rdx + r11*4]
  BBP r9, r8
  mov eax, [r9 + ko_bb.s0]
  call .past
  mov eax, [r9 + ko_bb.s1]
  call .past
  jmp .e
.past:
  cmp eax, KO_MAXB
  jae .pn
  cmp eax, r15d
  je .pn
  cmp byte [rsi + rax], 0
  je .pn
  mov r8d, r15d
  BBP rdx, r8
  mov dword [rdx + ko_bb.nfwd], 2
.pn:
  ret
.ed:
  xor ecx, ecx
.d:
  cmp byte [rsi + rcx], 0
  je .dn
  lea rdx, [ko_dep]
  inc byte [rdx + rcx]
  mov r8d, ecx
  BBP r9, r8
  mov [r9 + ko_bb.loop], r15d                     ; (the last one that has it: the innermost)
.dn:
  inc ecx
  cmp ecx, [K(nbb)]
  jb .d
.hn:
  inc ebx
  cmp ebx, [K(nord)]
  jb .h
  ; the counts
  xor ebx, ebx
.lc:
  lea rdx, [ko_ord]
  mov eax, [rdx + rbx*4]
  mov r15d, eax
  mov r8d, eax
  BBP r9, r8
  cmp byte [r9 + ko_bb.hdr], 0
  je .lcn
  imul eax, eax, KO_MAXB
  mov rsi, [ko_lb_ptr]
  add rsi, rax
  mov eax, r15d
  shl eax, 7
  mov rdi, [ko_lc_ptr]
  add rdi, rax
  lea rdx, [ko_dep]
  movzx r10d, byte [rdx + r15]
  call ko_count
.lcn:
  inc ebx
  cmp ebx, [K(nord)]
  jb .lc
  xor esi, esi                                    ; the region's: every block
  mov rdi, [ko_lc_ptr]
  lea rdi, [rdi + KO_MAXB * 128]
  xor r10d, r10d
  ; and on in ko_count

; ko_count: 128 counts at rdi of what the blocks marked at rsi (0: every one) use, those of loops deeper than
; r10d for more.  Clobbers rax, rcx, rdx, r8, r9, r11.
ko_count:
  push rbx
  push r15
  push rdi
  xor eax, eax
  mov ecx, 128 / 8
  rep stosq
  pop rdi
  xor ebx, ebx
.b:
  test rsi, rsi
  jz .in
  cmp byte [rsi + rbx], 0
  je .bn
.in:
  lea rdx, [ko_dep]
  movzx ecx, byte [rdx + rbx]
  sub ecx, r10d
  cmp ecx, 2
  jbe .w
  mov ecx, 2
.w:
  add ecx, ecx
  mov r11d, 1
  shl r11d, cl                                    ; 1, 4, 16: the weight
  mov r8d, ebx
  BBP r9, r8
  cmp dword [r9 + ko_bb.ord], -1
  je .bn
  mov r8d, [r9 + ko_bb.n]
  mov eax, [r9 + ko_bb.first]
  shl eax, 6
  mov r15, [ko_i_ptr]
  add r15, rax
.i:
  dec r8d
  js .bn
  mov rdx, [r15 + ko_ins.use]
  xor r9d, r9d
  cmp byte [r15 + ko_ins.cls], KU_JAL             ; ($ra of a call or a return: in memory will do)
  jb .in2
  btr rdx, 31
.in2:
  call .bits
  mov rdx, [r15 + ko_ins.def]
  cmp byte [r15 + ko_ins.cls], KU_JAL
  jb .in3
  btr rdx, 31
.in3:
  call .bits
  mov r9d, 64
  mov rdx, [r15 + ko_ins.fuse]
  mov rax, rdx
  shr rax, 32
  or edx, eax
  call .bits
  mov rdx, [r15 + ko_ins.fdef]
  mov rax, rdx
  shr rax, 32
  or edx, eax
  call .bits
  movzx eax, byte [r15 + ko_ins.op]
  lea rdx, [ko_fl]
  test dword [rdx + rax*4], OF_MEM
  jz .in1
  movzx eax, byte [r15 + ko_ins.rec + 1]
  and eax, 31
  add eax, 96
  call .add
.in1:
  add r15, ko_ins_size
  jmp .i
.bn:
  inc ebx
  cmp ebx, [K(nbb)]
  jb .b
  pop r15
  pop rbx
  ret
.bits:
  tzcnt rax, rdx
  jc .bout
  blsr rdx, rdx
  add eax, r9d
  call .add
  jmp .bits
.add:
  movzx ecx, byte [rdi + rax]
  add ecx, r11d
  cmp ecx, 250
  jbe .a1
  mov ecx, 250
.a1:
  mov [rdi + rax], cl
.bout:
  ret

; ko_flow: what is live at each block's ends (in, out, fin, fout), then after each instruction.
; Clobbers all but rbp, r12-r14.
ko_flow:
  xor ebx, ebx
.b:                                               ; each block's use and def
  mov r8d, ebx
  BBP r9, r8
  cmp dword [ko_old], 0                           ; (testing: a handler goes on behind a jump whose slot took an
  je .new                                         ; exception, where the region has no way to)
  movzx eax, byte [r9 + ko_bb.term]
  cmp eax, KT_LIKELY
  jbe .new
  mov eax, [r9 + ko_bb.first]
  add eax, [r9 + ko_bb.n]
  dec eax
  shl eax, 6
  mov r15, [ko_i_ptr]
  add r15, rax
  mov rax, KV_ALL
  or [r15 + ko_ins.use], rax
  or qword [r15 + ko_ins.fuse], -1
.new:
  xor eax, eax                                    ; use, def, fuse, fdef
  xor ecx, ecx
  xor edx, edx
  xor esi, esi
  mov r8d, [r9 + ko_bb.n]
  mov edi, [r9 + ko_bb.first]
  shl edi, 6
  mov r15, [ko_i_ptr]
  add r15, rdi
.i:
  dec r8d
  js .bd
  mov r10, [r15 + ko_ins.use]
  mov r11d, [r15 + ko_ins.br]                     ; a slot: what its branch reads too, as the interpreter starts
  cmp r11d, -1                                    ; there if the slot's access can't be made (a likely
  je .own                                         ; branch's slot is a block of its own; 2026-12-25)
  shl r11d, 6
  mov rdi, [ko_i_ptr]
  or r10, [rdi + r11 + ko_ins.use]
.own:
  andn r10, rcx, r10
  or rax, r10
  or rcx, [r15 + ko_ins.def]
  andn r10, rsi, [r15 + ko_ins.fuse]
  or rdx, r10
  or rsi, [r15 + ko_ins.fdef]
  add r15, ko_ins_size
  jmp .i
.bd:
  mov [r9 + ko_bb.use], rax
  mov [r9 + ko_bb.def], rcx
  mov [r9 + ko_bb.fuse], rdx
  mov [r9 + ko_bb.fdef], rsi
  xor eax, eax
  mov [r9 + ko_bb.in], rax
  mov [r9 + ko_bb.fin], rax
  inc ebx
  cmp ebx, [K(nbb)]
  jb .b
.again:
  xor esi, esi                                    ; (1: something changed)
  mov ebx, [K(nord)]
.o:
  dec ebx
  js .od
  lea rdx, [ko_ord]
  mov r8d, [rdx + rbx*4]
  BBP r9, r8
  xor r10d, r10d
  xor r11d, r11d
  movzx eax, byte [r9 + ko_bb.term]
  mov ecx, 1 << KT_JAL | 1 << KT_JALR | 1 << KT_JR | 1 << KT_JX | 1 << KT_RET | 1 << KT_ICALL
  bt ecx, eax
  jc .all                                         ; (a call, a jump out; one that may be)
  mov eax, [r9 + ko_bb.s0]
  call .way
  mov eax, [r9 + ko_bb.s1]
  call .way
  jmp .set
.all:
  mov eax, KO_OUT
  call .way
.set:
  cmp byte [K(exact)], 0
  je .set1
  mov r10, KV_ALL
  or r11, -1
.set1:
  mov [r9 + ko_bb.out], r10
  mov [r9 + ko_bb.fout], r11
  mov rcx, [r9 + ko_bb.def]
  andn r10, rcx, r10
  or r10, [r9 + ko_bb.use]
  mov rcx, [r9 + ko_bb.fdef]
  andn r11, rcx, r11
  or r11, [r9 + ko_bb.fuse]
  cmp byte [K(exact)], 0
  je .set2
  mov r10, KV_ALL
  or r11, -1
.set2:
  cmp r10, [r9 + ko_bb.in]
  jne .ch
  cmp r11, [r9 + ko_bb.fin]
  je .o
.ch:
  mov [r9 + ko_bb.in], r10
  mov [r9 + ko_bb.fin], r11
  mov esi, 1
  jmp .o
.od:
  test esi, esi
  jnz .again
  ; into a likely branch's slot, a block of its own, goes what either way needs: when the slot's access takes
  ; an exception, the branch hasn't been decided yet (a signal handler may even go on behind it; 2026-12-25)
  xor ebx, ebx
.l:
  mov r8d, ebx
  BBP r9, r8
  cmp byte [r9 + ko_bb.term], KT_LIKELY
  jne .ln
  mov eax, [r9 + ko_bb.s0]
  cmp eax, KO_MAXB
  jae .ln
  BBP rcx, rax
  mov rax, [r9 + ko_bb.out]
  or [rcx + ko_bb.in], rax
  mov rax, [r9 + ko_bb.fout]
  or [rcx + ko_bb.fin], rax
.ln:
  inc ebx
  cmp ebx, [K(nbb)]
  jb .l
  ; the instructions
  xor ebx, ebx
.p:
  mov r8d, ebx
  BBP r9, r8
  mov rax, [r9 + ko_bb.out]
  mov rdx, [r9 + ko_bb.fout]
  mov r8d, [r9 + ko_bb.n]
  mov ecx, [r9 + ko_bb.first]
  lea ecx, [rcx + r8 - 1]
  shl ecx, 6
  mov r15, [ko_i_ptr]
  add r15, rcx
.q:
  dec r8d
  js .pn
  mov ecx, [r15 + ko_ins.br]                      ; a branch is decided after its slot: what it reads
  cmp ecx, -1                                     ; lives on till then
  je .q1
  shl ecx, 6
  mov r10, [ko_i_ptr]
  or rax, [r10 + rcx + ko_ins.use]
.q1:
  mov [r15 + ko_ins.live], rax
  mov [r15 + ko_ins.flive], rdx
  cmp byte [K(exact)], 0
  jne .q2
  mov r10, [r15 + ko_ins.def]
  andn rax, r10, rax
  or rax, [r15 + ko_ins.use]
  mov r10, [r15 + ko_ins.fdef]
  andn rdx, r10, rdx
  or rdx, [r15 + ko_ins.fuse]
.q2:
  sub r15, ko_ins_size
  jmp .q
.pn:
  inc ebx
  cmp ebx, [K(nbb)]
  jb .p
  ret
.way:                                             ; what the way eax needs, into r10, r11
  cmp eax, -1
  je .wr
  cmp eax, KO_MAXB
  jb .wb
  mov rax, KV_ALL
  or r10, rax
  or r11, -1
  ret
.wb:
  BBP rcx, rax
  or r10, [rcx + ko_bb.in]
  or r11, [rcx + ko_bb.fin]
.wr:
  ret

; ── what leaves a region in the middle ──────────────────────────────────────────────────────────
; A stub is in the cold part.  The jumps to it are listed first (ko_jto), then it is written, with the
; state as it is then: an instruction asks for all its registers, checks, and only then changes anything.

; ko_jto: a jcc (cl) whose stub comes later.  Clobbers rax, rdx.
ko_jto:
  call x_jcc
ko_jlist:                                         ; (the rel32 at rax)
  mov edx, [K(nj)]
  cmp edx, KO_NJ
  jae .full
  mov [K(j) + rdx*8], rax
  inc dword [K(nj)]
  ret
.full:                                            ; (no instruction has so many: no region, if one had)
  mov byte [K(fail)], 1
  ret
%macro JTO 1                                      ; jcc to the instruction's stub
  mov cl, CC_%1
  call ko_jto
%endmacro
; ko_jhere: the jumps listed come here.  Clobbers rax, rcx, rdx.
ko_jhere:
  mov ecx, [K(nj)]
  mov dword [K(nj)], 0
.l:
  dec ecx
  js .out
  mov rax, [K(j) + rcx*8]
  call x_bind
  jmp .l
.out:
  ret

; ko_exitstub: the jumps listed leave the instruction to the interpreter.  ko_exitcode: ... from here on,
; all state being in memory already.  Clobber rax, rcx, rdx, r8-r11.
ko_exitstub:
  call ko_cold
  call ko_jhere
  call ko_wball
  call ko_contract
  call ko_exitcode
  jmp ko_hotp
ko_exitcode:
  mov edx, H_KOEXIT
                                                  ; (through ko_entry's K(tail): r12 with the word's
                                                  ; R4K_PG_SITE, ko_exit)
ko_leave:                                         ; (through helper edx: r13 = the pc, r12 its record)
  push rdx
  mov r8d, [K(lp)]
  call ko_addnow
  call ko_vexit
  mov r8d, [K(lw)]                                ; add r13, the word's offset
  shl r8d, 2
  jz .rec
  xor ecx, ecx
  mov edx, 13
  mov eax, XW
  call x_ri
.rec:
  mov eax, [K(curp)]                              ; mov r12, its record
  mov rcx, [K(prec) + rax*8]
  mov eax, [K(lw)]
  movzx edx, byte [rcx + rax - R4K_PG_REC + R4K_PG_SITE]
  lea rax, [rcx + rax*8]
  cmp dword [rsp], H_KOEXIT
  jne .lev
  or rax, rdx
.lev:
  mov ecx, 12
  call x_movq
  pop rdx
  cmp edx, H_KOEXIT
  jne .help
  call x_jmp
  mov rdx, [K(tail)]
  jmp x_to
.help:
  mov ecx, 1
  jmp x_help
; ko_addnow: add r15, r8d (nothing for 0).  Clobbers rax, rcx, rdx, r8, r10, r11.
ko_addnow:
  test r8d, r8d
  jz .out
  xor ecx, ecx
  mov edx, 15
  mov eax, XW
  jmp x_ri
.out:
  ret

; ko_missstub: the jumps listed are a check (ko_look's) that found no translation, or not what it was to
; find.  K(retry): the check.  The stub asks ko_miss, and the check runs again, or the instruction is left to
; the interpreter.  In a delay slot ko_miss is told so (rbx): a refill it answers itself leaves Cause.BD and
; EPC as the machine does; the interpreter starts at the branch.
; Clobbers rax, rcx, rdx, r8-r11.
ko_missstub:
  call ko_cold
  call ko_cross
  call ko_missbody
  jmp ko_hotp
; ko_cross: the check just made (ko_look's) may have failed only because what it covers goes on in the next
; 4 KiB: with both pages in the translation cache and the same host addend - they are parts of one larger page,
; most often - it goes on as if it had passed.  First in its stub: the key is still in K(v), the last unit's
; slot in ecx.  (One of 64 checks of 64 bytes spans two pages, and each cost an exit from the region: 110 M
; exits in the 26 programs of SPEC CPU2000, 2026-12-25.)  Clobbers rax, rcx, rdx, r8-r11.
ko_cross:
  mov eax, [K(rhi)]
  sub eax, [K(rlo)]
  mov ecx, [K(rm)]
  inc ecx
  cmp eax, ecx                                    ; (one unit: it is in one page)
  jbe .out
  call ko_jhere
  and dword [K(nj)], 0
  ERI 0, [K(v)], 4096, XW                         ; the last unit's page: in its slot?
  call .cmp
  ERI 5, HCX, 1 << R4K_DTLB_SHIFT, 0              ; the first's, in the slot before it?
  mov eax, 0xE181                                 ; (and ecx, the slots' bits)
  stosw
  ED (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
  ERI 5, [K(v)], 4096, XW
  call .cmp
  mov eax, 16                                     ; the same addend?
  call ko_tdisp
  mov ecx, [K(v)]
  mov r9d, HCX
  mov eax, XMOV | XW
  call x_rmx
  ERI 0, HCX, 1 << R4K_DTLB_SHIFT, 0
  mov eax, 0xE181
  stosw
  ED (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
  mov eax, 16
  call ko_tdisp
  mov ecx, [K(v)]
  mov r9d, HCX
  mov eax, XCMP | XW
  call x_rmx
  JTO ne
  call x_jmp
  mov rdx, [K(after)]
  call x_to
.out:
  ret
.cmp:
  xor eax, eax
  cmp dword [K(rst)], 0
  je .load
  mov eax, 24
.load:
  call ko_tdisp
  mov ecx, [K(v)]
  mov r9d, HCX
  mov eax, XCMP | XW
  call x_rmx
  JTO ne
  ret
ko_missbody:                                      ; (in the cold part already)
  call ko_jhere
  call ko_wball
  ; the instruction's own access, whatever else the check covers: the miss may be an exception, which has its
  ; address in BadVAddr (2026-12-25).  If the check fails again after that, ko_miss gives up.
  mov edx, [K(p)]                                 ; r8 = its address, as the guest has it
  cmp dword [K(own)], 0
  je .whole
  ERM XLEA_ | XW, 8, [K(p)], [K(own)]
  mov edx, 8
.whole:
  mov ecx, [K(bvr)]
  cmp ecx, KV_N
  jae .canon
  test byte [K(vfl) + rcx], KF_CANON
  jnz .canon
  ERR XMOVSXD, 8, edx
  jmp .addr
.canon:
  cmp edx, 8
  je .addr
  ERR XMOV | XW, 8, edx
.addr:
  call ko_contract
  mov r8d, [K(sz)]                                ; edx = a store? | the bits that misalign it << 8
  dec r8d
  shl r8d, 8
  or r8d, [K(st)]
  mov ecx, HDX
  call x_movi
  xor r8d, r8d
  cmp dword [r15 + ko_ins.br], -1
  je .slot
  mov r8d, 1
.slot:
  push r8
  add r8d, [K(lw)]
  shl r8d, 2
  mov ecx, 9
  call x_movi
  mov r8, [rsp]
  add r8d, [K(lp)]
  mov ecx, 10
  call x_movi
  cmp dword [rsp], 0
  je .bd
  EB 0xFF                                         ; inc ebx: R4K_DS_SLOT
  EB 0xC3
.bd:
  mov r8d, [K(xn)]
  mov ecx, HAX
  call x_movi
  xor ecx, ecx
  mov edx, H_KOMISS
  call x_help
  call ko_vmiss
  pop r8
  test r8d, r8d
  jz .nobd
  EB 0xFF                                         ; dec ebx (CF stays)
  EB 0xCB
.nobd:
  mov cl, CC_b
  call x_jcc
  push rax
  xor eax, eax
  mov rdx, [K(pchk)]
  test rdx, rdx
  jz .one
  cmp byte [K(user)], 0                           ; (what a refill has replaced stays right: r4kmmu.asm "Late
  je .check                                       ; slots")
  cmp byte [C(tlb_late)], 0
  jne .one
.check:
  EB 0xE8                                         ; call it
  sub rdx, rdi
  lea eax, [rdx - 4]
  stosd
  mov cl, CC_b
  call x_jcc
.one:
  push rax
  call ko_reload
  call x_jmp
  mov rdx, [K(retry)]
  call x_to
  pop rax
  test rax, rax
  jz .bind
  call x_bind
.bind:
  pop rax
  call x_bind
  jmp ko_exitcode

; ── loads and stores ────────────────────────────────────────────────────────────────────────────
; A check makes sure that some bytes at a base are in one page which the translation cache has, and gives
; its host addend; it covers what the rest of the block will access through that base too (ko_range).  The
; addend stays in a register for those (a group), which are one host instruction each then.  A group whose
; page is known (minus its address: KV_GDL) checks a new address with a lea and a compare; only where that
; fails does it look the translation up again.

; the operations' bytes: 0: not for a group
section .kol rdata align=8
ko_szl:
  dw R4K_OP_LB, 1, R4K_OP_LBU, 1, R4K_OP_LH, 2, R4K_OP_LHU, 2, R4K_OP_LW, 4, R4K_OP_LWU, 4, R4K_OP_LD, 8
  dw R4K_OP_SB, 1, R4K_OP_SH, 2, R4K_OP_SW, 4, R4K_OP_SD, 8
  dw R4K_OP_LWC1, 4, R4K_OP_LDC1, 8, R4K_OP_SWC1, 4, R4K_OP_SDC1, 8
  dw 0xffff
section .bss
ko_sz:       resb 256
section .text

; ko_range: what a check for the access K(bdisp), K(sz), K(st) of base K(bvr) is to cover: this one and those
; behind it in the block through the same value of the base, or that plus a constant, while they are all
; within KO_SPAN bytes.  Clobbers rax, rcx, rdx, r8-r11.
KO_SPAN      equ 64
KO_SPANSP    equ 512                              ; (through $sp: a frame)
ko_range:
  push rbx
  push rsi
  mov eax, [K(bdisp)]
  mov [K(rlo)], eax
  mov [K(rma)], eax
  mov [K(own)], eax
  mov ecx, [K(sz)]
  add eax, ecx
  mov [K(rhi)], eax
  dec ecx
  mov [K(rm)], ecx
  mov eax, [K(st)]
  mov [K(rst)], eax
  xor esi, esi                                    ; what was added to the base since
  mov [K(rn)], esi
  mov ecx, [K(bvr)]
  cmp ecx, 32
  jae .done
  mov rax, [r15 + ko_ins.def]                     ; (a load into its own base)
  bt rax, rcx
  jc .done
  mov eax, [K(curp)]
  mov rcx, [K(prec) + rax*8]
  mov eax, [K(lw)]
  cmp byte [rcx + rax - R4K_PG_REC + R4K_PG_SITE], 0
  jne .done
  mov ebx, [K(ci)]
.n:
  inc ebx
  cmp ebx, [K(cend)]
  jge .done
  mov r11d, ebx
  shl r11d, 6
  mov rax, [ko_i_ptr]
  add r11, rax                                    ; the instruction
  mov ecx, [K(bvr)]
  movzx eax, byte [r11 + ko_ins.op]
  lea rdx, [ko_sz]
  movzx r8d, byte [rdx + rax]                     ; its bytes
  test r8d, r8d
  jz .def
  cmp [r11 + ko_ins.rec + 1], cl
  jne .def
  mov r9d, [r11 + ko_ins.rec + 4]
  add r9d, esi                                    ; ... at
  dec r8d
  mov eax, [K(rma)]
  sub eax, r9d
  cmp r8d, [K(rm)]
  ja .larger
  test eax, r8d                                   ; (misaligned, if those before it aren't)
  jnz .def
  jmp .al
.larger:
  test eax, [K(rm)]
  jnz .def
.al:
  mov eax, [K(rlo)]
  cmp r9d, eax
  cmovl eax, r9d
  mov edx, [K(rhi)]
  lea r10d, [r9 + r8 + 1]
  cmp r10d, edx
  cmovg edx, r10d
  mov r10d, edx
  sub r10d, eax
  cmp ecx, 29
  je .sp
  cmp r10d, KO_SPAN
  jmp .sp1
.sp:
  cmp r10d, KO_SPANSP
.sp1:
  ja .def
  mov [K(rlo)], eax
  mov [K(rhi)], edx
  cmp r8d, [K(rm)]
  jbe .st
  mov [K(rm)], r8d
  mov [K(rma)], r9d
.st:
  inc dword [K(rn)]
  movzx eax, byte [r11 + ko_ins.op]
  lea rdx, [ko_fl]
  test dword [rdx + rax*4], OF_ST
  jz .def
  mov dword [K(rst)], 1
.def:
  mov rax, [r11 + ko_ins.def]
  bt rax, rcx
  jnc .n
  cmp byte [r11 + ko_ins.op], R4K_OP_ADDIU        ; the base changes: by a constant?
  je .inc
  cmp byte [r11 + ko_ins.op], R4K_OP_DADDIU
  jne .done
.inc:
  cmp [r11 + ko_ins.rec + 1], cl
  jne .done
  add esi, [r11 + ko_ins.rec + 4]
  jmp .n
.done:
  mov eax, [K(rlo)]                               ; down to where its first byte says whether all are
  sub eax, [K(rma)]                               ; aligned
  and eax, [K(rm)]
  sub [K(rlo)], eax
  pop rsi
  pop rbx
  ret

; ko_tdisp: edx, r8d = the base and displacement of field eax of the translation cache slot whose offset is
; in rcx.  Clobbers nothing else.
ko_tdisp:
  mov edx, 11
  mov r8d, eax
  bt dword [K(amask)], 11
  jnc .out
  mov edx, HBP
  lea r8d, [rax + r4k_t.dtlb]
.out:
  ret

; ko_look: code that looks the translation of [p + rlo, p + rhi) up, p = the base in K(p): K(gh) = the page's
; host addend, K(gd), if wanted, = minus its address.  Not found: the jump for ko_missstub.  It uses rax and
; rcx, or, for a base in rax, rdx and rcx.
; One compare does it all: the key is the first byte's page's, with the bits that would misalign it left in,
; the slot that of the last unit of rm + 1 bytes: a slot never has the key of the page before its own (of
; the page after it, it may: r4k.inc's posted window), and an aligned unit is inside one page.
; Clobbers rax, rcx, rdx, r8-r11.
ko_look:
  mov eax, [K(rhi)]                               ; the last unit, from the base
  sub eax, [K(rlo)]
  add eax, [K(rm)]
  mov ecx, [K(rm)]
  not ecx
  and eax, ecx
  add eax, ecx                                    ; (- (rm + 1))
  add eax, [K(rlo)]
  mov [K(v)], eax
  mov [K(retry)], rdi
  mov edx, [K(p)]
  and dword [K(tgt)], 0
  test eax, eax
  jz .slot
  cmp eax, [K(rlo)]
  je .one
  ERM XLEA_, HCX, [K(p)], [K(v)]
  mov eax, 0xE9C1                                 ; shr ecx, 12 - R4K_DTLB_SHIFT (the shorter one)
  stosw
  EB 12 - R4K_DTLB_SHIFT
  jmp .slots
.one:                                             ; (one unit, and the key's address is its own)
  mov ecx, HAX
  cmp edx, HAX
  jne .oner
  mov ecx, HDX
.oner:
  mov [K(tgt)], ecx
  inc dword [K(tgt)]
  push rcx
  mov r8d, eax
  mov eax, XLEA_ | XW
  call x_rm
  pop rdx
.slot:
  mov ecx, HCX                                    ; rorx ecx, it, 12 - R4K_DTLB_SHIFT
  xor r10d, r10d
  mov eax, XRORX
  call x_vrr
  EB 12 - R4K_DTLB_SHIFT
.slots:
  mov eax, 0xE181                                 ; and ecx, the slots' bits
  stosw
  ED (R4K_DTLB_N - 1) << R4K_DTLB_SHIFT
  xor eax, eax
  cmp dword [K(p)], HAX
  jne .kr
  mov eax, HDX
.kr:
  mov [K(v)], eax                                 ; (the key's register)
  cmp dword [K(tgt)], 0
  jne .key
  cmp dword [K(rlo)], 0
  jne .lea
  ERR XMOV | XW, [K(v)], [K(p)]
  jmp .key
.lea:
  ERM XLEA_ | XW, [K(v)], [K(p)], [K(rlo)]
.key:
  mov r8d, [K(rm)]                                ; and it, -4096 | rm
  or r8d, -4096
  mov ecx, 4
  mov edx, [K(v)]
  mov eax, XW
  call x_ri
  ERM XOR_ | XW, [K(v)], HBP, r4k_t.dprobe
  xor eax, eax
  cmp dword [K(rst)], 0
  je .load
  mov eax, 24                                     ; (the store key)
.load:
  call ko_tdisp
  mov ecx, [K(v)]
  mov r9d, HCX
  mov eax, XCMP | XW
  call x_rmx
  cmp dword [ko_chk], 0
  jne .never
  JTO ne
.done:
  mov [K(after)], rdi
  cmp dword [K(gd)], -1
  je .h
  ERM XLEA_ | XW, HDX, [K(p)], [K(rlo)]           ; minus the page: the first byte's offset - it
  ERR XMOV, HAX, HDX
  ERI 4, HAX, 4095, 0
  ERR XSUB | XW, HAX, HDX
  ERR XMOV | XW, [K(gd)], HAX
.h:
  mov eax, 16                                     ; the host addend
  call ko_tdisp
  mov ecx, [K(gh)]
  mov r9d, HCX
  mov eax, XMOV | XW
  jmp x_rmx
.never:
  call x_jmp
  call ko_jlist
  jmp .done
; ko_altest: test al, rm; not zero: the stub.
ko_altest:
  mov eax, [K(rm)]
  test eax, eax
  jz .out
  shl eax, 8
  or eax, 0xA8
  stosw
  JTO nz
.out:
  ret

; ko_addr: the access K(bvr) + K(bdisp), K(sz) bytes, K(st), K(lane) of instruction r15: code that checks it,
; if that is still to do -> its operand [K(a) + K(x) + K(ad)], registers that stay as they are till the
; instruction's end.  rdx is free then, and rax and rcx unless they are a or x.
; Clobbers rax, rcx, rdx, r8-r11.
ko_addr:
  push rbx
  push rsi
  and dword [K(nj)], 0
  mov dword [K(gh)], HCX
  or dword [K(gd)], -1
  mov ecx, [K(bvr)]
  call ko_needa
  mov [K(p)], eax
  mov ecx, [K(bvr)]
  test ecx, ecx
  jz .single
  xor ebx, ebx                                    ; a group through it, as it is now?
.g:
  cmp [K(gbase) + rbx], cl
  je .same
  inc ebx
  cmp ebx, KO_NG
  jb .g
  call ko_range
  cmp dword [K(rn)], 0
  je .probe
  call ko_gfree                                   ; the first of several: ebx = a group for them
  jmp .new
.same:
  call ko_gform
  cmp [K(gz) + rbx], al
  je .found
  call ko_range
  jmp .fresh
.single:
  call ko_range1
.probe:                                           ; for this one alone: the addend in rcx
  call ko_look
  call ko_missstub
  mov dword [K(x)], HCX
  mov eax, [K(bdisp)]
  mov ecx, [K(rma)]                               ; (what is known of the base: this check's)
  neg ecx
  mov edx, [K(rm)]
  jmp .lane

.found:
  mov eax, [K(bdisp)]                             ; what it was checked for?
  cmp eax, [K(glo) + rbx*4]
  jl .more
  mov edx, eax
  add edx, [K(sz)]
  cmp edx, [K(ghi) + rbx*4]
  jg .more
  mov ecx, [K(st)]
  cmp cl, [K(gst) + rbx]
  ja .more
  movzx ecx, byte [K(gmask) + rbx]
  mov edx, [K(sz)]
  dec edx
  cmp edx, ecx
  ja .more
  movzx ecx, byte [K(galn) + rbx]
  add ecx, eax
  test ecx, edx
  jnz .more
  lea ecx, [rbx + KV_GRP]
  call ko_need
  mov [K(x)], eax
  jmp .known
.more:
  call ko_range
  movzx eax, byte [K(gst) + rbx]
  cmp [K(rst)], eax
  ja .fresh0                                      ; (its page was never looked at for a store)
  cmp byte [K(vfl) + rbx + KV_GDL], 0
  je .fresh0
  ; its page is known: is it still in there?
  lea ecx, [rbx + KV_GDL]
  call ko_need
  mov [K(gd)], eax
  lea ecx, [rbx + KV_GRP]
  call ko_need
  mov [K(gh)], eax
  ERX XLEA_ | XW, HAX, [K(p)], [K(gd)], [K(rlo)]
  mov r8d, 4096
  sub r8d, [K(rhi)]
  add r8d, [K(rlo)]
  mov ecx, 7
  mov edx, HAX
  mov eax, XW
  call x_ri
  JTO a
  movzx eax, byte [K(gmask) + rbx]                ; (alignment: known, or looked at)
  cmp eax, [K(rm)]
  jb .al
  movzx eax, byte [K(galn) + rbx]
  add eax, [K(rma)]
  test eax, [K(rm)]
  jz .alok
.al:
  call ko_altest
.alok:
  mov [K(back)], rdi
  movzx eax, byte [K(gst) + rbx]                  ; (the page for all that uses it)
  or [K(rst)], eax
  call ko_cold
  call ko_jhere
  call ko_look
  call x_jmp
  mov rdx, [K(back)]
  call x_to
  call ko_missbody
  call ko_hotp
  or byte [K(vfl) + rbx + KV_GDL], KF_DIRTY
  or byte [K(vfl) + rbx + KV_GRP], KF_DIRTY
  jmp .checked
.fresh0:
  cmp dword [K(rn)], 0                            ; (for this one alone: the group stays as it is)
  je .probe
.fresh:
  mov r8d, ebx
  call ko_gend
.new:                                             ; group ebx, its page looked up
  lea ecx, [rbx + KV_GRP]
  call ko_allocv
  mov [K(gh)], eax
  call ko_look
  call ko_missstub
  mov ecx, [K(bvr)]
  mov [K(gbase) + rbx], cl
  mov al, [K(rst)]
  mov [K(gst) + rbx], al
  call ko_gform
  mov [K(gz) + rbx], al
  lea ecx, [rbx + KV_GRP]
  mov eax, [K(gh)]
  mov edx, KF_CANON
  call ko_bindg
.checked:
  mov eax, [K(rlo)]
  mov [K(glo) + rbx*4], eax
  mov eax, [K(rhi)]
  mov [K(ghi) + rbx*4], eax
  mov eax, [K(rm)]
  mov [K(gmask) + rbx], al
  mov ecx, [K(rma)]
  neg ecx
  and ecx, eax
  mov [K(galn) + rbx], cl
  mov eax, [K(gh)]
  mov [K(x)], eax
.known:
  mov eax, [K(bdisp)]
  movzx ecx, byte [K(galn) + rbx]
  movzx edx, byte [K(gmask) + rbx]
.lane:                                            ; eax = the displacement, ecx = the base's low bits as far
  mov r8d, [K(p)]                                 ; as edx's are known
  mov [K(a)], r8d
  mov [K(ad)], eax
  mov r9d, [K(lane)]
  test r9d, r9d
  jz .out
  cmp edx, 3
  jae .static
  mov r8d, eax                                    ; not known: in the code
  test eax, eax
  jnz .l1
  ERR XMOV | XW, HAX, [K(p)]
  jmp .l2
.l1:
  ERM XLEA_ | XW, HAX, [K(p)], r8d
.l2:
  ERI 6, HAX, [K(lane)], XW
  mov dword [K(a)], HAX
  mov dword [K(ad)], 0
  jmp .out
.static:
  add ecx, eax                                    ; (base + disp) mod 4, xored: the displacement moves by
  and ecx, 3                                      ; as much
  mov edx, ecx
  xor edx, r9d
  sub edx, ecx
  add [K(ad)], edx
.out:
  pop rsi
  pop rbx
  ret

; ko_gform: ecx = a base -> al = 1: its host register has 0 above the low 32 bits, whatever the guest's
; register has there (a group is for the form its base had).
ko_gform:
  mov al, [K(vfl) + rcx]
  and al, KF_ZEXT | KF_CANON
  cmp al, KF_ZEXT
  sete al
  ret

; ko_gfree: -> ebx = a group that nothing uses: a free one, or the one whose turn it is, ended.
; Clobbers rax, r8, r9.
ko_gfree:
  xor ebx, ebx
.f:
  cmp byte [K(gbase) + rbx], KV_NONE
  je .out
  inc ebx
  cmp ebx, KO_NG
  jb .f
  mov ebx, [K(gnext)]
  lea eax, [rbx + 1]
  cmp eax, KO_NG
  jb .t
  xor eax, eax
.t:
  mov [K(gnext)], eax
  mov r8d, ebx
  call ko_gend
.out:
  ret

; ko_ginc: virtual register ecx has r8d added: its groups' displacements move.  Clobbers rax, rdx, r9.
ko_ginc:
  xor edx, edx
.g:
  cmp [K(gbase) + rdx], cl
  jne .n
  sub [K(glo) + rdx*4], r8d
  sub [K(ghi) + rdx*4], r8d
  mov al, [K(galn) + rdx]
  add al, r8b
  and al, [K(gmask) + rdx]
  mov [K(galn) + rdx], al
.n:
  inc edx
  cmp edx, KO_NG
  jb .g
  ret

; ko_ea: the operands of access r15 (rs + imm) of ecx bytes, edx = 1: a store.
; Clobbers rax, r8.
ko_ea:
  mov [K(sz)], ecx
  mov [K(st)], edx
  xor eax, eax
  mov r8d, 3
  cmp ecx, 1
  cmove eax, r8d
  mov r8d, 2
  cmp ecx, 2
  cmove eax, r8d
  mov [K(lane)], eax
  movzx eax, byte [r15 + ko_ins.rec + 1]
  mov [K(bvr)], eax
  mov eax, [r15 + ko_ins.rec + 4]
  mov [K(bdisp)], eax
  ret

; ko_wmark: r4k_t.wrote, before the block's first store.  Clobbers rax, rcx, rdx, r8-r11.
ko_wmark:
  cmp byte [K(wmk)], 0
  jne .out
  mov byte [K(wmk)], 1
  ERM XO(0xC6, 0, 0), 0, HBP, r4k_t.wrote
  EB 1
.out:
  ret

; ko_op: eax = an operation on ecx = a register and the access's operand.  ko_opv: a VEX one (vvvv unused).
ko_op:
  mov edx, [K(a)]
  mov r9d, [K(x)]
  mov r8d, [K(ad)]
  jmp x_rmx
ko_opv:
  mov edx, [K(a)]
  mov r9d, [K(x)]
  mov r8d, [K(ad)]
  xor r10d, r10d
  jmp x_vrmx

; LB LBU LH LHU LW LWU LD (ebx = 0 .. 6)
kh_load:
  lea rax, [kh_lsz]
  movzx ecx, byte [rax + rbx]
  xor edx, edx
  call ko_ea
  call ko_addr
  call ko_wants
  jnc .out
  call ko_dst
  mov ecx, eax
  cmp ebx, 6
  je .ld
  lea rax, [kh_lop]
  mov eax, [rax + rbx*4]
  call ko_op
.fl:
  lea rax, [kh_lfl]
  movzx edx, byte [rax + rbx]
  jmp ko_bindd
.ld:                                              ; (the words are the other way round in RAM)
  mov eax, XRORX | XW
  call ko_opv
  EB 32
  jmp .fl
.out:
  ret
section .kol rdata align=8
kh_lop:      dd XMOVSX8, XMOVZX8, XMOVSX16, XMOVZX16, XMOVSXD, XMOV
kh_lsz:      db 1, 1, 2, 2, 4, 4, 8
kh_lfl:      db KF_X, KF_SMALL, KF_X, KF_SMALL, KF_X, KF_ZEXT | KF_CANON, KF_CANON
section .text

; SB SH SW SD (ebx = 0 .. 3)
kh_store:
  mov ecx, ebx
  mov eax, 1
  shl eax, cl
  mov ecx, eax
  mov edx, 1
  call ko_ea
  RT
  call ko_const
  jnc .reg
  mov esi, r8d                                    ; a constant: an immediate, but a doubleword whose
  cmp ebx, 3                                      ; halves differ
  jb .imm
  lea eax, [r8 + 1]
  cmp eax, 1
  jbe .imm
.reg:
  RT
  cmp ebx, 3
  je .r64
  call ko_need
  jmp .r
.r64:
  call ko_need64
.r:
  mov [K(t)], eax
  call ko_addr
  call ko_vstore
  call ko_wmark
  mov ecx, [K(t)]
  cmp ebx, 3
  je .sd
  lea rax, [kh_sop]
  mov eax, [rax + rbx*4]
  jmp ko_op
.sd:
  mov edx, ecx                                    ; rorx rdx, it, 32
  mov ecx, HDX
  xor r10d, r10d
  mov eax, XRORX | XW
  call x_vrr
  EB 32
  mov ecx, HDX
  mov eax, XMOVS | XW
  jmp ko_op
.imm:
  call ko_addr
  call ko_vstore
  call ko_wmark
  xor ecx, ecx
  lea rax, [kh_siop]
  mov eax, [rax + rbx*4]
  call ko_op
  mov eax, esi
  cmp ebx, 1
  jb .i8
  je .i16
  stosd
  ret
.i16:
  stosw
  ret
.i8:
  stosb
  ret
section .kol rdata align=8
kh_sop:      dd XMOVSB, XMOVSW, XMOVS
kh_siop:     dd XO(0xC6, 0, 0), XO(0xC7, 0, 1), XO(0xC7, 0, 0), XO(0xC7, 0, 0) | XW
section .text

; LWL LWR (ebx = 0, 1): W = the word there, k = the address's low two bits.  LWL: W << 8k over rt's lower 8k
; bits; LWR: W >> 8(3 - k) under the rest of rt.
kh_lwlr:
  mov ecx, 1
  xor edx, edx
  call ko_ea
  and dword [K(lane)], 0
  RT
  call ko_need
  mov [K(t)], eax
  call ko_one
  call ko_wants
  jnc .out
  call ko_dstf
  ; rax = the address, rcx = the host addend
  ERR XMOV | XW, HDX, HAX
  ERI 4, HDX, -4, XW
  ERX XMOV, HDX, HDX, HCX, 0                      ; edx = W
  ERR XMOV, HCX, HAX
  test ebx, ebx
  jz .k
  ERR XGRP3, 2, HCX                               ; (not: 3 - k)
.k:
  ERI 4, HCX, 3, 0
  ERR XSHI, 4, HCX
  EB 3
  test ebx, ebx
  jnz .r
  EVR XSHLX, HDX, HCX, HDX                        ; W << 8k
  EVR XBZHI, HAX, HCX, [K(t)]                     ; rt's lower 8k bits
  jmp .or
.r:
  EVR XSHRX, HDX, HCX, HDX                        ; W >> 8(3 - k)
  mov ecx, HAX                                    ; rt above them
  or r8d, -1
  mov al, 0xB8
  stosb
  mov eax, r8d
  stosd
  EVR XSHRX, HAX, HCX, HAX
  EVR XANDN, HAX, HAX, [K(t)]
.or:
  ERR XOR_, HAX, HDX
  ERR XMOV, [K(d)], HAX
  jmp ko_set32
.out:
  ret

; LDL LDR: the same of a doubleword (its halves the other way round in RAM).
kh_ldlr:
  mov ecx, 1
  xor edx, edx
  call ko_ea
  and dword [K(lane)], 0
  RT
  call ko_need64
  mov [K(t)], eax
  call ko_one
  call ko_wants
  jnc .out
  call ko_dstf
  ERR XMOV | XW, HDX, HAX
  ERI 4, HDX, -8, XW
  mov ecx, HDX                                    ; rorx rdx, [rdx + rcx], 32
  mov edx, HDX
  mov r9d, HCX
  xor r8d, r8d
  xor r10d, r10d
  mov eax, XRORX | XW
  call x_vrmx
  EB 32
  ERR XMOV, HCX, HAX
  test ebx, ebx
  jz .k
  ERR XGRP3, 2, HCX
.k:
  ERI 4, HCX, 7, 0
  ERR XSHI, 4, HCX
  EB 3
  test ebx, ebx
  jnz .r
  EVR XSHLX | XW, HDX, HCX, HDX
  EVR XBZHI | XW, HAX, HCX, [K(t)]
  jmp .or
.r:
  EVR XSHRX | XW, HDX, HCX, HDX
  mov ecx, HAX                                    ; rax = ~0 >> rcx
  or r8d, -1
  call x_movi
  EVR XSHRX | XW, HAX, HCX, HAX
  EVR XANDN | XW, HAX, HAX, [K(t)]
.or:
  ERR XOR_ | XW, HAX, HDX
  ERR XMOV | XW, [K(d)], HAX
  mov edx, KF_CANON
  jmp ko_bindd
.out:
  ret

; ko_wants: CF = 1: the instruction's dst is read later.  Clobbers rax, rcx.
ko_wants:
  RD
  cmp ecx, 32
  jae .no
  mov rax, [r15 + ko_ins.live]
  bt rax, rcx
  ret
.no:
  clc
  ret

; ko_one: a check for the access of ko_ea's by itself: rax = its address, rcx = the host addend.
ko_one:
  and dword [K(nj)], 0
  mov dword [K(gh)], HCX
  or dword [K(gd)], -1
  mov ecx, [K(bvr)]
  call ko_needa
  mov [K(p)], eax
  call ko_range1
  mov rax, rdi
  push rax
  ERM XLEA_ | XW, HAX, [K(p)], [K(bdisp)]
  mov dword [K(p)], HAX
  xor eax, eax
  mov [K(rlo)], eax
  mov [K(rma)], eax
  mov [K(own)], eax
  mov eax, [K(sz)]
  mov [K(rhi)], eax
  call ko_look
  pop rax
  mov [K(retry)], rax                             ; (a check that tries again adds them again)
  jmp ko_missstub
ko_range1:
  mov eax, [K(bdisp)]
  mov [K(rlo)], eax
  mov [K(rma)], eax
  mov [K(own)], eax
  mov ecx, [K(sz)]
  add eax, ecx
  mov [K(rhi)], eax
  dec ecx
  mov [K(rm)], ecx
  mov eax, [K(st)]
  mov [K(rst)], eax
  mov dword [K(rn)], 0
  ret

; ko_xaddr: an access of ecx bytes at rs + rt (edx = 1: a store): code that checks it -> its operand as
; ko_addr's.  Clobbers rax, rcx, rdx, r8-r11.
ko_xaddr:
  call ko_ea
  RT
  call ko_need64
  mov [K(u)], eax
  RS
  call ko_need64
  mov [K(s)], eax
  and dword [K(nj)], 0
  mov dword [K(gh)], HCX
  or dword [K(gd)], -1
  mov dword [K(bvr)], KV_NONE                     ; (the sum is an address as it is)
  and dword [K(bdisp)], 0
  call ko_range1
  mov dword [K(p)], HAX
  mov rax, rdi
  push rax                                        ; (a check that tries again adds them again)
  ERX XLEA_ | XW, HAX, [K(s)], [K(u)], 0
  call ko_look
  pop rax
  mov [K(retry)], rax
  call ko_missstub
  mov dword [K(a)], HAX
  mov dword [K(x)], HCX
  mov dword [K(ad)], 0
  ret

; ── arithmetic ──────────────────────────────────────────────────────────────────────────────────
; The routines of ko_list: r15 = the instruction, ebx = its argument there; they may use rax, rcx, rdx, rbx,
; rsi, r8-r11.  A 32-bit operation works on the low halves, which are right whatever form a register has.

; ko_is32: ecx = a virtual register -> ZF = 0: its value is a sign-extended 32-bit one.  Keeps the rest.
ko_is32:
  test byte [K(vfl) + rcx], KF_S32
  jnz .out
  push rax
  mov rax, [K(s32)]
  bt rax, rcx
  sbb eax, eax
  test eax, eax
  pop rax
.out:
  ret

; ko_gmove: edx = ecx + a constant is to come, another register: the groups through edx end; those through
; ecx, if nothing reads it after this, are edx's.  Clobbers rax, r8, r9.
ko_gmove:
  push rcx
  mov ecx, edx
  call ko_gkill
  pop rcx
  mov rax, [r15 + ko_ins.live]
  bt rax, rcx
  jc .out
  xor r8d, r8d
.g:
  cmp [K(gbase) + r8], cl
  jne .n
  mov [K(gbase) + r8], dl
.n:
  inc r8d
  cmp r8d, KO_NG
  jb .g
.out:
  ret

; ko_mv: dst = virtual register ecx, all 64 bits.  ko_mvto: virtual register edx = ecx.
ko_mv:
  movzx edx, byte [r15 + ko_ins.rec + 3]
ko_mvto:
  cmp ecx, edx
  je .out
  mov [K(v)], edx
  mov [K(u)], ecx
  call ko_const
  jnc .nc
  mov ecx, edx
  jmp ko_setcon
.nc:
  mov rax, [r15 + ko_ins.live]
  bt rax, rcx
  jc .copy
  movzx eax, byte [K(vloc) + rcx]
  cmp eax, 16
  jae .load
  call ko_gmove                                   ; nobody reads it after this: its host register is the
  mov ecx, [K(u)]                                 ; other's
  movzx eax, byte [K(vloc) + rcx]
  movzx edx, byte [K(vfl) + rcx]
  mov ecx, [K(v)]
  jmp ko_bindg
.load:
  mov ecx, edx                                    ; ... and it is in memory
  call ko_dstv
  mov ecx, [K(u)]
  mov r9d, KF_CANON
  call ko_load
  mov ecx, [K(u)]
  mov edx, KF_CANON
  call ko_is32
  jz .l1
  or edx, KF_S32
.l1:
  mov ecx, [K(v)]
  mov eax, [K(d)]
  jmp ko_bind
.copy:
  call ko_need
  mov [K(s)], eax
  mov ecx, [K(v)]
  call ko_dstv
  mov ecx, [K(u)]
  mov eax, XMOV | XW
  test byte [K(vfl) + rcx], KF_CANON
  jnz .c1
  mov eax, XMOV
.c1:
  mov ecx, [K(d)]
  mov edx, [K(s)]
  call x_rr
  mov ecx, [K(u)]
  movzx edx, byte [K(vfl) + rcx]
  and edx, ~KF_DIRTY
  mov ecx, [K(v)]
  mov eax, [K(d)]
  jmp ko_bind
.out:
  ret

; ko_sx32: dst = the low half of virtual register ecx, sign-extended.
ko_sx32:
  call ko_const                                   ; (a constant is one)
  jc ko_mv
  call ko_is32
  jnz ko_mv
  call ko_need
  mov [K(s)], eax
  call ko_dst
  ERR XMOV, [K(d)], [K(s)]
  jmp ko_set32

; ko_addc32: dst = virtual register ecx + esi, 32 bits.  ko_addc64: ... 64.
ko_addc32:
  test esi, esi
  jz ko_sx32
  and dword [K(cw)], 0
  jmp ko_addc
ko_addc64:
  test esi, esi
  jz ko_mv
  mov dword [K(cw)], XW
ko_addc:
  mov [K(u)], ecx
  call ko_const
  jnc .nc
  movsxd rax, r8d
  movsxd rdx, esi
  add rax, rdx
  movsxd r8, eax
  cmp dword [K(cw)], 0                            ; (a 64-bit sum that is no 32-bit number: in the code)
  je .con
  cmp r8, rax
  jne .nc
.con:
  RD
  jmp ko_setcon
.nc:
  mov ecx, [K(u)]
  cmp dword [K(cw)], 0
  jne .n64
  call ko_need
  jmp .have
.n64:
  call ko_need64
.have:
  mov [K(s)], eax
  RD
  cmp ecx, [K(u)]
  je .inc
  mov edx, ecx
  mov ecx, [K(u)]
  call ko_gmove
  call ko_dst
  cmp eax, [K(s)]
  je .add
  mov ecx, eax                                    ; lea d, [s + c]
  mov edx, [K(s)]
  mov r8d, esi
  mov eax, XLEA_
  or eax, [K(cw)]
  call x_rm
  jmp .bind
.inc:
  mov [K(d)], eax
.add:
  xor ecx, ecx
  mov edx, [K(d)]
  mov r8d, esi
  mov eax, [K(cw)]
  call x_ri
.bind:
  RD
  mov r8d, esi
  call ko_ginc
  mov edx, KF_Z
  cmp dword [K(cw)], 0
  je .b1
  mov edx, KF_CANON
.b1:
  RD
  mov eax, [K(d)]
  jmp ko_bindg

kh_addiu:
  RS
  mov esi, [r15 + ko_ins.rec + 4]
  jmp ko_addc32
kh_daddiu:
  RS
  mov esi, [r15 + ko_ins.rec + 4]
  jmp ko_addc64
kh_addu:
  and dword [K(cw)], 0
  RS
  call ko_const
  jnc .s
  mov esi, r8d
  RT
  jmp ko_addc32
.s:
  RT
  call ko_const
  jnc ko_add2
  mov esi, r8d
  RS
  jmp ko_addc32
kh_daddu:
  mov dword [K(cw)], XW
  RS
  call ko_const
  jnc .s
  mov esi, r8d
  RT
  jmp ko_addc64
.s:
  RT
  call ko_const
  jnc ko_add2
  mov esi, r8d
  RS
  jmp ko_addc64
ko_add2:                                          ; K(cw): the width
  call ko_need2
  call ko_dst
  mov edx, [K(t)]
  cmp eax, [K(s)]
  je .add
  mov edx, [K(s)]
  cmp eax, [K(t)]
  je .add
  mov ecx, eax                                    ; lea d, [s + t]
  mov r9d, [K(t)]
  xor r8d, r8d
  mov eax, XLEA_
  or eax, [K(cw)]
  call x_rmx
  jmp ko_setw
.add:
  mov ecx, eax
  mov eax, XADD_
  or eax, [K(cw)]
  call x_rr
ko_setw:                                          ; (the result, by K(cw))
  cmp dword [K(cw)], 0
  je ko_set32
  mov edx, KF_CANON
  jmp ko_bindd

; ko_need2: K(s), K(t) = rs, rt; K(cw) = XW: all 64 bits of them.
ko_need2:
  cmp dword [K(cw)], 0
  jne .w
  RS
  call ko_need
  mov [K(s)], eax
  RT
  call ko_need
  mov [K(t)], eax
  ret
.w:
  RS
  call ko_need64
  mov [K(s)], eax
  RT
  call ko_need64
  mov [K(t)], eax
  ret

kh_subu:
  and dword [K(cw)], 0
  jmp ko_sub2
kh_dsubu:
  mov dword [K(cw)], XW
ko_sub2:
  movzx eax, byte [r15 + ko_ins.rec + 1]
  cmp al, [r15 + ko_ins.rec + 2]
  jne .ne
  xor r8d, r8d                                    ; (rs - rs)
  RD
  jmp ko_setcon
.ne:
  RT
  call ko_const
  jnc .t
  cmp r8d, 0x80000000
  je .t
  mov esi, r8d
  neg esi
  RS
  cmp dword [K(cw)], 0
  je ko_addc32
  jmp ko_addc64
.t:
  RS
  call ko_const
  jnc .rr
  test r8d, r8d
  jnz .rr
  RT                                              ; 0 - rt
  cmp dword [K(cw)], 0
  jne .n64
  call ko_need
  jmp .neg
.n64:
  call ko_need64
.neg:
  mov [K(t)], eax
  call ko_dst
  cmp eax, [K(t)]
  je .neg1
  mov ecx, eax
  mov edx, [K(t)]
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
.neg1:
  mov ecx, 3
  mov edx, [K(d)]
  mov eax, XGRP3
  or eax, [K(cw)]
  call x_rr
  jmp ko_setw
.rr:
  call ko_need2
  call ko_dst
  cmp eax, [K(s)]
  je .sub
  cmp eax, [K(t)]
  je .rsub
  mov ecx, eax
  mov edx, [K(s)]
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
.sub:
  mov ecx, [K(d)]
  mov edx, [K(t)]
  mov eax, XSUB
  or eax, [K(cw)]
  call x_rr
  jmp ko_setw
.rsub:                                            ; d = s - d: -d + s
  mov ecx, 3
  mov edx, eax
  mov eax, XGRP3
  or eax, [K(cw)]
  call x_rr
  mov ecx, [K(d)]
  mov edx, [K(s)]
  mov eax, XADD_
  or eax, [K(cw)]
  call x_rr
  jmp ko_setw

; AND OR XOR NOR (ebx = 0 .. 3): two 32-bit values give one, so their low halves do.
kh_logic:
  RS
  call ko_const
  jnc .s
  mov esi, r8d
  RT
  call ko_const
  jnc .imm
  mov eax, esi                                    ; both known
  cmp ebx, 1
  jb .kand
  je .kor
  cmp ebx, 3
  je .knor
  xor r8d, eax
  jmp .kset
.kand:
  and r8d, eax
  jmp .kset
.kor:
  or r8d, eax
  jmp .kset
.knor:
  or r8d, eax
  not r8d
.kset:
  RD
  jmp ko_setcon
.s:
  RT
  call ko_const
  jnc .rr
  mov esi, r8d
  RS
.imm:                                             ; virtual register ecx with esi
  test esi, esi
  jnz .i1
  cmp ebx, 1
  je ko_mv
  cmp ebx, 2
  je ko_mv
  cmp ebx, 3
  je .i2
  xor r8d, r8d                                    ; (and 0)
  jmp .kset
.i1:
  cmp esi, -1
  jne .i2
  test ebx, ebx
  jz ko_mv
.i2:
  mov [K(u)], ecx
  call ko_need
  mov [K(s)], eax
  mov ecx, [K(u)]
  movzx eax, byte [K(vfl) + rcx]
  and eax, KF_S32 | KF_ZEXT | KF_CANON
  mov [K(v)], eax                                 ; what the result is
  xor edx, edx
  test al, KF_CANON
  jz .iw
  mov edx, XW
.iw:
  test ebx, ebx
  jnz .iw1
  test esi, esi
  js .iw1
  mov dword [K(v)], KF_SMALL                      ; (and with a number that isn't negative)
  xor edx, edx
.iw1:
  mov [K(cw)], edx
  cmp ebx, 3
  je .inz
  test esi, esi
  jns .iok
.inz:
  test dword [K(v)], KF_CANON                     ; (its upper half isn't 0 any more)
  jz .iok
  and dword [K(v)], ~KF_ZEXT
.iok:
  call ko_dst
  cmp eax, [K(s)]
  je .i3
  mov ecx, eax
  mov edx, [K(s)]
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
.i3:
  lea rax, [.ximm]
  movzx ecx, byte [rax + rbx]
  mov edx, [K(d)]
  mov r8d, esi
  mov eax, [K(cw)]
  test esi, esi
  jz .i4
  call x_ri
.i4:
  cmp ebx, 3
  jne .bind
.not:
  mov ecx, 2
  mov edx, [K(d)]
  mov eax, XGRP3
  or eax, [K(cw)]
  call x_rr
.bind:
  mov edx, [K(v)]
  jmp ko_bindd
.ximm: db 4, 1, 6, 1
.rr:
  movzx eax, byte [r15 + ko_ins.rec + 1]
  cmp al, [r15 + ko_ins.rec + 2]
  jne .r1
  RS                                              ; with itself
  cmp ebx, 1
  jbe ko_mv
  xor r8d, r8d
  cmp ebx, 2
  je .kset
  xor esi, esi
  jmp .i2
.r1:
  RS                                              ; the width: both in full, or both 32-bit ones
  call ko_need
  mov [K(s)], eax
  movzx esi, byte [K(vfl) + rcx]
  RT
  call ko_need
  mov [K(t)], eax
  movzx eax, byte [K(vfl) + rcx]
  mov edx, eax
  or edx, esi                                     ; either
  and eax, esi                                    ; both
  mov dword [K(cw)], XW
  test al, KF_CANON
  jnz .full
  and dword [K(cw)], 0
  mov dword [K(v)], KF_Z
  test al, KF_S32
  jnz .do
  mov dword [K(cw)], XW                           ; (one of each: the other extended)
  RS
  call ko_need64
  RT
  call ko_need64
  mov dword [K(v)], KF_CANON
  jmp .do
.full:
  mov ecx, eax
  and ecx, KF_S32 | KF_CANON
  cmp ebx, 3
  je .fv
  test ebx, ebx                                   ; (an upper half of 0)
  cmovz eax, edx
  and eax, KF_ZEXT
  or ecx, eax
.fv:
  mov [K(v)], ecx
.do:
  call ko_dst
  mov edx, [K(t)]
  cmp eax, [K(s)]
  je .op
  mov edx, [K(s)]
  cmp eax, [K(t)]
  je .op
  mov ecx, eax
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
  mov edx, [K(t)]
.op:
  lea rax, [.xrr]
  mov eax, [rax + rbx*4]
  or eax, [K(cw)]
  mov ecx, [K(d)]
  call x_rr
  cmp ebx, 3
  je .not
  jmp .bind
align 4
.xrr: dd XAND, XOR_, XXOR, XOR_

; ANDI
kh_andi:
  RS
  mov esi, [r15 + ko_ins.rec + 4]
  call ko_const
  jnc .r
  and r8d, esi
  RD
  jmp ko_setcon
.r:
  test esi, esi
  jz .zero
  call ko_need
  mov [K(s)], eax
  call ko_dst
  mov ecx, eax
  mov edx, [K(s)]
  mov eax, XMOVZX8 | XB_M
  cmp esi, 0xff
  je .zx
  mov eax, XMOVZX16
  cmp esi, 0xffff
  je .zx
  cmp ecx, edx
  je .and
  mov eax, XMOV
  call x_rr
.and:
  mov ecx, 4
  mov edx, [K(d)]
  mov r8d, esi
  xor eax, eax
  call x_ri
  jmp .bind
.zx:
  call x_rr
.bind:
  mov edx, KF_SMALL
  jmp ko_bindd
.zero:
  xor r8d, r8d
  RD
  jmp ko_setcon

; ORI XORI (ebx = 1, 6)
kh_ori:
  RS
  mov esi, [r15 + ko_ins.rec + 4]
  call ko_const
  jnc .r
  cmp ebx, 1
  jne .kx
  or r8d, esi
  jmp .k
.kx:
  xor r8d, esi
.k:
  RD
  jmp ko_setcon
.r:
  test esi, esi
  jz ko_mv
  mov [K(u)], ecx
  call ko_need
  mov [K(s)], eax
  mov ecx, [K(u)]
  movzx eax, byte [K(vfl) + rcx]
  and eax, KF_S32 | KF_ZEXT | KF_CANON            ; (the upper bits stay)
  mov [K(v)], eax
  xor edx, edx
  test al, KF_CANON
  jz .w
  mov edx, XW
.w:
  mov [K(cw)], edx
  call ko_dst
  cmp eax, [K(s)]
  je .op
  mov ecx, eax
  mov edx, [K(s)]
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
.op:
  mov ecx, ebx
  mov edx, [K(d)]
  mov r8d, esi
  mov eax, [K(cw)]
  call x_ri
  mov edx, [K(v)]
  jmp ko_bindd

kh_lui:
  mov r8d, [r15 + ko_ins.rec + 4]
  RD
  jmp ko_setcon

; ── compares ──
; ko_cmpw: virtual registers ecx and edx (KV_NONE: a constant) are to be compared: K(cw) = the width.
ko_cmpw:
  mov dword [K(cw)], XW
  call ko_is32
  jz .out
  cmp edx, KV_N
  jae .n
  mov ecx, edx
  call ko_is32
  jz .out
.n:
  mov dword [K(cw)], 0
.out:
  ret
; ko_cmp: K(s) with K(t), or (-1) with esi.  Clobbers rax, rcx, rdx, r8, r10, r11.
ko_cmp:
  mov ecx, [K(s)]
  mov edx, [K(t)]
  mov eax, XCMP
  cmp edx, -1
  jne .rr
  test esi, esi
  jnz .i
  mov edx, ecx
  mov eax, XTEST_
.rr:
  or eax, [K(cw)]
  jmp x_rr
.i:
  mov edx, ecx
  mov ecx, 7
  mov r8d, esi
  mov eax, [K(cw)]
  jmp x_ri
; ko_setcc: dst = 1 if K(s) and K(t) (or esi) compare as K(cc) says, else 0.
ko_setcc:
  call ko_dst
  cmp eax, [K(s)]
  je .al
  cmp eax, [K(t)]
  je .al
  ERR XXOR, [K(d)], [K(d)]
  call ko_cmp
  mov eax, XSETCC
  or eax, [K(cc)]
  xor ecx, ecx
  mov edx, [K(d)]
  call x_rr
  jmp .bind
.al:                                              ; (d is one of them)
  call ko_cmp
  mov eax, XSETCC
  or eax, [K(cc)]
  xor ecx, ecx
  xor edx, edx
  call x_rr
  ERR XMOVZX8, [K(d)], HAX
.bind:
  mov edx, KF_SMALL
  jmp ko_bindd

; SLT SLTU (ebx = 0, 1)
kh_slt:
  mov dword [K(cc)], CC_l
  test ebx, ebx
  jz .cc
  mov dword [K(cc)], CC_b
.cc:
  RT
  call ko_const
  jnc .t
  mov esi, r8d
  RS
  jmp ko_slti
.t:
  RS
  call ko_const
  jnc .rr
  test r8d, r8d
  jnz .rr
  mov dword [K(cc)], CC_g                         ; 0 < rt: rt > 0; unsigned: rt != 0
  test ebx, ebx
  jz .z
  mov dword [K(cc)], CC_ne
.z:
  xor esi, esi
  RT
  jmp ko_slti.r
.rr:
  RS
  movzx edx, byte [r15 + ko_ins.rec + 2]
  call ko_cmpw
  call ko_need2
  jmp ko_setcc
; SLTI SLTIU
kh_slti:
  mov dword [K(cc)], CC_l
  test ebx, ebx
  jz .cc
  mov dword [K(cc)], CC_b
.cc:
  RS
  mov esi, [r15 + ko_ins.rec + 4]
ko_slti:                                          ; virtual register ecx with esi
  call ko_const
  jnc .r
  xor eax, eax
  cmp r8d, esi
  setl al
  xor edx, edx
  cmp r8d, esi
  setb dl
  test ebx, ebx
  cmovnz eax, edx
  mov r8d, eax
  RD
  jmp ko_setcon
.r:
  or dword [K(t)], -1
  mov edx, KV_NONE
  call ko_cmpw
  cmp dword [K(cw)], 0
  jne .w
  call ko_need
  jmp .n
.w:
  call ko_need64
.n:
  mov [K(s)], eax
  jmp ko_setcc

; ── shifts ──
; SLL SRL SRA (ebx = x86's /4, /5, /7)
kh_shi:
  mov esi, [r15 + ko_ins.rec + 4]
  RT
ko_shi:                                           ; virtual register ecx by esi
  and esi, 31
  jz ko_sx32
  call ko_const
  jnc .r
  mov edx, r8d
  mov ecx, esi
  cmp ebx, 5
  je .kr
  ja .ka
  shl edx, cl
  jmp .k
.kr:
  shr edx, cl
  jmp .k
.ka:
  sar edx, cl
.k:
  mov r8d, edx
  RD
  jmp ko_setcon
.r:
  call ko_need
  mov [K(s)], eax
  and dword [K(cw)], 0
  call ko_shd
  mov edx, KF_Z
  cmp ebx, 5
  jne ko_bindd
  mov edx, KF_SMALL
  jmp ko_bindd
; ko_shd: d = s shifted by esi, K(cw) wide.
ko_shd:
  call ko_dst
  cmp eax, [K(s)]
  je .sh
  mov ecx, eax
  mov edx, [K(s)]
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
.sh:
  mov ecx, ebx
  mov edx, [K(d)]
  mov eax, XSHI
  or eax, [K(cw)]
  call x_rr
  mov eax, esi
  stosb
  ret
; SLLV SRLV SRAV
kh_shv:
  RS
  call ko_const
  jnc .r
  mov esi, r8d
  RT
  jmp ko_shi
.r:
  and dword [K(cw)], 0
  call ko_need2
  call ko_shvx
  jmp ko_set32
ko_shvx:                                          ; d = rt shifted by rs
  call ko_dst
  mov eax, XSHLX
  cmp ebx, 5
  jb .op
  mov eax, XSHRX
  je .op
  mov eax, XSARX
.op:
  or eax, [K(cw)]
  mov ecx, [K(d)]
  mov r10d, [K(s)]
  mov edx, [K(t)]
  jmp x_vrr
; DSLL DSRL DSRA, and those by 32 more
kh_dshi:
  mov esi, [r15 + ko_ins.rec + 4]
  RT
  and esi, 63
  jz ko_mv
  call ko_need64
  mov [K(s)], eax
  mov dword [K(cw)], XW
  call ko_shd
  mov edx, KF_CANON
  cmp ebx, 5
  jb ko_bindd
  ja .a
  cmp esi, 32
  jb ko_bindd
  mov edx, KF_CANON | KF_ZEXT
  je ko_bindd
  mov edx, KF_SMALL
  jmp ko_bindd
.a:
  cmp esi, 32
  jb ko_bindd
  mov edx, KF_X
  jmp ko_bindd
; DSLLV DSRLV DSRAV
kh_dshv:
  mov dword [K(cw)], XW
  RS
  call ko_need
  mov [K(s)], eax
  RT
  call ko_need64
  mov [K(t)], eax
  call ko_shvx
  mov edx, KF_CANON
  jmp ko_bindd

; ── what can overflow, and traps ──
; ADD SUB DADD DSUB (ebx = 0 .. 3)
kh_addo:
  and dword [K(nj)], 0
  and dword [K(cw)], 0
  cmp ebx, 2
  jb .w
  mov dword [K(cw)], XW
.w:
  call ko_need2
  mov ecx, HAX
  mov edx, [K(s)]
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
  mov ecx, HAX
  mov edx, [K(t)]
  mov eax, XADD_
  test ebx, 1
  jz .op
  mov eax, XSUB
.op:
  or eax, [K(cw)]
  call x_rr
ko_ovf:
  JTO o
  call ko_exitstub
  RD
  cmp ecx, 32
  jae .out
  call ko_dst
  mov ecx, eax
  mov edx, HAX
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
  jmp ko_setw
.out:
  ret
; ADDI DADDI (ebx = 0, 2)
kh_addio:
  and dword [K(nj)], 0
  and dword [K(cw)], 0
  RS
  test ebx, ebx
  jnz .w
  call ko_need
  jmp .n
.w:
  mov dword [K(cw)], XW
  call ko_need64
.n:
  mov [K(s)], eax
  mov ecx, HAX
  mov edx, eax
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
  xor ecx, ecx
  mov edx, HAX
  mov r8d, [r15 + ko_ins.rec + 4]
  mov eax, [K(cw)]
  call x_ri
  jmp ko_ovf

; TGE .. TNE, TGEI .. TNEI (ebx = the condition)
kh_trap:
  and dword [K(nj)], 0
  RS
  movzx edx, byte [r15 + ko_ins.rec + 2]
  call ko_cmpw
  call ko_need2
ko_trapj:
  call ko_cmp
  mov ecx, ebx
  call ko_jto
  jmp ko_exitstub
kh_trapi:
  and dword [K(nj)], 0
  or dword [K(t)], -1
  mov esi, [r15 + ko_ins.rec + 4]
  RS
  mov edx, KV_NONE
  call ko_cmpw
  cmp dword [K(cw)], 0
  jne .w
  call ko_need
  jmp .n
.w:
  call ko_need64
.n:
  mov [K(s)], eax
  jmp ko_trapj

; ── multiply, divide ──
; ko_wantv: CF = 1: virtual register ecx is read after the instruction.  Clobbers rax.
ko_wantv:
  mov rax, [r15 + ko_ins.live]
  bt rax, rcx
  ret
; ko_give: virtual register ecx = host register edx (rax or rdx), its low half (K(cw) = 0) or all of it, if
; it is read later.  Clobbers rax, rcx, rdx, r8-r11; not the others among rax and rdx in the code.
ko_give:
  mov [K(v)], ecx
  mov [K(u)], edx
  call ko_wantv
  jnc .out
  call ko_dstv
  mov ecx, eax
  mov edx, [K(u)]
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
  mov edx, KF_Z
  cmp dword [K(cw)], 0
  je .b
  mov edx, KF_CANON
.b:
  mov ecx, [K(v)]
  mov eax, [K(d)]
  jmp ko_bind
.out:
  ret

; MULT MULTU (ebx = 0, 1): the 64-bit product's halves, each sign-extended
kh_mult:
  and dword [K(cw)], 0
  call ko_need2
  mov ecx, KV_HI
  call ko_wantv
  jc .both
  mov ecx, KV_LO                                  ; only LO: the same for both
  call ko_dstv
  ERR XMOV, [K(d)], [K(s)]
  ERR XIMUL, [K(d)], [K(t)]
  mov ecx, KV_LO
  mov eax, [K(d)]
  mov edx, KF_Z
  jmp ko_bind
.both:
  mov eax, XMOVSXD
  test ebx, ebx
  jz .x
  mov eax, XMOV
.x:
  push rax
  mov ecx, HAX
  mov edx, [K(s)]
  call x_rr
  pop rax
  mov ecx, HDX
  mov edx, [K(t)]
  call x_rr
  ERR XIMUL | XW, HAX, HDX
  mov ecx, KV_LO
  mov edx, HAX
  call ko_give
  ERR XSHI | XW, 5, HAX                           ; (shr rax, 32)
  EB 32
  mov ecx, KV_HI
  mov edx, HAX
  jmp ko_give

; DMULT DMULTU (ebx = x86's /5 imul, /4 mul)
kh_dmult:
  mov dword [K(cw)], XW
  call ko_need2
  mov ecx, KV_HI
  call ko_wantv
  jc .both
  mov ecx, KV_LO
  call ko_dstv
  ERR XMOV | XW, [K(d)], [K(s)]
  ERR XIMUL | XW, [K(d)], [K(t)]
  mov ecx, KV_LO
  mov eax, [K(d)]
  mov edx, KF_CANON
  jmp ko_bind
.both:
  ERR XMOV | XW, HAX, [K(s)]
  ERR XGRP3 | XW, ebx, [K(t)]
  mov ecx, KV_LO
  mov edx, HAX
  call ko_give
  mov ecx, KV_HI
  mov edx, HDX
  jmp ko_give

; DIV DIVU DDIV DDIVU (ebx = 0 .. 3): a divisor of 0 (DDIV: or -1) is the interpreter's
kh_div:
  and dword [K(nj)], 0
  and dword [K(cw)], 0
  cmp ebx, 2
  jb .w
  mov dword [K(cw)], XW
.w:
  call ko_need2
  mov ecx, [K(t)]
  mov edx, ecx
  mov eax, XTEST_
  or eax, [K(cw)]
  call x_rr
  JTO z
  cmp ebx, 2
  jne .stub
  ERI 7, [K(t)], -1, XW
  JTO e
.stub:
  call ko_exitstub
  mov ecx, HAX
  mov edx, [K(s)]
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
  and qword [K(back)], 0
  test ebx, 1
  jnz .u
  test ebx, ebx
  jnz .cqo
  ERI 7, [K(t)], -1, 0                            ; (DIV by -1: 80000000 has no quotient for x86)
  mov cl, CC_e
  call x_jcc
  mov [K(back)], rax
  EB 0x99                                         ; cdq
  jmp .sdiv
.cqo:
  mov eax, 0x9948                                 ; cqo
  stosw
.sdiv:
  mov ecx, 7
  jmp .div
.u:
  ERR XXOR, HDX, HDX
  mov ecx, 6
.div:
  mov edx, [K(t)]
  mov eax, XGRP3
  or eax, [K(cw)]
  call x_rr
  cmp qword [K(back)], 0
  je .res
  mov rsi, rdi                                    ; the slow way comes back here
  call ko_cold
  mov rax, [K(back)]
  call x_bind
  ERR XGRP3, 3, HAX
  ERR XXOR, HDX, HDX
  call x_jmp
  mov rdx, rsi
  call x_to
  call ko_hotp
.res:
  mov ecx, KV_LO
  mov edx, HAX
  call ko_give
  mov ecx, KV_HI
  mov edx, HDX
  jmp ko_give

; MFHI MFLO, MTHI MTLO (ebx = KV_HI, KV_LO)
kh_mfhl:
  mov ecx, ebx
  jmp ko_mv
kh_mthl:
  RS
  mov edx, ebx
  jmp ko_mvto

; ── MIPS IV ──
; MOVZ MOVN (ebx = the condition of rt against 0 that moves)
kh_movzn:
  RT
  call ko_const
  jnc .r
  test r8d, r8d                                   ; known: a move, or none
  setz al
  cmp ebx, CC_e
  sete cl
  cmp al, cl
  jne .none
  RS
  jmp ko_mv
.none:
  ret
.r:
  or dword [K(t)], -1
  mov [K(v)], ecx
  call ko_is32
  jz .t64
  call ko_need
  xor edx, edx
  jmp .t
.t64:
  call ko_need64
  mov edx, XW
.t:
  or edx, XTEST_                                   ; (test it, it: just before the move)
  mov [K(cc)], edx
  mov [K(u)], eax
ko_cmove:                                         ; the test [K(cc)] of [K(u)], then dst = rs on ebx
  RS
  call ko_need
  mov [K(s)], eax
  movzx esi, byte [K(vfl) + rcx]
  RD
  call ko_need
  mov [K(d)], eax
  movzx eax, byte [K(vfl) + rcx]
  and esi, eax                                    ; both
  mov dword [K(cw)], XW
  test esi, KF_CANON
  jnz .go
  and dword [K(cw)], 0
  test esi, KF_S32
  jnz .go
  mov dword [K(cw)], XW
  RS
  call ko_need64
  RD
  call ko_need64
  xor esi, esi
.go:
  mov ecx, [K(u)]
  mov edx, ecx
  mov eax, [K(cc)]
  call x_rr
  mov eax, XCMOV
  or eax, ebx
  or eax, [K(cw)]
  mov ecx, [K(d)]
  mov edx, [K(s)]
  call x_rr
  mov edx, KF_Z
  cmp dword [K(cw)], 0
  je ko_bindd
  mov edx, esi
  and edx, KF_S32 | KF_ZEXT
  or edx, KF_CANON
  jmp ko_bindd
; MOVF MOVT (ebx = the condition's byte against 0 that moves)
kh_movft:
  RT
  call ko_ccbit
  call ko_need
  mov [K(u)], eax
  mov dword [K(cc)], XTEST_
  jmp ko_cmove
; PREF PREFX
kh_none:
  ret

; ── the FPU ─────────────────────────────────────────────────────────────────────────────────────
; Only where IRIX emulates what the R4000's FPU leaves to software (r4k_t.fp_ieee), and no trap is enabled:
; then what the host's operations give is what the program sees, but for a NaN, whose encoding is x86's: the
; interpreter makes it (r4kjit.asm FRESN).  With FCR31.FS denormals are 0 (MXCSR's FTZ, DAZ: K(daz)); where
; the FPU would still see one (a conversion, a compare), that is asked for.
; Singles: KF_SGL, the register's upper half at home; on the R10000 with FR = 1 (K(fr10)) a result clears
; it, so a single is a whole register whose bits 127:32 are 0 (KF_HZ): an operation takes them from its first
; source.
%macro FFS 0                                      ; ecx = the instruction's fs, ft, fd, fr
  movzx ecx, byte [r15 + ko_ins.rec + 1]
%endmacro
%macro FFT 0
  movzx ecx, byte [r15 + ko_ins.rec + 2]
%endmacro
%macro FFD 0
  movzx ecx, byte [r15 + ko_ins.rec + 6]
%endmacro
%macro FFR 0
  movzx ecx, byte [r15 + ko_ins.rec + 7]
%endmacro

; the constants beside the helper table (kj_htab + KJ_CONST), 16 bytes each, their upper lanes 0
KC_SGND      equ 0                                ; a double's sign
KC_ABSD      equ 1                                ; ... all but it
KC_SGNS      equ 2                                ; a single's
KC_ABSS      equ 3
KC_ONED      equ 4                                ; 1.0
KC_ONES      equ 5
section .rdata
align 16
ko_consts:   dq 1 << 63, 0, ~(1 << 63), 0
             dq 1 << 31, 0, 0x7fffffff, 0
             dq 1.0, 0
             dd 1.0, 0, 0, 0
section .text
; x_vk: a VEX operation eax, reg ecx, vvvv r10d, on constant edx.  Clobbers rax, rdx, r10, r11.
x_vk:
  push rdx
  xor r11d, r11d
  bt ecx, 3
  jnc .r
  or r11d, 4
.r:
  call x_vex
  mov eax, ecx
  and eax, 7
  lea eax, [rax*8 + 5]
  stosb
  pop rdx
  mov rax, [kj_htab]
  shl edx, 4
  lea rax, [rax + rdx + KJ_CONST]
  lea rdx, [rdi + 4]
  sub rax, rdx
  stosd
  ret

; In what follows esi = KF_SGL: singles, 0: doubles.
; ko_fw: eax = an operation's singles form (XO(.., 1, 2)) -> the form for esi.
ko_fw:
  test esi, esi
  jnz .s
  add eax, 1 << 12
.s:
  ret
; ko_fneeds: FPR ecx for esi -> eax; ko_fneed1: ... as an operation's first source.
; Keep rcx; clobber rdx, r8-r11.
ko_fneeds:
  mov r9d, esi
  jmp ko_fneed
ko_fneed1:
  mov r9d, esi
  call ko_fneed
  test esi, esi
  jz .out
  cmp byte [K(fr10)], 0
  je .out
  test byte [K(ffl) + rcx], KF_HZ
  jnz .out
  push rcx
  xor ecx, ecx                                    ; vinsertps xmm0, it, it: its low 32 bits alone
  mov r10d, eax
  mov edx, eax
  mov eax, XVINSERTPS
  call x_vrr
  EB 0x0E
  pop rcx
  xor eax, eax
.out:
  ret
; ko_fdsts: a register for the result in fd, for esi: K(d).
ko_fdsts:
  FFD
  mov r9d, esi
  jmp ko_fdst
; ko_nan: a result in K(d) that is a NaN: the interpreter makes it.
ko_nan:
  mov ecx, [K(d)]
  mov edx, ecx
  mov eax, XVUCOMI
  test esi, esi
  jnz .s
  add eax, 1 << 12
.s:
  xor r10d, r10d
  call x_vrr
  JTO p
  jmp ko_exitstub
; ko_fres: fd is what K(d) holds, for esi.  ko_fresz: ... its upper bits being 0 in any case.
; ko_fresn: FPR ecx.
ko_fresz:
  mov r9d, esi
  or r9d, KF_HZ
  jmp ko_fres.r
ko_fres:
  mov r9d, esi
.r:
  FFD
ko_fresn:
  test esi, esi
  jz .b
  cmp byte [K(fr10)], 0
  je .b
  mov r9d, KF_HZ                                  ; (a whole register)
.b:
  mov eax, [K(d)]
  jmp ko_fbind
; ko_denorm: an operand (K(s)) that is a denormal, which DAZ makes 0: the interpreter's.
ko_denorm:
  cmp byte [K(daz)], 0
  je .out
  mov ecx, [K(s)]
  mov edx, HAX
  xor r10d, r10d
  mov eax, XVMOVD_
  test esi, esi
  jnz .s
  or eax, XW
.s:
  push rax
  call x_vrr
  pop rax
  and eax, XW
  push rax
  or eax, XADD_                                    ; twice it - 1: below twice the smallest normal - 1
  mov ecx, HAX
  mov edx, HAX
  call x_rr
  mov eax, [rsp]
  or eax, XO(0xFF, 0, 0)                          ; (/1: dec)
  mov ecx, 1
  mov edx, HAX
  call x_rr
  pop rax
  test eax, eax
  jnz .d
  ERI 7, HAX, 0xFFFFFE, 0
  jmp .j
.d:
  mov ecx, HCX
  mov rax, 0x1FFFFFFFFFFFFE
  call x_movq
  ERR XCMP | XW, HAX, HCX
.j:
  JTO b
.out:
  ret

kh_fpu:
  and dword [K(nj)], 0
  movzx eax, byte [r15 + ko_ins.rec + 4]
  and eax, 63
  movzx esi, byte [r15 + ko_ins.rec + 5]          ; the format: 16 S, 17 D, 20 W, 21 L
  and esi, 1
  xor esi, 1
  shl esi, 5
  cmp eax, 48
  jae kf_cmp
  lea rdx, [kf_tab]
  movsxd rcx, dword [rdx + rax*4]
  add rcx, rdx
  jmp rcx
align 4
kf_tab:
  times 4 dd kf_bin - kf_tab
  dd kf_sqrt - kf_tab, kf_abs - kf_tab, kf_mov - kf_tab, kf_neg - kf_tab
  times 8 dd kf_toi - kf_tab
  dd kf_none - kf_tab
  dd kf_mcf - kf_tab, kf_mzn - kf_tab, kf_mzn - kf_tab, kf_none - kf_tab
  dd kf_recip - kf_tab, kf_rsqrt - kf_tab, kf_none - kf_tab
  times 8 dd kf_none - kf_tab
  dd kf_cvts - kf_tab, kf_cvtd - kf_tab, kf_none - kf_tab, kf_none - kf_tab
  dd kf_toi - kf_tab, kf_toi - kf_tab, kf_none - kf_tab, kf_none - kf_tab
  times 8 dd kf_none - kf_tab
kf_none:                                          ; (ko_cls lets none here)
  mov byte [K(fail)], 1
  ret

; ADD SUB MUL DIV
kf_bin:
  lea rdx, [.op]
  mov ebx, [rdx + rax*4]
  FFS
  call ko_fneed1
  mov [K(s)], eax
  FFT
  call ko_fneeds
  mov [K(t)], eax
  call ko_fdsts
  mov eax, ebx
  call ko_fw
  mov ecx, [K(d)]
  mov r10d, [K(s)]
  mov edx, [K(t)]
  call x_vrr
  call ko_nan
  jmp ko_fres
align 4
.op: dd XO(0x58, 1, 2), XO(0x5C, 1, 2), XO(0x59, 1, 2), XO(0x5E, 1, 2)

kf_sqrt:
  FFS
  call ko_fneed1
  mov [K(s)], eax
  call ko_fdsts
  mov eax, XO(0x51, 1, 2)
  call ko_fw
  mov ecx, [K(d)]
  mov r10d, [K(s)]
  mov edx, r10d
  call x_vrr
  call ko_nan
  jmp ko_fres

; ABS MOV NEG: the bits alone
kf_abs:
  FFS
  call ko_fneeds
  mov [K(s)], eax
  call ko_fdsts
  mov eax, XVANDPS
  mov edx, KC_ABSS
  test esi, esi
  jnz .k
  mov edx, KC_ABSD
.k:
  mov ecx, [K(d)]
  mov r10d, [K(s)]
  call x_vk
  test esi, esi
  jz ko_fres
  jmp ko_fresz
kf_neg:
  FFS
  call ko_fneed1
  mov [K(s)], eax
  call ko_fdsts
  mov eax, XVXORPS
  mov edx, KC_SGNS
  test esi, esi
  jnz .k
  mov edx, KC_SGND
.k:
  mov ecx, [K(d)]
  mov r10d, [K(s)]
  call x_vk
  jmp ko_fres
kf_mov:
  FFS
  call ko_fneed1
  mov [K(s)], eax
  call ko_fdsts
  mov ecx, eax
  mov edx, [K(s)]
  xor r10d, r10d
  mov eax, XVMOVAPS
  call x_vrr
  jmp ko_fres

; ko_fzero1: xmm1 = 0.
ko_fzero1:
  mov ecx, 1
  mov r10d, 1
  mov edx, 1
  mov eax, XVXORPS
  jmp x_vrr

; CVT.S, from D, W, L
kf_cvts:
  FFS
  call ko_fneeds
  mov [K(s)], eax
  movzx ebx, byte [K(ffl) + rcx]
  mov [K(u)], esi
  mov esi, KF_SGL
  call ko_fdsts
  movzx eax, byte [r15 + ko_ins.rec + 5]
  cmp eax, 20
  je .w
  ja .l
  mov r10d, [K(s)]
  cmp byte [K(fr10)], 0
  je .d
  call ko_fzero1
  mov r10d, 1
.d:
  mov ecx, [K(d)]
  mov edx, [K(s)]
  mov eax, XO(0x5A, 1, 3)                         ; vcvtsd2ss
  call x_vrr
  call ko_nan
  jmp ko_fres
.w:
  test ebx, KF_HZ
  jz .w1
  mov ecx, [K(d)]                                 ; vcvtdq2ps: the other lanes are 0
  mov edx, [K(s)]
  xor r10d, r10d
  mov eax, XO(0x5B, 1, 0)
  call x_vrr
  jmp ko_fresz
.w1:
  mov eax, XVMOVD_
  jmp .i
.l:
  mov eax, XVMOVD_ | XW
.i:
  mov ebx, eax
  and ebx, XW
  mov ecx, [K(s)]
  mov edx, HAX
  xor r10d, r10d
  call x_vrr
  call ko_fzero1
  mov ecx, [K(d)]
  mov r10d, 1
  mov edx, HAX
  mov eax, XO(0x2A, 1, 2)                         ; vcvtsi2ss
  or eax, ebx
  call x_vrr
  jmp ko_fresz

; CVT.D, from S, W, L
kf_cvtd:
  FFS
  call ko_fneeds
  mov [K(s)], eax
  mov ebx, esi
  xor esi, esi
  call ko_fdsts
  movzx eax, byte [r15 + ko_ins.rec + 5]
  cmp eax, 20
  je .w
  ja .l
  mov esi, ebx
  call ko_denorm
  xor esi, esi
  mov ecx, [K(d)]
  mov r10d, [K(s)]
  mov edx, r10d
  mov eax, XO(0x5A, 1, 2)                         ; vcvtss2sd
  call x_vrr
  call ko_nan
  jmp ko_fres
.w:
  mov ecx, [K(d)]
  mov edx, [K(s)]
  xor r10d, r10d
  mov eax, XVCVTDQ2PD
  call x_vrr
  jmp ko_fres
.l:
  mov ecx, [K(s)]
  mov edx, HAX
  xor r10d, r10d
  mov eax, XVMOVD_ | XW
  call x_vrr
  call ko_fzero1
  mov ecx, [K(d)]
  mov r10d, 1
  mov edx, HAX
  mov eax, XO(0x2A, 1, 3) | XW                    ; vcvtsi2sd
  call x_vrr
  jmp ko_fres

; ROUND TRUNC CEIL FLOOR .L (8 - 11), .W (12 - 15), CVT.W, CVT.L (36, 37)
kf_toi:
  mov ebx, eax
  FFS
  call ko_fneeds
  mov [K(s)], eax
  mov [K(u)], esi
  and dword [K(cw)], 0
  mov eax, ebx
  cmp eax, 12
  jb .long
  cmp eax, 37
  jne .kind
.long:
  mov dword [K(cw)], XW
.kind:
  mov esi, KF_SGL                                 ; the result's
  cmp dword [K(cw)], 0
  je .dst
  xor esi, esi
.dst:
  call ko_fdsts
  xchg esi, [K(u)]                                ; the operand's
  mov edx, [K(s)]
  mov [K(t)], edx                                 ; what is converted
  mov eax, XO(0x2D, 1, 2)                         ; vcvtss2si: as FCR31 says
  cmp ebx, 36
  jae .cvt
  and ebx, 3
  cmp ebx, 1
  je .trunc
  cmp ebx, 2
  jb .round
  call ko_denorm
.round:
  xor ecx, ecx                                    ; vroundss xmm0, it, it: 0, 2 up, 1 down
  mov r10d, [K(s)]
  mov edx, r10d
  mov eax, XO(0x0A, 3, 1)
  test esi, esi
  jnz .rs
  mov eax, XO(0x0B, 3, 1)
.rs:
  call x_vrr
  mov al, 0
  cmp ebx, 2
  jb .ri
  mov al, 2
  je .ri
  mov al, 1
.ri:
  stosb
  and dword [K(t)], 0
.trunc:
  mov eax, XO(0x2C, 1, 2)
.cvt:
  call ko_fw
  or eax, [K(cw)]
  mov ecx, HAX
  mov edx, [K(t)]
  xor r10d, r10d
  call x_vrr
  mov esi, [K(u)]
  cmp dword [K(cw)], 0
  jne .l
  ERI 7, HAX, 0x80000000, 0                       ; (a NaN, out of range)
  JTO e
  call ko_exitstub
  mov eax, XVMOVD
  jmp .put
.l:
  ERR XMOV | XW, HCX, HAX
  ERR XGRP3 | XW, 3, HCX
  JTO o
  call ko_exitstub
  mov eax, XVMOVD | XW
.put:
  mov ecx, [K(d)]
  mov edx, HAX
  xor r10d, r10d
  call x_vrr
  test esi, esi
  jz ko_fres
  jmp ko_fresz

; C.cond (eax = 48 .. 63): a NaN is the interpreter's; else (bit 1 and equal) or (bit 2 and less)
kf_cmp:
  mov ebx, eax
  shr ebx, 1
  and ebx, 3
  FFS
  call ko_fneeds
  mov [K(s)], eax
  FFT
  call ko_fneeds
  mov [K(t)], eax
  mov ecx, [r15 + ko_ins.rec + 4]
  call ko_ccv
  mov [K(v)], ecx
  call ko_dstv
  mov eax, XVUCOMI
  test esi, esi
  jnz .s
  add eax, 1 << 12
.s:
  mov ecx, [K(s)]
  mov edx, [K(t)]
  xor r10d, r10d
  call x_vrr
  JTO p
  call ko_exitstub
  test ebx, ebx
  jnz .set
  ERR XXOR, [K(d)], [K(d)]
  jmp .bind
.set:
  lea rax, [.cc]
  movzx eax, byte [rax + rbx]
  mov [K(cc)], eax
  or eax, XSETCC
  xor ecx, ecx
  mov edx, HAX
  call x_rr
  cmp byte [K(daz)], 0
  je .done
  ; what DAZ may have got wrong (r4kjit.asm T_FCMP): "equal", and the bits aren't
  xor r9d, r9d
  test esi, esi
  jnz .z
  mov r9d, XW
.z:
  mov [K(cw)], r9d
  mov eax, XVMOVD_
  or eax, r9d
  mov ecx, [K(s)]
  mov edx, HCX
  xor r10d, r10d
  call x_vrr
  mov eax, XVMOVD_
  or eax, [K(cw)]
  mov ecx, [K(t)]
  mov edx, HDX
  xor r10d, r10d
  call x_vrr
  mov eax, XCMOV | CC_ne
  or eax, [K(cw)]
  mov ecx, HCX
  mov edx, HDX
  call x_rr
  mov eax, XCMP
  or eax, [K(cw)]
  mov ecx, HCX
  mov edx, HDX
  call x_rr
  mov cl, CC_ne
  call x_jcc
  mov [K(back)], rax
  push rdi
  call ko_cold
  mov rax, [K(back)]
  call x_bind
  EB 0x41                                         ; push r8 (.key's)
  EB 0x50
  mov ecx, HCX
  call .key
  mov ecx, HDX
  call .key
  mov eax, XCMP
  or eax, [K(cw)]
  mov ecx, HCX
  mov edx, HDX
  call x_rr
  mov eax, XSETCC
  or eax, [K(cc)]
  xor ecx, ecx
  mov edx, HAX
  call x_rr
  EB 0x41                                         ; pop r8
  EB 0x58
  call x_jmp
  pop rdx
  call x_to
  call ko_hotp
.done:
  ERR XMOVZX8, [K(d)], HAX
.bind:
  mov ecx, [K(v)]
  mov eax, [K(d)]
  mov edx, KF_SMALL
  jmp ko_bind
.key:                                             ; register ecx (its bits) as an integer that compares: x +
  push rcx                                        ; 2^63, or - x if it is negative
  mov edx, ecx
  mov ecx, 8
  mov eax, XMOV
  or eax, [K(cw)]
  call x_rr
  mov ecx, 3                                      ; neg r8
  mov edx, 8
  mov eax, XGRP3
  or eax, [K(cw)]
  call x_rr
  mov ecx, 7                                      ; btc it, 63 (31)
  mov edx, [rsp]
  mov eax, XO(0xBA, 1, 0)
  or eax, [K(cw)]
  call x_rr
  mov al, 63
  cmp dword [K(cw)], 0
  jne .k1
  mov al, 31
.k1:
  stosb
  mov ecx, [rsp]
  mov edx, 8
  mov eax, XCMOV | CC_b
  or eax, [K(cw)]
  call x_rr
  pop rcx
  ret
.cc: db 0, CC_e, CC_b, CC_be
; ko_ccv: ecx = a C.cond's imm -> the virtual register of its condition: fd >> 2, the R10000's.
; Clobbers nothing else.
ko_ccv:
  shr ecx, 18
  and ecx, 7
  IF_R10K .r10
  xor ecx, ecx
.r10:
  add ecx, KV_FCC
  ret

; RECIP = 1 / fs, RSQRT = 1 / sqrt(fs), each step rounded
kf_rsqrt:
  mov ebx, 1
  jmp ko_recip
kf_recip:
  xor ebx, ebx
ko_recip:
  FFS
  call ko_fneeds
  mov [K(s)], eax
  call ko_fdsts
  mov eax, XVMOVLS                                ; xmm0 = 1.0
  call ko_fw
  xor ecx, ecx
  xor r10d, r10d
  mov edx, KC_ONES
  test esi, esi
  jnz .one
  mov edx, KC_ONED
.one:
  call x_vk
  mov edx, [K(s)]
  test ebx, ebx
  jz .div
  mov eax, XO(0x51, 1, 2)
  call ko_fw
  mov ecx, 1
  xor r10d, r10d
  call x_vrr
  mov edx, 1
.div:
  mov eax, XO(0x5E, 1, 2)
  call ko_fw
  mov ecx, [K(d)]
  xor r10d, r10d
  call x_vrr
  call ko_nan
  jmp ko_fres

; MOVF.fmt MOVT.fmt; MOVZ.fmt MOVN.fmt: the bits, moved through rax and rcx
kf_mcf:
  movzx ecx, byte [r15 + ko_ins.rec + 2]          ; the condition: ft >> 2; moves if it is ft's bit 0
  mov ebx, CC_e
  test ecx, 1
  jz .c
  mov ebx, CC_ne
.c:
  shr ecx, 2
  and ecx, 7
  add ecx, KV_FCC
  call ko_need
  and dword [K(cw)], 0
  jmp ko_fcmov
kf_mzn:
  mov ebx, CC_e
  cmp eax, 18
  je .r
  mov ebx, CC_ne
.r:
  RT
  and dword [K(cw)], 0
  call ko_is32
  jz .t64
  call ko_need
  jmp ko_fcmov
.t64:
  call ko_need64
  mov dword [K(cw)], XW
ko_fcmov:                                         ; GPR eax against 0, K(cw) wide; moves on ebx
  mov [K(u)], eax
  FFS
  call ko_fneeds
  mov [K(s)], eax
  FFD
  call ko_fneeds
  mov [K(t)], eax
  test esi, esi                                   ; (a single into a register that holds a double: its
  jz .up                                          ; upper half home first)
  cmp byte [K(fr10)], 0
  jne .up
  test byte [K(ffl) + rcx], KF_SGL
  jnz .up
  call ko_fhomeit
.up:
  mov eax, XVMOVD_
  mov r9d, XW
  test esi, esi
  jz .w
  xor r9d, r9d
.w:
  mov [K(cc)], r9d
  or eax, r9d
  mov ecx, [K(t)]
  mov edx, HAX
  xor r10d, r10d
  call x_vrr
  mov eax, XVMOVD_
  or eax, [K(cc)]
  mov ecx, [K(s)]
  mov edx, HCX
  xor r10d, r10d
  call x_vrr
  mov ecx, [K(u)]
  mov edx, ecx
  mov eax, XTEST_
  or eax, [K(cw)]
  call x_rr
  mov eax, XCMOV
  or eax, ebx
  or eax, [K(cc)]
  mov ecx, HAX
  mov edx, HCX
  call x_rr
  mov ecx, [K(t)]                                 ; (fd's own register: whole, or its low half)
  mov [K(d)], ecx
  mov edx, HAX
  xor r10d, r10d
  mov eax, XVMOVD
  or eax, [K(cc)]
  call x_vrr
  test esi, esi
  jz ko_fres
  jmp ko_fresz

; MADD MSUB NMADD NMSUB: the product rounded, then the sum; the N forms' sign changed after that
kh_fpux:
  and dword [K(nj)], 0
  movzx ebx, byte [r15 + ko_ins.rec + 4]
  movzx esi, byte [r15 + ko_ins.rec + 5]
  and esi, 1
  xor esi, 1
  shl esi, 5
  FFS
  call ko_fneed1
  mov [K(s)], eax
  FFT
  call ko_fneeds
  mov [K(t)], eax
  FFR
  call ko_fneeds
  mov [K(u)], eax
  call ko_fdsts
  mov eax, XO(0x59, 1, 2)
  call ko_fw
  xor ecx, ecx
  mov r10d, [K(s)]
  mov edx, [K(t)]
  call x_vrr
  mov eax, XO(0x58, 1, 2)
  test ebx, 8
  jz .add
  mov eax, XO(0x5C, 1, 2)
.add:
  call ko_fw
  mov ecx, [K(d)]
  xor r10d, r10d
  mov edx, [K(u)]
  call x_vrr
  call ko_nan
  test ebx, 16
  jz ko_fres
  mov eax, XVXORPS
  mov edx, KC_SGNS
  test esi, esi
  jnz .k
  mov edx, KC_SGND
.k:
  mov ecx, [K(d)]
  mov r10d, ecx
  call x_vk
  jmp ko_fres

; ── the FPRs' moves, loads and stores ──
; ko_fhalf: ecx = an FPR's number as a single's -> ecx = its 64-bit register, ebx = 1: it is the upper half
; of that (FR = 0, an odd number), else 0.
ko_fhalf:
  xor ebx, ebx
  cmp byte [K(fr)], 0
  jne .out
  test ecx, 1
  jz .out
  dec ecx
  inc ebx
.out:
  ret
; ko_fput: 32 bits are to go into half ebx of FPR ecx: -> CF = 1: into one lane of eax = K(d), its
; register, whose other half is (or will be) right; CF = 0: into all of K(d), the upper bits 0 (a load, a
; vmovd), then ko_fput1 or, for CF = 1, ko_fput2 binds it.  Clobbers rdx, r8-r11; keeps rcx.
ko_fput:
  test ebx, ebx
  jnz .up
  cmp byte [K(fr10)], 0
  jne .whole
  mov al, [K(ffl) + rcx]                          ; a lower half: with the upper one, if that is here and
  test al, KF_SGL                                 ; still wanted
  jnz .whole
  movzx eax, byte [K(floc) + rcx]
  cmp eax, 16
  jae .whole
  mov rdx, [r15 + ko_ins.flive]
  shr rdx, 32
  bt rdx, rcx
  jnc .whole
  jmp .lane
.whole:
  mov r9d, KF_SGL
  call ko_fdst
  clc
  ret
.up:
  movzx eax, byte [K(floc) + rcx]
  cmp eax, 16
  jb .lane
  mov rdx, [r15 + ko_ins.flive]                   ; the lower half: loaded, if it is still wanted
  bt rdx, rcx
  jc .load
  push rcx
  call ko_falloc
  push rax
  mov ecx, eax
  mov r10d, eax
  mov edx, eax
  mov eax, XVXORPS
  call x_vrr
  pop rax
  pop rcx
  jmp .lane
.load:
  xor r9d, r9d
  call ko_fneed
.lane:
  bts dword [K(lockx)], eax
  mov [K(d)], eax
  stc
  ret
ko_fput1:
  mov esi, KF_SGL
  mov r9d, KF_SGL | KF_HZ
  jmp ko_fresn
ko_fput2:
  xor esi, esi
  xor r9d, r9d
  jmp ko_fresn
; ko_flives: CF = 1: what the instruction writes to the FPRs is read later.  Clobbers rax.
ko_flives:
  mov rax, [r15 + ko_ins.flive]
  and rax, [r15 + ko_ins.fdef]
  neg rax                                         ; (CF = 0 only for 0)
  ret

kh_mfc1:
  mov ecx, [r15 + ko_ins.rec + 4]
  and ecx, 31
  call ko_fhalf
  movzx eax, byte [K(floc) + rcx]
  cmp eax, 16
  jae .home
  test ebx, ebx
  jz .low
  test byte [K(ffl) + rcx], KF_SGL
  jnz .home
  bts dword [K(lockx)], eax
  mov [K(s)], eax
  call ko_dst
  mov ecx, [K(s)]                                 ; vpextrd d, it, 1
  mov edx, [K(d)]
  xor r10d, r10d
  mov eax, XVPEXTRD
  call x_vrr
  EB 1
  jmp ko_set32
.low:
  bts dword [K(lockx)], eax
  mov [K(s)], eax
  call ko_dst
  mov ecx, [K(s)]
  mov edx, [K(d)]
  xor r10d, r10d
  mov eax, XVMOVD_
  call x_vrr
  jmp ko_set32
.home:
  mov [K(v)], ecx
  call ko_dst
  mov ecx, [K(v)]
  call ko_fhome
  lea r8d, [r8 + rbx*4]
  mov ecx, [K(d)]
  mov eax, XMOV
  call x_rm
  jmp ko_set32

kh_dmfc1:
  mov ecx, [r15 + ko_ins.rec + 4]
  and ecx, 31
  xor r9d, r9d
  call ko_fneed
  mov [K(s)], eax
  call ko_dst
  mov ecx, [K(s)]
  mov edx, [K(d)]
  xor r10d, r10d
  mov eax, XVMOVD_ | XW
  call x_vrr
  mov edx, KF_CANON
  jmp ko_bindd

kh_mtc1:
  RT
  call ko_need
  mov [K(t)], eax
  mov ecx, [r15 + ko_ins.rec + 4]
  and ecx, 31
  call ko_fhalf
  call ko_fput
  jc .lane
  push rcx
  mov ecx, [K(d)]
  mov edx, [K(t)]
  xor r10d, r10d
  mov eax, XVMOVD
  call x_vrr
  pop rcx
  jmp ko_fput1
.lane:
  push rcx
  mov ecx, [K(d)]
  mov r10d, ecx
  mov edx, [K(t)]
  mov eax, XVPINSRD
  call x_vrr
  mov eax, ebx
  stosb
  pop rcx
  jmp ko_fput2

kh_dmtc1:
  RT
  call ko_need64
  mov [K(t)], eax
  mov ecx, [r15 + ko_ins.rec + 4]
  and ecx, 31
  xor r9d, r9d
  call ko_fdst
  push rcx
  mov ecx, eax
  mov edx, [K(t)]
  xor r10d, r10d
  mov eax, XVMOVD | XW
  call x_vrr
  pop rcx
  jmp ko_fput2

; ko_fea: the address of a load or store of the FPU's (ebx = 1: at rs + rt), ecx bytes, edx = 1: a store
; -> its operand; ecx = the FPR's number, ebx = 0.
ko_fea:
  test ebx, ebx
  jnz .x
  call ko_ea
  call ko_addr
  RT
  ret
.x:
  call ko_xaddr
  mov ecx, [r15 + ko_ins.rec + 4]
  and ecx, 31
  xor ebx, ebx
  ret

kh_lwc1:
  mov ecx, 4
  xor edx, edx
  call ko_fea
  call ko_flives
  jnc .out
  call ko_fhalf
  call ko_fput
  jc .lane
  push rcx
  mov ecx, [K(d)]
  mov eax, XVMOVLS
  call ko_opv
  pop rcx
  jmp ko_fput1
.lane:
  push rcx
  mov ecx, [K(d)]
  mov r10d, ecx
  mov eax, XVPINSRD
  mov edx, [K(a)]
  mov r9d, [K(x)]
  mov r8d, [K(ad)]
  call x_vrmx
  mov eax, ebx
  stosb
  pop rcx
  jmp ko_fput2
.out:
  ret

kh_ldc1:
  mov ecx, 8
  xor edx, edx
  call ko_fea
  call ko_flives
  jnc kh_lwc1.out
  xor r9d, r9d
  call ko_fdst
  push rcx
  mov ecx, eax
  mov eax, XVMOVLD
  call ko_opv
  mov ecx, [K(d)]                                 ; (the words are the other way round in RAM)
  mov edx, ecx
  xor r10d, r10d
  mov eax, XVPSHUFD
  call x_vrr
  EB 0xE1
  pop rcx
  jmp ko_fput2

kh_swc1:
  mov ecx, 4
  mov edx, 1
  call ko_fea
  push rcx
  call ko_vstore
  call ko_wmark
  pop rcx
  call ko_fhalf
  movzx eax, byte [K(floc) + rcx]
  cmp eax, 16
  jae .home
  test ebx, ebx
  jz .low
  test byte [K(ffl) + rcx], KF_SGL
  jnz .home
  mov ecx, eax                                    ; vpextrd [it], x, 1
  mov eax, XVPEXTRD
  call ko_opv
  EB 1
  ret
.low:
  mov ecx, eax
  mov eax, XVMOVSS_
  jmp ko_opv
.home:
  call ko_fhome
  lea r8d, [r8 + rbx*4]
  mov ecx, HDX
  mov eax, XMOV
  call x_rm
  mov ecx, HDX
  mov eax, XMOVS
  jmp ko_op

kh_sdc1:
  mov ecx, 8
  mov edx, 1
  call ko_fea
  push rcx
  call ko_vstore
  call ko_wmark
  pop rcx
  movzx eax, byte [K(floc) + rcx]
  cmp eax, 16
  jae .home
  xor r9d, r9d
  call ko_fneed
  mov edx, eax
  xor ecx, ecx
  xor r10d, r10d
  mov eax, XVPSHUFD
  call x_vrr
  EB 0xE1
  xor ecx, ecx
  mov eax, XVMOVSD_
  jmp ko_opv
.home:
  call ko_fhome                                   ; rorx rdx, [home], 32
  mov ecx, HDX
  xor r10d, r10d
  mov eax, XRORX | XW
  call x_vrm
  EB 32
  mov ecx, HDX
  mov eax, XMOVS | XW
  jmp ko_op

; ── what is known to be a 32-bit value ──────────────────────────────────────────────────────────
; In a program with 32-bit addresses nearly every register holds a sign-extended 32-bit value, but only
; what a 32-bit operation has just written is known to.  A value known to be one may be kept in either
; form, and compared by its low half; one that isn't is kept whole.  K(s32) is what is known while the code
; is made, ko_bb.s32 what is known at a block's start whatever way was taken to it.
KO_S32A      equ 1 | ((1 << KV_N) - (1 << KV_FCC))  ; always: $zero, the conditions

; ko_s32: rax = the virtual registers known to be so before instruction r15 -> after it.
; Clobbers rcx, rdx, r8.
ko_s32:
  UNLESS_R3K .n3k
  or rax, -1                                      ; (the R3000 has no others)
  ret
.n3k:
  mov rdx, [r15 + ko_ins.def]
  test rdx, rdx
  jz .out
  movzx ecx, byte [r15 + ko_ins.op]
  lea r8, [ko_fl]
  mov r8d, [r8 + rcx*4]
  test r8d, OF_S32
  jnz .set
  test r8d, OF_SIF
  jnz .sif
  cmp ecx, R4K_OP_DADDU                           ; the 64-bit ones that only move
  je .add
  cmp ecx, R4K_OP_DSUBU
  je .sub
  cmp ecx, R4K_OP_DADDIU
  je .addi
  cmp ecx, R4K_OP_DSRA                            ; ... or leave no more than 32 bits
  je .sra
  cmp ecx, R4K_OP_DSRL
  je .srl
.clear:
  andn rax, rdx, rax
  mov rcx, KO_S32A
  or rax, rcx
.out:
  ret
.add:
  cmp byte [r15 + ko_ins.rec + 1], 0
  je .sif
.sub:
  cmp byte [r15 + ko_ins.rec + 2], 0
  jne .clear
.sif:
  andn rcx, rax, [r15 + ko_ins.use]
  jnz .clear
.set:
  or rax, rdx
  ret
.addi:
  cmp byte [r15 + ko_ins.rec + 1], 0
  je .set
  cmp dword [r15 + ko_ins.rec + 4], 0
  je .sif
  jmp .clear
.sra:
  cmp dword [r15 + ko_ins.rec + 4], 32
  jae .set
  jmp .clear
.srl:
  cmp dword [r15 + ko_ins.rec + 4], 33
  jae .set
  jmp .clear

; ko_lmask: eax = a loop's header -> what the loop reads and writes: K(lu), K(ld), K(ldx), K(fu), K(fd),
; K(lst).  Clobbers rax, rcx, rdx, r8, r9.
ko_lmask:
  push rbx
  push rsi
  push r15
  imul eax, eax, KO_MAXB
  mov rsi, [ko_lb_ptr]
  add rsi, rax
  xor eax, eax
  mov [K(lu)], rax
  mov [K(ld)], rax
  mov [K(ldx)], rax
  mov [K(fu)], rax
  mov [K(fd)], rax
  mov [K(lst)], eax
  xor ebx, ebx
.b:
  cmp byte [rsi + rbx], 0
  je .bn
  mov r8d, ebx
  BBP r9, r8
  mov rax, [r9 + ko_bb.use]
  or [K(lu)], rax
  mov rax, [r9 + ko_bb.def]
  or [K(ld)], rax
  mov rax, [r9 + ko_bb.fuse]
  or [K(fu)], rax
  mov rax, [r9 + ko_bb.fdef]
  or [K(fd)], rax
  mov ecx, [r9 + ko_bb.n]
  mov eax, [r9 + ko_bb.first]
  shl eax, 6
  mov r15, [ko_i_ptr]
  add r15, rax
.i:
  dec ecx
  js .bn
  movzx eax, byte [r15 + ko_ins.op]
  lea rdx, [ko_fl]
  mov eax, [rdx + rax*4]
  test eax, OF_ST
  jz .nst
  mov dword [K(lst)], 1
  jmp .in
.nst:
  test eax, OF_MEM
  jz .in
  mov rax, [r15 + ko_ins.def]
  or [K(ldx)], rax
.in:
  add r15, ko_ins_size
  jmp .i
.bn:
  inc ebx
  cmp ebx, [K(nbb)]
  jb .b
  pop r15
  pop rsi
  pop rbx
  ret

KO_MAXSG     equ 8

; ko_sguard: K(s32g) = the registers the loops use whose value now (all of it is in memory) is a 32-bit
; one: the region's entry makes sure of it each time, and loads them with that.  Clobbers all but rbp,
; r12-r14.
ko_sguard:
  and qword [K(s32g)], 0
  IF_R3K .out
  cmp byte [K(nloops)], 0
  je .out
  xor esi, esi                                    ; the headers in order
  xor edi, edi
.h:
  lea rdx, [ko_ord]
  mov eax, [rdx + rsi*4]
  mov r8d, eax
  BBP r9, r8
  cmp byte [r9 + ko_bb.hdr], 0
  je .hn
  call ko_lmask
  or rdi, [K(lu)]
.hn:
  inc esi
  cmp esi, [K(nord)]
  jb .h
  mov r8d, [K(b0)]
  BBP r9, r8
  and rdi, [r9 + ko_bb.in]
  mov rax, ((1 << KV_FCC) - 1) & ~(1 | 3 << 26)
  and rdi, rax
  xor esi, esi
  mov r8d, KO_MAXSG
.v:
  tzcnt rcx, rdi
  jc .done
  blsr rdi, rdi
  lea rax, [rbp + rcx*8 + r4k_t.regs]
  cmp ecx, 32
  jb .r
  lea rax, [rbp + (rcx - 32)*8 + r4k_t.hi]
.r:
  mov rax, [rax]
  movsxd rdx, eax
  cmp rdx, rax
  jne .v
  bts rsi, rcx
  dec r8d
  jnz .v
.done:
  mov [K(s32g)], rsi
.out:
  ret

; ko_sflow: ko_bb.s32 from K(s32g) at the entry.  Clobbers all but rbp, r12-r14.
ko_sflow:
  mov ecx, [K(nbb)]
  mov rdx, [ko_b_ptr]
.c:
  or qword [rdx + ko_bb.s32], -1
  add rdx, ko_bb_size
  dec ecx
  jnz .c
  IF_R3K .wr
  mov r8d, [K(b0)]
  BBP r9, r8
  mov rax, KO_S32A
  or rax, [K(s32g)]
  mov [r9 + ko_bb.s32], rax
.again:
  xor esi, esi                                    ; (1: something changed)
  xor ebx, ebx
.b:
  lea rdx, [ko_ord]
  mov r8d, [rdx + rbx*4]
  BBP r9, r8
  mov rax, [r9 + ko_bb.s32]
  mov r11d, [r9 + ko_bb.n]
  mov ecx, [r9 + ko_bb.first]
  shl ecx, 6
  mov r15, [ko_i_ptr]
  add r15, rcx
.i:
  dec r11d
  js .e
  call ko_s32
  add r15, ko_ins_size
  jmp .i
.e:
  movzx ecx, byte [r9 + ko_bb.term]
  cmp ecx, KT_CALL
  je .link
  cmp ecx, KT_ICALL
  jne .ways
.link:                                            ; ($ra is a pc of the block's page then)
  btr rax, 31
  mov ecx, [r9 + ko_bb.w]
  shr ecx, 10
  and ecx, KO_NP - 1
  mov rcx, [K(pva) + rcx*8]
  movsxd rdx, ecx
  cmp rdx, rcx
  jne .ways
  bts rax, 31
.ways:
  mov ecx, [r9 + ko_bb.s0]
  call .way
  mov ecx, [r9 + ko_bb.s1]
  call .way
  inc ebx
  cmp ebx, [K(nord)]
  jb .b
  test esi, esi
  jnz .again
  ret
.way:
  cmp ecx, KO_MAXB
  jae .wr
  BBP r10, rcx
  mov rdx, [r10 + ko_bb.s32]
  and rdx, rax
  cmp rdx, [r10 + ko_bb.s32]
  je .wr
  mov [r10 + ko_bb.s32], rdx
  mov esi, 1
.wr:
  ret

; ko_regs: K(amask) = the host registers the region uses: five that an ordinary block leaves free, too, and
; of those it keeps something in (ko_contract puts that back, an instruction each at every way out) as
; many as the guest's registers in it need.  Clobbers rax, rcx, rdx, r8, r9.
ko_regs:
  push rbx
  xor eax, eax
  xor ebx, ebx
  lea r8, [ko_ord]
.b:
  mov ecx, [r8 + rbx*4]
  BBP r9, rcx
  or rax, [r9 + ko_bb.use]
  or rax, [r9 + ko_bb.def]
  inc ebx
  cmp ebx, [K(nord)]
  jb .b
  mov rdx, KV_ALL & ~(3 << 26)
  and rax, rdx
  popcnt rcx, rax
  mov r8, [ko_lc_ptr]
  lea r8, [r8 + KO_MAXB*128 + 96]                 ; (a base of several accesses: its group's, too)
  mov eax, 31
.a:
  cmp byte [r8 + rax], 2
  sbb edx, edx
  lea ecx, [rcx + rdx + 1]
  dec eax
  jnz .a
  mov eax, 1 << HSI | 1 << 8 | 1 << 9 | 1 << 10 | 1 << 12
  mov edx, [K(nins)]
  cmp edx, [ko_big]
  lea rdx, [.more]
  lea r9, [.few]
  jb .size
  lea rdx, [.moreb]
  lea r9, [.fewb]
.size:
  cmp byte [K(nloops)], 0
  cmove rdx, r9
  mov r8d, 5
  mov r10d, 16
  mov r9d, [K(nins)]
  cmp r9d, [ko_big]
  jb .m
  mov r10d, [ko_regn]
.m:
  dec r10d
  js .out
  movzx r9d, byte [rdx]
  inc rdx
  cmp r9d, 16
  jae .out
  cmp ecx, r8d
  jle .out
  bts eax, r9d
  inc r8d
  jmp .m
.out:
  mov [K(amask)], eax
  bt eax, 13
  jnc .r13
  mov byte [K(needva)], 1
.r13:
  pop rbx
  ret
.few:        db HBX, 11, 0xff
.fewb:       db HBX, 0xff
.moreb:      db HBX, 14, 13, 0xff
.more:       db HBX, 11, HDI, 14, 13, 0xff

; ── the ways between the blocks ─────────────────────────────────────────────────────────────────
; A block is made once, for the state in its snapshot.  The first way to it that is made decides that:
;   one way in           the state as it is there
;   several              the same, but only in forms any other way can give it (ko_weaken)
;   a loop's head        what the loop uses, in registers and in the forms it leaves them in (ko_header)
; and every later way makes its state the same (ko_conform).  A way back to a loop's head looks whether the
; check is due (r15 against the limit): a loop leaves there, as an ordinary block does at its entry.

section .bss
KO_MAXW      equ 1024
KO_LATE      equ 0x10000                          ; (ko_fxb) a header's late stub
ko_wa_ptr:   array KO_MAXW * 8                    ; the region's ways out: their jumps' rel32s ...
ko_wo:       resd KO_MAXW                         ; ... and where to: kj_wayo's offsets ...
ko_wp:       resb KO_MAXW                         ; ... from the start of this page
alignb 8
ko_gj:       resq 32                              ; the entry's guards' jumps
ko_io:       resd KO_MAXI                         ; (the profiler's log) each instruction's code, from the
                                                  ; region's start
ko_mvs:      resb 16                              ; ko_moves: where each register comes from ...
ko_mvf:      resb 16                              ; ... 1: movsxd, 2: mov r32
section .text

; ko_fix: the rel32 at rax goes to block ecx (KO_LATE + it: to its late stub), when that is known.
; Clobbers rdx, r8.
ko_fix:
  mov edx, [K(nfx)]
  cmp edx, KO_MAXFX
  jae ko_fail
  mov r8, [ko_fxa_ptr]
  mov [r8 + rdx*8], rax
  mov r8, [ko_fxb_ptr]
  mov [r8 + rdx*4], ecx
  inc dword [K(nfx)]
  ret
ko_fail:
  mov byte [K(fail)], 1
  ret
; ko_addway: ... leaves the region, for edx, an offset from the page's start.  Clobbers rcx, r8.
ko_addway:
  mov ecx, [K(nway)]
  cmp ecx, KO_MAXW
  jae ko_fail
  mov r8, [ko_wa_ptr]
  mov [r8 + rcx*8], rax
  lea r8, [ko_wo]
  mov [r8 + rcx*4], edx
  lea r8, [ko_wp]
  mov eax, [K(curp)]
  mov [r8 + rcx], al
  inc dword [K(nway)]
  ret
; ko_pad: with threads, the rel32 that starts ecx bytes from here lies inside an aligned quadword
; (r4kjit.asm .pad).  Clobbers rax, rcx.
ko_pad:
  cmp dword [r14 + r4k_ctx_t.mt], 0
  je .out
  add ecx, edi
  and ecx, 7
  cmp ecx, 4
  jbe .out
  neg ecx
  add ecx, 8
  lea rax, [kj_nops]
  mov eax, [rax + rcx*8]
  mov [rdi], eax
  add rdi, rcx
.out:
  ret

; ko_state0: the state at the region's entry: all in memory.  Clobbers rax, rcx, rdx.
ko_state0:
  push rdi
  lea rdi, [K(vloc)]
  xor eax, eax
  mov ecx, KS_BYTES
  rep stosb
  mov al, KV_NONE
  lea rdi, [K(vloc)]
  mov ecx, 64
  rep stosb
  lea rdi, [K(floc)]
  mov ecx, 32
  rep stosb
  lea rdi, [K(hx)]
  mov ecx, 16
  rep stosb
  lea rdi, [K(gbase)]
  mov ecx, KO_NG
  rep stosb
  mov word [K(hx)], KV_KEEP | KV_KEEP << 8
  mov byte [K(vfl)], KF_CONST | KF_SMALL
  mov edx, [K(amask)]
.h:                                               ; (ecx = 0)
  mov al, KV_KEEP
  bt edx, ecx
  jnc .h1
  mov al, KV_NONE
.h1:
  mov [K(hv) + rcx], al
  inc ecx
  cmp ecx, 16
  jb .h
  pop rdi
  ret

; ko_ssave, ko_srest: the state aside, and back.  ko_snapp: rax = block eax's snapshot.
; Clobber rax, rcx.
ko_ssave:
  push rsi
  push rdi
  lea rsi, [K(vloc)]
  lea rdi, [ko_tmpks]
  mov ecx, KS_BYTES / 8
  rep movsq
  pop rdi
  pop rsi
  ret
ko_srest:
  push rsi
  push rdi
  lea rsi, [ko_tmpks]
  lea rdi, [K(vloc)]
  mov ecx, KS_BYTES / 8
  rep movsq
  pop rdi
  pop rsi
  ret
ko_snapp:
  imul eax, eax, KS_BYTES
  mov rcx, [ko_snap_ptr]
  add rax, rcx
  ret

; ko_dropdead: what K(lvb) and K(flvb) don't have is given up, without code.  Clobbers rax, rcx, r8, r9.
ko_dropdead:
  mov r8, [K(lvb)]
  mov ecx, 1
.v:
  bt r8, rcx
  jc .n
  call ko_drop
.n:
  inc ecx
  cmp ecx, KV_COND
  jb .v
  mov r8, [K(flvb)]
  mov rax, r8
  shr rax, 32
  or r8d, eax
  xor ecx, ecx
.f:
  bt r8d, ecx
  jc .fn
  call ko_fdrop
.fn:
  inc ecx
  cmp ecx, 32
  jb .f
  xor r8d, r8d
  mov rcx, [K(lvb)]
.g:
  movzx eax, byte [K(gbase) + r8]
  cmp eax, 32
  jae .gn
  bt rcx, rax
  jc .gn
  call ko_gend
.gn:
  inc r8d
  cmp r8d, KO_NG
  jb .g
  ret

; ko_way: the way eax (a block, or KO_OUT + an offset): code that makes the state the block's.  CF = 0: a jump to
; block K(eb) is still to come; CF = 1: it is there (a way out, a loop's way back).  The state is used up.
; Keeps rbx, rsi; clobbers the rest.
ko_way:
  cmp eax, KO_MAXB
  jae ko_wayout
  push rbx
  push rsi
  mov [K(eb)], eax
  mov ebx, eax
  mov r8d, eax
  BBP rsi, r8                                     ; rsi = the block
  mov [K(ebp)], rsi
  xor eax, eax
  mov [K(lock)], eax
  mov [K(lockx)], eax
  mov [K(lockz)], eax
  mov [K(nj)], eax
  mov eax, [K(cend)]                              ; (nothing of this block is to come)
  mov [K(ci)], eax
  lea r15, [ko_spare]
  xor eax, eax
  mov [r15 + ko_ins.use], rax
  mov [r15 + ko_ins.def], rax
  mov [r15 + ko_ins.fuse], rax
  mov [r15 + ko_ins.fdef], rax
  mov rax, [rsi + ko_bb.in]
  mov [K(lvb)], rax
  mov [r15 + ko_ins.live], rax
  mov rax, [rsi + ko_bb.fin]
  mov [K(flvb)], rax
  mov [r15 + ko_ins.flive], rax
  cmp byte [rsi + ko_bb.has], 0
  jne .later
  mov eax, [rsi + ko_bb.ord]                      ; (its turn has passed, and no way had led there)
  cmp eax, [K(cord)]
  jg .first
  mov eax, [rsi + ko_bb.w]                        ; (from the start of this block's page)
  mov ecx, eax
  shr ecx, 10
  and ecx, KO_NP - 1
  and eax, 1023
  shl eax, 2
  add eax, [K(pva) + rcx*8]
  mov ecx, [K(curp)]
  sub eax, [K(pva) + rcx*8]
  add eax, KO_OUT
  pop rsi
  pop rbx
  jmp ko_wayin
.first:
  cmp byte [rsi + ko_bb.hdr], 0
  jne .hdr
  call ko_dropdead
  cmp dword [rsi + ko_bb.npred], 1
  jbe .snap
  call ko_weaken
  jmp .snap
.hdr:
  push qword [K(lcp)]
  push qword [K(hsn)]
  call ko_header
  pop qword [K(hsn)]
  pop qword [K(lcp)]
.snap:
  mov eax, ebx
  call ko_snapp
  push rsi
  push rdi
  mov rdi, rax
  lea rsi, [K(vloc)]
  mov ecx, KS_BYTES / 8
  rep movsq
  pop rdi
  pop rsi
  mov byte [rsi + ko_bb.has], 1
  jmp .open
.later:
  call ko_conform
  cmp qword [rsi + ko_bb.code], 0
  je .open
  cmp byte [K(xend)], 0                           ; (exact ends: every block looks for itself)
  jne .open
  bt dword [K(amask)], 14                         ; back to a loop's head: is the check due?
  jc .lim
  ERR XCMP | XW, 15, 14
  jmp .cc
.lim:
  ERM XCMP | XW, 15, HBP, r4k_t.ko_lim
.cc:
  mov cl, CC_b
  call x_jcc
  mov ecx, ebx
  call ko_fix
  call x_jmp
  lea ecx, [rbx + KO_LATE]
  call ko_fix
  pop rsi
  pop rbx
  stc
  ret
.open:
  pop rsi
  pop rbx
  clc
  ret

; ko_wayout: the way eax (KO_OUT + an offset) out of the region: all state goes back, and a jump that is a way
; as an ordinary block's are (r4kjit.asm "ends and exits").  CF = 1.  ko_wayin: to a block that is one of the
; region's but has no code here: only what is live there (K(lvb), K(flvb)) goes back; the rest may have been
; dropped before.
ko_wayout:
  mov rdx, KV_ALL
  mov [K(lvb)], rdx
  or qword [K(flvb)], -1
ko_wayin:
  sub eax, KO_OUT
  push rax
  call ko_wball
  call ko_contract
  mov r8d, [K(pend)]
  call ko_addnow
  call ko_vexit
  mov ecx, 1
  call ko_pad
  call x_jmp
  pop rdx
  call ko_addway
  stc
  ret

; ko_last: the way eax ends the block being made: code for it here, and no jump if its block is the next one.
; Keeps rbx, rsi.
ko_last:
  call ko_way
  jc .out
  mov eax, [K(cord)]
  inc eax
  cmp eax, [K(nord)]
  jae .jmp
  lea rdx, [ko_ord]
  mov eax, [rdx + rax*4]
  cmp eax, [K(eb)]
  jne .jmp
  imul eax, eax, ko_bb_size
  mov rdx, [ko_b_ptr]
  cmp qword [rdx + rax + ko_bb.code], 0
  je .out
.jmp:
  call x_jmp
  mov ecx, [K(eb)]
  jmp ko_fix
.out:
  ret

; ko_free: CF = 1: a host register holds nothing.  Clobbers rax.
ko_free:
  xor eax, eax
.h:
  cmp byte [K(hv) + rax], KV_NONE
  je .yes
  inc eax
  cmp eax, 16
  jb .h
  clc
  ret
.yes:
  stc
  ret

; ko_weaken: the state becomes one that every way to block K(ebp) can make: no constants, and each register in
; one form: the one it has for a 32-bit value, whole for others.
ko_weaken:
  push rbx
  push rsi
  mov rsi, [K(ebp)]
  mov ebx, 1
.v:
  mov ecx, ebx
  test byte [K(vfl) + rbx], KF_CONST
  jz .reg
  call ko_free
  jc .mat
  mov r9d, [K(vcon) + rbx*4]
  call ko_wcon
  mov byte [K(vfl) + rbx], 0
  jmp .n
.mat:
  call ko_need
.reg:
  movzx eax, byte [K(vloc) + rbx]
  cmp eax, 16
  jae .n
  mov rdx, [rsi + ko_bb.s32]
  bt rdx, rbx
  jc .s32
  test byte [K(vfl) + rbx], KF_CANON
  jnz .whole
  call ko_canon
.whole:
  and byte [K(vfl) + rbx], ~(KF_S32 | KF_ZEXT)
  jmp .n
.s32:
  test byte [K(vfl) + rbx], KF_CANON              ; (both: as if extended)
  jz .n
  and byte [K(vfl) + rbx], ~KF_ZEXT
.n:
  inc ebx
  cmp ebx, KV_COND
  jb .v
  xor r8d, r8d                                    ; a group that isn't in a register isn't worth it
.g:
  cmp byte [K(gbase) + r8], KV_NONE
  je .gn
  cmp byte [K(vloc) + r8 + KV_GRP], 16
  jae .gend
  cmp byte [K(vfl) + r8 + KV_GDL], 0
  je .gn
  cmp byte [K(vloc) + r8 + KV_GDL], 16
  jb .gn
.gend:
  call ko_gend
.gn:
  inc r8d
  cmp r8d, KO_NG
  jb .g
  pop rsi
  pop rbx
  ret

; ko_header: the state before the loop whose head is block K(eb): the registers it uses are loaded, as many as
; there is room for, those it uses most first; what it doesn't use goes home.  One that the loop only
; reads is whole; one that it writes has the form the loop leaves it in: a sum its low half, what is loaded all
; of it.
ko_header:
  push rbx
  push rsi
  call ko_dropdead
  mov rsi, [K(ebp)]
  mov eax, [K(eb)]
  push rax
  call ko_lmask
  pop rax
  shl eax, 7
  mov rdx, [ko_lc_ptr]
  add rdx, rax
  mov [K(lcp)], rdx
  and qword [K(hsn)], 0
  mov r8d, [K(pend)]
  call ko_addnow
  and dword [K(pend)], 0
  cmp dword [K(lst)], 0
  je .nst
  call ko_wmark
.nst:
  xor r8d, r8d
.g:
  call ko_gend
  inc r8d
  cmp r8d, KO_NG
  jb .g
  mov rbx, [K(lu)]                                ; what it has to do with, of what is live here
  or rbx, [K(ld)]
  and rbx, [K(lvb)]
  mov rax, KV_ALL & ~(3 << 26)
  and rbx, rax
  ; constants it doesn't change stay that, but those it uses as an address
  xor r11d, r11d
  mov ecx, 1
  mov r8, [K(lcp)]
.k:
  test byte [K(vfl) + rcx], KF_CONST
  jz .kn
  cmp dword [rsi + ko_bb.nfwd], 1                 ; (another way in may have another value)
  jne .kn
  mov rax, [K(ld)]
  bt rax, rcx
  jc .kn
  bt rbx, rcx
  jnc .kk
  cmp ecx, 32
  jae .kk
  cmp byte [r8 + rcx + 96], 0
  jne .kn
.kk:
  bts r11, rcx
  btr rbx, rcx
.kn:
  inc ecx
  cmp ecx, KV_COND
  jb .k
  mov [K(hkc)], r11
  ; how many there is room for: what the loop makes and uses up needs some, too, and its groups
  mov rax, [K(ld)]
  mov rdx, [K(lvb)]
  andn rax, rdx, rax
  popcnt rax, rax
  cmp eax, 3
  jbe .t1
  mov eax, 3
.t1:
  xor edx, edx
  mov ecx, 31
.t2:
  cmp byte [r8 + rcx + 96], 2
  jb .t3
  inc edx
.t3:
  dec ecx
  jnz .t2
  cmp edx, 2
  jbe .t4
  mov edx, 2
.t4:
  add eax, edx
  popcnt edx, dword [K(amask)]
  sub edx, eax
  cmp edx, 3
  jge .t5
  mov edx, 3
.t5:
  mov [K(cap)], edx
  xor r11d, r11d                                  ; the ones chosen
.pick:
  test rbx, rbx
  jz .picked
  dec dword [K(cap)]
  js .picked
  mov rdx, rbx
  xor r9d, r9d
.p1:
  tzcnt rcx, rdx
  jc .p2
  blsr rdx, rdx
  movzx eax, byte [r8 + rcx]
  cmp eax, r9d
  jle .p1
  mov r9d, eax
  mov r10d, ecx
  jmp .p1
.p2:
  test r9d, r9d                                   ; (none it uses)
  jz .picked
  btr rbx, r10
  bts r11, r10
  jmp .pick
.picked:
  mov [K(hch)], r11
  mov ebx, 1                                      ; the others go home
.e:
  mov rax, [K(hch)]
  or rax, [K(hkc)]
  bt rax, rbx
  jc .en
  mov ecx, ebx
  test byte [K(vfl) + rbx], KF_CONST
  jnz .ec
  movzx eax, byte [K(vloc) + rbx]
  cmp eax, 16
  jae .en
  call ko_evict
  jmp .en
.ec:
  mov r9d, [K(vcon) + rbx*4]
  call ko_wcon
  mov byte [K(vfl) + rbx], 0
.en:
  inc ebx
  cmp ebx, KV_COND
  jb .e
  mov ebx, 1                                      ; and these are loaded
.h:
  mov rax, [K(hch)]
  bt rax, rbx
  jnc .hn
  mov ecx, ebx
  call ko_need
  mov rdx, [K(ld)]
  bt rdx, rbx
  jc .wr
  test byte [K(vfl) + rbx], KF_CANON
  jnz .hn
  call ko_canon
  jmp .hn
.wr:
  mov rdx, [rsi + ko_bb.s32]
  bt rdx, rbx
  jnc .whole
  mov rdx, [K(ldx)]
  bt rdx, rbx
  jc .ext
  test byte [K(vfl) + rbx], KF_ZEXT
  jnz .z1
  ERR XMOV, eax, eax
.z1:
  mov byte [K(vfl) + rbx], KF_Z | KF_DIRTY
  jmp .hn
.ext:
  test byte [K(vfl) + rbx], KF_CANON
  jnz .x1
  call ko_canon
.x1:
  mov byte [K(vfl) + rbx], KF_X | KF_DIRTY
  jmp .hn
.whole:
  test byte [K(vfl) + rbx], KF_CANON
  jnz .w1
  call ko_canon
.w1:
  mov byte [K(vfl) + rbx], KF_CANON | KF_DIRTY
.hn:
  inc ebx
  cmp ebx, KV_COND
  jb .h
  call ko_fheader
  pop rsi
  pop rbx
  ret

; ko_fheader: the FPRs' part: K(fu), K(fd), rsi = the block.  A register the loop uses only as a single is one:
; its low half (the upper one is at home), or on the R10000, which clears the upper half with every single
; it writes, all of it, once that half has been looked at here (where there is one way in).
ko_fheader:
  mov rax, [K(fu)]
  or rax, [K(fd)]
  mov rcx, rax
  shr rcx, 32
  mov [K(fhi)], ecx                               ; those whose upper half it has to do with
  or ecx, eax
  mov rax, [K(flvb)]
  mov rdx, rax
  shr rdx, 32
  or eax, edx
  mov edx, eax
  mov rax, [K(fd)]
  mov r8, rax
  shr r8, 32
  or eax, r8d
  mov [K(fwr)], eax                               ; those it writes
  andn eax, edx, eax                              ; ... and uses up
  popcnt eax, eax
  cmp eax, 5
  jbe .c1
  mov eax, 5
.c1:
  neg eax
  add eax, 14
  mov [K(cap)], eax
  and ecx, edx                                    ; the candidates
  mov ebx, ecx
  mov r8, [K(lcp)]
  xor r11d, r11d
.pick:
  test ebx, ebx
  jz .picked
  dec dword [K(cap)]
  js .picked
  mov edx, ebx
  or r9d, -1
.p1:
  tzcnt ecx, edx
  jc .p2
  blsr edx, edx
  movzx eax, byte [r8 + rcx + 64]
  cmp eax, r9d
  jle .p1
  mov r9d, eax
  mov r10d, ecx
  jmp .p1
.p2:
  btr ebx, r10d
  bts r11d, r10d
  jmp .pick
.picked:
  mov [K(hch)], r11
  xor ebx, ebx
.e:
  bt dword [K(hch)], ebx
  jc .en
  cmp byte [K(floc) + rbx], 16
  jae .en
  mov ecx, ebx
  call ko_fevict
.en:
  inc ebx
  cmp ebx, 32
  jb .e
  cmp byte [K(fr10)], 0                           ; where checks leave from here (.r10), what is dirty goes home
  je .homed                                       ; before the first of them: they share a stub
  cmp dword [rsi + ko_bb.nfwd], 1
  jne .homed
  xor ebx, ebx
.o:
  bt dword [K(hch)], ebx
  jnc .on
  cmp byte [K(floc) + rbx], 16
  jae .on
  mov ecx, ebx
  call ko_fhomeit
.on:
  inc ebx
  cmp ebx, 32
  jb .o
.homed:
  xor ebx, ebx
.h:
  bt dword [K(hch)], ebx
  jnc .hn
  mov ecx, ebx
  bt dword [K(fhi)], ebx
  jc .d
  cmp byte [K(fr10)], 0
  je .single
  cmp dword [rsi + ko_bb.nfwd], 1
  je .r10
.single:                                          ; its low half
  cmp byte [K(floc) + rbx], 16
  jae .s1
  test byte [K(ffl) + rbx], KF_SGL
  jnz .s1
  call ko_fhomeit                                 ; (a whole one here: its upper half home)
  or byte [K(ffl) + rbx], KF_SGL
.s1:
  mov ecx, ebx
  mov r9d, KF_SGL
  call ko_fneed
  jmp .wr
.r10:
  cmp byte [K(floc) + rbx], 16
  jae .r1
  test byte [K(ffl) + rbx], KF_SGL
  jnz .r2
  test byte [K(ffl) + rbx], KF_HZ                 ; (known to be 0 above)
  jnz .hn
.r2:
  call ko_fhomeit
.r1:
  mov ecx, ebx
  mov r9d, KF_SGL
  call ko_fneed
  mov ecx, ebx
  call ko_fhome                                   ; cmp dword [its upper half], 0
  add r8d, 4
  mov ecx, 7
  mov eax, XO(0x83, 0, 0)
  call x_rm
  EB 0
  JTO ne
  mov byte [K(ffl) + rbx], KF_HZ                  ; (clean till the stub is made)
  jmp .hn
.d:
  xor r9d, r9d
  call ko_fneed
.wr:
  bt dword [K(fwr)], ebx
  jnc .hn
  and byte [K(ffl) + rbx], ~KF_HZ
.hn:
  inc ebx
  cmp ebx, 32
  jb .h
  cmp dword [K(nj)], 0
  je .dirty
  ; not 0 there: the interpreter runs the loop's first instruction (the check comes again next time)
  push qword [K(curp)]                            ; (its page: it may be another one)
  mov eax, [rsi + ko_bb.w]
  call ko_place
  and dword [K(lp)], 0
  mov dword [K(sth)], H_EXIT
  call ko_stubh
  pop rax
  mov [K(curp)], eax
.dirty:                                           ; what the loop writes is that when it comes back
  xor ebx, ebx
.y:
  mov eax, [K(hch)]
  and eax, [K(fwr)]
  bt eax, ebx
  jnc .yn
  or byte [K(ffl) + rbx], KF_DIRTY
.yn:
  inc ebx
  cmp ebx, 32
  jb .y
  ret

; ko_stubh: the stub for the jumps listed, which leaves through helper K(sth): in the cold part, or, there
; already, right here, jumped over.  Clobbers rax, rcx, rdx, r8-r11.
ko_stubh:
  cmp dword [K(iscold)], 0
  jne .here
  call ko_cold
  call .body
  jmp ko_hotp
.here:
  call x_jmp
  push rax
  call .body
  pop rax
  jmp x_bind
.body:
  call ko_jhere
  call ko_wball
  call ko_contract
  mov edx, [K(sth)]
  jmp ko_leave

; ko_moves: host register i = what register ko_mvs[i] holds (0xff: i stays as it is), all at once.
; K(mvx) = 1: xmm registers.  rax (xmm0) is free.
ko_moves:
  push rbx
  push rsi
.again:
  xor esi, esi                                    ; bit 0: one was made, bit 1: one has to wait
  xor ebx, ebx
.r:
  lea r8, [ko_mvs]
  cmp byte [r8 + rbx], 0xff
  je .n
  xor ecx, ecx                                    ; does another one still want what it holds?
.u:
  cmp ecx, ebx
  je .u1
  cmp [r8 + rcx], bl
  je .busy
.u1:
  inc ecx
  cmp ecx, 16
  jb .u
  movzx edx, byte [r8 + rbx]
  mov byte [r8 + rbx], 0xff
  lea r8, [ko_mvf]
  movzx eax, byte [r8 + rbx]
  mov ecx, ebx
  call .emit
  or esi, 1
  jmp .n
.busy:
  or esi, 2
.n:
  inc ebx
  cmp ebx, 16
  jb .r
  test esi, 1
  jnz .again
  test esi, 2
  jz .out
  lea r8, [ko_mvs]                                ; a ring: one of them through rax
  xor ebx, ebx
.f:
  cmp byte [r8 + rbx], 0xff
  jne .ring
  inc ebx
  jmp .f
.ring:
  xor ecx, ecx
.f1:
  cmp [r8 + rcx], bl
  jne .f2
  mov byte [r8 + rcx], 0
.f2:
  inc ecx
  cmp ecx, 16
  jb .f1
  xor ecx, ecx
  mov edx, ebx
  xor eax, eax
  call .emit
  jmp .again
.out:
  pop rsi
  pop rbx
  ret
.emit:                                            ; ecx = edx, as eax says
  cmp dword [K(mvx)], 0
  jne .x
  cmp eax, 1
  mov eax, XMOV
  ja .go
  mov eax, XMOVSXD
  je .go
  mov eax, XMOV | XW
.go:
  jmp x_rr
.x:
  xor r10d, r10d
  mov eax, XVMOVAPS
  jmp x_vrr

; ko_conform: code that makes the state the one block K(ebp) was, or will be, made for.  Where it isn't made yet,
; what this way can't give is taken out of its snapshot.
%define T(x) rsi + ko_t. %+ x
ko_conform:
  push rbx
  push rsi
  call ko_dropdead
  mov eax, [K(eb)]
  call ko_snapp
  mov rsi, rax                                    ; rsi = the snapshot
  call ko_cgroups
  ; what is home there
  mov ebx, 1
.a:
  mov ecx, ebx
  movzx eax, byte [T(vfl) + rbx]
  movzx r9d, byte [K(vfl) + rbx]
  test eax, KF_CONST                              ; (a constant there is one the loop doesn't change)
  jz .an1
  test r9d, KF_CONST                              ; (another one here can't be: no region then)
  jz .an
  mov eax, [T(vcon) + rbx*4]
  cmp eax, [K(vcon) + rbx*4]
  je .an
  mov byte [K(fail)], 1
  jmp .an
.an1:
  test r9d, KF_DIRTY
  jz .an
  cmp byte [T(vloc) + rbx], 16
  jae .ahome
  test eax, KF_DIRTY
  jnz .an
.ahome:
  test r9d, KF_CONST
  jnz .acon
  movzx eax, byte [K(vloc) + rbx]
  call ko_store
  and r9d, ~KF_DIRTY
  mov [K(vfl) + rbx], r9b
  jmp .an
.acon:
  mov r9d, [K(vcon) + rbx*4]
  call ko_wcon
  and byte [K(vfl) + rbx], ~KF_DIRTY
.an:
  inc ebx
  cmp ebx, KV_COND
  jb .a
  ; the host registers
  xor ebx, ebx
.m:
  lea r10, [ko_mvs]
  mov byte [r10 + rbx], 0xff
  movzx ecx, byte [T(hv) + rbx]
  cmp ecx, KV_N
  jae .mn
  xor edx, edx                                    ; (as it is)
  cmp ecx, KV_COND
  jae .mg
  movzx eax, byte [K(vloc) + rcx]
  cmp eax, 16
  jae .mn                                         ; (loaded, below)
  movzx r8d, byte [K(vfl) + rcx]
  test byte [T(vfl) + rcx], KF_CANON
  jz .mz
  test r8d, KF_CANON
  jnz .mh
  mov edx, 1
  jmp .mset
.mz:
  test r8d, KF_ZEXT
  jnz .mh
  mov edx, 2
  jmp .mset
.mg:                                              ; (a group's addend: from its number here)
  sub ecx, KV_GRP
  js .mn
  mov r8d, KV_GRP - 1
  cmp ecx, KO_NG
  jb .mg1
  sub ecx, KO_NG
  mov r8d, KV_GDL - 1
.mg1:
  movzx eax, byte [K(gmap) + rcx]
  add eax, r8d
  movzx eax, byte [K(vloc) + rax]
.mh:
  cmp eax, ebx
  je .mn
.mset:
  mov [r10 + rbx], al
  lea r10, [ko_mvf]
  mov [r10 + rbx], dl
.mn:
  inc ebx
  cmp ebx, 16
  jb .m
  and dword [K(mvx)], 0
  call ko_moves
  xor ebx, ebx                                    ; and those that are in memory, or known
.l:
  movzx ecx, byte [T(hv) + rbx]
  cmp ecx, KV_COND
  jae .ln
  cmp byte [K(vloc) + rcx], 16
  jb .ln
  movzx r9d, byte [T(vfl) + rcx]
  test byte [K(vfl) + rcx], KF_CONST
  jnz .lc
  mov eax, ebx
  call ko_load
  jmp .ln
.lc:
  mov r8d, [K(vcon) + rcx*4]
  mov ecx, ebx
  test r9d, KF_CANON
  jz .lz
  call x_movi
  jmp .ln
.lz:
  call x_movz
.ln:
  inc ebx
  cmp ebx, 16
  jb .l
  call ko_fconform
  mov r8d, [K(pend)]
  sub r8d, [T(pend)]
  call ko_addnow
  cmp byte [T(wmk)], 0
  je .out
  cmp byte [K(wmk)], 0
  jne .out
  mov rax, [K(ebp)]
  cmp qword [rax + ko_bb.code], 0
  jne .mark
  mov byte [T(wmk)], 0
  jmp .out
.mark:
  call ko_wmark
.out:
  pop rsi
  pop rbx
  ret

; ko_fconform: the FPRs' part.
ko_fconform:
  xor ebx, ebx
.f:
  movzx eax, byte [K(floc) + rbx]
  cmp eax, 16
  jae .fn
  mov ecx, ebx
  movzx r9d, byte [T(ffl) + rbx]
  cmp byte [T(floc) + rbx], 16
  jae .home
  test r9d, KF_DIRTY
  jz .home
  test r9d, KF_SGL                                ; (a single there, a whole one here: its upper half home)
  jz .form
  test byte [K(ffl) + rbx], KF_SGL
  jnz .form
.home:
  call ko_fhomeit
  mov ecx, ebx
  cmp byte [T(floc) + rbx], 16
  jae .fn
.form:
  mov al, [T(ffl) + rbx]
  and al, KF_HZ | KF_SGL
  cmp al, KF_HZ
  jne .form1
  mov al, [K(ffl) + rbx]                          ; a whole one with its upper half 0: the same here?
  and al, KF_HZ | KF_SGL
  cmp al, KF_HZ
  je .fn
  mov rcx, [K(ebp)]
  cmp qword [rcx + ko_bb.code], 0
  je .weak
  test al, KF_HZ                                  ; back to a loop's head: a register the loop keeps as a
  jnz .fn                                         ; single; loaded again, its upper half is still 0
  mov byte [K(fail)], 1
  jmp .fn
.weak:
  and byte [T(ffl) + rbx], ~KF_HZ
.form1:
  mov ecx, ebx
  test byte [T(ffl) + rbx], KF_SGL
  jnz .hz
  test byte [K(ffl) + rbx], KF_SGL
  jz .hz
  xor r9d, r9d                                    ; (whole there)
  call ko_fneed
.hz:
  test byte [T(ffl) + rbx], KF_HZ
  jz .fn
  test byte [K(ffl) + rbx], KF_HZ
  jnz .fn
  mov rax, [K(ebp)]
  cmp qword [rax + ko_bb.code], 0
  jne .made
  and byte [T(ffl) + rbx], ~KF_HZ
  jmp .fn
.made:
  movzx ecx, byte [K(floc) + rbx]                 ; vinsertps it, it, it: its low 32 bits alone
  mov r10d, ecx
  mov edx, ecx
  mov eax, XVINSERTPS
  call x_vrr
  EB 0x0E
.fn:
  inc ebx
  cmp ebx, 32
  jb .f
  xor ebx, ebx
.m:
  lea r10, [ko_mvs]
  mov byte [r10 + rbx], 0xff
  movzx ecx, byte [T(hx) + rbx]
  cmp ecx, 32
  jae .mn
  movzx eax, byte [K(floc) + rcx]
  cmp eax, 16
  jae .mn
  cmp eax, ebx
  je .mn
  mov [r10 + rbx], al
.mn:
  inc ebx
  cmp ebx, 16
  jb .m
  mov dword [K(mvx)], 1
  call ko_moves
  xor ebx, ebx
.l:
  movzx ecx, byte [T(hx) + rbx]
  cmp ecx, 32
  jae .ln
  cmp byte [K(floc) + rcx], 16
  jb .ln
  movzx r9d, byte [T(ffl) + rcx]
  and r9d, KF_SGL
  jnz .ld                                         ; (a whole one from home: its upper half isn't known,
  mov rax, [K(ebp)]                               ; but to a loop's head: ko_fheader)
  cmp qword [rax + ko_bb.code], 0
  jne .ld
  and byte [T(ffl) + rcx], ~KF_HZ
.ld:
  mov eax, ebx
  call ko_fload
.ln:
  inc ebx
  cmp ebx, 16
  jb .l
  ret

; ko_cgroups: K(gmap): for each group of the snapshot rsi the one here that does for it (+ 1).  One that has none is
; taken out of the snapshot, and what a group covers is what both do.
ko_cgroups:
  xor ebx, ebx
.g:
  mov byte [K(gmap) + rbx], 0
  movzx ecx, byte [T(gbase) + rbx]
  cmp ecx, 32
  jae .gn
  xor edx, edx
.s:
  cmp [K(gbase) + rdx], cl
  jne .sn
  mov al, [T(gz) + rbx]
  cmp al, [K(gz) + rdx]
  jne .sn
  cmp byte [K(vloc) + rdx + KV_GRP], 16
  jb .found
.sn:
  inc edx
  cmp edx, KO_NG
  jb .s
.drop:
  mov rax, [K(ebp)]                               ; (a loop's head has none)
  cmp qword [rax + ko_bb.code], 0
  je .d1
  mov byte [K(fail)], 1
.d1:
  mov byte [T(gbase) + rbx], KV_NONE
  lea ecx, [rbx + KV_GRP]
  call .gone
  lea ecx, [rbx + KV_GDL]
  call .gone
  jmp .gn
.found:
  mov eax, [K(glo) + rdx*4]
  cmp eax, [T(glo) + rbx*4]
  jle .lo
  mov [T(glo) + rbx*4], eax
.lo:
  mov eax, [K(ghi) + rdx*4]
  cmp eax, [T(ghi) + rbx*4]
  jge .hi
  mov [T(ghi) + rbx*4], eax
.hi:
  mov eax, [T(glo) + rbx*4]
  cmp eax, [T(ghi) + rbx*4]
  jge .drop
  mov al, [K(gst) + rdx]
  and [T(gst) + rbx], al
  mov al, [K(gmask) + rdx]
  and al, [T(gmask) + rbx]
  mov cl, [K(galn) + rdx]
  xor cl, [T(galn) + rbx]
  test cl, al
  jz .al
  xor eax, eax
.al:
  mov [T(gmask) + rbx], al
  and [T(galn) + rbx], al
  lea eax, [rdx + 1]
  mov [K(gmap) + rbx], al
  or byte [T(vfl) + rbx + KV_GRP], KF_DIRTY       ; (its home isn't written by this way)
  cmp byte [T(vfl) + rbx + KV_GDL], 0             ; its page's address: only if it is known here, too
  je .gn
  cmp byte [K(vloc) + rdx + KV_GDL], 16
  jb .gn
  lea ecx, [rbx + KV_GDL]
  call .gone
.gn:
  inc ebx
  cmp ebx, KO_NG
  jb .g
  ret
.gone:                                            ; the snapshot's virtual register ecx
  movzx eax, byte [T(vloc) + rcx]
  mov byte [T(vloc) + rcx], KV_NONE
  mov byte [T(vfl) + rcx], 0
  cmp eax, 16
  jae .g1
  mov byte [T(hv) + rax], KV_NONE
.g1:
  ret

; ── making the code ─────────────────────────────────────────────────────────────────────────────

; ko_pre: instruction K(ci) comes next: r15 = its entry, no register is locked; what is live before it, and
; where a fault in it leaves the region: at itself, or, for a delay slot, at its branch.
; Clobbers rax, rcx, rdx, r8-r10.
ko_pre:
  mov eax, [K(ci)]
  shl eax, 6
  mov r15, [ko_i_ptr]
  add r15, rax
  xor eax, eax
  mov [K(lock)], eax
  mov [K(lockx)], eax
  mov [K(lockz)], eax
  mov [K(nj)], eax
  mov ecx, [r15 + ko_ins.br]
  movzx edx, word [r15 + ko_ins.w]
  mov eax, [K(pend)]
  xor r8d, r8d                                    ; (a slot: what the branch reads, and all that lives behind
  xor r10d, r10d                                  ; it, whichever way it goes)
  cmp ecx, -1
  je .w
  shl ecx, 6
  mov r9, [ko_i_ptr]
  add r9, rcx
  movzx edx, word [r9 + ko_ins.w]
  mov r8, [r9 + ko_ins.use]
  or r8, [r9 + ko_ins.live]
  mov r10, [r9 + ko_ins.flive]
  dec eax
.w:
  and edx, 1023
  mov [K(lw)], edx
  mov [K(lp)], eax
  cmp byte [K(exact)], 0
  jne .all
  mov rdx, [r15 + ko_ins.def]
  andn rax, rdx, [r15 + ko_ins.live]
  or rax, [r15 + ko_ins.use]
  or rax, r8
  mov [K(lvb)], rax
  mov rdx, [r15 + ko_ins.fdef]
  andn rax, rdx, [r15 + ko_ins.flive]
  or rax, [r15 + ko_ins.fuse]
  or rax, r10
  mov [K(flvb)], rax
  ret
.all:
  mov rax, KV_ALL
  mov [K(lvb)], rax
  mov qword [K(flvb)], -1
  ret

; ko_place: eax = a block's key: K(curp) = its page, K(lw) = its word.  Clobbers rax.
ko_place:
  push rax
  and eax, 1023
  mov [K(lw)], eax
  pop rax
  shr eax, 10
  and eax, KO_NP - 1
  mov [K(curp)], eax
  ret

; ko_mark: (the profiler's log) instruction K(ci)'s code starts here.  Clobbers rax, rcx, rdx.
ko_mark:
  mov eax, [K(ci)]
  mov rcx, rdi
  sub rcx, [K(start)]
  lea rdx, [ko_io]
  mov [rdx + rax*4], ecx
  ret

; ko_one1: the code of instruction K(ci), which isn't a branch.  Keeps rbx, rsi.
ko_one1:
  push rbx
  push rsi
  call ko_mark
  mov rax, rdi                                    ; (room: KJ_BLOCK_MAX behind jit_limit)
  sub rax, [K(start)]
  cmp rax, KJ_BLOCK_MAX - 8192
  jbe .room
  mov byte [K(fail)], 1
  mov rdi, [K(start)]
.room:
  call ko_pre
  cmp byte [r15 + ko_ins.cls], KU_PURE            ; (nobody reads what it gives: none)
  jne .do
  mov rdx, [r15 + ko_ins.def]
  test rdx, [r15 + ko_ins.live]
  jnz .do
  mov rdx, [r15 + ko_ins.fdef]
  test rdx, [r15 + ko_ins.flive]
  jz .none
.do:
  movzx eax, byte [r15 + ko_ins.op]
  lea rdx, [ko_a]
  movzx ebx, byte [rdx + rax]
  lea rdx, [ko_h]
  call [rdx + rax*8]
.none:
  call ko_sweep
  or qword [K(lvb)], 3 << 26                      ; k0, k1: always at home (a refill in the region writes
  mov ecx, 26                                     ; them as the kernel's handler would)
  call .k
  mov ecx, 27
  call .k
  inc dword [K(pend)]
  mov rax, [K(s32)]
  call ko_s32
  mov [K(s32)], rax
  pop rsi
  pop rbx
  ret
.k:
  call ko_gkill                                   ; (nor does a check through them hold)
  movzx eax, byte [K(vloc) + rcx]
  cmp eax, 16
  jb ko_evict
  test byte [K(vfl) + rcx], KF_CONST
  jz .kr
  mov r9d, [K(vcon) + rcx*4]
  call ko_wcon
  mov byte [K(vfl) + rcx], 0
.kr:
  ret

; ko_brcmp: branch r15's compare -> eax = 2: made, and it is taken on K(cc); 1, 0: known: taken, not.
; Clobbers rcx, rdx, r8-r11.
ko_brcmp:
  push rsi
  movzx eax, byte [r15 + ko_ins.op]
  lea rdx, [ko_a]
  movzx ecx, byte [rdx + rax]
  mov [K(cc)], ecx
  lea rdx, [ko_fl]
  mov eax, [rdx + rax*4]
  test eax, OF_FP
  jnz .fp
  xor esi, esi
  test eax, OF_RT
  jz .zero
  RS
  call ko_const
  jnc .s
  mov esi, r8d
  RT
  jmp .one
.s:
  RT
  call ko_const
  jnc .two
  mov esi, r8d
.zero:
  RS
.one:                                             ; virtual register ecx with esi
  call ko_const
  jc .known
  mov edx, KV_NONE
  call ko_cmpw
  cmp dword [K(cw)], 0
  jne .o64
  call ko_need
  jmp .o1
.o64:
  call ko_need64
.o1:
  mov [K(s)], eax
  or dword [K(t)], -1
  jmp .cmp
.two:
  RS
  movzx edx, byte [r15 + ko_ins.rec + 2]
  cmp ecx, edx
  je .same
  call ko_cmpw
  call ko_need2
.cmp:
  call ko_cmp
  mov eax, 2
  pop rsi
  ret
.same:
  xor r8d, r8d
.known:                                           ; r8d with esi, by the condition
  mov ecx, [K(cc)]
  xor eax, eax
  cmp r8d, esi
  sete al
  cmp ecx, CC_e
  je .k1
  cmp r8d, esi
  setne al
  cmp ecx, CC_ne
  je .k1
  cmp r8d, esi
  setle al
  cmp ecx, CC_le
  je .k1
  cmp r8d, esi
  setg al
  cmp ecx, CC_g
  je .k1
  cmp r8d, esi
  setl al
  cmp ecx, CC_s
  je .k1
  cmp r8d, esi
  setge al
.k1:
  pop rsi
  ret
.fp:                                              ; one of the FPU's conditions
  RS
  call ko_ccbit
  movzx eax, byte [K(vloc) + rcx]
  cmp eax, 16
  jae .mem
  ERR XTEST_, eax, eax
  mov eax, 2
  pop rsi
  ret
.mem:
  call ko_home                                    ; cmp byte [its home], 0
  mov ecx, 7
  mov eax, XO(0x80, 0, 0)
  call x_rm
  EB 0
  mov eax, 2
  pop rsi
  ret

; ko_xcheck: exact ends (r4k_ctx_t.jit_soft 0): a block runs only if all of it fits before the check.
; rsi = the block.
ko_xcheck:
  and dword [K(xn)], 0
  cmp byte [K(xend)], 0
  je .out
  mov eax, [rsi + ko_bb.first]
  shl eax, 6
  mov r15, [ko_i_ptr]
  add r15, rax
  mov eax, [rsi + ko_bb.n]
  cmp byte [rsi + ko_bb.term], KT_LIKELY          ; (with the slot, which is a block of its own)
  jne .n
  inc eax
.n:
  add eax, [K(pend)]
  mov [K(xn)], eax
  cmp dword [r15 + ko_ins.br], -1
  jne .out
  ERM XLEA_ | XW, HAX, 15, [K(xn)]
  bt dword [K(amask)], 14
  jc .lim
  ERR XCMP | XW, HAX, 14
  jmp .cc
.lim:
  ERM XCMP | XW, HAX, HBP, r4k_t.ko_lim
.cc:
  and dword [K(nj)], 0
  JTO a
  mov rax, [rsi + ko_bb.in]
  mov [K(lvb)], rax
  mov rax, [rsi + ko_bb.fin]
  mov [K(flvb)], rax
  mov eax, [rsi + ko_bb.w]
  call ko_place
  mov eax, [K(pend)]
  mov [K(lp)], eax
  mov dword [K(sth)], H_LATE
  jmp ko_stubh
.out:
  ret

; ko_gen: the region's blocks.  K(fail) if it can't be made.  Clobbers all but rbp, r12-r14.
ko_gen:
  or dword [K(cord)], -1
  xor eax, eax
  mov [K(ci)], eax
  mov [K(cend)], eax
  mov rax, [ko_lc_ptr]
  lea rax, [rax + KO_MAXB*128]
  mov [K(lcp)], rax
  and qword [K(hsn)], 0
  mov rax, [K(s32g)]
  mov rcx, KO_S32A
  or rax, rcx
  UNLESS_R3K .n3k
  or rax, -1
.n3k:
  mov [K(s32)], rax
  mov eax, [K(b0)]
  call ko_last
  and dword [K(cord)], 0
.block:
  cmp byte [K(fail)], 0
  jne .out
  mov ebx, [K(cord)]
  cmp ebx, [K(nord)]
  jae .done
  lea rdx, [ko_ord]
  mov eax, [rdx + rbx*4]
  mov [K(cb)], eax
  mov r8d, eax
  BBP rsi, r8                                     ; rsi = the block
  mov eax, [rsi + ko_bb.w]
  call ko_place
  cmp byte [rsi + ko_bb.has], 0
  je .next
  mov [rsi + ko_bb.code], rdi
  mov eax, [K(cb)]
  call ko_snapp
  push rsi
  push rdi
  mov rsi, rax
  lea rdi, [K(vloc)]
  mov ecx, KS_BYTES / 8
  rep movsq
  pop rdi
  pop rsi
  mov eax, [rsi + ko_bb.loop]                     ; the loop around it: how often it uses each register,
  xor r8d, r8d                                    ; and the state at its head
  cmp eax, -1
  je .noloop
  mov ecx, eax
  imul ecx, ecx, ko_bb_size
  mov rdx, [ko_b_ptr]
  cmp byte [rdx + rcx + ko_bb.has], 0
  je .loop1
  push rax
  call ko_snapp
  mov r8, rax
  pop rax
  jmp .loop1
.noloop:
  mov eax, KO_MAXB
.loop1:
  mov [K(hsn)], r8
  shl eax, 7
  mov rdx, [ko_lc_ptr]
  add rdx, rax
  mov [K(lcp)], rdx
  mov eax, [rsi + ko_bb.first]
  mov [K(ci)], eax
  add eax, [rsi + ko_bb.n]
  mov [K(cend)], eax
  movzx ebx, byte [rsi + ko_bb.term]
  lea rdx, [.tail]
  movzx ecx, byte [rdx + rbx]
  sub eax, ecx
  mov [K(cbody)], eax
  mov rax, [rsi + ko_bb.s32]
  mov [K(s32)], rax
  call ko_xcheck
.i:
  mov eax, [K(ci)]
  cmp eax, [K(cbody)]
  jge .term
  call ko_one1
  inc dword [K(ci)]
  cmp byte [K(fail)], 0
  jne .out
  jmp .i
.term:
  mov [rsi + ko_bb.eoff], rdi
  cmp ebx, KT_FALL
  je .t1
  call ko_mark
.t1:
  lea rdx, [.tt]
  movsxd rcx, dword [rdx + rbx*4]
  add rcx, rdx
  call rcx
  mov [rsi + ko_bb.cend], rdi
.next:
  inc dword [K(cord)]
  jmp .block
.out:
  ret
.done:
  jmp ko_resolve
.tail: db 0, 2, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2
align 4
.tt:   dd kt_fall - .tt, kt_cond - .tt, kt_likely - .tt, kt_goto - .tt, kt_jal - .tt, kt_jalr - .tt
       dd kt_jr - .tt, kt_jx - .tt, kt_call - .tt, kt_retc - .tt, kt_ret - .tt, kt_icall - .tt

; ko_resolve: the jumps between the blocks, and the stubs the loops' heads leave by when the check is due.
ko_resolve:
  xor ebx, ebx
.f:
  cmp ebx, [K(nfx)]
  jae .out
  mov rdx, [ko_fxb_ptr]
  mov eax, [rdx + rbx*4]
  mov ecx, eax
  and ecx, KO_LATE - 1
  BBP rsi, rcx
  mov rdx, [rsi + ko_bb.code]
  test eax, KO_LATE
  jz .to
  mov rdx, [rsi + ko_bb.late]
  test rdx, rdx
  jnz .to
  ; the state is the one at its head, all instructions counted
  lea eax, [rax - KO_LATE]
  call ko_snapp
  push rsi
  push rdi
  mov rsi, rax
  lea rdi, [K(vloc)]
  mov ecx, KS_BYTES / 8
  rep movsq
  pop rdi
  pop rsi
  mov rax, [rsi + ko_bb.in]
  mov [K(lvb)], rax
  mov rax, [rsi + ko_bb.fin]
  mov [K(flvb)], rax
  mov eax, [rsi + ko_bb.w]
  call ko_place
  and dword [K(lp)], 0
  and dword [K(nj)], 0
  mov dword [K(sth)], H_LATE
  call ko_cold
  mov [rsi + ko_bb.late], rdi
  call ko_stubh.body
  call ko_hotp
  mov rdx, [rsi + ko_bb.late]
.to:
  test rdx, rdx                                   ; (a block that was never made)
  jz .bad
  mov rax, [ko_fxa_ptr]
  mov rax, [rax + rbx*8]
  call x_to
  inc ebx
  jmp .f
.bad:
  mov byte [K(fail)], 1
.out:
  ret

; the blocks' ends (rsi = the block; K(ci) = its branch)
kt_fall:
  mov eax, [rsi + ko_bb.s1]
  jmp ko_last
; ko_slot: the branch is counted, and its delay slot's code made.  Then r15 = the branch's entry, and what is
; live is what is live behind the slot.
ko_slot:
  inc dword [K(ci)]
  inc dword [K(pend)]
  call ko_one1
  mov [rsi + ko_bb.eoff], rdi
  mov eax, [K(ci)]
  shl eax, 6
  mov r15, [ko_i_ptr]
  add r15, rax
  mov rax, [r15 + ko_ins.live]
  mov [K(lvb)], rax
  mov rax, [r15 + ko_ins.flive]
  mov [K(flvb)], rax
  cmp byte [K(exact)], 0
  je .l
  mov rax, KV_ALL
  mov [K(lvb)], rax
  or qword [K(flvb)], -1
.l:
  sub r15, ko_ins_size
  xor eax, eax
  mov [K(lock)], eax
  mov [K(lockx)], eax
  mov [K(lockz)], eax
  mov [K(nj)], eax
  ret
kt_goto:
  call ko_slot
  mov eax, [rsi + ko_bb.s0]
  jmp ko_last

kt_cond:
  push rbx
  call ko_pre
  mov byte [K(bcond)], 0
  mov rax, [r15 + ko_ins_size + ko_ins.def]       ; the slot writes what it compares: the compare first,
  test rax, [r15 + ko_ins.use]                    ; its result in a register of its own
  jz .slot
  call ko_brcmp
  lea ecx, [rax + 1]
  mov [K(bcond)], cl
  cmp eax, 2
  jne .slot
  mov eax, XSETCC
  or eax, [K(cc)]
  xor ecx, ecx
  xor edx, edx
  call x_rr
  mov ecx, KV_COND
  call ko_allocv
  mov [K(d)], eax
  ERR XMOVZX8, [K(d)], HAX
  mov ecx, KV_COND
  mov eax, [K(d)]
  mov edx, KF_SMALL
  call ko_bindg
.slot:
  call ko_slot
  movzx eax, byte [K(bcond)]
  dec eax
  js .cmp
  cmp eax, 2
  jne .have
  mov ecx, KV_COND
  call ko_need
  ERR XTEST_, eax, eax
  mov ecx, KV_COND
  call ko_drop
  mov dword [K(cc)], CC_ne
  mov eax, 2
  jmp .have
.cmp:
  call ko_brcmp
.have:
  mov ebx, eax
  call ko_ends
  pop rbx
  ret
kt_likely:
  push rbx
  call ko_pre
  call ko_brcmp
  mov ebx, eax
  inc dword [K(pend)]
  call ko_ends
  pop rbx
  ret

; ko_ends: the two ways on from block rsi, ebx = ko_brcmp's answer: ko_bb.s0 when taken, else ko_bb.s1.
ko_ends:
  mov eax, [rsi + ko_bb.s1]
  test ebx, ebx
  jz ko_last
  mov eax, [rsi + ko_bb.s0]
  cmp ebx, 1
  je ko_last
  cmp eax, KO_MAXB
  jae .ahead
  mov r8d, eax
  BBP r9, r8
  cmp qword [r9 + ko_bb.code], 0
  je .ahead
  mov ecx, [K(cc)]                                ; back to a loop's head: its code here, and the way on
  xor ecx, 1                                      ; jumps over it
  call x_jcc
  push rax
  call ko_ssave
  mov eax, [rsi + ko_bb.s0]
  call ko_way
  jc .b1
  call x_jmp
  mov ecx, [K(eb)]
  call ko_fix
.b1:
  call ko_srest
  pop rax
  call x_bind
  mov eax, [rsi + ko_bb.s1]
  jmp ko_last
.ahead:                                           ; what it needs on the way: in the cold part
  mov ecx, [K(cc)]
  call x_jcc
  push rax
  call ko_ssave
  call ko_cold
  push rdi
  mov eax, [rsi + ko_bb.s0]
  call ko_way
  pop rdx
  pop rax                                         ; the jump's rel32
  jc .own
  cmp rdx, rdi
  je .none                                        ; (nothing: straight there)
  push rax
  push rdx
  call x_jmp
  mov ecx, [K(eb)]
  call ko_fix
  pop rdx
  pop rax
.own:
  call x_to
  jmp .on
.none:
  mov ecx, [K(eb)]
  call ko_fix
.on:
  call ko_hotp
  call ko_srest
  mov eax, [rsi + ko_bb.s1]
  jmp ko_last

; the ends that leave: calls, returns, jumps.  All goes home, then it is r4kjit.asm's end.
kt_jal:
  call ko_slot
  mov ecx, 31
  call ko_allout
  mov ecx, 31
  call ko_link
  jmp ko_endd
kt_jx:
  call ko_slot
  mov ecx, 32
  call ko_allout
  jmp ko_endd
kt_jalr:
  call ko_slot
  RD
  call ko_allout
  RD
  call ko_link
  ENDT t_end_call
  jmp ko_endt
kt_jr:
  call ko_slot
  mov ecx, 32
  call ko_allout
  mov edx, t_end_jmp_d
  cmp byte [r15 + ko_ins.rec + 1], 31
  jne ko_endt
  mov edx, t_end_ret_d
  jmp ko_endt

; the ends that stay: calls of functions the region has, and their returns.  The call's link goes straight to
; $ra's home, where the function's ways out want it.
kt_call:
  call ko_slot
  call ko_setra
  mov eax, [rsi + ko_bb.s0]
  jmp ko_last
kt_retc:
  call ko_slot
  mov eax, [rsi + ko_bb.s0]
  jmp ko_last
kt_ret:                                           ; ... if it goes there
  call ko_slot
  mov eax, [rsi + ko_bb.w]
  shr eax, KO_KCX
  imul eax, eax, ko_cx_size
  lea rdx, [ko_cxs]
  mov rax, [rdx + rax + ko_cx.rpc]
  mov ecx, 31
  call ko_cmppc
  call ko_else
  mov ecx, 32
  call ko_allout
  mov edx, t_end_jmp_d                            ; (no level of the host's return stack is this call's)
  call ko_endtc
  call ko_hotp
  call ko_srest
  mov eax, [rsi + ko_bb.s0]
  jmp ko_last
kt_icall:
  call ko_slot
  mov r8d, [rsi + ko_bb.s0]
  BBP rdx, r8
  mov eax, [rdx + ko_bb.w]
  shr eax, KO_KCX
  imul eax, eax, ko_cx_size
  lea rdx, [ko_cxs]
  mov rax, [rdx + rax + ko_cx.pc]
  RS
  call ko_cmppc
  call ko_else
  RD
  call ko_allout
  RD
  call ko_link
  ENDT t_end_call
  call ko_endtc
  call ko_hotp
  call ko_srest
  call ko_setra
  mov eax, [rsi + ko_bb.s0]
  jmp ko_last
; ko_setra: $ra = the pc behind the slot of the call r15.  Clobbers rax, rcx, rdx, r8-r11.
ko_setra:
  mov ecx, 31
  call ko_gkill
  call ko_drop
  movzx eax, word [r15 + ko_ins.w]
  and eax, 1023
  mov edx, [K(curp)]
  mov rdx, [K(pva) + rdx*8]
  lea rax, [rdx + rax*4 + 8]
  movsxd r9, eax
  cmp r9, rax
  je ko_wcon
  mov ecx, HAX
  call x_movq
  mov ecx, 31
  call ko_home
  mov ecx, HAX
  mov eax, XMOVS | XW
  jmp x_rm
; ko_cmppc: compare virtual register ecx, all of it, with the pc rax.  Clobbers rax, rcx, rdx, r8-r11.
ko_cmppc:
  push rax
  call ko_need64
  pop rcx
  movsxd r8, ecx
  cmp r8, rcx
  jne .wide
  mov edx, eax
  mov ecx, 7
  mov eax, XW
  jmp x_ri
.wide:
  push rax
  mov rax, rcx
  mov ecx, HAX
  call x_movq
  pop rcx
  mov edx, HAX
  mov eax, XCMP | XW
  jmp x_rr
; ko_else: where the compare says no, on in the cold part: its code comes now, the state goes aside for the
; rest (ko_hotp, ko_srest).  Clobbers rax, rcx, rdx.
ko_else:
  mov cl, CC_ne
  call x_jcc
  mov [K(tgt)], rax
  call ko_ssave
  call ko_cold
  mov rax, [K(tgt)]
  jmp x_bind
; ko_endtc: ko_endt in the cold part: the template's own COLD part goes behind it there.
KO_ENDTC     equ 256
ko_endtc:
  lea rax, [rdi + KO_ENDTC]
  mov [r14 + r4k_ctx_t.jit_cold], rax
  push rax
  call ko_endt
  pop rax
  cmp rdi, rax
  jbe .ok
  mov byte [K(fail)], 1
.ok:
  mov rdi, [r14 + r4k_ctx_t.jit_cold]
  ret
; ko_endt: r4kjit.asm's end template edx, and its ways.
ko_endt:
  call ko_vexit
  push rbx
  push rdx
  movzx eax, word [r15 + ko_ins.w]
  and eax, 1023
  lea eax, [rax*4 + 8]
  mov [kj_val + K_NEXT*4], eax
  and dword [kj_nway], 0
  pop rdx
  call ko_put
  xor ebx, ebx
.w:
  cmp ebx, [kj_nway]
  jae .out
  lea rax, [kj_wayo]
  mov edx, [rax + rbx*4]
  lea rax, [kj_waya]
  mov rax, [rax + rbx*8]
  call ko_addway
  inc ebx
  jmp .w
.out:
  pop rbx
  ret
; ko_allout: all state goes home but virtual register ecx (32: none), which the end writes; for JR and JALR
; rcx = where they go.
ko_allout:
  mov rax, KV_ALL
  cmp ecx, 32
  jae .all
  btr rax, rcx
.all:
  mov [K(lvb)], rax
  or qword [K(flvb)], -1
  call ko_wball
  cmp byte [r15 + ko_ins.cls], KU_JR
  jb .go
  RS
  call ko_const
  jnc .reg
  mov ecx, HCX
  call x_movi
  jmp .go
.reg:
  movzx edx, byte [K(vloc) + rcx]
  cmp edx, 16
  jae .home
  mov eax, XMOV | XW
  test byte [K(vfl) + rcx], KF_CANON
  jnz .mov
  mov eax, XMOVSXD
.mov:
  mov ecx, HCX
  call x_rr
  jmp .go
.home:
  call ko_home
  mov ecx, HCX
  mov eax, XMOV | XW
  call x_rm
.go:
  call ko_contract
  mov r8d, [K(pend)]
  jmp ko_addnow
; ko_link: the call's link into guest register ecx (32: none).
ko_link:
  cmp ecx, 32
  jae .out
  lea eax, [rcx*8 - KJ_RB]
  mov [kj_val + K_RD*4], eax
  movzx eax, word [r15 + ko_ins.w]
  and eax, 1023
  lea eax, [rax*4 + 8]
  mov [kj_val + K_OFF8*4], eax
  mov edx, t_lnk_d
  jmp ko_put
.out:
  ret
; ko_endd: a JAL's end, or a J's to another page (kj_compile .ej_direct).
ko_endd:
  mov ecx, [r15 + ko_ins.rec + 4]
  mov edx, ecx
  and edx, ~0xfff
  mov [kj_val + K_JPAGE*4], edx
  mov edx, ecx
  and edx, 0xfff
  mov [kj_val + K_JTO*4], edx
  cmp byte [r15 + ko_ins.cls], KU_JAL
  jne .map
  cmp byte [K(user)], 0                           ; the kernel's own calls in kseg0
  jne .map
  mov eax, [K(curp)]
  mov rax, [K(pva) + rax*8]
  mov r8, rax
  sar r8, 29
  cmp r8, -4
  jne .map
  mov r8d, eax
  and r8d, 0xf0000000
  or r8d, ecx
  mov edx, r8d
  and edx, 0x1fffffff
  cmp rdx, [C(ram_kseg)]
  jae .map
  and r8d, -4096
  mov [kj_val + K_KTGT*4], r8d
  mov [kj_val + K_KPAGE*4], eax
  ENDT t_end_callk
  jmp ko_endt
.map:
  cmp dword [r14 + r4k_ctx_t.mt], 0               ; (threads: the records' quadword, 1: none yet)
  je .m1
  mov rax, [r14 + r4k_ctx_t.jit_cell]
  add rax, 7
  and rax, -8
  mov qword [rax], 1
  mov [kj_qcell], rax
  add rax, 8
  mov [r14 + r4k_ctx_t.jit_cell], rax
.m1:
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
  cmp byte [r15 + ko_ins.cls], KU_JAL
  jne .j
  ENDT t_end_calld
  jmp ko_endt
.j:
  ENDT t_end_j
  jmp ko_endt

; What a region rests on (2026-12-25).  Its code goes from page to page without a look at the translation: a block
; looks at the next page's whenever it goes there.  An instruction whose page isn't in the TLB must not run,
; though: IRIX relies on that when it takes an exception (r4k.asm, kj_dmiss: 2026-11-15).  So the set of pages that a
; region has code of has a number, and each CPU a stamp for each number (r4k_t.ko_stamps): the generation
; (ko_gen) in which these pages were all found in the TLB.  Another generation begins as soon as one of the
; entries that regions count on (ko_tmask) is written.  A region looks at its stamp when it is entered, and
; after a miss of its own, which may have replaced such an entry; if that is of another generation, ko_remap
; has its pages looked up again.  (At first each entry compared the pages' slots of the translation cache.  A page
; of the region's that seldom ran, lost by the TLB or in a slot that a data page wanted too, then kept the
; whole region from running: on the R3000, SPEC's crafty was slower with regions than without.)
;   Regions of the same pages share the number.  A set can have one of four (ko_num); where they are all
; taken, another set loses its own, but not its regions: the stamp also has how many sets the number stood for
; before (the salt), so two that take turns at one number only look their pages up more often.

; A set, as a region's K(pchk) has it behind it:
KS_NUM       equ 0                                ; dword: its number | its salt << 16
KS_N         equ 4                                ; word: how many pages
KS_FAIL      equ 6                                ; word: in how many generations they weren't to be had (this region)
KS_START     equ 8                                ; qword: the region
KS_PG        equ 16                               ; each page's address and record 0, sorted by address
KO_SALTS     equ 0x7fff

; ko_num: K(num), K(salt) = the number and the salt of the set in ko_set, ecx pages; K(shared) = 1: another region has
; given it to them already.  CF = 1: there is none.  Clobbers rax, rcx, rdx, rbx, r8-r11.
ko_num:
  mov r11d, ecx
  shl r11d, 4
  lea r10, [ko_set]
  xor eax, eax
  xor edx, edx
.h:
  crc32 rax, qword [r10 + rdx]
  add edx, 8
  cmp edx, r11d
  jb .h
  and eax, R4K_KO_NST / 4 - 1
  lea r9d, [rax*4]                                ; the first of its four
  xor r8d, r8d
.way:                                             ; is one of them this set's?
  mov eax, r9d
  add eax, r8d
  jz .wn                                          ; (0: no number)
  mov rdx, [ko_sown_ptr]
  mov rdx, [rdx + rax*8]
  test rdx, rdx
  jz .wn
  cmp [rdx + KS_N], cx
  jne .wn
  mov ebx, r11d
.same:
  mov rax, [r10 + rbx - 8]
  cmp rax, [rdx + rbx + KS_PG - 8]
  jne .wn
  sub ebx, 8
  jnz .same
  mov eax, [rdx + KS_NUM]
  movzx ecx, ax
  mov [K(num)], ecx
  shr eax, 16
  mov [K(salt)], eax
  mov byte [K(shared)], 1
  ret                                             ; (CF = 0)
.wn:
  inc r8d
  cmp r8d, 4
  jb .way
  xor r8d, r8d
.free:                                            ; a free one, or each in turn
  mov eax, r9d
  add eax, r8d
  jz .fn
  mov rdx, [ko_sown_ptr]
  cmp qword [rdx + rax*8], 0
  je .take
.fn:
  inc r8d
  cmp r8d, 4
  jb .free
  mov eax, [ko_snum]
  inc dword [ko_snum]
  and eax, 3
  add eax, r9d
  jnz .take
  inc eax
.take:
  mov [K(num)], eax
  mov rdx, [ko_ssalt_ptr]
  movzx eax, word [rdx + rax*2]
  mov [K(salt)], eax
  mov byte [K(shared)], 0
  cmp eax, KO_SALTS                               ; (a stamp has no room for more)
  cmc
  ret

; ko_stampc: code: are its pages as they were found (ZF)?  Clobbers eax there.  Clobbers rax, rcx, rdx, r8-r11.
ko_stampc:
  ERM XMOV, HAX, HBP, r4k_t.ko_gen
  mov r8d, [K(salt)]
  test r8d, r8d
  jz .cmp
  ERI 1, HAX, r8d, 0
.cmp:
  mov r8d, [K(num)]
  lea r8d, [r8*4 + r4k_t.ko_stamps]
  mov ecx, HAX
  mov edx, HBP
  mov eax, XCMP
  jmp x_rm

; ko_pchk: (in the cold part) K(pchk) = a routine of the region's: CF = 1: a page of its own isn't mapped as it was,
; and isn't to be had; 0: a region that needs none.  Behind it the set of its pages, for ko_remap.
; Clobbers rax, rcx, rdx, rbx, r8-r11, xmm0.
ko_pchk:
  xor eax, eax
  mov [K(pchk)], rax
  or dword [K(num)], -1
  mov ebx, 1
.c:                                               ; a page beside its entry's that is mapped?
  cmp ebx, [K(npg)]
  jae .out
  bt dword [K(pused)], ebx
  jnc .cn
  cmp byte [K(pmap) + rbx], 0
  jne .yes
.cn:
  inc ebx
  jmp .c
.yes:
  xor ebx, ebx                                    ; ko_set: those that are, by address
  xor ecx, ecx
  lea r8, [ko_set]
.pg:
  bt dword [K(pused)], ebx
  jnc .n
  cmp byte [K(pmap) + rbx], 0
  je .n
  mov rax, [K(pva) + rbx*8]
  mov edx, ecx
  shl edx, 4
.up:
  test edx, edx
  jz .at
  cmp [r8 + rdx - 16], rax
  jb .at
  vmovdqu xmm0, [r8 + rdx - 16]
  vmovdqu [r8 + rdx], xmm0
  sub edx, 16
  jmp .up
.at:
  mov [r8 + rdx], rax
  mov rax, [K(prec) + rbx*8]
  mov [r8 + rdx + 8], rax
  inc ecx
.n:
  inc ebx
  cmp ebx, [K(npg)]
  jb .pg
  mov [K(nset)], ecx
  call ko_num
  jc .nonum
  mov [K(pchk)], rdi
  call ko_stampc
  mov cl, CC_ne
  call x_jcc
  push rax
  EB 0xC3                                         ; ret (CF = 0: they are equal)
  pop rax
  call x_bind
  mov ax, 0x8D48                                  ; lea rax, [the set]
  stosw
  mov al, 0x05
  stosb
  push rdi
  add rdi, 4
  mov edx, H_KOREMAP
  mov ecx, 1
  call x_help
  add rdi, 7
  and rdi, -8
  pop rax
  mov rdx, rdi
  call x_to
  mov [K(pset)], rdi
  mov eax, [K(salt)]
  shl eax, 16
  or eax, [K(num)]
  mov [rdi + KS_NUM], eax
  mov ecx, [K(nset)]
  mov [rdi + KS_N], ecx                           ; (KS_FAIL = 0)
  mov rax, [K(start)]
  mov [rdi + KS_START], rax
  add rdi, KS_PG
  lea r8, [ko_set]
.put:
  vmovdqu xmm0, [r8]
  vmovdqu [rdi], xmm0
  add r8, 16
  add rdi, 16
  dec ecx
  jnz .put
.out:
  ret
.nonum:                                           ; (again, with one page: ko_compile)
  mov dword [ko_onepg], 1
  mov byte [K(fail)], 1
  ret

; ── the entry ───────────────────────────────────────────────────────────────────────────────────
; ko_entry: what comes before the first block: the check an ordinary block's entry makes (its first bytes
; become a jump when the page's blocks die), and what the code relies on: the mode, the FPU's, the page's
; va, and that certain registers hold 32-bit values, which are loaded by that.  Where one isn't so, the
; block the region takes the place of runs instead, behind its own entry check.
ko_entry:
  mov edx, t_enter_d
  cmp byte [K(xend)], 0
  jne .put
  mov edx, t_enter_soft_d
  cmp dword [r14 + r4k_ctx_t.mt], 0
  jne .put
  mov edx, t_enter_soft_st_d
.put:
  call ko_put
  mov rax, [kj_entx]
  mov [K(entx)], rax
  mov rax, rdi
  sub rax, [K(start)]
  mov [K(oldk)], eax                              ; (the old one's is as long)
  cmp byte [K(xend)], 0
  je .late
  mov eax, [K(b0)]                                ; its count: the longer one's
  imul eax, eax, ko_bb_size
  mov rdx, [ko_b_ptr]
  mov ecx, [rdx + rax + ko_bb.n]
  inc ecx
  mov rdx, [K(old)]
  mov eax, [rdx + 3]
  cmp eax, ecx
  cmovb eax, ecx
  mov rdx, [kj_naddr]
  mov [rdx], eax
.late:
  call ko_cold
  mov [K(tail)], rdi                              ; the end of its exits (ko_leave): which region it was
  mov ax, 0x8D48                                  ; lea rax, [its start]
  stosw
  mov al, 0x05
  stosb
  mov rax, [K(start)]
  sub rax, rdi
  sub rax, 4
  stosd
  mov edx, H_KOEXIT
  mov ecx, 1
  call x_help
  call ko_pchk
  mov rax, [K(entx)]
  call x_bind
  mov eax, [K(entry)]
  lea ecx, [rax*4]
  mov [kj_val + K_OFF*4], ecx
  lea rax, [r12 + rax*8]
  mov [kj_rec], rax
  mov edx, t_late_d
  call ko_put
  call ko_hotp
  call ko_state0
  xor eax, eax
  mov [K(lock)], eax
  mov [K(lockx)], eax
  mov [K(lockz)], eax
  mov [K(ngj)], eax
  mov [K(iscold)], eax
  bt dword [K(amask)], 14
  jnc .mode
  ERM XMOVS | XW, 14, HBP, r4k_t.ko_lim
.mode:
  cmp byte [K(eager)], 0                          ; addresses not extended, 64-bit operations: the mode
  je .m1
  cmp byte [K(has64)], 0
  je .x4
.m1:
  mov ecx, 7                                      ; cmp dword [kernel, xmode, mode, x64ok], as now
  mov r8d, r4k_t.kernel
  mov edx, HBP
  mov eax, XO(0x81, 0, 0)
  call x_rm
  mov eax, [rbp + r4k_t.kernel]
  stosd
  call .ne
.x4:
  cmp byte [K(hasx4)], 0
  je .va
  mov ecx, 7
  mov r8d, r4k_t.x4ok
  mov edx, HBP
  mov eax, XO(0x80, 0, 0)
  call x_rm
  EB 0
  mov cl, CC_e
  call .cc
.va:
  cmp byte [K(needva)], 0
  je .fp
  mov rax, [K(page)]
  movsxd r8, eax
  cmp r8, rax
  jne .va64
  ERI 7, 13, r8d, XW
  jmp .va1
.va64:
  mov ecx, HAX
  call x_movq
  ERR XCMP | XW, 13, HAX
.va1:
  call .ne
  cmp qword [K(pchk)], 0                          ; its other pages
  je .fp
  call ko_stampc
  mov cl, CC_ne
  call x_jcc
  push rax
  push rdi
  call ko_cold
  mov rax, [rsp + 8]
  call x_bind
  EB 0xE8                                         ; call its check
  mov rdx, [K(pchk)]
  sub rdx, rdi
  lea eax, [rdx - 4]
  stosd
  mov cl, CC_b
  call .cc
  call x_jmp
  pop rdx
  call x_to
  pop rax
  call ko_hotp
.fp:
  cmp byte [K(hasfp)], 0
  je .sub
  ERM XMOV, HAX, HBP, STATUS_OFF                  ; (t_fguard)
  ERI 4, HAX, R4K_SR_CU1 | R4K_SR_FR, 0
  mov eax, [rbp + STATUS_OFF]
  and eax, R4K_SR_CU1 | R4K_SR_FR
  mov r8d, eax
  mov ecx, 7
  mov edx, HAX
  xor eax, eax
  call x_ri
  call .ne
  ERM XMOV, HAX, HBP, r4k_t.fcr31
  mov r8d, [kj_val + K_FGM*4]
  or r8d, R4K_FCR31_FS
  mov ecx, 4
  mov edx, HAX
  xor eax, eax
  call x_ri
  xor r8d, r8d
  cmp byte [K(daz)], 0
  je .fs
  mov r8d, R4K_FCR31_FS
.fs:
  mov ecx, 7
  mov edx, HAX
  xor eax, eax
  call x_ri
  call .ne
  IF_R10K .sub                                    ; (t_fguard2)
  mov ecx, 7
  mov r8d, r4k_t.fp_nojit
  mov edx, HBP
  mov eax, XO(0x80, 0, 0)
  call x_rm
  EB 0
  call .ne
.sub:
  UNLESS_R3K .s32
  cmp byte [K(hassub)], 0
  je .s32
  mov ecx, 7
  mov r8d, r4k_t.partial
  mov edx, HBP
  mov eax, XO(0x83, 0, 0)
  call x_rm
  EB 0
  call .ne
.s32:
  call ko_ventry
  mov rsi, [K(s32g)]
.g:
  tzcnt rbx, rsi
  jc .gd
  blsr rsi, rsi
  lea r15, [ko_spare]
  mov ecx, ebx
  call ko_alloc
  mov [K(d)], eax
  mov ecx, ebx                                    ; movsxd r, dword [home]; cmp r, [home]
  call ko_home
  mov ecx, [K(d)]
  mov eax, XMOVSXD
  call x_rm
  mov ecx, ebx
  call ko_home
  mov ecx, [K(d)]
  mov eax, XCMP | XW
  call x_rm
  mov cl, CC_ne
  call x_jcc
  mov ecx, [K(ngj)]
  lea rdx, [ko_gj]
  mov [rdx + rcx*8], rax
  inc dword [K(ngj)]
  mov eax, [K(d)]
  mov [K(vloc) + rbx], al
  mov byte [K(vfl) + rbx], KF_X
  mov [K(hv) + rax], bl
  jmp .g
.gd:
  mov ebx, [K(ngj)]
  test ebx, ebx
  jz .out
  call ko_cold
.gj:
  dec ebx
  js .gb
  lea rax, [ko_gj]
  mov rax, [rax + rbx*8]
  call x_bind
  jmp .gj
.gb:
  call ko_contract
  call x_jmp
  call .oldb
  call ko_hotp
.out:
  ret
.ne:
  mov cl, CC_ne
.cc:                                              ; jcc (cl) to the old block, behind its check
  call x_jcc
.oldb:
  mov rdx, [K(old)]
  mov ecx, [K(oldk)]
  add rdx, rcx
  jmp x_to

; ── the check of the regions against the loop (debugging) ───────────────────────────────────────
; With ko_vfy set (1: all regions, 2: only those of user programs; the CPUs on one thread; bits 31:8 = 2^n - 1:
; the first 4,096 runs of each entry, then only one in 2^n), a region's entry keeps the CPU's state, its stores what was there before, and each way out has the interpreter do the same
; instructions again from that state and compares: the registers that count there (dead ones may be stale), and
; the memory stored to.  A difference is noted (kv_bad; the emulator lists them at its end) and what the loop
; made counts: 1 .. 31 a register, 32 HI, 33 LO, 34 FCR31, 64 + n an FPR's low half, 96 + n its upper one, 200 the
; cycle, 201 a delay slot, 300 memory.
KV_MAX       equ 65536
extern r4k_run, k_xlate, k_xlate_entry, k_exc_regs
section .bss
alignb 64
kv_pre_ptr:  array r4k_t.dtlb_own
kv_post_ptr: array r4k_t.dtlb_own
kv_loop_ptr: array r4k_t.dtlb_own
KV_NB        equ 16
kv_bad:      resq 8 * KV_NB                       ; the differences: pc, what, the region's, the loop's value, the
                                                  ; instructions, the way out, the memory's address, the cycle
kv_log_ptr:  array 2 * KV_MAX * 8                 ; the stores: a host address, what was there
kv_new_ptr:  array KV_MAX * 8
kv_pc:       resq 1
kv_now:      resq 1
kv_n:        resd 1
kv_act:      resd 1                               ; 1: a region runs; 2: the loop does
kv_mx:       resd 1
kv_fcr:      resd 1
kv_cnt_ptr:  array 65536 * 4                      ; how often each entry was used (hashed)
ko_von:      resd 1                               ; the region being made is one to check
section .text

ko_ventry:
  cmp dword [ko_von], 0
  je ko_vcall.out
  mov r8d, [K(entry)]
  shl r8d, 2
  mov ecx, HCX
  call x_movi
  lea rax, [kv_ent]
  jmp ko_vcall
; code: call rax, in rax.  Clobbers rax, rcx, rdx, r8-r11.
ko_vcall:
  mov ecx, HAX
  call x_movq
  EB 0xFF
  EB 0xD0
.out:
  ret
ko_vexit:
  cmp dword [ko_von], 0
  je ko_vcall.out
  push rdx
  EB 0x50                                         ; push rax
  mov rax, [K(lvb)]
  mov ecx, HAX
  call x_movq
  ERM XMOVS | XW, HAX, HBP, r4k_t.ko_vl
  mov rax, [K(flvb)]
  mov ecx, HAX
  call x_movq
  ERM XMOVS | XW, HAX, HBP, r4k_t.ko_vf
  lea rax, [kv_exit]
  call ko_vcall
  EB 0x58
  pop rdx
  ret
ko_vmiss:                                         ; (behind ko_miss's call)
  cmp dword [ko_von], 0
  je ko_vcall.out
  EB 0x50
  lea rax, [kv_miss]
  call ko_vcall
  EB 0x58
  ret
ko_vstore:
  cmp dword [ko_von], 0
  je ko_vcall.out
  EB 0x50
  mov ecx, HAX
  mov eax, XLEA_ | XW
  call ko_op
  EB 0x51                                         ; push rcx
  mov ecx, HCX
  lea rax, [kv_store]
  call x_movq
  EB 0xFF                                         ; call rcx
  EB 0xD1
  EB 0x59
  EB 0x58
  ret

; At run time, all with rbp = the CPU.
; kv_save: its state goes to rdi; kv_load: it comes back from rsi.  Not the TLB nor what keeps pace with it.
; Clobber rcx, rsi, rdi.
kv_save:
  mov rsi, rbp
  jmp kv_copy
kv_load:
  mov rdi, rbp
kv_copy:
  mov ecx, r4k_t.tlb_hi
  rep movsb
  add rsi, r4k_t.stat_instret - r4k_t.tlb_hi
  add rdi, r4k_t.stat_instret - r4k_t.tlb_hi
  mov ecx, r4k_t.dtlb_own - r4k_t.stat_instret
  rep movsb
  ret
kv_ent:                                           ; ecx = the entry's offset in the page r13; clobbers rax, rcx
  add rcx, r13
  push rdx
  and dword [kv_act], 0
  mov eax, ecx
  shr eax, 2
  mov edx, ecx
  shr edx, 15
  xor eax, edx
  movzx eax, ax
  mov rdx, [kv_cnt_ptr]
  inc dword [rdx + rax*4]
  mov eax, [rdx + rax*4]
  mov edx, [ko_vfy]
  shr edx, 8
  cmp eax, 4096
  jbe .do
  test eax, edx
  jz .do
  pop rdx
  ret
.do:
  pop rdx
  mov [kv_pc], rcx
  mov [kv_now], r15
  and dword [kv_n], 0
  mov dword [kv_act], 1
  push rdx
  push rsi
  push rdi
  mov rdi, [kv_pre_ptr]
  call kv_save
  pop rdi
  pop rsi
  pop rdx
  ret
kv_store:                                         ; rax = a store's host address; clobbers rax, rcx
  cmp dword [kv_act], 1
  jne kv_nop
  push rdx
  and rax, -8
  mov ecx, [kv_n]
  cmp ecx, KV_MAX
  jae .full
  shl rcx, 4
  mov rdx, [kv_log_ptr]
  add rdx, rcx
  mov [rdx], rax
  mov rax, [rax]
  mov [rdx + 8], rax
  inc dword [kv_n]
  pop rdx
  ret
.full:
  mov dword [kv_act], 0
  pop rdx
  ret
kv_nop:
  ret
kv_exc:                                           ; (r4k_t.exc_hook: rcx = the CPU)
  mov byte [rcx + r4k_t.stopreq], 1
  ret
kv_miss:                                          ; the refill's cycles aren't the region's; clobbers rax
  pushfq
  mov rax, r15
  sub rax, [C(ko_lnow)]
  add [kv_now], rax
  popfq
  ret
kv_exit:                                          ; keeps every register but rax and the flags
  cmp dword [kv_act], 1
  jne kv_nop
  push rcx
  push rdx
  push rbx
  push rsi
  push rdi
  push r8
  push r9
  push r10
  push r11
  push r12
  push r13
  push r14
  push r15
  mov r12, rsp
  and dword [kv_act], 0
  mov rax, r15
  sub rax, [kv_now]
  jz .ret
  cmp rax, 1 << 20
  ja .ret
  mov dword [kv_act], 2
  and rsp, -16
  sub rsp, 32
  stmxcsr [kv_mx]
  mov rdi, [kv_post_ptr]
  call kv_save
  call k_fcc_in
  mov [kv_fcr], eax
  mov ecx, [kv_n]                                 ; what was stored to as it was, the last first
.u:
  dec ecx
  js .undone
  mov eax, ecx
  shl eax, 4
  mov rdx, [kv_log_ptr]
  add rdx, rax
  mov r8, [rdx]
  mov rax, [rdx + 8]
  xchg rax, [r8]
  mov [rdx + 8], rax
  jmp .u
.undone:
  mov rsi, [kv_pre_ptr]
  call kv_load
  call k_fcc_in
  mov rax, [kv_now]
  mov [C(now)], rax
  mov rax, [kv_pc]
  mov [C(pc)], rax
  xor eax, eax
  mov [C(ds)], eax
  mov [C(int_req)], al
  mov [C(count_src)], rax
  dec rax
  mov [C(timer_at)], rax
  mov [C(trace_left)], rax
  lea rax, [kv_nop]
  mov [C(trace_fn)], rax
  lea rax, [kv_exc]                               ; (an exception ends it: what the guest's handler stores would stay)
  mov [C(exc_hook)], rax
  mov rcx, rbp
  mov rdx, r15
  sub rdx, [kv_now]
  mov r13, rdx
  call r4k_run
  ; the memory as each left it
  xor ecx, ecx
.m1:
  cmp ecx, [kv_n]
  jae .m2
  mov eax, ecx
  shl eax, 4
  mov rdx, [kv_log_ptr]
  mov r8, [rdx + rax]
  mov rax, [r8]
  mov rdx, [kv_new_ptr]
  mov [rdx + rcx*8], rax
  inc ecx
  jmp .m1
.m2:
  xor ecx, ecx
.m3:
  cmp ecx, [kv_n]
  jae .m4
  mov eax, ecx
  shl eax, 4
  mov rdx, [kv_log_ptr]
  mov r8, [rdx + rax]
  mov rax, [rdx + rax + 8]
  mov [r8], rax
  inc ecx
  jmp .m3
.m4:
  mov rax, [C(stat_exc)]                          ; (an exception on the way: not the same run)
  mov rdx, [kv_pre_ptr]
  cmp rax, [rdx + r4k_t.stat_exc]
  jne .skip
  mov ecx, 200
  mov rdx, r15
  mov r8, [C(now)]
  cmp rdx, r8
  jne .bad
  inc ecx
  xor edx, edx
  mov r8d, [C(ds)]
  test r8d, r8d
  jnz .bad
  mov r9, [kv_post_ptr]
  mov r9, [r9 + r4k_t.ko_vl]
  mov ecx, 1
.r:
  cmp ecx, 26                                     ; (k0, k1: a refill's)
  je .rn
  cmp ecx, 27
  je .rn
  bt r9, rcx
  jnc .rn
  mov rax, [kv_post_ptr]
  mov rdx, [rax + r4k_t.regs + rcx*8]
  mov r8, [C(regs) + rcx*8]
  cmp rdx, r8
  jne .bad
.rn:
  inc ecx
  cmp ecx, 32
  jb .r
  bt r9, KV_HI
  jnc .lo
  mov rdx, [kv_post_ptr]
  mov rdx, [rdx + r4k_t.hi]
  mov r8, [C(hi)]
  cmp rdx, r8
  jne .bad
.lo:
  inc ecx
  bt r9, KV_LO
  jnc .fc
  mov rdx, [kv_post_ptr]
  mov rdx, [rdx + r4k_t.lo]
  mov r8, [C(lo)]
  cmp rdx, r8
  jne .bad
.fc:
  inc ecx
  mov edx, [kv_fcr]
  mov r8d, [C(fcr31)]
  mov eax, edx
  xor eax, r8d
  and eax, 0x00000f83                             ; the enables, the rounding mode; FCC0
  bt r9, KV_FCC
  jnc .fc1
  mov r10d, edx
  xor r10d, r8d
  and r10d, R4K_FCR31_C
  or eax, r10d
.fc1:
  test eax, eax
  jnz .bad
  mov r9, [kv_post_ptr]
  mov r9, [r9 + r4k_t.ko_vf]
  xor r10d, r10d
.f:
  mov rax, [kv_post_ptr]
  mov rdx, [rax + r4k_t.fpr + r10*8]
  mov r8, [C(fpr) + r10*8]
  bt r9, r10
  jnc .fh
  lea ecx, [r10 + 64]
  cmp edx, r8d
  jne .bad
.fh:
  lea ecx, [r10 + 32]
  bt r9, rcx
  jnc .fn
  add ecx, 64
  shr rdx, 32
  shr r8, 32
  cmp edx, r8d
  jne .bad
.fn:
  inc r10d
  cmp r10d, 32
  jb .f
  xor r10d, r10d
  mov ecx, 300
.m5:
  cmp r10d, [kv_n]
  jae .same
  mov eax, r10d
  shl eax, 4
  mov rdx, [kv_log_ptr]
  mov r11, [rdx + rax]
  mov rdx, [r11]
  mov rax, [kv_new_ptr]
  mov r8, [rax + r10*8]
  cmp rdx, r8
  jne .bad
  inc r10d
  jmp .m5
.same:
  mov rax, [C(ctx)]
  inc qword [rax + r4k_ctx_t.jit_nkov]
  jmp .back
.skip:
  mov rax, [C(ctx)]
  inc qword [rax + r4k_ctx_t.jit_nkovs]
.back:
  mov rsi, [kv_post_ptr]
  call kv_load
.on:
  ldmxcsr [kv_mx]
  mov dword [kv_act], 0
.ret:
  mov rsp, r12
  pop r15
  pop r14
  pop r13
  pop r12
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdi
  pop rsi
  pop rbx
  pop rdx
  pop rcx
  ret
.bad:
  mov rax, [C(ctx)]                               ; noted, each region once
  mov r9, [rax + r4k_ctx_t.jit_nkobad]
  lea rbx, [kv_bad]
  mov [rax + r4k_ctx_t.jit_kobad], rbx
  mov r10, [kv_pc]
.b1:
  test r9, r9
  jz .b2
  cmp [rbx], r10
  je .noted
  add rbx, 64
  dec r9
  jmp .b1
.b2:
  cmp qword [rax + r4k_ctx_t.jit_nkobad], KV_NB
  jae .noted
  inc qword [rax + r4k_ctx_t.jit_nkobad]
  mov [rbx], r10
  mov eax, ecx
  mov [rbx + 8], rax
  mov [rbx + 16], rdx
  mov [rbx + 24], r8
  mov [rbx + 32], r13
  mov rax, [r12 + 13*8]
  mov [rbx + 40], rax
  mov [rbx + 48], r11
  mov [rbx + 56], r15
.noted:
  and ecx, ~1                                     ; (another number of instructions: as the region left it)
  cmp ecx, 200
  je .back
  mov rdi, [kv_loop_ptr]
  call kv_save
  xor ecx, ecx
.b3:
  cmp ecx, [kv_n]
  jae .b4
  mov eax, ecx
  shl eax, 4
  mov rdx, [kv_log_ptr]
  mov r8, [rdx + rax]
  mov rdx, [kv_new_ptr]
  mov rax, [rdx + rcx*8]
  mov [r8], rax
  inc ecx
  jmp .b3
.b4:
  mov rsi, [kv_post_ptr]
  call kv_load
  mov rsi, [kv_loop_ptr]
  lea rsi, [rsi + r4k_t.regs]
  lea rdi, [C(regs)]
  mov ecx, 34 * 8
  rep movsb
  mov rsi, [kv_loop_ptr]
  lea rsi, [rsi + r4k_t.fpr]
  lea rdi, [C(fpr)]
  mov ecx, 32 * 8
  rep movsb
  mov rax, [kv_loop_ptr]
  mov ecx, [rax + r4k_t.fcr31]
  mov [C(fcr31)], ecx
  mov cl, [rax + r4k_t.fcc]
  mov [C(fcc)], cl
  mov rcx, [rax + r4k_t.fcc + 1]
  mov [C(fcc) + 1], rcx
  jmp .on

; ── a region's making ───────────────────────────────────────────────────────────────────────────

; ko_links: the ways out (kj_compile .links): to the block there, or by a stub that finds it.
ko_links:
  call ko_cold
  xor ebx, ebx
.w:
  cmp ebx, [K(nway)]
  jae .out
  lea rdx, [ko_wo]
  mov edx, [rdx + rbx*4]
  mov rax, [ko_wa_ptr]
  mov rax, [rax + rbx*8]
  cmp edx, 4096
  jae .go
  lea r9, [ko_wp]                                 ; r10 = its page's record 0
  movzx r9d, byte [r9 + rbx]
  mov r10, [K(prec) + r9*8]
  mov ecx, edx
  shr ecx, 2
  test r9d, r9d
  jnz .other
  mov r8, [K(start)]                              ; (to the region's own entry)
  cmp ecx, [K(entry)]
  je .to
.other:
  mov r8, [r10 + R4K_REC_BLK + rcx*8]
  cmp r8, R4K_JCMAX
  jb .stub
  lea r9, [kj_interp]
  cmp r8, r9
  je .stub
.to:
  mov rdx, r8
  call x_to
  jmp .next
.stub:
  mov [kj_rec], rax
  lea rcx, [r10 + rcx*8]
  mov [kj_trec1], rcx
  mov [kj_val + K_NEXT*4], edx
  call x_bind
  mov edx, t_link_d
  call ko_put
  jmp .next
.go:
  mov [kj_val + K_NEXT*4], edx
  call x_bind
  mov edx, t_go_d
  call ko_put
.next:
  inc ebx
  jmp .w
.out:
  jmp ko_hotp

; ko_pages: K(pused) = the pages its blocks are in.  Code for more than one is for their addresses alone.
; Clobbers rax, rcx, rdx, r8, r9.
ko_pages:
  xor ecx, ecx
  xor edx, edx
.b:
  lea r9, [ko_ord]
  mov r8d, [r9 + rcx*4]
  BBP r9, r8
  mov eax, [r9 + ko_bb.w]
  shr eax, 10
  and eax, KO_NP - 1
  bts edx, eax
  inc ecx
  cmp ecx, [K(nord)]
  jb .b
  mov [K(pused)], edx
  cmp edx, 1
  je .out
  mov byte [K(needva)], 1
.out:
  ret

; ko_deps: each further page of the region notes it (R4K_PG_DEP: a list in ko_pgd): it goes when that page's
; blocks die (kj_kill_page).  CF = 1: no room.  With threads the caller holds the context's lock.
; Clobbers rax, rbx, rcx, rdx, r8-r10.
ko_deps:
  mov ebx, 1
  mov r8, [ko_pgd_ptr]
  mov r9, [K(start)]
.p:
  cmp ebx, [K(npg)]
  jae .out
  bt dword [K(pused)], ebx
  jnc .n
  mov rcx, [K(prec) + rbx*8]
  sub rcx, R4K_PG_REC
  mov eax, [ko_dfree]
  test eax, eax
  jz .fresh
  mov edx, eax
  shl rdx, 4
  mov r10d, [r8 + rdx + 8]
  mov [ko_dfree], r10d
  jmp .put
.fresh:
  mov eax, [ko_ndep]
  inc eax
  cmp eax, KO_NDEP
  jae .full
  mov [ko_ndep], eax
  mov edx, eax
  shl rdx, 4
.put:
  mov [r8 + rdx], r9
  mov r10d, [rcx + R4K_PG_DEP]
  mov [r8 + rdx + 8], r10d
  mov [rcx + R4K_PG_DEP], eax
.n:
  inc ebx
  jmp .p
.out:
  clc
  ret
.full:
  stc
  ret

; ko_retire: the region that starts at rax is undone, unless something else has taken its place: its entry's
; block is the one it replaced again, and its start a jump there, for the ways linked to it; a CPU inside it
; goes on.  cl: what the entry's count (R4K_PG_HOT) starts from.  With threads the caller holds the context's lock.
; A device's DMA comes here too: rbp is no CPU then.  Clobbers rax, rcx.
ko_retire:
  push rdx
  push r8
  push r9
  mov rdx, [rax - KO_HEAD + KH_REC]
  cmp [rdx + R4K_REC_BLK], rax
  jne .out
  mov r8, [kj_ctx_g]
  inc qword [r8 + r4k_ctx_t.jit_nkoout]
  mov r8, [rax - KO_HEAD + KH_HOT]
  mov [r8], cl
  mov rcx, [rax - KO_HEAD + KH_OLD]
  mov r8, [rax - KO_HEAD + KH_WAS]
  mov [rcx], r8
  mov r8, rcx                                     ; jmp the block, bytes 5-7 as they were
  sub r8, rax
  sub r8, 5
  mov r8d, r8d
  shl r8, 8
  or r8, 0xe9
  mov r9, [rax]
  shr r9, 40
  shl r9, 40
  or r8, r9
  mov [rax], r8
  mov [rdx + R4K_REC_BLK], rcx
.out:
  pop r9
  pop r8
  pop rdx
  ret

; ko_log: the region in the profiler's log: a record for each of its blocks, as kj_log's; the first one's code
; starts with the region's entry.  The kind: KO_KIND + how the block ends (KT_*).
KO_KIND      equ 64
KO_KSTUB     equ KO_KIND + 16
ko_log:
  mov r8, [r14 + r4k_ctx_t.jit_log]               ; its stubs, as a block of one instruction and all end
  cmp r8, [r14 + r4k_ctx_t.jit_log_end]
  jae .out
  mov dword [r8], 64
  mov dword [r8 + 4], 1
  mov rax, [K(cbase)]
  mov [r8 + 8], rax
  mov rax, [r14 + r4k_ctx_t.jit_cold]
  mov [r8 + 16], rax
  mov edx, [K(entry)]
  mov rax, [K(page)]
  lea rax, [rax + rdx*4]
  mov [r8 + 24], rax
  mov rax, [r12 - R4K_PG_REC]                     ; (its pa)
  lea rax, [rax + rdx*4]
  mov [r8 + 32], rax
  mov rax, [r14 + r4k_ctx_t.jit_log_tick]
  mov rax, [rax]
  mov [r8 + 40], rax
  and dword [r8 + 48], 0
  mov byte [r8 + 52], R4K_OP_SLL
  and dword [r8 + 53], 0
  mov byte [r8 + 57], KO_KSTUB
  add r8, 64
  mov [r14 + r4k_ctx_t.jit_log], r8
  xor ebx, ebx
.b:
  cmp ebx, [K(nord)]
  jae .out
  lea rdx, [ko_ord]
  mov eax, [rdx + rbx*4]
  mov r8d, eax
  BBP rsi, r8
  cmp qword [rsi + ko_bb.code], 0
  je .n
  mov r8, [r14 + r4k_ctx_t.jit_log]
  cmp r8, [r14 + r4k_ctx_t.jit_log_end]
  jae .out
  mov ecx, [rsi + ko_bb.n]
  lea eax, [rcx*4 + 48 + 5 + 7]
  add eax, ecx
  and eax, ~7
  mov [r8], eax
  mov [r8 + 4], ecx
  mov r10, [rsi + ko_bb.code]
  test ebx, ebx
  cmovz r10, [K(start)]
  mov [r8 + 8], r10
  mov rax, [rsi + ko_bb.cend]
  mov [r8 + 16], rax
  mov edx, [rsi + ko_bb.w]
  mov r9d, edx
  shr r9d, 10
  and r9d, KO_NP - 1
  and edx, 1023
  mov rax, [K(pva) + r9*8]
  lea rax, [rax + rdx*4]
  mov [r8 + 24], rax
  mov rax, [K(prec) + r9*8]
  mov rax, [rax - R4K_PG_REC]
  lea rax, [rax + rdx*4]
  mov [r8 + 32], rax
  mov rax, [r14 + r4k_ctx_t.jit_log_tick]
  mov rax, [rax]
  mov [r8 + 40], rax
  sub r10, [K(start)]                             ; (ko_io counts from the region's start)
  lea r9, [r8 + 48]
  lea r11, [r9 + rcx*4]
  mov edx, [rsi + ko_bb.first]
  mov edi, edx
  shl edi, 6
  mov r15, [ko_i_ptr]
  add r15, rdi
  lea rdi, [ko_io]
  lea rdi, [rdi + rdx*4]
  xor edx, edx
.i:
  cmp edx, ecx
  jae .d
  mov eax, [rdi + rdx*4]
  sub eax, r10d
  mov [r9 + rdx*4], eax
  mov al, [r15 + ko_ins.op]
  mov [r11 + rdx], al
  add r15, ko_ins_size
  inc edx
  jmp .i
.d:
  mov rax, [rsi + ko_bb.eoff]
  sub rax, [K(start)]
  sub eax, r10d
  mov [r11 + rcx], eax
  mov al, [rsi + ko_bb.term]
  add al, KO_KIND
  mov [r11 + rcx + 4], al
  mov eax, [r8]
  add r8, rax
  mov [r14 + r4k_ctx_t.jit_log], r8
.n:
  inc ebx
  jmp .b
.out:
  ret

;
; ko_compile - from r4k.asm's kj_late (and k_cold, when every block is to have its region: ko_all):
; make the region around the pc r13 (rbp = the CPU, r12 = its record), whose block is made already.
; The block's table entry becomes the region, and its first bytes a jump there, for the jumps other
; blocks have to it.
;   keeps rbx, rbp, rsi, rdi, r12-r15; clobbers rax, rcx, rdx, r8-r11
;   (entered with rsp = 8 mod 16)
;
ko_compile:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 64                                     ; ([rsp + 32]: jit_cell before)
  mov r14, [C(ctx)]
  mov ebx, r13d
  and ebx, 0xffc
  lea rax, [rbx*2]
  sub r12, rax                                    ; r12 = record 0 of the page
  shr ebx, 2                                      ; ebx = the word
  cmp dword [r14 + r4k_ctx_t.mt], 0               ; threads: under the context's lock, or, when another
  je .locked                                      ; CPU has it, next time
  mov eax, 1
  xchg eax, [r14 + r4k_ctx_t.lock]
  test eax, eax
  jz .locked
  dec byte [r12 - R4K_PG_REC + R4K_PG_HOT + rbx]
  jmp .ret
.locked:
  mov byte [r12 - R4K_PG_REC + R4K_PG_HOT + rbx], 0xff  ; (once, whatever comes of it)
  mov rax, [r12 + R4K_REC_BLK + rbx*8]
  cmp rax, R4K_JCMAX
  jb .out
  lea rcx, [kj_interp]
  cmp rax, rcx
  je .out
  mov rcx, [r14 + r4k_ctx_t.jit_cell]             ; room?  (no: the next block that is made sees to it)
  cmp rcx, [r14 + r4k_ctx_t.jit_cell_end]
  ja .out
  mov [rsp + 32], rcx
  mov rcx, [r14 + r4k_ctx_t.jit_cold]
  cmp rcx, [r14 + r4k_ctx_t.jit_cold_end]
  ja .out
  mov rcx, [r14 + r4k_ctx_t.jit_free]
  cmp rcx, [r14 + r4k_ctx_t.jit_limit]
  ja .out
  mov rdx, [ko_max]                               ; (debugging: so many and no more)
  test rdx, rdx
  jz .go
  cmp [ko_made], rdx
  jae .out
.go:
  and dword [ko_onepg], 0
  mov rcx, [r14 + r4k_ctx_t.nflush]               ; a flush since the last one: no page is decoded any more, and
  cmp rcx, [ko_dflush]                            ; there are no regions
  je .lists
  mov [ko_dflush], rcx
  and dword [ko_ndep], 0
  and dword [ko_dfree], 0
  mov rdx, rax
  mov rdi, [ko_sown_ptr]
  mov ecx, R4K_KO_NST
  xor eax, eax
  rep stosq
  mov rax, rdx
.lists:
  mov edx, r13d
  sub edx, [ko_pclo]
  mov ecx, [ko_pcn]
  dec ecx                                         ; (none: all of them)
  cmp edx, ecx
  ja .out
  movzx ecx, byte [ko_vfy]
  cmp ecx, 2
  jb .chk
  mov rdx, r13                                    ; (2: a user program's)
  shr rdx, 40
  cmp rdx, 1
  sbb ecx, ecx
.chk:
  mov [ko_von], ecx
  mov [rsp + 40], r13                             ; the pc
  mov [rsp + 48], rax                             ; the block
  mov ecx, [ko_size]
  mov [rsp + 56], ecx                             ; how large it may be
  mov [rsp + 60], ebx
.try:
  mov r10, [rsp + 40]
  mov r11, [rsp + 48]
  mov ebx, [rsp + 60]
  lea r13, [ko_g]
  mov rdi, r13
  xor eax, eax
  mov ecx, (ko_t_size + 7) / 8
  rep stosq
  and r10, -4096
  lea rax, [rsp + 64]                             ; (r15, as it was pushed)
  mov [K(nowat)], rax
  mov [K(page)], r10
  mov [K(pva)], r10
  mov [K(prec)], r12
  mov dword [K(npg)], 1
  mov dword [K(pused)], 1
  mov [K(old)], r11
  movzx ecx, word [r12 - R4K_PG_REC + R4K_PG_OWN + rbx*2]
  mov rax, -1
  test ecx, ecx
  jz .noown
  mov rax, [ko_rstart_ptr]
  mov rax, [rax + rcx*8]
.noown:
  mov [K(owner)], rax
  mov [K(entry)], ebx
  mov eax, [ko_pgmax]
  mov ecx, 1
  cmp dword [ko_onepg], 0
  cmovne eax, ecx
  mov [K(pgmax)], eax
  mov eax, [rsp + 56]
  mov [K(maxi)], eax
  mov ecx, [ko_maxi]
  test ecx, ecx
  jz .all
  mov eax, [ko_mpc]
  test eax, eax
  jz .bynum
  cmp eax, [rsp + 40]
  jne .all
  mov [K(maxi)], ecx
  jmp .all
.bynum:
  mov rax, [ko_made]
  inc rax
  cmp rax, [ko_max]
  jne .all
  mov [K(maxi)], ecx
.all:
  mov eax, [ko_all]
  mov [K(all)], al
  cmp byte [rbp + r4k_t.kernel], 0
  sete [K(user)]
  setne [K(eager)]
  cmp qword [r14 + r4k_ctx_t.jit_soft], 0
  sete [K(xend)]
  mov al, [K(eager)]                              ; (the kernel's registers are looked at by its own
  or al, [K(xend)]                                ; handlers: right at every way out)
  mov [K(exact)], al
  test dword [rbp + STATUS_OFF], R4K_SR_FR
  setnz al
  mov [K(fr)], al
  and al, [C(core)]                               ; (R4K_CORE_R10000: 1)
  mov [K(fr10)], al
  mov eax, [rbp + r4k_t.fcr31]
  test eax, R4K_FCR31_FS
  setnz [K(daz)]
  cmp byte [rbp + r4k_t.fp_ieee], 0               ; the FPU's, as t_fguard lets a block run
  je .nofp
  test dword [rbp + STATUS_OFF], R4K_SR_CU1
  jz .nofp
  test eax, [kj_val + K_FGM*4]
  jnz .nofp
  cmp byte [rbp + r4k_t.fp_nojit], 0
  jne .nofp
  mov byte [K(fpok)], 1
.nofp:
  mov rax, [r14 + r4k_ctx_t.jit]
  mov [kj_htab], rax
  and dword [kj_cur], 0
  and dword [kj_nfix], 0
  call ko_walk
  call ko_build
  jc .out
  call ko_order
  call ko_pages
  call ko_loops
  call ko_flow
  call ko_sguard
  call ko_sflow
  call ko_regs
  mov rax, [r14 + r4k_ctx_t.jit_cold]
  mov [K(cbase)], rax
  mov rdi, [r14 + r4k_ctx_t.jit_free]
  add rdi, KO_HEAD
  mov [K(start)], rdi
  call ko_entry
  call ko_gen
  cmp byte [K(fail)], 0
  jne .undo
  call ko_links
  cmp byte [K(fail)], 0
  jne .undo
  mov rax, [r14 + r4k_ctx_t.jit_cold]
  add rax, 15
  and rax, ~15
  mov [r14 + r4k_ctx_t.jit_cold], rax
  add rdi, 15
  and rdi, ~15
  mov [r14 + r4k_ctx_t.jit_free], rdi
  xor ecx, ecx                                    ; the words it was made from
  mov rdx, [ko_i_ptr]
.cover:
  movzx eax, word [rdx + ko_ins.w]
  mov r8d, eax
  shr r8d, 10
  mov r8, [K(prec) + r8*8]
  and eax, 1023
  bts [r8 - R4K_PG_REC + R4K_PG_COVER], eax
  add rdx, ko_ins_size
  inc ecx
  cmp ecx, [K(nins)]
  jb .cover
  call ko_deps
  jc .undo
  mov eax, [K(num)]                               ; its pages' number is theirs now
  test eax, eax
  js .nonum
  cmp byte [K(shared)], 0
  jne .nonum
  mov rcx, [K(pset)]
  mov rdx, [ko_sown_ptr]
  mov [rdx + rax*8], rcx
  mov rdx, [ko_ssalt_ptr]
  inc word [rdx + rax*2]
.nonum:
  mov eax, [ko_rid]                               ; its number: which words have it
  inc eax
  cmp eax, 0x10000
  jb .num
  mov eax, 1
.num:
  mov [ko_rid], eax
  mov rcx, [ko_rstart_ptr]
  mov rdx, [K(start)]
  mov [rcx + rax*8], rdx
  xor ebx, ebx
.own:
  mov r8d, ebx
  BBP r9, r8
  test dword [r9 + ko_bb.w], ~KO_KPG              ; (not in what it has taken in)
  jnz .ownn
  mov ecx, [r9 + ko_bb.n]
  test ecx, ecx
  jz .ownn
  mov edx, [r9 + ko_bb.first]
  shl edx, 6
  mov r8, [ko_i_ptr]
  add rdx, r8
.ownw:
  movzx r8d, word [rdx + ko_ins.w]
  mov r10d, r8d
  shr r10d, 10
  mov r10, [K(prec) + r10*8]
  and r8d, 1023
  mov [r10 - R4K_PG_REC + R4K_PG_OWN + r8*2], ax
  add rdx, ko_ins_size
  dec ecx
  jnz .ownw
.ownn:
  inc ebx
  cmp ebx, [K(nbb)]
  jb .own
  mov ebx, [K(entry)]
  mov rax, [K(start)]
  mov rdx, [K(old)]
  lea rcx, [r12 + rbx*8]                          ; its head (ko_retire)
  mov [rax - KO_HEAD + KH_REC], rcx
  mov [rax - KO_HEAD + KH_OLD], rdx
  mov rcx, [rdx]
  mov [rax - KO_HEAD + KH_WAS], rcx
  lea rcx, [r12 - R4K_PG_REC + R4K_PG_HOT + rbx]
  mov [rax - KO_HEAD + KH_HOT], rcx
  mov [r12 + R4K_REC_BLK + rbx*8], rax            ; the block: jmp the region, bytes 5-7 as they were
  sub rax, rdx                                    ; (kj_kill_page's one store)
  sub rax, 5
  mov eax, eax
  shl rax, 8
  or rax, 0xe9
  mov rcx, [rdx]
  mov r8, 0xffffff0000000000
  and rcx, r8
  or rax, rcx
  mov [rdx], rax
  cmp dword [r14 + r4k_ctx_t.mt], 0               ; threads: published, then the records looked at
  je .log                                         ; again (kj_compile .table)
  mfence
  xor ecx, ecx
  mov rdx, [ko_i_ptr]
.stale:
  movzx eax, word [rdx + ko_ins.w]
  mov r8d, eax
  shr r8d, 10
  mov r8, [K(prec) + r8*8]
  and eax, 1023
  cmp byte [r8 + rax*8], R4K_OP_STALE
  je .kill
  add rdx, ko_ins_size
  inc ecx
  cmp ecx, [K(nins)]
  jb .stale
  jmp .log
.kill:
  lea rax, [r12 - R4K_PG_REC]
  call kj_kill_page
.log:
  cmp qword [r14 + r4k_ctx_t.jit_log], 0
  je .made
  call ko_log
.made:
  inc qword [r14 + r4k_ctx_t.jit_nblock]
  inc qword [r14 + r4k_ctx_t.jit_nko]
  inc qword [ko_made]
  popcnt eax, dword [K(pused)]
  cmp eax, 5
  cmc
  adc qword [ko_many], 0
  lea rdx, [ko_dbg]                               ; (the tests' runner shows the last one made)
  mov rax, [K(start)]
  mov [rdx], rax
  mov [rdx + 8], rdi
  mov rax, [K(cbase)]
  mov [rdx + 16], rax
  mov rax, [r14 + r4k_ctx_t.jit_cold]
  mov [rdx + 24], rax
  mov rax, [K(page)]
  mov [rdx + 32], rax
  mov eax, [K(nins)]
  mov [rdx + 40], rax
  mov rax, [ko_i_ptr]
  mov [rdx + 48], rax
  lea rax, [ko_io]
  mov [rdx + 56], rax
  jmp .out
.undo:                                            ; it is too large: half of it (a program's hottest loop
  mov rax, [K(cbase)]                             ; can be one of these)
  mov [r14 + r4k_ctx_t.jit_cold], rax
  mov rax, [rsp + 32]
  mov [r14 + r4k_ctx_t.jit_cell], rax
  inc qword [ko_failed]
  inc qword [r14 + r4k_ctx_t.jit_nkono]
  cmp dword [ko_onepg], 1                         ; (or it is a number that it lacked)
  jne .size
  mov dword [ko_onepg], 2
  jmp .try
.size:
  mov eax, [K(nins)]                              ; (what it was)
  cmp eax, [rsp + 56]
  jbe .half
  mov eax, [rsp + 56]
.half:
  shr eax, 1
  mov [rsp + 56], eax
  cmp eax, KO_MINTRY
  jae .try
.out:
  and dword [r14 + r4k_ctx_t.lock], 0
.ret:
  add rsp, 64
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ── what a region calls (the JIT's helper table) ────────────────────────────────────────────────

; ko_miss: kj_dmiss (r4k.asm: its arguments and answers) for a region's check, which runs again behind it.
; Where that fails at the same place without a cycle gone by, what the check wants isn't to be had (a
; device's page, one with a record in it for a store, an address the check can't have): CF = 1, the
; interpreter's.  So it is where the same comes back until the check limit has passed: the TLB may lose the
; access's page to one of the region's own, which the region looks up again after a miss, and that one to
; the access's, each time (IRIX 6.2 booted with -d hung there; with late slots what is lost stays).
ko_miss:
  mov rcx, [rsp]
  cmp rcx, [C(ko_lret)]
  jne .new
  cmp r8, [C(ko_lva)]
  jne .new
  cmp r15, [C(ko_lnow)]
  je .no
  cmp r15, r14
  jb .new
.no:
  mov qword [C(ko_lret)], 0
  mov [C(ko_lnow)], r15                           ; (kv_miss: nothing was refilled)
  stc
  ret
.new:
  mov [C(ko_lret)], rcx
  mov [C(ko_lva)], r8
  mov [C(ko_lnow)], r15
  jmp kj_dmiss

; ko_exit: a region leaves the instruction at r13 (record r12) to the loop, as a block does by kj_exit.
; rax = the region's start; r12's low bits: the word's mark when it was made.  Where a page's words are left often
; (KO_NEXIT times within KO_TEXIT cycles), the word that did it last is marked (R4K_PG_SITE): 1: no check of a
; load or store there covers more than its own bytes; 2: it is not part of a region.  The region it was
; is undone, and soon made again.
KO_NEXIT     equ 64
KO_TEXIT     equ 0x20000
ko_exit:
  mov r10, rax
  mov r9d, r12d
  and r9d, 7
  xor r12, r9
  mov eax, r13d
  and eax, 0xffc
  lea rcx, [rax*2 + R4K_PG_REC]
  neg rcx
  add rcx, r12                                    ; the page
  inc dword [rcx + R4K_PG_XN]
  cmp dword [rcx + R4K_PG_XN], KO_NEXIT
  jb kj_exit
  cmp dword [ko_chk], 0
  jne kj_exit
  and dword [rcx + R4K_PG_XN], 0
  mov rdx, r15
  xchg rdx, [rcx + R4K_PG_XT]
  neg rdx
  add rdx, r15
  cmp rdx, KO_TEXIT
  ja kj_exit
  shr eax, 2
  inc r9d
  cmp [rcx + R4K_PG_SITE + rax], r9b
  jae .marked
  mov [rcx + R4K_PG_SITE + rax], r9b
.marked:
  mov rax, r10
  call ko_undone
  jmp kj_exit

; ko_undone: the region that starts at rax is undone, and soon made again.  Clobbers rax, rcx, rdx.
ko_undone:
  mov rdx, [C(ctx)]
  cmp dword [rdx + r4k_ctx_t.mt], 0
  je .undo
.lock:
  mov ecx, 1
  xchg ecx, [rdx + r4k_ctx_t.lock]
  test ecx, ecx
  jz .undo
.spin:
  pause
  cmp dword [rdx + r4k_ctx_t.lock], 0
  jne .spin
  jmp .lock
.undo:
  mov cl, [ko_hot]
  sub cl, 2
  call ko_retire
  mov dword [rdx + r4k_ctx_t.lock], 0
  ret

; ko_remap: a region's K(pchk) found its stamp to be of another generation (ko_num): are its pages still mapped to what it
; was made from?  One that the TLB has lost is refilled here, as the region's next instruction in it would have
; it done.  Then the TLB's entries for them are noted (ko_tmask), and the stamp is this generation's.
; Where one isn't to be had (a program that shares the code has yet to touch it), the stamp says that for this
; generation, and the next begins when the kernel is entered or left.  After KO_NFAIL generations of that the
; region is undone.
;   in:  rax = the set (KS_*); the state as at a block's start
;   out: CF = 1: not all are to be had; r15 has moved on by what the refills took
;   keeps rbx, rbp, rdi, r11, r13, r14; clobbers the rest;  rsp = 8 mod 16
KO_NFAIL     equ 1000
KO_SFAIL     equ 0x8000                           ; (a stamp's bit: failed)
KR_DATA      equ 32
KR_RDI       equ 40
KR_AT        equ 48
KR_NOW       equ 56
KR_N         equ 64
KR_GEN       equ 68
KR_TRY       equ 72
KR_SIZE      equ 88
ko_remap:
  sub rsp, KR_SIZE
  mov [rsp + KR_DATA], rax
  mov [rsp + KR_RDI], rdi
  mov [rsp + KR_NOW], r15
  mov dword [rsp + KR_TRY], 6
  mov ecx, [rax + KS_NUM]
  movzx edx, cx
  shr ecx, 16
  or ecx, [C(ko_gen)]
  or ecx, KO_SFAIL
  cmp ecx, [C(ko_stamps) + rdx*4]
  je .f
.again:
  dec dword [rsp + KR_TRY]
  js .no
  mov eax, [C(ko_gen)]
  mov [rsp + KR_GEN], eax
  mov rcx, [rsp + KR_DATA]
  movzx edx, word [rcx + KS_N]
  mov [rsp + KR_N], edx
  add rcx, KS_PG
  mov [rsp + KR_AT], rcx
.page:
  mov r8, [rcx]
  mov edx, 2
  call ko_mapped                                  ; eax = the TLB's entry, edx = the slot, rcx = the pa page
  jc .no
  mov r9, [rsp + KR_AT]
  mov r10, [r9 + 8]
  cmp r10, [C(dtlb_rec) + rdx*8]
  jne .rec
.mark:
  cmp eax, R4K_TLB_MAX                            ; (a late slot: until the kernel is entered)
  jae .late
  mov r8, [C(ko_tmask)]
  bts r8, rax
  mov [C(ko_tmask)], r8
.next:
  lea rcx, [r9 + 16]
  mov [rsp + KR_AT], rcx
  dec dword [rsp + KR_N]
  jnz .page
  mov eax, [C(ko_gen)]
  cmp eax, [rsp + KR_GEN]                         ; (a refill took one of them away again)
  jne .again
  mov rcx, [rsp + KR_DATA]
  mov ecx, [rcx + KS_NUM]
  movzx r8d, cx
  shr ecx, 16
  or eax, ecx
  mov [C(ko_stamps) + r8*4], eax
  xor eax, eax
.out:                                             ; (al = 1: no)
  cmp dword [kv_act], 0                           ; (debugging: the region's own cycles count there)
  je .time
  mov rcx, r15
  sub rcx, [rsp + KR_NOW]
  add [kv_now], rcx
.time:
  mov rdi, [rsp + KR_RDI]
  lea r11, [C(dtlb)]
  add rsp, KR_SIZE
  bt eax, 0
  ret
.late:
  mov byte [C(late_ko)], 1
  mov byte [C(late_any)], 1
  jmp .next
.rec:                                             ; no fetch has gone through the slot since it was filled, or
  cmp rcx, [C(ram_size)]                          ; it is another page now
  jae .no
  shr rcx, 12
  mov r8, [C(pg_pages)]
  lea r11, [r10 - R4K_PG_REC]
  cmp r11, [r8 + rcx*8]
  jne .no
  mov [C(dtlb_rec) + rdx*8], r10
  jmp .mark
.no:
  mov r9, [rsp + KR_DATA]
  mov ecx, [r9 + KS_NUM]
  movzx r8d, cx
  shr ecx, 16
  mov eax, [C(ko_gen)]
  or eax, ecx
  or eax, KO_SFAIL
  mov [C(ko_stamps) + r8*4], eax
  mov byte [C(late_ko)], 1                        ; (another generation with the next change of mode)
  mov byte [C(late_any)], 1
  inc word [r9 + KS_FAIL]
  cmp word [r9 + KS_FAIL], KO_NFAIL
  jb .f
  mov word [r9 + KS_FAIL], 0
  mov rax, [r9 + KS_START]
  call ko_undone
.f:
  mov eax, 1
  jmp .out

; ko_mapped: the page of address r8 (its first byte) into the translation cache, as an access edx's (0 a load's, 2 a
; fetch's).  If the TLB doesn't have it the CPU takes the refill for it, where nobody can tell: in a user program,
; when the system does it natively without the mode's change (r4k_t.refill_lite), and not with exact block ends.
;   in:  r15, r13, ebx as in a block (the exception's registers are set from them)
;   out: CF = 0: edx = its slot, rcx = its pa, eax = its TLB entry, or R4K_TLB_MAX or more: a kept or late slot; CF = 1:
;        it isn't to be had
;   keeps rbx, rbp, r12-r14; clobbers rax, rcx, rdx, rsi, rdi, r8-r11, xmm0-3;  rsp = 8 mod 16
KM_ACC       equ 32
KM_TRY       equ 36
KM_REG       equ 40                               ; the exception's registers, as they were
KM_SIZE      equ 88
%macro KM_REGS 1                                  ; save / back
  %assign %%i 0
  %rep 6
    %if %%i == 0
      %assign %%r R4K_C0_BADVADDR
    %elif %%i == 1
      %assign %%r R4K_C0_ENTRYHI
    %elif %%i == 2
      %assign %%r R4K_C0_CONTEXT
    %elif %%i == 3
      %assign %%r R4K_C0_XCONTEXT
    %elif %%i == 4
      %assign %%r R4K_C0_CAUSE
    %else
      %assign %%r R4K_C0_EPC
    %endif
    %ifidn %1, save
      mov rax, [rbp + r4k_t.cp0 + 8*%%r]
      mov [rsp + KM_REG + 8*%%i], rax
    %else
      mov rax, [rsp + KM_REG + 8*%%i]
      mov [rbp + r4k_t.cp0 + 8*%%r], rax
    %endif
    %assign %%i %%i + 1
  %endrep
%endmacro
ko_mapped:
  push r12
  push r13
  sub rsp, KM_SIZE
  mov r12, r8
  mov [rsp + KM_ACC], edx
  mov dword [rsp + KM_TRY], 2
.probe:
  mov rdx, r12
  shr rdx, 12
  and edx, R4K_DTLB_N - 1
  mov ecx, edx
  shl ecx, R4K_DTLB_SHIFT
  mov r9, r12
  or r9, [C(dprobe)]
  cmp r9, [C(dtlb) + rcx]
  jne .fill
  movzx eax, byte [C(dtlb_own) + rdx]
  dec eax
  cmp dword [rsp + KM_ACC], 2
  jne .have
  cmp eax, R4K_TLB_MAX                            ; (not for a fetch: not known whose, or kept, unless it is
  jb .have                                        ; a late one)
  cmp eax, 0xff
  ja .fill
  cmp qword [C(dtlb_rec) + rdx*8], 0
  je .fill
.have:
  mov rcx, [C(dtlb) + rcx + 8]
  xor rcx, r12
  and rcx, -4096
  xor r8d, r8d
.out:
  add rsp, KM_SIZE
  pop r13
  pop r12
  bt r8d, 0
  ret
.no:
  mov r8d, 1
  jmp .out
.fill:
  dec dword [rsp + KM_TRY]
  js .no
  mov r8, r12
  mov edx, [rsp + KM_ACC]
  call k_xlate
  test eax, eax
  jz .probe
  test eax, R4K_EXCF_REFILL
  jz .no
  cmp byte [C(kernel)], 0
  jne .no
  cmp qword [C(refill_lite)], 0
  je .no
  cmp qword [C(exc_hook)], 0
  jne .no
  mov ecx, [KC(heavy)]
  test [rbp + STATUS_OFF], ecx
  jnz .no
  mov rdx, [C(ctx)]
  cmp qword [rdx + r4k_ctx_t.jit_soft], 0
  je .no
  mov r9d, eax                                    ; the exception, as kj_dmiss takes it
  KM_REGS save
  mov eax, r9d
  inc r15
  inc qword [C(stat_excins)]
  inc qword [C(stat_exc)]
  mov r8, r12
  call k_exc_regs
  call [C(refill_lite)]
  test eax, eax
  jnz .undo
  inc qword [C(stat_refill)]
  test edx, edx                                   ; (the entry it wrote, if it says so)
  js .probe
  mov eax, edx
  mov r8, r12
  mov edx, [rsp + KM_ACC]
  call k_xlate_entry
  jmp .probe
.undo:                                            ; (nothing done: the guest's handler would have to run)
  KM_REGS back
  dec r15
  dec qword [C(stat_excins)]
  dec qword [C(stat_exc)]
  jmp .no

; ko_bring: ko_mapped for page rax while a region is made: the CPU waits, and its r15 is at [K(nowat)].
; CF = 1: it isn't to be had.  Keeps every register.
ko_bring:
  push rax
  push rcx
  push rdx
  push rbx
  push rsi
  push rdi
  push r8
  push r9
  push r10
  push r11
  push r14
  push r15
  mov r8, rax
  mov r15, [K(nowat)]
  mov r15, [r15]
  mov r13, [K(page)]
  xor ebx, ebx
  mov r14, rsp
  and rsp, -16
  call ko_mapped
  mov rsp, r14
  lea r13, [ko_g]
  setc bl
  mov rax, [K(nowat)]
  mov [rax], r15
  bt ebx, 0
  pop r15
  pop r14
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdi
  pop rsi
  pop rbx
  pop rdx
  pop rcx
  pop rax
  ret
