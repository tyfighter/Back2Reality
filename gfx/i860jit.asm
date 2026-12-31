;
; i860jit.asm - one RealityEngine geometry engine: i860XP code translated to x86-64
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The semantics are tools/re/repipe/i860.c's, exactly (the oracle: gfx/test/getest.asm against
;  build/repipe.exe, byte for byte).  Not cycle accurate: there is no timing at all.
;
;  Translation.  Copy-and-patch: every guest instruction becomes one or more pre-assembled x86
;  fragments (section .rdata below) copied into an executable arena, with placeholder dwords
;  0x717171nn replaced by register offsets, constants and exit values.  A block is translated
;  for a (pc, mode) pair - mode = dual | enter_dual << 8 | leave_dual << 16, because the
;  dual-instruction state machine (i860.c unit/tick_mode) is simulated at translation time -
;  and runs until its branch (plus delay slot), at most BLOCK_UNITS units.  An exit adds the
;  units completed and goes on to the next block: a static one by a jmp ge_run patches in, a bri
;  through the hash.  What can't stores pc and mode and returns to ge_run.
;
;  Translated code: rbx = ge_t, r12 = host DRAM - 0xFFE00000 (guest address + r12 = host),
;  r13 = the block hash, r15 = the helper table; only rax, rcx, rdx, r8-r11 are scratch.  Helpers
;  are reached as call [r15 + 8 n], so translated code holds no absolute addresses.
;
;  Inline: the integer ALU, branches, the fast paths of ld/st/fld/fst/pfld/ixfr (DRAM and the
;  GEF RAM's plain part; an r0-relative address in either is a constant: static_gram, k_dram;
;  other sites try first the region their address had when the block was translated, output
;  stores going straight to the conversion: spec_addr, docs/re-ge.md "Speed"), and the
;  FP instructions ge.u lives on - fmul/fadd/fsub/famov and their pipelined forms, the dual
;  operations, compares, fxfr, frcp, frsqr, ftrunc, fix, fmlow, fiadd/fisub at 32 bits - decoded
;  at translation time and done in the host's own precision, with h_fp (the whole instruction)
;  as the fallback of those that have checks (emit_fp; docs/re-ge.md "Speed").  Helpers: MMIO (the
;  GEF: the Command, the Nop, control registers, output stores) and the packet buffer at the top
;  of DRAM, the graphics unit's FP instructions and 64-bit fiadd/fisub, every FP case the fast
;  path can't prove, ld.c/st.c, pst.d, halting.
;
;  Dual pairs.  Both halves read the registers as they were before the pair (i860.c's
;  snapshot): the pair copies r and f to snap_r/snap_f first, inline reads use the snapshot
;  offsets, and helpers look at snapon.  The FP half runs first, as in i860.c.  A pair whose
;  core half reads nothing the FP half writes, or whose FP half is pipelined (it writes F(d) only
;  as its prewrite, which the core half sees either way), needs no copy and runs on the live
;  registers (pair_snap).
;
;  FP pipelines.  Within a block a stage doesn't move: it sits in slot (rotation + stage) % 3 and
;  a commit is one store into the oldest slot.  The translation tracks the rotations and what it
;  knows of each value's kind (t_k), so a known kind costs no test.  Every way out of a block puts
;  the slots back in order (f_rot*), so blocks start, and h_fp and h_pfld run, with them in order
;  (the graphics unit's instructions, which touch no slot, don't need it: emit_fp .helper_g).
;
;  Out of line.  An instruction's fallback, a status exit and a conditional branch's exit go after
;  the block's last exit (cold_add, cold_site, cond_exit, emit_cold), so the fall-through runs
;  straight on.
;
;  The GEF (as far as known; tools/re/repipe/ge.c):
;    0x00000000-0x7fff   32 KiB of RAM (GUESS: the full ucode ge.u keeps variables here with
;                        r0-relative addressing - its dispatch table pointer at 0x3824, the X
;                        foreground mode at 0x1314 - and must read back what it stored; its
;                        polygon code works at 0x4000-0x42ff, so more than 16 KiB).  The
;                        first 256 bytes at 0x0000 are the same as 0x2000-0x20ff (the canonical
;                        address: 0x00-0xff | 0x2000, else itself)
;    0x00002000          Command: read = the next command; with no packet queued the GE blocks
;                        there (the block exits with pc = that load, which runs again when one
;                        arrives).  Popping a packet writes the slots the CP set to 0x2080 + 4 n
;                        (the packet buffer keeps the others)
;    0x00002004          Nop: reads 0xa0000000
;    0x00002008          the command of the packet last popped (GUESS, ge_pbregs.u)
;    0x00002010          GEF_PBPIXCNT: the stream entries (pixels) that the packet last popped has.  The
;                        CP counts them, or sets them (WR.26 [08]); ge.u's context save reads them
;                        here, and 0x01001000, GEF_PBDEFCMD: the CP's default command (WR.26 [02]) as
;                        of that packet (SGI's ge_gef.h names both; tools/re/repipe/ge.c pop)
;    0x01000000-0x1fff   GEF control registers: logged, read back what was written; reset
;                        values from the diags' GEFRegs table (Mode 8, DRAM Control 0x180...)
;    0x00002080 + 4 n    packet slot n (plain RAM)
;                        Canonical 0x2000-0x20ff is logged like MMIO; the rest of the RAM isn't
;  The GE executes from the window too (packet-buffer programs; the GE8prom bootstrap): it
;  waits at address 0, where a fetch takes the next packet's command as the instruction, and
;  the delay slot at 4 is the Nop.  The packet buffer changes under window code, so a translation
;  is only used again after checking the words it was made from (w_cache; a command fetch, whose
;  word is the packet's own, is translated afresh each time and isn't kept: ge_run).
;    0x02000000 + ...    write: output store -> g_ge_out (raster stream or MPG side); an fst of a
;                        word or 64 bits on the raster side, unlogged, -> g_ge_ras / g_ge_out64
;                        (h_fstx)
;    0x03400000-0x037fffff  DRAM 0xfffe8000-0xffff7fff, 64 times over: SGI's lookup tables
;                        (GE_TABLE_BASE), as ge.u's own page tables map them (gfx.inc
;                        GE_TABLE_*; docs/re-ge.md).  Its lighting table is there (GE command
;                        0x64 builds it, the vertex path reads it); h_ld and h_st turn the
;                        address into the DRAM one, so the slow paths reach it
;    anything else       read 0 / write ignored; every access goes to g_ge_log when set
;  The addresses above are ge.u's virtual ones.  Paging isn't modelled: DIRBASE is plain storage,
;  and ge.u's page tables, which it builds once at start (sub_FFEA9560), are the map above.
;
;  Translations are dropped (all of them) when DRAM a translation was made from is written by
;  ge_load or by the GE itself (codepage flags), when the FSR first gets an RM other than nearest
;  (h_stc, fe_rm), and when the arena fills.
;
;  A pipe's GEs (8) share the translations: translated code reaches its GE only through rbx, and
;  every GE runs the same ucode (loaded into all of them alike).  So a page that holds code is
;  marked in every GE ge_init has seen, and dropping the translations clears every GE's marks.
;  Two pipes' GEs share nothing: IRIX loads one pipe's ucode and then the other's, so one pipe's
;  GEs can be running ge.u while the other's are still in their bootstrap, at the same addresses.
;  The translations and the translator's own state are therefore the pipe's (PIPE_STATE jit,
;  through rbp).  Only the profiling image is one, and pipe 0's (aot_find).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)
%include "mem.inc"

default rel
bits 64

extern VirtualProtect
extern os_valloc, os_write_file                   ; (sys/osutil.asm)
extern g_aot_n, g_aot_tab, g_aot_lo, g_aot_hi, g_aot_cnt   ; (gfx/geaot_none.asm, or a profiling image)
extern log_str, log_hex32, log_nl
extern gw_tr_lock, gw_tr_unlock, gw_flush_begin, gw_flush_end ; (gfx/gework.asm)
PIPE_EXTERN g_gw_on, g_pipe_no
extern gef_reset, gw_gef_reset, gw_ge_word, gef_word ; (texture copies skipped: tc_resume)
PIPE_EXTERN g_tc_x0, g_tc_chunks                  ; (cp.asm h_tcopy)

global ge_init, ge_load, ge_start, ge_send, ge_run, g_ge_out, g_ge_out64, g_ge_log, g_ge_step, g_ge_units
global g_ge_chain, g_ge_ras, frag_put
global g_ge_rec, ge_aot_dump, ge_aot_report
global g_tcopy                                    ; (texture copies skipped: tc_hook)

ARENA_SIZE      equ 32 << 20
HASH_BITS       equ 18
HASH_SIZE       equ 1 << HASH_BITS
MODE_HASH       equ 0x45d9f3b                     ; a slot = (pc >> 2 ^ mode * this) & (size - 1)
; MODE_PEND in ge_t.mode: the GE blocked (the Command register, no packet queued) in a delayed
; branch's delay unit, at the unit's pc; ge_t.pend_t is the branch's target.  Run again, the
; block is that unit alone, then the target (translate, f_exit_pend): the hardware only stalls
; the bus, and running the branch again counted a bla's loop twice (ge.u's 0xFFE7C618, pfld
; 0x2000(r0) in its delay slot), and resuming at the unit without it lost the branch (2026-11-15;
; tools/re/repipe/i860.c i860_step, pend)
MODE_PEND       equ 1 << 24
; a kept window block's record, in the arena after its code: what it was translated from
WB_CODE         equ 0                             ; u64 the code
WB_MODE         equ 8
WB_N            equ 12                            ; the words
WB_LO           equ 16                            ; the first one's canonical address
WB_MISS         equ 20                            ; times the words haven't matched since they last did
WB_GEN          equ 24                            ; how many blocks this pc has had before this one
WB_WORDS        equ 28
WB_MAX          equ 64                            ; (more words than this: not kept)
BLOCK_UNITS     equ 32
ARENA_SLACK     equ 256 * 1024                    ; a block never needs more than this
REC_SIZE        equ 64 << 20                      ; the translation record (g_ge_rec: below)
AOT_LINKS       equ 1 << 18                       ; a profiling image's exits linked at once (aot_links)
REC_BLOCK_MAX   equ 32 + 256 * 20                 ; room a block's record may need

; placeholders (patched per copy)
P_A             equ 0x71717101                    ; disp: source register A
P_B             equ 0x71717102                    ; disp: source register B
P_D             equ 0x71717103                    ; disp: destination register
P_IMM           equ 0x71717104                    ; imm32
P_PC            equ 0x71717105                    ; exit: next pc
P_MODE          equ 0x71717106                    ; exit: mode
P_ICNT          equ 0x71717107                    ; exit: units completed
P_D2            equ 0x71717108                    ; disp: second destination (autoincrement)
P_F0            equ 0x71717109                    ; disp: f register k = 0..3
P_F1            equ 0x7171710A
P_F2            equ 0x7171710B
P_F3            equ 0x7171710C
P_HELP          equ 0x7171710D                    ; disp: helper table slot
P_PC2           equ 0x7171710E                    ; imm32: this instruction's pc (for helpers)
P_SLOW          equ 0x7171710F                    ; rel32: to the instruction's fallback (JSLOW;
                                                  ;   emit records it, emit_cold fixes it)
P_GLO           equ 0x71717110                    ; imm32: where the GEF RAM's upper plain part starts
P_W1            equ 0x71717111                    ; disp: a constant address's words 1, 2, 3 (P_A + 4
P_W2            equ 0x71717112                    ;   would read as another placeholder)
P_W3            equ 0x71717113
NPATCH          equ 19                            ; patch[]: P_A..P_W3 (P_SLOW, P_SEXIT: emit's own)
P_SEXIT         equ 0x71717114                    ; rel32: a status exit (emit records it: emit_cold)

; helper table slots
H_LD            equ 0 * 8
H_ST            equ 1 * 8
H_FLDX          equ 2 * 8
H_FSTX          equ 3 * 8
H_FP            equ 4 * 8
H_PFLD          equ 5 * 8
H_LDC           equ 6 * 8
H_STC           equ 7 * 8
H_HALT          equ 8 * 8
H_PST           equ 9 * 8
H_RAS           equ 10 * 8                        ; the direct output stores' (h_ras, h_out64)
H_OUT64         equ 11 * 8
H_TC            equ 12 * 8                        ; a texture copy's start or end (h_tc)
H_TRAP          equ 13 * 8                        ; the trap instruction (h_trap, BR_TRAP)

; texture copies skipped (tc_hook): where its words begin (tc_sig), the rows' loop and the unit
; after it, the loop's row count and its last row, the 0x2C8 that ends a copy, and where the 0x220
; handler keeps the GE's number in the copy (GE 0 talks to the CP)
TC_SIG_PC       equ 0xFFECCF0C
TC_ARM          equ 0xFFECCF34
TC_RESUME       equ 0xFFECCF7C
TC_ROWS         equ 0xFFFFDE38
TC_LAST         equ 0xFFFFDE30
TC_END_CMD      equ 0x2C8
TC_GE_NUM       equ 0xFFFFDE20
TC_TEXADDR      equ 0xFFFFDE0C                    ; (and the texture's place: slots 1 | 2, bank | offset)

; ══ fragments ═══════════════════════════════════════════════════════════════════════════════════
%include "frag.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

; the plain exit sequence, no chaining (f_exit_plain)
%macro EXIT_SEQ 0
  mov dword [rbx + ge_t.pc], P_PC
  mov dword [rbx + ge_t.mode], P_MODE
  add qword [rbx + ge_t.icount], P_ICNT
  ret
%endmacro

; a helper call: rcx = ge, edx/r8d/r9d set by the fragment
%macro HCALL 1
  mov rcx, rbx
  sub rsp, 40
  call [r15 + %1]
  add rsp, 40
%endmacro
; the status check after it (the exit is out of line: its stub puts the pipelines in order first)
%macro STATUS_EXIT 0
  cmp dword [rbx + ge_t.status], 0
  db 0x0f, 0x85
  dd P_SEXIT
%endmacro
; a conditional jump to the instruction's fallback (the whole instruction by h_fp, or h_pfld): the
; condition's second opcode byte (0x84 je, 0x85 jne, ...)
%macro JSLOW 1
  db 0x0f, %1
  dd P_SLOW
%endmacro

section .gjt rdata align=16                       ; the fragments and their tables: their own
align 16                                          ; section, code's bytes as .text's are
                                                  ; (tools/perf/build_id.py)

FRAG f_lda_r
  mov eax, [rbx + P_A]
FEND f_lda_r
FRAG f_lda_i
  mov eax, P_IMM
FEND f_lda_i
FRAG f_ldb
  mov ecx, [rbx + P_B]
FEND f_ldb
FRAG f_std
  mov [rbx + P_D], eax
FEND f_std

FRAG f_addu
  add eax, ecx
  setc byte [rbx + ge_t.cc]
FEND f_addu
FRAG f_subu
  cmp eax, ecx
  setae byte [rbx + ge_t.cc]                      ; cc = src2 <= src1 (unsigned)
  sub eax, ecx
FEND f_subu
FRAG f_adds
  add eax, ecx
  setl byte [rbx + ge_t.cc]                       ; cc = src2 < -src1, i.e. src1 + src2 < 0 (SF != OF:
FEND f_adds                                       ; the sign of the sum without its overflow)
FRAG f_subs
  cmp eax, ecx
  setl byte [rbx + ge_t.cc]                       ; cc = src2 > src1 (signed)
  sub eax, ecx
FEND f_subs
FRAG f_shl
  shlx eax, ecx, eax
FEND f_shl
FRAG f_shr
  and eax, 31
  mov [rbx + ge_t.sc], eax
  shrx eax, ecx, eax
FEND f_shr
FRAG f_shrd
  mov edx, eax
  mov eax, ecx
  mov ecx, [rbx + ge_t.sc]
  shrd eax, edx, cl
FEND f_shrd
FRAG f_shra
  sarx eax, ecx, eax
FEND f_shra
FRAG f_and
  and eax, ecx
  setz byte [rbx + ge_t.cc]
FEND f_and
FRAG f_andnot
  not eax
  and eax, ecx
  setz byte [rbx + ge_t.cc]
FEND f_andnot
FRAG f_or
  or eax, ecx
  setz byte [rbx + ge_t.cc]
FEND f_or
FRAG f_xor
  xor eax, ecx
  setz byte [rbx + ge_t.cc]
FEND f_xor

; effective addresses: eax = R(s2) + imm / + R(s1); f_autoinc = setR(s2, address)
FRAG f_addr_i
  mov eax, [rbx + P_B]
  add eax, P_IMM
FEND f_addr_i
FRAG f_addr_r
  mov eax, [rbx + P_B]
  add eax, [rbx + P_A]
FEND f_addr_r
FRAG f_autoinc
  mov [rbx + P_D2], eax
FEND f_autoinc

; The GEF RAM's plain part, ge.u's variables (r0-relative: 0x100-0x1fff and P_GLO-0x7fff; a store
; needs no code check, kept window code checks its words on entry: ge_run), is inline too: on to
; the label unless the n bytes at eax are in it.  P_GLO is 0x2100 under
; g_ge_log, which sees the command and slot area's accesses, else 0x2008, the packet slots being
; plain RAM (only the Command and the Nop, 0x2000 and 0x2004, aren't).
%macro GRAMCHK 3  ; bytes, the label, a scratch register
  lea %3, [rax - 0x100]
  cmp %3, 0x2000 - 0x100 - %1
  jbe %%in
  cmp eax, P_GLO
  jb %2
  cmp eax, 0x8000 - %1
  ja %2
%%in:
%endmacro

; loads: eax = address -> eax = value (then f_std)
%macro LDFRAG 4  ; name, host load (DRAM), size, host load (the GEF RAM)
FRAG %1
  LDBODY {%2}, %3, {%4}
FEND %1
%endmacro
%macro LDBODY 3  ; (LDFRAG's code, from the host load (DRAM) on)
  lea edx, [rax + DRAM_SIZE]                      ; DRAM below its last 128 bytes (those are the
  cmp edx, DRAM_SIZE - 0x80                       ; packet buffer: h_ld)
  jae %%notdram
  %1
  jmp %%done
%%notdram:
  GRAMCHK %2, %%slow, edx
  %3
  jmp %%done
%%slow:
  mov edx, eax
  mov r8d, %2
  HCALL H_LD
  STATUS_EXIT
%if %2 == 1
  movsx eax, al
%elif %2 == 2
  movsx eax, ax
%endif
%%done:
%endmacro
LDFRAG f_ld32, {mov eax, [r12 + rax]}, 4, {mov eax, [rbx + rax + ge_t.gram]}
LDFRAG f_ld16, {movsx eax, word [r12 + rax]}, 2, {movsx eax, word [rbx + rax + ge_t.gram]}
LDFRAG f_ld8, {movsx eax, byte [r12 + rax]}, 1, {movsx eax, byte [rbx + rax + ge_t.gram]}

; The GEF RAM first (docs/re-ge.md, "Loads and stores by region"): a load or store whose
; address was in the GEF RAM's plain part above the packet slots (P_GLO-0x7fff: ge.u's work areas)
; when its block was translated (spec_addr, gram_spec) tries there first, and else the general
; fragment's code, which follows.  eax = the address.
%macro GHICHK 2  ; bytes, the label when the address isn't there
  cmp eax, P_GLO
  jb %2
  cmp eax, 0x8000 - %1
  ja %2
%endmacro
%macro LDRFRAG 4  ; name, host load (DRAM), size, host load (the GEF RAM)
FRAG %1
  GHICHK %3, %%gen
  %4
  jmp %%done
%%gen:
  LDBODY {%2}, %3, {%4}
%%done:
FEND %1
%endmacro
LDRFRAG f_ldr32, {mov eax, [r12 + rax]}, 4, {mov eax, [rbx + rax + ge_t.gram]}
LDRFRAG f_ldr16, {movsx eax, word [r12 + rax]}, 2, {movsx eax, word [rbx + rax + ge_t.gram]}
LDRFRAG f_ldr8, {movsx eax, byte [r12 + rax]}, 1, {movsx eax, byte [rbx + rax + ge_t.gram]}

; stores: eax = address, data R(s1) (P_A)
%macro STFRAG 5  ; name, host store (DRAM), size, value zero-extension for the helper, host
FRAG %1          ; store (the GEF RAM)
  STBODY {%2}, %3, {%4}, {%5}
FEND %1
%endmacro
%macro STBODY 4  ; (STFRAG's code, from the host store (DRAM) on)
  mov edx, [rbx + P_A]
  lea r8d, [rax + DRAM_SIZE]                      ; (DRAM below the packet buffer)
  cmp r8d, DRAM_SIZE - 0x80
  jae %%notdram
  FIELD r8d, eax, 12, (DRAM_SIZE / 4096) - 1
  cmp byte [rbx + ge_t.codepage + r8], 0
  jne %%slow
  %1
  jmp %%done
%%notdram:
  GRAMCHK %2, %%slow, r8d
  %4
  jmp %%done
%%slow:
  %3
  mov edx, eax
  mov r9d, %2
  HCALL H_ST
%%done:
%endmacro
STFRAG f_st32, {mov [r12 + rax], edx}, 4, {mov r8d, edx}, {mov [rbx + rax + ge_t.gram], edx}
STFRAG f_st16, {mov [r12 + rax], dx}, 2, {movzx r8d, dx}, {mov [rbx + rax + ge_t.gram], dx}
STFRAG f_st8, {mov [r12 + rax], dl}, 1, {movzx r8d, dl}, {mov [rbx + rax + ge_t.gram], dl}
%macro STRFRAG 5  ; name, as STFRAG: the GEF RAM first (GHICHK)
FRAG %1
  GHICHK %3, %%gen
  mov edx, [rbx + P_A]
  %5
  jmp %%done
%%gen:
  STBODY {%2}, %3, {%4}, {%5}
%%done:
FEND %1
%endmacro
STRFRAG f_str32, {mov [r12 + rax], edx}, 4, {mov r8d, edx}, {mov [rbx + rax + ge_t.gram], edx}
STRFRAG f_str16, {mov [r12 + rax], dx}, 2, {movzx r8d, dx}, {mov [rbx + rax + ge_t.gram], dx}
STRFRAG f_str8, {mov [r12 + rax], dl}, 1, {movzx r8d, dl}, {mov [rbx + rax + ge_t.gram], dl}

; An r0-relative address is a constant: in the GEF RAM's plain part (static_gram), the access is
; just that memory.  P_A = ge_t's offset of it for a load, fld, fst or pfld (P_W1-3 the next words);
; a store's is P_B, its data P_A.
FRAG f_ldg32
  mov eax, [rbx + P_A]
FEND f_ldg32
FRAG f_ldg16
  movsx eax, word [rbx + P_A]
FEND f_ldg16
FRAG f_ldg8
  movsx eax, byte [rbx + P_A]
FEND f_ldg8
FRAG f_stg32
  mov edx, [rbx + P_A]
  mov [rbx + P_B], edx
FEND f_stg32
FRAG f_stg16
  mov edx, [rbx + P_A]
  mov [rbx + P_B], dx
FEND f_stg16
FRAG f_stg8
  mov edx, [rbx + P_A]
  mov [rbx + P_B], dl
FEND f_stg8
FRAG f_fldg1
  mov ecx, [rbx + P_A]
  mov [rbx + P_F0], ecx
FEND f_fldg1
FRAG f_fldg2
  mov rcx, [rbx + P_A]
  mov [rbx + P_F0], ecx
  shr rcx, 32
  mov [rbx + P_F1], ecx
FEND f_fldg2
FRAG f_fldg4                                      ; (f0 and f1 among them: the junk, one by one)
  mov ecx, [rbx + P_A]
  mov [rbx + P_F0], ecx
  mov ecx, [rbx + P_W1]
  mov [rbx + P_F1], ecx
  mov ecx, [rbx + P_W2]
  mov [rbx + P_F2], ecx
  mov ecx, [rbx + P_W3]
  mov [rbx + P_F3], ecx
FEND f_fldg4
FRAG f_fldg4x                                     ; (four registers in a row)
  vmovdqu xmm0, [rbx + P_A]
  vmovdqu [rbx + P_F0], xmm0
FEND f_fldg4x
FRAG f_fstg1
  mov ecx, [rbx + P_F0]
  mov [rbx + P_A], ecx
FEND f_fstg1
FRAG f_fstg2
  mov ecx, [rbx + P_F0]
  mov [rbx + P_A], ecx
  mov ecx, [rbx + P_F1]
  mov [rbx + P_W1], ecx
FEND f_fstg2
FRAG f_fstg4
  mov ecx, [rbx + P_F0]
  mov [rbx + P_A], ecx
  mov ecx, [rbx + P_F1]
  mov [rbx + P_W1], ecx
  mov ecx, [rbx + P_F2]
  mov [rbx + P_W2], ecx
  mov ecx, [rbx + P_F3]
  mov [rbx + P_W3], ecx
FEND f_fstg4
FRAG f_pfldg1
  vmovd xmm1, [rbx + P_A]
FEND f_pfldg1
FRAG f_pfldg2
  vmovq xmm1, [rbx + P_A]
FEND f_pfldg2
FRAG f_pfldg4
  vmovdqu xmm1, [rbx + P_A]
FEND f_pfldg4

; fld/fst of 1, 2 or 4 words: eax = address; f registers P_F0..P_F3 (write / read offsets)
%macro FLDFRAG 2  ; name, words
FRAG %1
  FLDBODY %2
FEND %1
%endmacro
%macro FLDWORDS 1  ; the words at rdx into F(d) on
  mov ecx, [rdx]
  mov [rbx + P_F0], ecx
%if %1 >= 2
  mov ecx, [rdx + 4]
  mov [rbx + P_F1], ecx
%endif
%if %1 >= 4
  mov ecx, [rdx + 8]
  mov [rbx + P_F2], ecx
  mov ecx, [rdx + 12]
  mov [rbx + P_F3], ecx
%endif
%endmacro
%macro FLDBODY 1  ; (FLDFRAG's code: the words)
  lea rdx, [r12 + rax]
  lea ecx, [rax + DRAM_SIZE]                      ; all 16 bytes in DRAM below the packet buffer,
  cmp ecx, DRAM_SIZE - 0x90                       ; or the words in the GEF RAM's plain part
  jbe %%in
  GRAMCHK 4 * %1, %%slow, ecx
  lea rdx, [rbx + rax + ge_t.gram]
%%in:
  FLDWORDS %1
  jmp %%done
%%slow:
  mov edx, eax
  mov r8d, %1
  mov r9d, P_IMM                                  ; the destination register number
  HCALL H_FLDX
  STATUS_EXIT
%%done:
%endmacro
FLDFRAG f_fld1, 1
FLDFRAG f_fld2, 2
FLDFRAG f_fld4, 4
%macro FLDRFRAG 2  ; name, words: the GEF RAM first (GHICHK)
FRAG %1
  GHICHK 4 * %2, %%gen
  lea rdx, [rbx + rax + ge_t.gram]
  FLDWORDS %2
  jmp %%done
%%gen:
  FLDBODY %2
%%done:
FEND %1
%endmacro
FLDRFRAG f_fldr1, 1
FLDRFRAG f_fldr2, 2
FLDRFRAG f_fldr4, 4

%macro FSTFRAG 2
FRAG %1
  FSTBODY %2
FEND %1
%endmacro
%macro FSTBODY 1  ; (FSTFRAG's code: the words)
  lea rdx, [r12 + rax]
  lea ecx, [rax + DRAM_SIZE]                      ; (likewise; DRAM that holds no translated code)
  cmp ecx, DRAM_SIZE - 0x90
  jbe %%dram
  GRAMCHK 4 * %1, %%slow, ecx
  lea rdx, [rbx + rax + ge_t.gram]
  jmp %%in
%%dram:
  FIELD r8d, eax, 12, (DRAM_SIZE / 4096) - 1
  cmp byte [rbx + ge_t.codepage + r8], 0
  jne %%slow
%%in:
  FSTWORDS %1
  jmp %%done
%%slow:
  mov edx, eax
  mov r8d, %1
  mov r9d, P_IMM                                  ; the source register number
  HCALL H_FSTX
%%done:
%endmacro
%macro FSTWORDS 1  ; F(d) on into the words at rdx
  mov ecx, [rbx + P_F0]
  mov [rdx], ecx
%if %1 >= 2
  mov ecx, [rbx + P_F1]
  mov [rdx + 4], ecx
%endif
%if %1 >= 4
  mov ecx, [rbx + P_F2]
  mov [rdx + 8], ecx
  mov ecx, [rbx + P_F3]
  mov [rdx + 12], ecx
%endif
%endmacro
FSTFRAG f_fst1, 1
FSTFRAG f_fst2, 2
FSTFRAG f_fst4, 4
%macro FSTRFRAG 2  ; name, words: the GEF RAM first (GHICHK)
FRAG %1
  GHICHK 4 * %2, %%gen
  lea rdx, [rbx + rax + ge_t.gram]
  FSTWORDS %2
  jmp %%done
%%gen:
  FSTBODY %2
%%done:
FEND %1
%endmacro
FSTRFRAG f_fstr1, 1
FSTRFRAG f_fstr2, 2
FSTRFRAG f_fstr4, 4

; An r0-relative address in DRAM below the packet buffer (ge.u's variables at its top: r0 plus a
; negative immediate; docs/re-ge.md, "Loads and stores by region") is a constant there too:
; loads are just that memory, stores keep the code page test, on a page known now.  Loads and fld:
; P_IMM = the address.  st: P_IMM the address, P_B ge_t's offset of its page's mark, P_A the data.
; fst: P_B the address, P_D the page's mark, P_IMM the source register for the fallback (h_fstx).
FRAG f_ldk32
  mov eax, P_IMM
  mov eax, [r12 + rax]
FEND f_ldk32
FRAG f_ldk16
  mov eax, P_IMM
  movsx eax, word [r12 + rax]
FEND f_ldk16
FRAG f_ldk8
  mov eax, P_IMM
  movsx eax, byte [r12 + rax]
FEND f_ldk8
%macro STKFRAG 4  ; name, host store, size, value zero-extension for the helper
FRAG %1
  mov edx, [rbx + P_A]
  mov eax, P_IMM
  cmp byte [rbx + P_B], 0
  jne .slow
  %2
  jmp .done
.slow:
  %4
  mov edx, eax
  mov r9d, %3
  HCALL H_ST
.done:
FEND %1
%endmacro
STKFRAG f_stk32, {mov [r12 + rax], edx}, 4, {mov r8d, edx}
STKFRAG f_stk16, {mov [r12 + rax], dx}, 2, {movzx r8d, dx}
STKFRAG f_stk8, {mov [r12 + rax], dl}, 1, {movzx r8d, dl}
%macro FLDKFRAG 2  ; name, words
FRAG %1
  mov eax, P_IMM
  lea rdx, [r12 + rax]
  FLDWORDS %2
FEND %1
%endmacro
FLDKFRAG f_fldk1, 1
FLDKFRAG f_fldk2, 2
FLDKFRAG f_fldk4, 4
%macro FSTKFRAG 2  ; name, words
FRAG %1
  mov eax, P_B
  cmp byte [rbx + P_D], 0
  jne .slow
  lea rdx, [r12 + rax]
  FSTWORDS %2
  jmp .done
.slow:
  mov edx, eax
  mov r8d, %2
  mov r9d, P_IMM
  HCALL H_FSTX
.done:
FEND %1
%endmacro
FSTKFRAG f_fstk1, 1
FSTKFRAG f_fstk2, 2
FSTKFRAG f_fstk4, 4

; Direct output stores (docs/re-ge.md, "Loads and stores by region"): an st.l, fst.l or fst.d
; whose address was on the output's raster side when its block was translated (spec_addr: a site
; keeps to one region) goes straight to the GEF conversion, h_ras / h_out64 calling g_ge_ras /
; g_ge_out64 with what h_fstx's fast path passes them: rcx the address, rdx the value, rbx the GE.
; Translated only while nothing logs (out_spec).  An address anywhere else, or on the MPG side, or
; a 64-bit store's high word, takes the general fragment's code, which follows.  eax = address.
%macro OUTCHK 2  ; the general code's label, more bits that must be clear (4: a 64-bit store's)
  lea ecx, [rax - 0x2000000]
  cmp ecx, 0x1000000
  jae %1
  test eax, 0x10000 | %2
  jnz %1
%endmacro
FRAG f_sto32
  OUTCHK .gen, 0
  mov ecx, eax
  mov edx, [rbx + P_A]
  sub rsp, 40
  call [r15 + H_RAS]
  add rsp, 40
  jmp .done
.gen:
  STBODY {mov [r12 + rax], edx}, 4, {mov r8d, edx}, {mov [rbx + rax + ge_t.gram], edx}
.done:
FEND f_sto32
FRAG f_fsto1
  OUTCHK .gen, 0
  mov ecx, eax
  mov edx, [rbx + P_F0]
  sub rsp, 40
  call [r15 + H_RAS]
  add rsp, 40
  jmp .done
.gen:
  FSTBODY 1
.done:
FEND f_fsto1
FRAG f_fsto2
  OUTCHK .gen, 4
  mov ecx, eax
  mov edx, [rbx + P_F0]
  mov r8d, [rbx + P_F1]
  shl r8, 32
  or rdx, r8
  sub rsp, 40
  call [r15 + H_OUT64]
  add rsp, 40
  jmp .done
.gen:
  FSTBODY 2
.done:
FEND f_fsto2

; pfld.l / .d / .q (h_pfld), eax = the address: the words from DRAM below the packet buffer or
; the GEF RAM's plain part (else the fallback, h_pfld, before anything has changed: the
; Command register blocks there) into xmm1; then the autoincrement (f_autoinc), then the commit
; (f_pfr*, below): the new words go in (P_IMM = how many) and the ones leaving go to F(d) on
; (P_F0..P_F3, the junk for f0 / f1), as many as they were
%macro PFLDFRAG 1  ; words
FRAG f_pfld%1
  lea rdx, [r12 + rax]
  lea ecx, [rax + DRAM_SIZE]
  cmp ecx, DRAM_SIZE - 0x80 - 4 * %1
  jbe .in
  lea rdx, [rbx + rax + ge_t.gram]
  lea ecx, [rax - 0x100]
  cmp ecx, 0x2000 - 0x100 - 4 * %1
  jbe .in
  cmp eax, P_GLO
  JSLOW 0x82
  cmp eax, 0x8000 - 4 * %1
  JSLOW 0x87
.in:
%if %1 == 1
  vmovd xmm1, [rdx]
%elif %1 == 2
  vmovq xmm1, [rdx]
%else
  vmovdqu xmm1, [rdx]
%endif
FEND f_pfld%1
%endmacro
PFLDFRAG 1
PFLDFRAG 2
PFLDFRAG 4
; The commit: the words in the oldest slot (P_B; its word count P_D), the old words first to F(d)
; on (P_F0..P_F3, the junk for f0 / f1), as many as there were.  Known at translation (K_L2):
; f_pfr0, 1, 2, 4, else f_pfrx's test; then f_pfn, unless the slot's count is the new one already.
FRAG f_pfrx
  mov r8d, [rbx + P_D]
  vmovdqu xmm2, [rbx + P_B]
  vmovdqu [rbx + P_B], xmm1
  test r8d, r8d                                   ; (0: the stage was empty)
  jz .done
  vmovd [rbx + P_F0], xmm2
  cmp r8d, 1
  je .done
  vpextrd [rbx + P_F1], xmm2, 1
  cmp r8d, 2
  je .done
  vpextrd [rbx + P_F2], xmm2, 2
  vpextrd [rbx + P_F3], xmm2, 3
.done:
FEND f_pfrx
FRAG f_pfr0
  vmovdqu [rbx + P_B], xmm1
FEND f_pfr0
FRAG f_pfr1
  mov ecx, [rbx + P_B]
  vmovdqu [rbx + P_B], xmm1
  mov [rbx + P_F0], ecx
FEND f_pfr1
FRAG f_pfr2
  mov rcx, [rbx + P_B]
  vmovdqu [rbx + P_B], xmm1
  mov [rbx + P_F0], ecx
  shr rcx, 32
  mov [rbx + P_F1], ecx
FEND f_pfr2
FRAG f_pfr4
  vmovdqu xmm2, [rbx + P_B]
  vmovdqu [rbx + P_B], xmm1
  vmovd [rbx + P_F0], xmm2
  vpextrd [rbx + P_F1], xmm2, 1
  vpextrd [rbx + P_F2], xmm2, 2
  vpextrd [rbx + P_F3], xmm2, 3
FEND f_pfr4
FRAG f_pfr4x                                      ; (four registers in a row)
  vmovdqu xmm2, [rbx + P_B]
  vmovdqu [rbx + P_B], xmm1
  vmovdqu [rbx + P_F0], xmm2
FEND f_pfr4x
FRAG f_pfn
  mov dword [rbx + P_D], P_IMM
FEND f_pfn

; ixfr: F(d) = R(s1)
FRAG f_ixfr
  mov eax, [rbx + P_A]
  mov [rbx + P_D], eax
FEND f_ixfr

; a helper for the whole instruction: edx = the word, r8d = its pc
FRAG f_hcall
  mov edx, P_IMM
  mov r8d, P_PC2
  HCALL P_HELP
  STATUS_EXIT
FEND f_hcall
FRAG f_pst                                        ; pst.d (eax = the address)
  mov edx, eax
  mov r8d, P_IMM                                  ; d
  HCALL H_PST
  STATUS_EXIT
FEND f_pst

; branches
; A static exit chains (docs/re-ge.md "Speed"): the jmp falls through to the code below it
; until ge_run has found the next block for this exit, then goes straight there.  The GE's pc and
; mode are only written when the chain goes back to ge_run.  ge_t.flush (it wrote code) stops it;
; the status needs no test, every helper that can change it is followed by STATUS_EXIT.
; %1 = the fragment: %1_rel32, the rel32's place in it, is for EMIT_EXIT, which emits one.
%macro CHAIN_EXIT 1
  add qword [rbx + ge_t.icount], P_ICNT
  cmp dword [rbx + ge_t.flush], 0
  jne %%out
  db 0xe9                                         ; (jmp rel32: ge_run patches the rel32)
  dd 0
%%link:
%1_rel32 equ %%link - 4 - %1
  lea rax, [rel %%link]
  mov [rbx + ge_t.link], rax                      ; ge_run: link this exit to what it finds
%%out:
  mov dword [rbx + ge_t.pc], P_PC
  mov dword [rbx + ge_t.mode], P_MODE
  ret
%endmacro
; A conditional exit can be in a pair whose snapshot is on (the rest of the pair's unit is skipped)
%macro CHAIN_EXIT_SNAP 1
  mov dword [rbx + ge_t.snapon], 0
  CHAIN_EXIT %1
%endmacro
FRAG f_exit
  CHAIN_EXIT f_exit
FEND f_exit
FRAG f_exit_dyn                                   ; to the target saved in tmp (no chaining:
  mov eax, [rbx + ge_t.tmp]                       ; g_ge_chain off, each block back through ge_run)
  mov [rbx + ge_t.pc], eax
  mov dword [rbx + ge_t.mode], P_MODE
  add qword [rbx + ge_t.icount], P_ICNT
  ret
FEND f_exit_dyn
FRAG f_exit_pend                                  ; a MODE_PEND block's end: the branch taken
  mov eax, [rbx + ge_t.pend_t]                    ; before its delay unit blocked (P_MODE: the
  mov [rbx + ge_t.pc], eax                        ; mode after the unit, MODE_PEND off)
  mov dword [rbx + ge_t.mode], P_MODE
  add qword [rbx + ge_t.icount], P_ICNT
  ret
FEND f_exit_pend
FRAG f_pend_static                                ; a status exit in a delay unit (emit_cold):
  mov dword [rbx + ge_t.pend_t], P_IMM            ; the branch's target, for MODE_PEND
FEND f_pend_static
FRAG f_pend_dyn                                   ; ... bri / calli's, saved in tmp
  mov eax, [rbx + ge_t.tmp]
  mov [rbx + ge_t.pend_t], eax
FEND f_pend_dyn
; To the target saved in tmp, by the hash's first slot with the indirect jump here (each bri has
; its own, for the predictor).  P_IMM = the mode's hash, as ge_run's.  A slot that doesn't match,
; a command fetch (pc 0, which an empty slot would match) and a flush go back to ge_run.
FRAG f_exit_probe
  mov eax, [rbx + ge_t.tmp]
  add qword [rbx + ge_t.icount], P_ICNT
  mov edx, eax
  shr edx, 2
  xor edx, P_IMM
  and edx, HASH_SIZE - 1
  shl edx, 4
  cmp eax, [r13 + rdx]
  jne .out
  cmp dword [r13 + rdx + 4], P_MODE
  jne .out
  test eax, eax
  jz .out
  cmp dword [rbx + ge_t.flush], 0
  jne .out
  jmp [r13 + rdx + 8]
.out:
  mov [rbx + ge_t.pc], eax
  mov dword [rbx + ge_t.mode], P_MODE
  ret
FEND f_exit_probe
FRAG f_exit_snap                                  ; a conditional exit (out of line: emit_cold)
  CHAIN_EXIT_SNAP f_exit_snap
FEND f_exit_snap
FRAG f_exit_plain                                 ; a status exit (the same)
  EXIT_SEQ
FEND f_exit_plain
FRAG f_bt_test                                    ; bte / btne: eax against R(s2)
  cmp eax, [rbx + P_B]
FEND f_bt_test
FRAG f_cc_test
  cmp byte [rbx + ge_t.cc], 0
FEND f_cc_test
; (in a pair: the CC from before it)
FRAG f_cc_test_p
  cmp byte [rbx + ge_t.snap_cc], 0
FEND f_cc_test_p
FRAG f_setr1                                      ; call / calli: r1 = return address
  mov dword [rbx + ge_t.r + 4], P_IMM
FEND f_setr1
FRAG f_savetgt                                    ; bri / calli: the target, read now
  mov eax, [rbx + P_A]
  mov [rbx + ge_t.tmp], eax
FEND f_savetgt
FRAG f_bla                                        ; leaves ZF = (old LCC == 0)
  movsxd rax, dword [rbx + P_A]
  movsxd rcx, dword [rbx + P_B]
  add rcx, rax
  test rcx, rcx
  setns dl                                        ; LCC_temp = src2 >= -src1
  mov [rbx + P_D], ecx                            ; src2 = src1 + src2
  movzx eax, byte [rbx + ge_t.lcc]
  mov [rbx + ge_t.lcc], dl
  test eax, eax
FEND f_bla
FRAG f_snap
  vmovdqu ymm0, [rbx + 0]
  vmovdqu [rbx + 256], ymm0
  vmovdqu ymm0, [rbx + 32]
  vmovdqu [rbx + 288], ymm0
  vmovdqu ymm0, [rbx + 64]
  vmovdqu [rbx + 320], ymm0
  vmovdqu ymm0, [rbx + 96]
  vmovdqu [rbx + 352], ymm0
  vmovdqu ymm0, [rbx + 128]
  vmovdqu [rbx + 384], ymm0
  vmovdqu ymm0, [rbx + 160]
  vmovdqu [rbx + 416], ymm0
  vmovdqu ymm0, [rbx + 192]
  vmovdqu [rbx + 448], ymm0
  vmovdqu ymm0, [rbx + 224]
  vmovdqu [rbx + 480], ymm0
  vzeroupper
  movzx eax, byte [rbx + ge_t.cc]                 ; (a byte, as setcc stores it: a dword load couldn't
  mov [rbx + ge_t.snap_cc], eax                   ; be forwarded.  The core half's bc/bnc read the CC from before
  mov dword [rbx + ge_t.snapon], 1                ; the pair, as its register reads: i860.c)
FEND f_snap
FRAG f_unsnap
  mov dword [rbx + ge_t.snapon], 0
FEND f_unsnap
FRAG f_snapcc                                     ; a pair without the snapshot (pair_snap): its
  movzx eax, byte [rbx + ge_t.cc]                 ; core half's bc / bnc still read the CC from
  mov [rbx + ge_t.snap_cc], eax                   ; before it
FEND f_snapcc
FRAG f_savecc                                     ; a pair's FP compare sets CC: it stands even
  movzx eax, byte [rbx + ge_t.cc]                 ; when the core half sets CC (manual 8.6.1)
  mov [rbx + ge_t.cmp_cc], eax
FEND f_savecc
FRAG f_restcc
  mov eax, [rbx + ge_t.cmp_cc]
  mov [rbx + ge_t.cc], eax
FEND f_restcc
FRAG f_tc                                         ; a texture copy's start (0) or end (1): h_tc
  mov edx, P_IMM
  HCALL H_TC
FEND f_tc
FRAG f_cmdwait                                    ; a pair whose core half reads the Command
  cmp dword [rbx + ge_t.qn], 0                    ; with nothing queued waits whole, before
  jne .go                                         ; either half runs (tools/re/repipe/i860.c unit)
  mov dword [rbx + ge_t.status], GE_STATUS_BLOCKED
  db 0xe9
  dd P_SEXIT
.go:
FEND f_cmdwait

; ── FP instructions (emit_fp) ─────────────────────────────────────────────────────────────────
; The translated form of h_fp's common cases: the operation in the host's own precision, under
; ge_run's MXCSR (round to nearest, no FTZ / DAZ).  It gives h_fp's bits whenever the FSR's RM is
; nearest and each result is a normal number or an exact zero (one IEEE rounding of the exact
; value, as i860.c ieee_round): fround's fast path argument, without the double.  Anything else
; goes to the fallback, h_fp for the whole instruction, before any state has changed but the
; prewrite (which h_fp repeats with the same value).  An exponent-255 single (1.f x 2^128 to the
; i860, an infinity or NaN to the host) always gives an exponent-255 result, so the result checks
; catch it; denormal operands are exact both ways.
;
; Registers: the multiplier's operands xmm0, xmm1 -> xmm4; the adder's xmm2, xmm3 -> xmm5.  A
; single is in the low 32 bits with the next 32 zero (loaded by vmovd, the first operand of the
; scalar op), so vmovq stores it as a ge_val's bits.  rax, rcx, rdx, r8 are scratch.
FRAG f_rmchk                                      ; RM (FSR bits 3:2) not nearest: the fallback
  test dword [rbx + ge_t.cr + 4*4], 0xc
  JSLOW 0x85
FEND f_rmchk

; a pipelined operation's prewrite (h_fp prewrite): F(d) = the result leaving its pipeline (P_B
; its bits, P_A its kind), by its kind (P_F0 = F(d), P_F1 = F(d & 30)), the snapshot too in a pair
; (P_F2, P_F3).  It's also what the operation stores at the end, so the commit doesn't store it again.
%macro PWFRAG 2  ; name, pair
FRAG %1
  mov rax, [rbx + P_B]
  test byte [rbx + P_A], 1
  jnz .w64
  mov [rbx + P_F0], eax
%if %2
  mov [rbx + P_F2], eax
%endif
  jmp .done
.w64:
  mov [rbx + P_F1], rax
%if %2
  mov [rbx + P_F3], rax
%endif
.done:
FEND %1
%endmacro
; the same with the kind known at translation (t_k): P_B = the last stage
FRAG f_pwk_s
  mov eax, [rbx + P_B]
  mov [rbx + P_F0], eax
FEND f_pwk_s
FRAG f_pwk_d
  mov rax, [rbx + P_B]
  mov [rbx + P_F1], rax
FEND f_pwk_d
FRAG f_pwk_s_p
  mov eax, [rbx + P_B]
  mov [rbx + P_F0], eax
  mov [rbx + P_F2], eax
FEND f_pwk_s_p
FRAG f_pwk_d_p
  mov rax, [rbx + P_B]
  mov [rbx + P_F1], rax
  mov [rbx + P_F3], rax
FEND f_pwk_d_p
PWFRAG f_pw, 0
PWFRAG f_pw_p, 1

; operand loads into xmm n: from a register (P_A = its read offset) as a single, a single made a
; double, or a double; from a ge_val (P_A = its offset), as h_fp dualop reads them:
;   - A or M (a pipeline's last stage) by its value (gx): for a single operation a single, or a
;     double that is exactly one (so the exact operation is the same: the double bubble of a
;     2-stage multiplier, say), else the fallback; for a double operation either kind;
;   - T or K rekinded to the precision first (a single's bits made a double's, or the reverse:
;     T / KR / KI hold singles unconverted, manual 8.4; h_fp rekind), then by its value.
; Raw kinds read 0.0: the fallback.  xmm5 is the temporary (the adder's result comes last).
%macro LDFRAGS 1
FRAG f_ld_s%1
  vmovd xmm%1, [rbx + P_A]
FEND f_ld_s%1
FRAG f_ld_sd%1
  vcvtss2sd xmm%1, xmm%1, [rbx + P_A]
FEND f_ld_sd%1
FRAG f_ld_d%1
  vmovsd xmm%1, [rbx + P_A]
FEND f_ld_d%1
FRAG f_lv_s%1                                    ; A / M as a single
  lea rcx, [rbx + P_A]
  cmp dword [rcx + ge_val.kind], GV_SINGLE
  jne .d
  vmovd xmm%1, [rcx + ge_val.bits]
  jmp .done
.d:
  cmp dword [rcx + ge_val.kind], GV_DOUBLE
  JSLOW 0x85
  vmovsd xmm5, [rcx + ge_val.bits]                ; a double: on when it converts both ways
  vxorps xmm%1, xmm%1, xmm%1                      ; to the same bits
  vcvtsd2ss xmm%1, xmm%1, xmm5
  vmovq rax, xmm5
  vcvtss2sd xmm5, xmm5, xmm%1
  vmovq rdx, xmm5
  cmp rax, rdx
  JSLOW 0x85
.done:
FEND f_lv_s%1
FRAG f_lv_x%1                                     ; A / M as a double
  lea rcx, [rbx + P_A]
  cmp dword [rcx + ge_val.kind], GV_DOUBLE
  jne .s
  vmovsd xmm%1, [rcx + ge_val.bits]
  jmp .done
.s:
  cmp dword [rcx + ge_val.kind], GV_SINGLE        ; (raw kinds read 0.0: the fallback)
  JSLOW 0x85
  vcvtss2sd xmm%1, xmm%1, [rcx + ge_val.bits]
.done:
FEND f_lv_x%1
FRAG f_lv_ts%1                                    ; T / K at single: a double's bits are
  lea rcx, [rbx + P_A]                            ; s | e[7:0] << 23 | f >> 29
  cmp dword [rcx + ge_val.kind], GV_SINGLE
  jne .d
  vmovd xmm%1, [rcx + ge_val.bits]
  jmp .done
.d:
  cmp dword [rcx + ge_val.kind], GV_DOUBLE
  JSLOW 0x85
  mov rax, [rcx + ge_val.bits]
  mov rdx, rax
  shr rdx, 29
  and edx, 0x7fffff
  mov r8, rax
  shr r8, 52
  and r8d, 0xff
  shl r8d, 23
  or edx, r8d
  shr rax, 63
  shl eax, 31
  or edx, eax
  vmovd xmm%1, edx
.done:
FEND f_lv_ts%1
FRAG f_lv_tsd%1                                   ; K at single (S = 0), for a double operation
  lea rcx, [rbx + P_A]
  cmp dword [rcx + ge_val.kind], GV_SINGLE
  jne .d
  vmovd xmm%1, [rcx + ge_val.bits]
  jmp .cvt
.d:
  cmp dword [rcx + ge_val.kind], GV_DOUBLE
  JSLOW 0x85
  mov rax, [rcx + ge_val.bits]
  mov rdx, rax
  shr rdx, 29
  and edx, 0x7fffff
  mov r8, rax
  shr r8, 52
  and r8d, 0xff
  shl r8d, 23
  or edx, r8d
  shr rax, 63
  shl eax, 31
  or edx, eax
  vmovd xmm%1, edx
.cvt:
  vcvtss2sd xmm%1, xmm%1, xmm%1
FEND f_lv_tsd%1
FRAG f_lv_td%1                                    ; T / K at double: a single's bits are
  lea rcx, [rbx + P_A]                            ; s << 63 | e << 52 | f << 29
  cmp dword [rcx + ge_val.kind], GV_DOUBLE
  jne .s
  vmovsd xmm%1, [rcx + ge_val.bits]
  jmp .done
.s:
  cmp dword [rcx + ge_val.kind], GV_SINGLE
  JSLOW 0x85
  mov eax, [rcx + ge_val.bits]
  mov edx, eax
  shr edx, 31
  shl rdx, 63
  FIELD r8d, eax, 23, 0xff
  shl r8, 52
  or rdx, r8
  and eax, 0x7fffff
  shl rax, 29
  or rdx, rax
  vmovq xmm%1, rdx
.done:
FEND f_lv_td%1
%endmacro
LDFRAGS 0
LDFRAGS 1
LDFRAGS 2
LDFRAGS 3

FRAG f_mul_s
  vmulss xmm4, xmm0, xmm1
FEND f_mul_s
FRAG f_mul_d
  vmulsd xmm4, xmm0, xmm1
FEND f_mul_d
FRAG f_add_s
  vaddss xmm5, xmm2, xmm3
FEND f_add_s
FRAG f_sub_s
  vsubss xmm5, xmm2, xmm3
FEND f_sub_s
FRAG f_add_d
  vaddsd xmm5, xmm2, xmm3
FEND f_add_d
FRAG f_sub_d
  vsubsd xmm5, xmm2, xmm3
FEND f_sub_d
FRAG f_mov                                        ; famov: the operand (converted by its load)
  vmovaps xmm5, xmm2
FEND f_mov
FRAG f_mov_ds                                     ; famov.ds: the one rounding to single
  vxorps xmm5, xmm5, xmm5
  vcvtsd2ss xmm5, xmm5, xmm2
FEND f_mov_ds

; result checks: on when normal (field + 1 in 2..255 for a single: bits 30:24 of x + 2^23 not all
; zero), or an exact zero.  A zero sum is always exact (two operands' exact sum is a multiple of
; the smallest denormal), a zero product only with a zero operand (else it underflowed).  The
; rest - tiny (FZ, the wraps), overflowed (the exponent wraps), exponent 255 - is the fallback's.
FRAG f_chkm_s
  vmovd eax, xmm4
  lea ecx, [rax + 0x800000]
  test ecx, 0x7f000000
  jnz .ok
  test eax, 0x7fffffff
  JSLOW 0x85
  vmovd eax, xmm0
  add eax, eax
  jz .ok
  vmovd eax, xmm1
  add eax, eax
  JSLOW 0x85
.ok:
FEND f_chkm_s
FRAG f_chkm_d
  vmovq rax, xmm4
  mov rcx, rax
  shr rcx, 52
  and ecx, 0x7ff
  dec ecx
  cmp ecx, 0x7fe                                  ; (field 1..0x7fe)
  jb .ok
  add rax, rax
  JSLOW 0x85
  vmovq rax, xmm0
  add rax, rax
  jz .ok
  vmovq rax, xmm1
  add rax, rax
  JSLOW 0x85
.ok:
FEND f_chkm_d
FRAG f_chka_s
  vmovd eax, xmm5
  lea ecx, [rax + 0x800000]
  test ecx, 0x7f000000
  jnz .ok
  test eax, 0x7fffffff
  JSLOW 0x85
.ok:
FEND f_chka_s
FRAG f_chka_d
  vmovq rax, xmm5
  mov rcx, rax
  shr rcx, 52
  and ecx, 0x7ff
  dec ecx
  cmp ecx, 0x7fe
  jb .ok
  add rax, rax
  JSLOW 0x85
.ok:
FEND f_chka_d
FRAG f_chkmov_ds                                  ; famov.ds: a zero only from a zero (a tiny
  vmovd eax, xmm5                                 ; double rounds to one)
  lea ecx, [rax + 0x800000]
  test ecx, 0x7f000000
  jnz .ok
  test eax, 0x7fffffff
  JSLOW 0x85
  vmovq rax, xmm2
  add rax, rax
  JSLOW 0x85
.ok:
FEND f_chkmov_ds

; commits.  Within a block a pipeline's stages don't move: they are its three slots, in an order
; the translation keeps (K_RA, K_RM, K_RL: stage i is in slot (rotation + i) % 3), so a pipelined
; operation just overwrites the oldest slot.  That's one store; with the kind that was there
; already, without the kind.  Every way out of a block puts the slots back in order first
; (f_rot*; a block starts with them in order, and h_fp only sees them so, but for the graphics
; unit's instructions, which touch none: .helper_g).  P_A = the slot.
FRAG f_push5
  mov eax, P_IMM
  vpinsrd xmm0, xmm5, eax, 2
  vmovdqu [rbx + P_A], xmm0
FEND f_push5
FRAG f_push5k
  vmovq [rbx + P_A], xmm5
FEND f_push5k
FRAG f_push4
  mov eax, P_IMM
  vpinsrd xmm0, xmm4, eax, 2
  vmovdqu [rbx + P_A], xmm0
FEND f_push4
FRAG f_push4k
  vmovq [rbx + P_A], xmm4
FEND f_push4k
FRAG f_pushzero                                   ; a pipelined compare: ZERO_S goes in (GV_SINGLE is 0)
  vpxor xmm0, xmm0, xmm0
  vmovdqu [rbx + P_A], xmm0
FEND f_pushzero
; the multiplier with double sources has 2 stages: [new, a double 0, old stage 0].  P_A / P_D =
; old stage 0's slot and its kind, P_B / P_D2 = old stage 1's, which becomes stage 2 and takes it;
; old stage 0's becomes stage 1; P_F0 = old stage 2's, which becomes stage 0
FRAG f_mpush2
  mov rax, [rbx + P_A]
  mov ecx, [rbx + P_D]
  mov [rbx + P_B], rax
  mov [rbx + P_D2], ecx
  mov eax, GV_DOUBLE
  vpxor xmm0, xmm0, xmm0
  vpinsrd xmm0, xmm0, eax, 2
  vmovdqu [rbx + P_A], xmm0
  mov eax, P_IMM
  vpinsrd xmm0, xmm4, eax, 2
  vmovdqu [rbx + P_F0], xmm0
FEND f_mpush2
; a scalar operation's result is its pipeline's last stage (P_A, its kind P_B) and F(d) (P_D: the
; junk for f0 / f1)
FRAG f_last5
  vmovq [rbx + P_A], xmm5
  mov dword [rbx + P_B], P_IMM
FEND f_last5
FRAG f_last4
  vmovq [rbx + P_A], xmm4
  mov dword [rbx + P_B], P_IMM
FEND f_last4
; the slots back in order, for a rotation of 1 or 2.  Bits and kinds apart: a slot's last store may
; be just the bits, and a 16-byte load couldn't be forwarded from it.
%macro ROTV 3  ; name, the pipeline, rotation
FRAG %1
  mov rax, [rbx + %2 + ((%3 + 0) % 3) * ge_val_size + ge_val.bits]
  mov ecx, [rbx + %2 + ((%3 + 0) % 3) * ge_val_size + ge_val.kind]
  mov rdx, [rbx + %2 + ((%3 + 1) % 3) * ge_val_size + ge_val.bits]
  mov r8d, [rbx + %2 + ((%3 + 1) % 3) * ge_val_size + ge_val.kind]
  mov r9, [rbx + %2 + ((%3 + 2) % 3) * ge_val_size + ge_val.bits]
  mov r10d, [rbx + %2 + ((%3 + 2) % 3) * ge_val_size + ge_val.kind]
  mov [rbx + %2 + ge_val.bits], rax
  mov [rbx + %2 + ge_val.kind], ecx
  mov [rbx + %2 + ge_val_size + ge_val.bits], rdx
  mov [rbx + %2 + ge_val_size + ge_val.kind], r8d
  mov [rbx + %2 + 2 * ge_val_size + ge_val.bits], r9
  mov [rbx + %2 + 2 * ge_val_size + ge_val.kind], r10d
FEND %1
%endmacro
ROTV f_rota1, ge_t.apipe, 1
ROTV f_rota2, ge_t.apipe, 2
ROTV f_rotm1, ge_t.mpipe, 1
ROTV f_rotm2, ge_t.mpipe, 2
%macro ROTL 2  ; name, rotation
FRAG %1
  vmovdqu xmm0, [rbx + ge_t.lpipe + ((%2 + 0) % 3) * ge_lval_size]
  mov eax, [rbx + ge_t.lpipe + ((%2 + 0) % 3) * ge_lval_size + ge_lval.n]
  vmovdqu xmm1, [rbx + ge_t.lpipe + ((%2 + 1) % 3) * ge_lval_size]
  mov ecx, [rbx + ge_t.lpipe + ((%2 + 1) % 3) * ge_lval_size + ge_lval.n]
  vmovdqu xmm2, [rbx + ge_t.lpipe + ((%2 + 2) % 3) * ge_lval_size]
  mov edx, [rbx + ge_t.lpipe + ((%2 + 2) % 3) * ge_lval_size + ge_lval.n]
  vmovdqu [rbx + ge_t.lpipe], xmm0
  mov [rbx + ge_t.lpipe + ge_lval.n], eax
  vmovdqu [rbx + ge_t.lpipe + ge_lval_size], xmm1
  mov [rbx + ge_t.lpipe + ge_lval_size + ge_lval.n], ecx
  vmovdqu [rbx + ge_t.lpipe + 2 * ge_lval_size], xmm2
  mov [rbx + ge_t.lpipe + 2 * ge_lval_size + ge_lval.n], edx
FEND %1
%endmacro
ROTL f_rotl1, 1
ROTL f_rotl2, 2
; ftrunc, fix (xmm0 = the operand as a double, its single's exponent 255 an infinity or NaN where
; h_fp has 2^128: all out of range, the same indefinite integer) -> rax; fix by the MXCSR, nearest
; (with another RM it's h_fp's).  Then its raw result into xmm5, 64 bits or the low 32.
FRAG f_trunc
  vcvttsd2si rax, xmm0
FEND f_trunc
FRAG f_fix
  vcvtsd2si rax, xmm0
FEND f_fix
FRAG f_raw64
  vmovq xmm5, rax
FEND f_raw64
FRAG f_raw32
  mov eax, eax
  vmovq xmm5, rax
FEND f_raw32
; fmlow (P_A, P_B = F(s1 & 30), F(s2 & 30)): the low 53 bits of the product of their low 53 bits,
; bit 53 = its top bit, into xmm4
FRAG f_fmlow
  mov rax, [rbx + P_A]
  mov rcx, [rbx + P_B]
  mov r8, (1 << 53) - 1
  and rax, r8
  and rcx, r8
  mul rcx
  and rax, r8
  bt rdx, 41
  jnc .low
  bts rax, 53
.low:
  vmovq xmm4, rax
FEND f_fmlow
; frsqr (xmm1 = s2 -> xmm4 = 1 / sqrt(|s2|) as a double; zero, exponent 255 and NaN: the fallback's)
FRAG f_frsq_s
  vmovd eax, xmm1
  mov ecx, eax
  and ecx, 0x7f800000
  cmp ecx, 0x7f800000
  JSLOW 0x84
  and eax, 0x7fffffff
  JSLOW 0x84
  vmovd xmm1, eax
  vcvtss2sd xmm1, xmm1, xmm1
  vsqrtsd xmm1, xmm1, xmm1
  mov rax, 0x3ff0000000000000
  vmovq xmm4, rax
  vdivsd xmm4, xmm4, xmm1
FEND f_frsq_s
FRAG f_frsq_d
  vmovq rax, xmm1
  btr rax, 63
  mov rcx, 0x7ff0000000000000
  cmp rax, rcx
  JSLOW 0x83
  test rax, rax
  JSLOW 0x84
  vmovq xmm1, rax
  vsqrtsd xmm1, xmm1, xmm1
  mov rax, 0x3ff0000000000000
  vmovq xmm4, rax
  vdivsd xmm4, xmm4, xmm1
FEND f_frsq_d
; fiadd / fisub at 32 bits: the graphics unit's raw result (no checks: an integer), its stage
FRAG f_fiadd
  mov eax, [rbx + P_A]
  add eax, [rbx + P_B]
FEND f_fiadd
FRAG f_fisub
  mov eax, [rbx + P_A]
  sub eax, [rbx + P_B]
FEND f_fisub
FRAG f_gstore
  mov [rbx + ge_t.gpipe + ge_val.bits], rax
  mov dword [rbx + ge_t.gpipe + ge_val.kind], GV_RAW32
FEND f_gstore
FRAG f_gput
  mov [rbx + P_D], eax
FEND f_gput
FRAG f_put4s
  vmovd [rbx + P_D], xmm4
FEND f_put4s
FRAG f_put4d
  vmovq [rbx + P_D], xmm4
FEND f_put4d
FRAG f_put5s
  vmovd [rbx + P_D], xmm5
FEND f_put5s
FRAG f_put5d
  vmovq [rbx + P_D], xmm5
FEND f_put5d
FRAG f_tload                                      ; a dual op's T load: T = the multiplier's last
  mov rax, [rbx + P_A]                            ; stage (P_A, its kind P_B), before it moves on
  mov ecx, [rbx + P_B]
  mov [rbx + ge_t.t + ge_val.bits], rax
  mov [rbx + ge_t.t + ge_val.kind], ecx
FEND f_tload
FRAG f_tloadk                                     ; (T's kind known to be that already)
  mov rax, [rbx + P_A]
  mov [rbx + ge_t.t + ge_val.bits], rax
FEND f_tloadk
FRAG f_kload_s                                    ; a dual op's K load: K = s1 (P_A) in the source
  mov eax, [rbx + P_A]                            ; precision (P_D = KR or KI)
  lea rcx, [rbx + P_D]
  mov [rcx + ge_val.bits], rax
  mov dword [rcx + ge_val.kind], GV_SINGLE
FEND f_kload_s
FRAG f_kload_d
  mov rax, [rbx + P_A]
  lea rcx, [rbx + P_D]
  mov [rcx + ge_val.bits], rax
  mov dword [rcx + ge_val.kind], GV_DOUBLE
FEND f_kload_d

; compares (xmm0 = s1, xmm1 = s2 -> CC).  Singles compare as their values, so exponent 255
; (b2f's 2^128) is the fallback's; doubles are as the host has them (i860.c b2d)
FRAG f_cmpchk_s
  vmovd eax, xmm0
  and eax, 0x7f800000
  cmp eax, 0x7f800000
  JSLOW 0x84
  vmovd eax, xmm1
  and eax, 0x7f800000
  cmp eax, 0x7f800000
  JSLOW 0x84
FEND f_cmpchk_s
%macro CMPFRAGS 2  ; suffix, compare
FRAG f_pfgt_%1                                    ; pfgt: CC = a > b (false if unordered)
  xor eax, eax
  %2 xmm0, xmm1
  seta al
  mov [rbx + ge_t.cc], eax
FEND f_pfgt_%1
FRAG f_pfle_%1                                    ; pfle: CC cleared when a <= b, else set
  xor eax, eax
  %2 xmm1, xmm0
  setae al
  xor al, 1
  mov [rbx + ge_t.cc], eax
FEND f_pfle_%1
FRAG f_pfeq_%1
  xor eax, eax
  %2 xmm0, xmm1
  sete al
  setnp cl
  and al, cl
  mov [rbx + ge_t.cc], eax
FEND f_pfeq_%1
%endmacro
CMPFRAGS s, vucomiss
CMPFRAGS d, vucomisd

; fxfr: R(d) (P_D) = F(s1) (P_A); the graphics unit's stage gets it as a raw word
FRAG f_fxfr
  mov eax, [rbx + P_A]
  mov [rbx + ge_t.gpipe + ge_val.bits], rax
  mov dword [rbx + ge_t.gpipe + ge_val.kind], GV_RAW32
  mov [rbx + P_D], eax
FEND f_fxfr

; frcp (xmm1 = s2 -> xmm4 = 1 / s2 as a double; h_fp's zero and exponent 255 are the fallback's)
FRAG f_frcp_s
  vmovd eax, xmm1
  mov ecx, eax
  and ecx, 0x7f800000
  cmp ecx, 0x7f800000
  JSLOW 0x84
  add eax, eax
  JSLOW 0x84
  vcvtss2sd xmm1, xmm1, xmm1
  mov rax, 0x3ff0000000000000                     ; 1.0
  vmovq xmm4, rax
  vdivsd xmm4, xmm4, xmm1
FEND f_frcp_s
FRAG f_frcp_d
  vmovq rax, xmm1
  add rax, rax
  JSLOW 0x84
  mov rax, 0x3ff0000000000000
  vmovq xmm4, rax
  vdivsd xmm4, xmm4, xmm1
FEND f_frcp_d
FRAG f_cvt4_s                                     ; xmm4 to single (h_fp mk: by the MXCSR)
  vxorps xmm5, xmm5, xmm5
  vcvtsd2ss xmm4, xmm5, xmm4
FEND f_cvt4_s

FRAGS_END gfrags

; The pipe's: where its GEs' output goes.
PIPE_STATE jit
g_ge_out:   resq 1
g_ge_out64: resq 1                                ; the raster side's 64-bit store, when there is one
g_ge_ras:   resq 1                                ; and its 32-bit one (both, or neither)
PIPE_STATE_END

section .data
align 8
g_ge_log:   dq 0
g_ge_step:  dq 0                                  ; debugging: void (*)(ge_t *) before each block
g_ge_units: dd BLOCK_UNITS                        ; debugging: units per block (1: one each)
g_ge_chain: dd 1                                  ; blocks go on to the next themselves (0: each back
                                                  ; through ge_run, for g_ge_step and stop_pc)
g_ge_rec:   dd 0                                  ; profiling: record the translations (ge_aot_dump)
align 8
helpers:    ADDRS h_ld, h_st, h_fldx, h_fstx, h_fp, h_pfld, h_ldc, h_stc, h_halt, h_pst, h_ras, h_out64
            ADDRS h_tc, h_trap
; Texture copies skipped (tc_hook): 1 only when asked for (b2r: -J; getest: GETEST_TCOPY=1)
g_tcopy:    dd 0
; ge.u's words from TC_SIG_PC on (the master's 1998 ge.u, IRIX 6.2: the call of sub_FFEC9D90, the
; copies of the row counts, the handler's row loop and its exit), as DRAM holds them (little-endian)
tc_sig:     dd 0x6FFFF3A0, 0xA0000000, 0x941CDE24, 0x139D0001, 0x941EDE34, 0x1FC0E801, 0x941CDE28
            dd 0x139D0001, 0x941EDE38, 0x1FC0E801, 0x941CDE30, 0x139D0001, 0x941EDE38, 0x13DC0001
            dd 0x9BA0E000, 0x7800000C, 0x9410BD80, 0x9411CD80, 0x121C0001, 0x4C00E002, 0xA0000000
            dd 0x9410C3A0, 0x9411D3A0, 0x121C0001, 0x4C00E002, 0xA0000000, 0x6BFFFFF0, 0x941CDE30
            dd 0x941CDE20
TC_SIG_N    equ ($ - tc_sig) / 4

; What the block's translation knows of the FP values' kinds at this point: GV_SINGLE, GV_DOUBLE or
; KU, unknown.  Everything is unknown at a block's start; a commit tells the stage it fills, and
; h_fp commits the same kinds when an instruction falls back to it (the result precision: fround,
; mk), so only an instruction left to h_fp altogether (.helper) forgets them all.  A kind known
; here takes the load or prewrite without its test.  (Bytes of t_k:)
K_A0        equ 0
K_A1        equ 1
K_A2        equ 2
K_M0        equ 3
K_M1        equ 4
K_M2        equ 5
K_T         equ 6
K_KR        equ 7
K_KI        equ 8
K_L0        equ 9                                 ; the load pipeline's stages: their word counts
K_L1        equ 10
K_L2        equ 11
K_RA        equ 12                                ; the pipelines' rotations (commits, above); these
K_RM        equ 13                                ;   three are always known, and read as a dword
K_RL        equ 14
KU          equ 0xff

; An instruction's fallback goes after the block's code, so the fast path runs straight on
COLD_MAX    equ 1024
COLD_SITES  equ 4096
COLD_STATUS equ -1                                ; (a cold entry's helper: not a call but an exit
COLD_BRANCH equ -2                                ;   at a status check, or a conditional branch)
struc cold
  .word:    resd 1
  .pc:      resd 1
  .helper:  resd 1
  .upc:     resd 1                                ; the exit values (for a helper's own status exit,
  .umode:   resd 1                                ;   the unit's start state: set_exit_here)
  .uicnt:   resd 1
  .first:   resd 1                                ; the jumps here in t_csites
  .n:       resd 1
  .rots:    resd 1                                ; the rotations (K_RA..) there
  .after:   resd 1                                ; and where a fallback rejoins the fast path
  .pend:    resd 1                                ; in a delay unit (t_pend): a status exit sets
  .ptgt:    resd 1                                ;   MODE_PEND, and pend_t from ptgt or tmp
  .resume:  resq 1                                ; that place
endstruc

; The pipe's translations, and the translator's state while it makes one.
PIPE_STATE jit
; Every GE's thread (gfx/gework.asm) reads these as it runs: they have cache lines of their own,
; which a translation doesn't write (2026-12-17: next to t_wlo, short replays took up to 9% longer).
alignb 64
arena:      resq 1
hash:       resq 1                                ; {u32 pc, u32 mode, u64 code} [HASH_SIZE]
w_cache_ptr: array GRAM_SIZE / 4 * 8              ; the kept window block at each pc (WB_*), or 0
g_ge_rmchk: resd 1                                ; the FSR's RM has been other than nearest: fe_rm
n_ges:      resd 1                                ; every GE ge_init has seen (they share the
all_ges:    resq GE_MAX                           ; translations: see the header)
; The translator's, one thread's at a time (gw_tr_lock):
alignb 64
arena_ptr:  resq 1
patch:      resd NPATCH + 1                       ; this copy's placeholder values (frag_put)
t_wlo:      resd 1                                ; the window words the block being translated
t_whi:      resd 1                                ;   read: the lowest and highest pc
t_wcmd:     resd 1                                ;   1: the Command or the Nop among them
cur_ge:     resq 1                                ; the ge_t being translated
t_pc:       resd 1                                ; translator state
t_mode:     resd 1
t_icnt:     resd 1
t_snap:     resd 1                                ; the unit being emitted reads its pair's snapshot
t_word:     resd 1                                ; bte / btne being emitted: src1 is an immediate
t_units:    resd 1
; ── the profiling image (docs/re-ge.md "Profiling the GEs") ─────────────────────────────
; With g_ge_rec set (b2r -j), translate keeps a record of every block it makes in DRAM: a
; header {u32 'GEBK', pc, mode, units, u64 code, u32 bytes, pad} and per unit {u32 host offset,
; pc, word, core word of a pair (else 0), 1 for a pair}.  ge_aot_dump writes the blocks still live
; at exit, code included; tools/re/geaot.py makes them a NASM image with a symbol per block and
; a source line per i860 instruction, which a profiling build links instead of geaot_none.asm.
; translate then takes a block from the image (aot_find) when its words still match DRAM.
alignb 8
rec_buf:    resq 1
rec_ptr:    resq 1
rec_cur:    resq 1                                ; the block being recorded (its header)
t_bstart:   resq 1                                ; the block's first byte in the arena
t_rec:      resd 1                                ; 1: recording this block
t_nunit:    resd 1
aot_img_n:  resq 1                                ; dispatches into the image, and into the arena
aot_jit_n:  resq 1                                ;   (window code included), for ge_aot_report
aot_links:  resq 1                                ; the image's linked exits (AOT_LINKS): flush_all
aot_nlinks: resd 1                                ;   undoes them; how many
            resd 1
; ── the unit being translated ──────────────────────────────────────────────────────────────────
t_unit_pc:  resd 1                                ; the unit's start state, for exits that stop at
t_unit_mode: resd 1                               ;   it (blocking, halting)
t_unit_icnt: resd 1
t_pend:     resd 1                                ; the unit is a delay unit (cold.pend): 1 the
t_ptgt:     resd 1                                ;   branch's target t_ptgt, 2 tmp's, 3 a MODE_PEND
t_dyn:      resd 1                                ;   block's (pend_t already); t_dyn: bri / calli
t_pendblk:  resd 1                                ; translating a MODE_PEND block
t_br:       resd 1                                ; branch info of the unit's core instruction
t_br_w:     resd 1
t_br_pc:    resd 1
t_size:     resd 1                                ; the unit's size (4 or 8)
t_save:     resd 4                                ; branch state saved across the delay unit
alignb 8
t_slow:     resq 32                               ; the JSLOWs of the instruction being emitted
t_nslow:    resd 1
            resd 1
t_k:        resq 2                                ; the FP values' kinds (K_*)
t_ksave:    resq 2                                ;   (bc.t, bla: across the taken path's delay unit)
t_rbefore:  resd 1                                ; the rotations before the FP instruction / pfld
            resd 1                                ;   being emitted (its fallback's)
t_cold_ptr: array COLD_MAX * cold_size
t_csites_ptr: array COLD_SITES * 8
t_ncold:    resd 1
t_ncsites:  resd 1
t_stc:      resd 1                                ; the block has an st.c: it ends after that unit
t_glo:      resd 1                                ; P_GLO's value for this block
t_gs:       resd 1                                ; the fld / fst being emitted: its GEF RAM offset
t_wr:       resd 1                                ; the integer registers the block has written so
                                                  ; far (woff, f_setr1, ld.c): bit n = r(n)
t_ks:       resd 1                                ; the fld / fst being emitted: its constant DRAM
                                                  ; address (r0-relative), or 0 (k_dram)
t_sv:       resd 1                                ; 1: t_sa is the address the load / store being
t_sa:       resd 1                                ;   emitted would use now (spec_addr)
t_fs:       resd 1                                ; S: double sources
t_fr:       resd 1                                ; Rr: a double result (= its ge_val kind)
t_fpp:      resd 1                                ; P: pipelined
t_fd:       resd 1
t_fs1:      resd 1
t_fs2:      resd 1
t_fkk:      resd 1                                ; a dual op's K: ge_t.kr or ge_t.ki
t_fkind:    resd 1                                ; a commit's kind
t_fent:     resq 1                                ; its dpc_table entry
PIPE_STATE_END

section .rdata
s_full:     db "ge: packet queue full", 0

section .text

; ══ the translator ══════════════════════════════════════════════════════════════════════════════

%include "cold.inc"                               ; (sys/: the translator)
; emit(eax = a fragment's number): copied to the arena, the placeholders patched from patch[].
; Preserves rbx, r9-r15 (uses rax, rcx, rdx, rsi, rdi, r8).
emit:
  lea rsi, [gfrags]
  lea rdx, [arena_ptr]
; frag_put(eax = a fragment's number, rsi = its module's table, rdx = that module's arena_ptr,
; patch[] behind it): emit, for gfx/cp.asm too
frag_put:
  movzx ecx, word [rsi + rax*2 + 2]
  movzx eax, word [rsi + rax*2]
  sub rsi, rax
  sub eax, ecx
  mov ecx, eax                                    ; its bytes
  mov rdi, [rdx]
  mov r8, rdi
  rep movsb
  mov [rdx], rdi
  lea edi, [rax - 3]                              ; scan the copy for 0x717171nn
  xor eax, eax
  jmp .more
.scan:
  cmp word [r8 + rax + 1], 0x7171
  jne .next
  cmp byte [r8 + rax + 3], 0x71
  jne .next
  movzx ecx, byte [r8 + rax]
  cmp cl, P_SLOW & 0xff
  je .slow
  cmp cl, P_SEXIT & 0xff
  je .sexit
  cmp cl, NPATCH
  ja .next                                        ; (nor 0: no fragment has a 0x71717100)
  mov ecx, [rdx + rcx*4 + 4]
  mov [r8 + rax], ecx
.took:
  add eax, 3
.next:
  inc eax
.more:
  cmp eax, edi
  jl .scan
  ret
.sexit:                                           ; a status exit: a stub after the block's code
  push rdx
  push rdi
  lea rdi, [r8 + rax]
  mov esi, COLD_STATUS
  call cold_site
  pop rdi
  pop rdx
  jmp .took
.slow:                                            ; a JSLOW: its rel32, fixed by fix_slow
  mov ecx, [t_nslow]
  inc dword [t_nslow]
  lea rsi, [t_slow]
  lea rsi, [rsi + rcx*8]
  lea rcx, [r8 + rax]
  mov [rsi], rcx
  jmp .took

; fix_slow(): the JSLOWs recorded since t_nslow was cleared jump to the arena's current position
fix_slow:
  mov ecx, [t_nslow]
  test ecx, ecx
  jz .done
  lea r8, [t_slow]
  mov rdx, [arena_ptr]
.fix:
  mov rax, [r8 + rcx*8 - 8]
  mov r9, rdx
  sub r9, rax
  sub r9, 4
  mov [rax], r9d
  dec ecx
  jnz .fix
.done:
  ret

; emit_jmp32() -> rax = the position of the rel32 to fix (fix_jcc32)
emit_jmp32:
  mov rdi, [arena_ptr]
  mov byte [rdi], 0xe9
  mov dword [rdi + 1], 0
  lea rax, [rdi + 1]
  add rdi, 5
  mov [arena_ptr], rdi
  ret

; EMIT_EXIT: EMIT for an exit that is linked later (CHAIN_EXIT), its rel32 inside eight aligned bytes.
; Another GE may be running the exit when ge_run writes the rel32 (gfx/gework.asm), and a processor
; fetches code in pieces.  Seen on the Ryzen 9 9950X3D, 2026-12-11: a rel32 across the middle of a
; cache line (32 bytes) read half old and half new, about once in 1e8 runs of a jmp rewritten all
; the time, and one across two lines far more often; never one inside 32 bytes.  It took a GE to
; the exit's link less 16 MiB, or anywhere: a crash now and then.  Eight bytes rather than 32 is
; for other processors (GUESS: that they all fetch at least that at once).  ge_run looks too
; (.patch): an exit that isn't so placed stays unlinked.
%macro EMIT_EXIT 1
  mov ecx, %1_rel32
  call exit_align
  EMIT %1
%endmacro
; exit_align(ecx = the rel32's place in the fragment): nops, up to three bytes, so that it is
exit_align:
  mov rdi, [arena_ptr]
  lea eax, [rdi + rcx]
  and eax, 7
  cmp eax, 4
  jbe .ret
  mov ecx, 8
  sub ecx, eax                                    ; (3, 2 or 1 bytes to the next eight)
  lea rax, [exit_nops]
  mov eax, [rax + rcx*4]
  mov [rdi], eax
  add rdi, rcx
  mov [arena_ptr], rdi
.ret:
  ret
section .rdata
b26_kind:   db BR_BR, BR_CALL, BR_BC, BR_BCT, BR_BNC, BR_BNCT
align 4
exit_nops:
  dd 0, 0x90, 0x9066, 0x001f0f                    ; a nop of 1, 2 and 3 bytes
section .text

; emit_jcc32(cl = condition code) -> rax = position of the rel32 to fix
emit_jcc32:
  mov rdi, [arena_ptr]
  mov byte [rdi], 0x0f
  sub cl, -128
  mov [rdi + 1], cl
  mov dword [rdi + 2], 0
  lea rax, [rdi + 2]
  add rdi, 6
  mov [arena_ptr], rdi
  ret
; fix_jcc32(rax = position): the jump goes to the current arena position
fix_jcc32:
  mov rdx, [arena_ptr]
  sub rdx, rax
  sub rdx, 4
  mov [rax], edx
  ret

; register operand offsets (t_snap selects the snapshot for reads)
; roff(ecx = n) -> eax ; woff(ecx = n) -> eax ; froff / fwoff likewise
roff:
  lea eax, [rcx*4 + ge_t.r]
  cmp dword [t_snap], 0
  je .r
  add eax, ge_t.snap_r - ge_t.r
.r:
  ret
woff:
  lea eax, [rcx*4 + ge_t.r]
  test ecx, ecx
  jz .zero
  bts dword [t_wr], ecx                           ; (the block writes it: spec_addr)
  ret
.zero:
  mov eax, ge_t.junk
  ret
froff:
  and ecx, 31
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [t_snap], 0
  je .r
  add eax, ge_t.snap_f - ge_t.f
.r:
  ret
fwoff:
  and ecx, 31
  lea eax, [rcx*4 + ge_t.f]
  cmp ecx, 1
  ja .r
  mov eax, ge_t.junk
.r:
  ret

; set the exit placeholders: PC = edx, MODE = [t_mode], ICNT = [t_icnt]
set_exit:
  PATCH P_PC, edx
  mov eax, [t_mode]
  PATCH P_MODE, eax
  mov eax, [t_icnt]
  PATCH P_ICNT, eax
  ret

; tick(): i860.c tick_mode on t_mode
tick:
  mov eax, [t_mode]
  movzx ecx, ah                                   ; enter_dual
  test ecx, ecx
  jz .leave
  dec ecx
  mov ah, cl
  test ecx, ecx
  jnz .store
  mov al, 1                                       ; dual mode starts
  and eax, 0x0000ffff                             ; leave_dual = 0
  jmp .store
.leave:
  FIELD ecx, eax, 16, 0xff
  test ecx, ecx
  jz .store
  dec ecx
  and eax, 0xff00ffff
  shl ecx, 16
  or eax, ecx
  test ecx, ecx
  jnz .store
  and eax, 0xffffff00                             ; back to single mode
.store:
  mov [t_mode], eax
  ret

; fetch(ecx = guest pc, in DRAM or the GEF window) -> eax = instruction word; uses rax, rdx.  A
; window fetch also notes, for ge_run's w_cache, what the block has read (t_wlo, t_whi, t_wcmd).
fetch:
  mov rax, [cur_ge]
  cmp ecx, DRAM_BASE
  jb .window
  mov rax, [rax + ge_t.dram]
  lea edx, [rcx + DRAM_SIZE]
  mov eax, [rax + rdx]
  ret
.window:                                          ; the GEF window (translate only gets here
  cmp ecx, [t_wlo]                                ; with pc < GRAM_SIZE)
  jae .w_lo
  mov [t_wlo], ecx
.w_lo:
  cmp ecx, [t_whi]
  jbe .w_hi
  mov [t_whi], ecx
.w_hi:
  mov edx, ecx
  cmp edx, 0x100
  jae .canon
  or edx, 0x2000                                  ; the canonical address
.canon:
  cmp edx, 0x2000
  je .cmd
  cmp edx, 0x2004
  je .nop
  mov eax, [rax + ge_t.gram + rdx]
  ret
.cmd:
  mov dword [t_wcmd], 1
  mov eax, [rax + ge_t.fcmd]                      ; (ge_run popped it)
  ret
.nop:
  mov dword [t_wcmd], 1
  mov eax, GRAM_NOP
  ret

; mark_code(ecx = guest pc): the page holds translated code from now on (in every GE)
mark_code:
  cmp ecx, DRAM_BASE
  jb .no                                          ; (window code: its words are checked on entry)
  lea edx, [rcx + DRAM_SIZE]
  shr edx, 12
  xor r8d, r8d
.ge:
  cmp r8d, [n_ges]
  jae .no
  lea rax, [all_ges]
  mov rax, [rax + r8*8]
  mov byte [rax + ge_t.codepage + rdx], 1
  inc r8d
  jmp .ge
.no:
  ret

; clear_marks(): no page holds translated code (after flush_all); keeps rcx, rdx, r8, r9
clear_marks:
  push rdi
  push rcx
  push rsi
  xor esi, esi
.ge:
  cmp esi, [n_ges]
  jae .done
  lea rdi, [all_ges]
  mov rdi, [rdi + rsi*8]
  lea rdi, [rdi + ge_t.codepage]
  mov ecx, DRAM_SIZE / 4096
  xor eax, eax
  rep stosb
  inc esi
  jmp .ge
.done:
  pop rsi
  pop rcx
  pop rdi
  ret

; emit_halt(edx = word, r8d = pc): a call to h_halt
emit_hcall:                                       ; (r9d = helper slot)
  PATCH P_IMM, edx
  PATCH P_PC2, r8d
  PATCH P_HELP, r9d
  call set_exit_here                              ; a status exit stops at this unit
  EMIT f_hcall
  ret
emit_halt:
  mov r9d, H_HALT
  jmp emit_hcall

; set_exit_here(): exit values for "stop at this unit": its start state, t_unit_*
set_exit_here:
  mov eax, [t_unit_pc]
  PATCH P_PC, eax
  mov eax, [t_unit_mode]
  PATCH P_MODE, eax
  mov eax, [t_unit_icnt]
  PATCH P_ICNT, eax
  ret


; branch kinds (t_br)
BR_NONE   equ 0
BR_EQ     equ 1           ; bte (non-delayed)
BR_NE     equ 2           ; btne
BR_BC     equ 3           ; bc
BR_BNC    equ 4           ; bnc
BR_BR     equ 5           ; br  (delayed)
BR_CALL   equ 6           ; call
BR_BRI    equ 7           ; bri
BR_CALLI  equ 8           ; calli
BR_BCT    equ 9           ; bc.t
BR_BNCT   equ 10          ; bnc.t
BR_BLA    equ 11          ; bla
BR_END    equ 12          ; the unit ended the block (halt)
BR_TRAP   equ 13          ; trap: on at GE_TRAP_HANDLER, not delayed (h_trap ran first)

; emit_instr(edx = word, r8d = pc): one instruction's code; sets t_br for branches.
; Uses everything volatile + rsi, rdi; preserves rbx, r12-r15.
emit_instr:
  push r13
  push r14
  sub rsp, 8
  mov r13d, edx
  mov r14d, r8d
  call set_exit_here                              ; for fragments that can stop at this unit
  mov eax, r13d
  shr eax, 26                                     ; op
  cmp eax, 0x12
  je .fp
  cmp eax, 0x20
  jae .alu
  JUMP rax, rcx, .op_table
.op_table:                                         ; ops 0x00-0x1f
  JUMPS emit_instr.ld, emit_instr.ld, emit_instr.ixfr, emit_instr.st          ; 00-03
  JUMPS emit_instr.ld, emit_instr.ld, emit_instr.bad, emit_instr.st           ; 04-07
  JUMPS emit_instr.fldst, emit_instr.fldst, emit_instr.fldst, emit_instr.fldst ; 08-0b
  JUMPS emit_instr.ldc, emit_instr.fldst, emit_instr.stc, emit_instr.fldst    ; 0c-0f
  JUMPS emit_instr.bri, emit_instr.trap, emit_instr.fp, emit_instr.esc        ; 10-13
  JUMPS emit_instr.bt, emit_instr.bt, emit_instr.bt, emit_instr.bt            ; 14-17
  JUMPS emit_instr.fldst, emit_instr.fldst, emit_instr.b26, emit_instr.b26    ; 18-1b
  JUMPS emit_instr.b26, emit_instr.b26, emit_instr.b26, emit_instr.b26        ; 1c-1f

.fp:                                              ; FP ops: translated, or the helper
  mov edx, r13d
  mov r8d, r14d
  call emit_fp
  jmp .done

.alu:                                             ; integer ALU, op 0x20-0x3f (and bla 0x2d)
  cmp eax, 0x2d
  je .bla
  cmp eax, 0x32                                   ; no register forms of andh/andnoth/orh/xorh
  je .bad
  cmp eax, 0x36
  je .bad
  cmp eax, 0x3a
  je .bad
  cmp eax, 0x3e
  je .bad
  mov ecx, eax                                    ; shl / shra to r0 changes nothing: nop is shl r0,
  and ecx, ~1                                     ; r0, r0, and ge.u's pairs are full of them
  cmp ecx, 0x28
  je .alu_noeffect
  cmp ecx, 0x2e
  jne .alu_go
.alu_noeffect:
  test r13d, 31 << 16
  jz .done
.alu_go:
  mov ecx, eax
  and ecx, 1
  jz .alu_reg
  ; immediate src1: sign-extended for add/sub, else zero-extended; h forms shifted up 16
  movzx edx, r13w
  cmp eax, 0x28
  jae .alu_zext
  movsx edx, r13w
.alu_zext:
  cmp eax, 0x33
  je .alu_hi
  cmp eax, 0x37
  je .alu_hi
  cmp eax, 0x3b
  je .alu_hi
  cmp eax, 0x3f
  je .alu_hi
  jmp .alu_imm
.alu_hi:
  shl edx, 16
.alu_imm:
  PATCH P_IMM, edx
  push rax
  EMIT f_lda_i
  pop rax
  jmp .alu_b
.alu_reg:
  FIELD ecx, r13d, 11, 31
  push rax
  call roff
  PATCH P_A, eax
  EMIT f_lda_r
  pop rax
.alu_b:
  FIELD ecx, r13d, 21, 31
  push rax
  call roff
  PATCH P_B, eax
  EMIT f_ldb
  pop rax
  shr eax, 1                                      ; f_addu .. f_shra: ops 0x20, 0x22 .. 0x2e
  sub eax, 0x10
  cmp eax, 8
  jb .alu_n
  shr eax, 1                                      ; f_and .. f_xor: 0x30, 0x34, 0x38, 0x3c
  add eax, 4
.alu_n:
  add eax, f_addu_n
  call emit
  FIELD ecx, r13d, 16, 31
  call woff
  PATCH P_D, eax
  EMIT f_std
  jmp .done

.bla:
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  FIELD ecx, r13d, 21, 31
  call roff
  PATCH P_B, eax
  FIELD ecx, r13d, 21, 31
  call woff
  PATCH P_D, eax
  mov dword [t_br], BR_BLA
  jmp .branch_info

.ld:                                              ; op 0, 1, 4, 5
  mov eax, r13d
  shr eax, 26
  test eax, 1
  jz .ld_any
  test r13d, 31 << 21
  jnz .ld_any
  movzx r8d, r13w                                 ; (r0 + a constant)
  mov ecx, 1
  cmp eax, 4
  jb .ldc_size
  and r8d, 0xfffe
  mov ecx, 2
  test r13d, 1
  jz .ldc_size
  mov ecx, 4
.ldc_size:
  movsx eax, r8w
  mov r8d, ecx
  call static_gram
  jnz .ld_k
  PATCH P_A, eax
  cmp r8d, 2
  jb .ldg8
  je .ldg16
  EMIT f_ldg32
  jmp .ld_st
.ldg16:
  EMIT f_ldg16
  jmp .ld_st
.ldg8:
  EMIT f_ldg8
  jmp .ld_st
.ld_k:                                            ; (eax = the constant, ecx = r8d = bytes)
  call k_dram
  jnz .ld_any
  PATCH P_IMM, eax
  cmp r8d, 2
  jb .ldk8
  je .ldk16
  EMIT f_ldk32
  jmp .ld_st
.ldk16:
  EMIT f_ldk16
  jmp .ld_st
.ldk8:
  EMIT f_ldk8
  jmp .ld_st
.ld_any:
  call spec_addr
  mov eax, r13d
  shr eax, 26
  call emit_ea_ld
  mov eax, r13d
  shr eax, 26
  cmp eax, 4
  jb .ld8
  test r13d, 1
  jnz .ld32
  mov r9d, 2
  call gram_spec
  test eax, eax
  jz .ld16_gen
  EMIT f_ldr16
  jmp .ld_st
.ld16_gen:
  EMIT f_ld16
  jmp .ld_st
.ld8:
  mov r9d, 1
  call gram_spec
  test eax, eax
  jz .ld8_gen
  EMIT f_ldr8
  jmp .ld_st
.ld8_gen:
  EMIT f_ld8
  jmp .ld_st
.ld32:
  mov r9d, 4
  call gram_spec
  test eax, eax
  jz .ld32_gen
  EMIT f_ldr32
  jmp .ld_st
.ld32_gen:
  EMIT f_ld32
.ld_st:
  FIELD ecx, r13d, 16, 31
  call woff
  PATCH P_D, eax
  EMIT f_std
  jmp .done

.st:                                              ; op 3, 7: offset split over dest and low 11
  FIELD ecx, r13d, 21, 31
  call roff
  PATCH P_B, eax
  FIELD eax, r13d, 5, 0xf800
  mov ecx, r13d
  and ecx, 0x7ff
  or eax, ecx
  movsx eax, ax
  mov ecx, r13d
  shr ecx, 26
  cmp ecx, 7
  jne .st_off
  and eax, ~1
.st_off:
  PATCH P_IMM, eax
  test r13d, 31 << 21
  jnz .st_any
  mov r8d, r13d                                   ; (r0 + a constant)
  shr r8d, 26
  mov ecx, 1
  cmp r8d, 3
  je .stc_size
  mov ecx, 2
  test r13d, 1
  jz .stc_size
  mov ecx, 4
.stc_size:
  mov r8d, ecx
  call static_gram
  jnz .st_k
  PATCH P_B, eax
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  cmp r8d, 2
  jb .stg8
  je .stg16
  EMIT f_stg32
  jmp .done
.stg16:
  EMIT f_stg16
  jmp .done
.stg8:
  EMIT f_stg8
  jmp .done
.st_k:                                            ; (eax = the constant, ecx = r8d = bytes)
  call k_dram
  jnz .st_any
  PATCH P_IMM, eax
  call k_page
  PATCH P_B, eax
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  cmp r8d, 2
  jb .stk8
  je .stk16
  EMIT f_stk32
  jmp .done
.stk16:
  EMIT f_stk16
  jmp .done
.stk8:
  EMIT f_stk8
  jmp .done
.st_any:
  call spec_addr
  EMIT f_addr_i
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  mov eax, r13d
  shr eax, 26
  cmp eax, 3
  je .st8
  test r13d, 1
  jnz .st32
  mov r9d, 2
  call gram_spec
  test eax, eax
  jz .st16_gen
  EMIT f_str16
  jmp .done
.st16_gen:
  EMIT f_st16
  jmp .done
.st8:
  mov r9d, 1
  call gram_spec
  test eax, eax
  jz .st8_gen
  EMIT f_str8
  jmp .done
.st8_gen:
  EMIT f_st8
  jmp .done
.st32:
  mov r9d, 4
  call out_spec
  test eax, eax
  jz .st32_g
  EMIT f_sto32
  jmp .done
.st32_g:
  call gram_spec                                  ; (r9d still 4)
  test eax, eax
  jz .st32_gen
  EMIT f_str32
  jmp .done
.st32_gen:
  EMIT f_st32
  jmp .done

.ixfr:
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  FIELD ecx, r13d, 16, 31
  call fwoff
  PATCH P_D, eax
  EMIT f_ixfr
  jmp .done

.fldst:                                           ; 8 9 10 11 (fld/fst), 0x0d flush, 0x0f pst.d, 0x18/0x19 pfld
  mov eax, r13d
  shr eax, 26
  cmp eax, 0x18
  jae .pfld
  cmp eax, 0x0f
  je .pst
  mov dword [t_gs], 0
  mov dword [t_ks], 0
  cmp eax, 0x0d
  je .f_ea
  mov ecx, r13d                                   ; r0 + a constant, no autoincrement: its offset
  and ecx, 31 << 21 | 1
  jnz .f_ea
  test eax, 1
  jz .f_ea
  call static_f
  jnz .f_k
  mov [t_gs], eax
  jmp .f_words
.f_k:                                             ; (eax = the constant, ecx = its bytes: static_f)
  call k_dram
  jnz .f_ea
  mov [t_ks], eax
  jmp .f_words
.f_ea:
  ; the effective address, autoincrement
  call spec_addr
  call emit_ea_f
.f_words:
  mov eax, r13d
  shr eax, 26
  cmp eax, 0x0d
  je .done                                        ; flush: only the autoincrement
  ; words: 1 (.l), 4 (.q), 2 (.d)
  mov r9d, 1
  test r13d, 2
  jnz .w_ok
  mov r9d, 2
  test r13d, 4
  jz .w_ok
  mov r9d, 4
.w_ok:
  FIELD ecx, r13d, 16, 31                         ; d
  PATCH P_IMM, ecx
  push r9
  ; the register offsets for k = 0..3
  cmp eax, 10
  jae .fst_regs
  push rcx
  call fwoff
  PATCH P_F0, eax
  mov ecx, [rsp]
  inc ecx
  call fwoff
  PATCH P_F1, eax
  mov ecx, [rsp]
  add ecx, 2
  call fwoff
  PATCH P_F2, eax
  mov ecx, [rsp]
  add ecx, 3
  call fwoff
  PATCH P_F3, eax
  pop rcx
  pop r9
  mov eax, [t_ks]
  test eax, eax
  jnz .fldk
  mov eax, [t_gs]
  test eax, eax
  jnz .fldg
  cmp r9d, 1
  je .fld1
  cmp r9d, 2
  je .fld2
  mov r9d, 16
  call gram_spec
  test eax, eax
  jz .fld4_gen
  EMIT f_fldr4
  jmp .done
.fld4_gen:
  EMIT f_fld4
  jmp .done
.fldg:
  call patch_gwords
  cmp r9d, 1
  je .fldg1
  cmp r9d, 2
  je .fldg2
  cmp ecx, 2
  jb .fldg4
  cmp ecx, 28
  ja .fldg4
  EMIT f_fldg4x
  jmp .done
.fldg4:
  EMIT f_fldg4
  jmp .done
.fldg2:
  EMIT f_fldg2
  jmp .done
.fldg1:
  EMIT f_fldg1
  jmp .done
.fldk:
  PATCH P_IMM, eax
  cmp r9d, 1
  je .fldk1
  cmp r9d, 2
  je .fldk2
  EMIT f_fldk4
  jmp .done
.fldk2:
  EMIT f_fldk2
  jmp .done
.fldk1:
  EMIT f_fldk1
  jmp .done
.fld1:
  mov r9d, 4
  call gram_spec
  test eax, eax
  jz .fld1_gen
  EMIT f_fldr1
  jmp .done
.fld1_gen:
  EMIT f_fld1
  jmp .done
.fld2:
  mov r9d, 8
  call gram_spec
  test eax, eax
  jz .fld2_gen
  EMIT f_fldr2
  jmp .done
.fld2_gen:
  EMIT f_fld2
  jmp .done
.fst_regs:
  push rcx
  call froff
  PATCH P_F0, eax
  mov ecx, [rsp]
  inc ecx
  call froff
  PATCH P_F1, eax
  mov ecx, [rsp]
  add ecx, 2
  call froff
  PATCH P_F2, eax
  mov ecx, [rsp]
  add ecx, 3
  call froff
  PATCH P_F3, eax
  pop rcx
  pop r9
  mov eax, [t_ks]
  test eax, eax
  jnz .fstk
  mov eax, [t_gs]
  test eax, eax
  jnz .fstg
  cmp r9d, 1
  je .fst1
  cmp r9d, 2
  je .fst2
  mov r9d, 16
  call gram_spec
  test eax, eax
  jz .fst4_gen
  EMIT f_fstr4
  jmp .done
.fst4_gen:
  EMIT f_fst4
  jmp .done
.fstg:
  call patch_gwords
  cmp r9d, 1
  je .fstg1
  cmp r9d, 2
  je .fstg2
  EMIT f_fstg4
  jmp .done
.fstg2:
  EMIT f_fstg2
  jmp .done
.fstg1:
  EMIT f_fstg1
  jmp .done
.fstk:
  PATCH P_B, eax
  call k_page
  PATCH P_D, eax
  cmp r9d, 1
  je .fstk1
  cmp r9d, 2
  je .fstk2
  EMIT f_fstk4
  jmp .done
.fstk2:
  EMIT f_fstk2
  jmp .done
.fstk1:
  EMIT f_fstk1
  jmp .done
.fst1:
  mov r9d, 4
  call out_spec
  test eax, eax
  jz .fst1_g
  EMIT f_fsto1
  jmp .done
.fst1_g:
  call gram_spec                                  ; (r9d still 4)
  test eax, eax
  jz .fst1_gen
  EMIT f_fstr1
  jmp .done
.fst1_gen:
  EMIT f_fst1
  jmp .done
.fst2:
  mov r9d, 8
  call out_spec
  test eax, eax
  jz .fst2_g
  EMIT f_fsto2
  jmp .done
.fst2_g:
  call gram_spec
  test eax, eax
  jz .fst2_gen
  EMIT f_fstr2
  jmp .done
.fst2_gen:
  EMIT f_fst2
  jmp .done
.pfld:                                            ; pfld: inline, h_pfld the fallback
  mov dword [t_nslow], 0
  mov ecx, [t_k + K_RA]
  mov [t_rbefore], ecx
  mov ecx, r13d                                   ; r0 + a constant, no autoincrement, in the plain
  and ecx, 31 << 21 | 1                           ; part: just that memory, no fallback
  jnz .pf_any
  test eax, 1
  jz .pf_any
  call static_f
  jnz .pf_any
  PATCH P_A, eax
  test r13d, 2
  jz .pfg_dq
  EMIT f_pfldg1
  mov ecx, 1
  jmp .pf_inc
.pfg_dq:
  test r13d, 4
  jz .pfg_d
  EMIT f_pfldg4
  mov ecx, 4
  jmp .pf_inc
.pfg_d:
  EMIT f_pfldg2
  mov ecx, 2
  jmp .pf_inc
.pf_any:
  FIELD ecx, r13d, 21, 31                         ; the address: as fld's, the autoincrement
                                                  ; after the loads
  call roff
  PATCH P_B, eax
  test r13d, 1 << 26                              ; (op 0x19: an immediate)
  jz .pf_reg
  movzx ecx, r13w
  mov edx, 0xfff8
  test r13d, 2
  jz .pf_mask
  mov edx, 0xfffc
.pf_mask:
  and ecx, edx
  movsx ecx, cx
  PATCH P_IMM, ecx
  EMIT f_addr_i
  jmp .pf_words
.pf_reg:
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  EMIT f_addr_r
.pf_words:
  test r13d, 2                                    ; .l 1, .q 4, .d 2 words
  jz .pf_dq
  EMIT f_pfld1
  mov ecx, 1
  jmp .pf_inc
.pf_dq:
  test r13d, 4
  jz .pf_d
  EMIT f_pfld4
  mov ecx, 4
  jmp .pf_inc
.pf_d:
  EMIT f_pfld2
  mov ecx, 2
.pf_inc:
  PATCH P_IMM, ecx
  test r13d, 1
  jz .pf_regs
  FIELD ecx, r13d, 21, 31
  call woff
  PATCH P_D2, eax
  EMIT f_autoinc
.pf_regs:
  mov ecx, r13d                                   ; F(d) .. F(d + 3), wrapping
  shr ecx, 16
  call fwoff
  PATCH P_F0, eax
  mov ecx, r13d
  shr ecx, 16
  inc ecx
  call fwoff
  PATCH P_F1, eax
  mov ecx, r13d
  shr ecx, 16
  add ecx, 2
  call fwoff
  PATCH P_F2, eax
  mov ecx, r13d
  shr ecx, 16
  add ecx, 3
  call fwoff
  PATCH P_F3, eax
  mov ecx, 2                                      ; the oldest slot
  call l_slot
  PATCH P_B, eax
  add eax, ge_lval.n
  PATCH P_D, eax
  movzx eax, byte [t_k + K_L2]                    ; the words leaving: known, or not
  mov ecx, f_pfr0_n
  test eax, eax
  jz .pf_shift
  mov ecx, f_pfr1_n
  cmp eax, 1
  je .pf_shift
  mov ecx, f_pfr2_n
  cmp eax, 2
  je .pf_shift
  cmp eax, 4
  jne .pf_any_n
  mov ecx, f_pfr4_n
  FIELD eax, r13d, 16, 31
  cmp eax, 2
  jb .pf_shift
  cmp eax, 28
  ja .pf_shift
  mov ecx, f_pfr4x_n
  jmp .pf_shift
.pf_any_n:
  mov ecx, f_pfrx_n
.pf_shift:
  mov eax, ecx
  call emit
  mov eax, 1                                      ; the new words' count: there already?
  test r13d, 2
  jnz .pf_n
  mov eax, 2
  test r13d, 4
  jz .pf_n
  mov eax, 4
.pf_n:
  cmp al, [t_k + K_L2]
  je .pf_counts
  EMIT f_pfn                                      ; (P_IMM: since .pf_inc)
.pf_counts:
  mov ax, [t_k + K_L0]                            ; (what it did, to the word counts)
  mov [t_k + K_L1], ax
  mov eax, 1
  test r13d, 2
  jnz .pf_m
  mov eax, 2
  test r13d, 4
  jz .pf_m
  mov eax, 4
.pf_m:
  mov [t_k + K_L0], al
  mov al, [t_k + K_RL]                            ; (and the rotation)
  add al, 2
  cmp al, 3
  jb .pf_r
  sub al, 3
.pf_r:
  mov [t_k + K_RL], al
  cmp dword [t_nslow], 0
  je .done
  mov edx, r13d                                   ; the fallback (which blocks at the Command with
  mov r8d, r14d                                   ; nothing changed, and exits)
  mov r9d, H_PFLD
  call cold_add
  jmp .done
.pst:                                             ; pst.d: h_pst
  call emit_ea_f
  FIELD ecx, r13d, 16, 31
  PATCH P_IMM, ecx
  EMIT f_pst
  jmp .done

.ldc:
  FIELD ecx, r13d, 16, 31                         ; (h_ldc writes R(d))
  bts dword [t_wr], ecx
  mov edx, r13d
  mov r8d, r14d
  mov r9d, H_LDC
  call emit_hcall
  jmp .done
.stc:
  mov dword [t_stc], 1
  mov edx, r13d
  mov r8d, r14d
  mov r9d, H_STC
  call emit_hcall
  jmp .done

.bri:
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  mov dword [t_br], BR_BRI
  jmp .branch_info
.esc:                                             ; core escape: calli, lock/unlock/intovr
  mov eax, r13d
  and eax, 31
  cmp eax, 2
  je .calli
  cmp eax, 1
  je .done
  cmp eax, 7
  je .done
  cmp eax, 4
  je .done
  jmp .bad
.calli:
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  mov dword [t_br], BR_CALLI
  jmp .branch_info
.bt:                                              ; 0x14-0x17 btne/bte
  mov eax, r13d
  shr eax, 26
  test eax, 1
  jz .bt_reg
  FIELD ecx, r13d, 11, 31
  PATCH P_IMM, ecx
  mov dword [t_word], 1                           ; src1 is the immediate
  jmp .bt_b
.bt_reg:
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  mov dword [t_word], 0
.bt_b:
  FIELD ecx, r13d, 21, 31
  call roff
  PATCH P_B, eax
  mov eax, r13d
  shr eax, 26
  mov ecx, BR_NE
  cmp eax, 0x16
  jb .bt_kind
  mov ecx, BR_EQ
.bt_kind:
  mov [t_br], ecx
  jmp .branch_info
.b26:                                             ; 0x1a-0x1f
  mov eax, r13d
  shr eax, 26
  lea rcx, [b26_kind]
  movzx eax, byte [rcx + rax - 0x1a]
  mov [t_br], eax
  jmp .branch_info
.trap:                                            ; trap (ge.u's GE_PAGEKEY, GE_PAGELOAD): h_trap,
  cmp dword [t_unit_mode], 0                      ; then on at GE_TRAP_HANDLER (BR_TRAP).  In dual
  jne .bad                                        ; mode a halt, as i860.c (and in a delay slot:
  mov edx, r13d                                   ; emit_delay)
  mov r8d, r14d
  mov r9d, H_TRAP
  call emit_hcall
  mov dword [t_br], BR_TRAP
  jmp .branch_info
.bad:
  mov edx, r13d
  mov r8d, r14d
  call emit_halt
  mov dword [t_br], BR_END
  jmp .done
.branch_info:
  mov [t_br_w], r13d
  mov [t_br_pc], r14d
.done:
  add rsp, 8
  pop r14
  pop r13
  ret

; ── FP instructions ────────────────────────────────────────────────────────────────────────────
; emit_fp(edx = word, r8d = pc): an FP instruction (op 0x12) decoded now, as h_fp would at run
; time, and translated: fmul / pfmul / pfmul3, fadd / fsub / famov and their pipelined forms,
; pfgt / pfle / pfeq, the dual operations (pfam, pfsm, pfmam, pfmsm), fxfr and frcp, in the
; precisions where one IEEE rounding gives h_fp's bits (not double sources with a single result,
; but famov).  Each check that fails goes to h_fp for the whole instruction (the fragments'
; header).  ftrunc, fix, fmlow, frsqr and fiadd / fisub at 32 bits are here too.  The rest - the
; graphics unit's, 64-bit fiadd - is h_fp's.
;
; Sources (dpc_table's codes): 0 K, 1 s1, 2 s2, 3 T, 4 A, 5 M.  K is read at the source precision
; (rekind) and T at the result precision; s1 and s2 at the source precision for the multiplier
; and the result precision for the adder (h_fp dualop).

LK_S        equ 0                                 ; register loads (ld_tab): a single, a single as
LK_SD       equ 1                                 ;   a double, a double
LK_D        equ 2
LV_S        equ 0                                 ; ge_val loads (lv_tab): A / M at single, at
LV_X        equ 1                                 ;   double; T / K rekinded to single, the same
LV_TS       equ 2                                 ;   as a double (K for S = 0, Rr = 1), rekinded
LV_TSD      equ 3                                 ;   to double
LV_TD       equ 4

emit_fp:
  push rbx
  push r12
  push r13
  push r14
  push r15
  mov r13d, edx
  mov r14d, r8d
  mov dword [t_nslow], 0
  mov eax, [t_k + K_RA]
  mov [t_rbefore], eax
  FIELD eax, r13d, 8, 1
  mov [t_fs], eax
  FIELD eax, r13d, 7, 1
  mov [t_fr], eax
  FIELD eax, r13d, 10, 1
  mov [t_fpp], eax
  FIELD eax, r13d, 16, 31
  mov [t_fd], eax
  FIELD eax, r13d, 11, 31
  mov [t_fs1], eax
  FIELD eax, r13d, 21, 31
  mov [t_fs2], eax
  mov eax, r13d
  and eax, 0x7f
  mov r12d, eax                                   ; op
  cmp eax, 0x20
  jb .dual
  je .mul
  cmp eax, 0x24
  je .mul
  cmp eax, 0x30
  je .addsub
  cmp eax, 0x31
  je .addsub
  cmp eax, 0x33
  je .famov
  cmp eax, 0x34
  je .cmp
  cmp eax, 0x35
  je .cmp
  cmp eax, 0x40
  je .fxfr
  cmp eax, 0x22
  je .frcp
  cmp eax, 0x23
  je .frsqr
  cmp eax, 0x21
  je .fmlow
  cmp eax, 0x3a
  je .ftrunc
  cmp eax, 0x32
  je .ffix
  cmp eax, 0x49
  je .fiadd
  cmp eax, 0x4d
  je .fiadd
  cmp eax, 0x50                                   ; the graphics unit's (their stage isn't A or M)
  je .helper_g
  cmp eax, 0x51
  je .helper_g
  cmp eax, 0x57
  je .helper_g
  cmp eax, 0x5f
  je .helper_g
  cmp eax, 0x5a
  je .helper_g
.helper:                                          ; (h_fp sees the slots in order, and leaves them so)
  mov eax, [t_k + K_RA]
  call e_rots
  mov dword [t_k + K_RA], 0
  call k_forget
  mov edx, r13d
  mov r8d, r14d
  mov r9d, H_FP
  call emit_hcall
  jmp .out

.helper_g:                                        ; (touches no slot or kind: the rotations can stay)
  mov edx, r13d
  mov r8d, r14d
  mov r9d, H_FP
  call emit_hcall
  jmp .out

.ffix:                                            ; fix: by the FSR's RM, here nearest
  cmp dword [g_ge_rmchk], 0
  jne .helper
.ftrunc:                                          ; ftrunc / fix: the adder's, a raw result
  cmp dword [t_fpp], 0
  je .tr_op
  xor ecx, ecx
  call fe_pw
.tr_op:
  mov ecx, [t_fs1]
  xor edx, edx
  mov r9d, LK_SD
  cmp dword [t_fs], 0
  je .tr_ld
  mov r9d, LK_D
.tr_ld:
  call fe_rd
  cmp r12d, 0x32
  je .tr_fix
  EMIT f_trunc
  jmp .tr_r
.tr_fix:
  EMIT f_fix
.tr_r:
  cmp dword [t_fr], 0
  jne .tr_64
  EMIT f_raw32
  jmp .tr_k
.tr_64:
  EMIT f_raw64
.tr_k:
  mov eax, [t_fr]
  add eax, GV_RAW32                               ; (GV_RAW64 with Rr)
  cmp dword [t_fpp], 0
  je .tr_scalar
  call e_push5k
  jmp .fast
.tr_scalar:
  call e_last5k
  call fe_put5
  jmp .fast

.fmlow:                                           ; fmlow: the multiplier's last stage, raw, and F(d)
  mov ecx, [t_fs1]
  and ecx, 30
  call froff
  PATCH P_A, eax
  mov ecx, [t_fs2]
  and ecx, 30
  call froff
  PATCH P_B, eax
  EMIT f_fmlow
  mov eax, GV_RAW64
  call e_last4k
  mov ecx, [t_fd]
  and ecx, 30
  call fwoff
  PATCH P_D, eax
  EMIT f_put4d
  jmp .fast

.frsqr:                                           ; frsqr: as frcp
  mov r9d, LK_S
  cmp dword [t_fs], 0
  je .rsq_ld
  mov r9d, LK_D
.rsq_ld:
  mov ecx, [t_fs2]
  mov edx, 1
  call fe_rd
  cmp dword [t_fs], 0
  jne .rsq_d
  EMIT f_frsq_s
  jmp .rcp_r
.rsq_d:
  EMIT f_frsq_d
  jmp .rcp_r

.fiadd:                                           ; fiadd / fisub.ss: 32 bits, raw
  FIELD eax, r13d, 7, 3
  jnz .helper_g                                   ; (64 bits)
  cmp dword [t_fpp], 0
  je .fi_ops
  mov ecx, 2                                      ; its prewrite: the stage's last result
  call fe_pw
.fi_ops:
  mov ecx, [t_fs1]
  call froff
  PATCH P_A, eax
  mov ecx, [t_fs2]
  call froff
  PATCH P_B, eax
  cmp r12d, 0x49
  jne .fi_sub
  EMIT f_fiadd
  jmp .fi_g
.fi_sub:
  EMIT f_fisub
.fi_g:
  EMIT f_gstore
  cmp dword [t_fpp], 0
  jne .fast
  mov ecx, [t_fd]                                 ; (scalar: F(d) too)
  call fwoff
  PATCH P_D, eax
  EMIT f_gput
  jmp .fast

.mul:                                             ; fmul / pfmul / pfmul3
  call fe_ds
  jc .helper
  call fe_rm
  cmp dword [t_fpp], 0
  je .mul_ops
  mov ecx, 1
  call fe_pw
.mul_ops:
  call fe_opkind
  mov r15d, eax
  mov ecx, [t_fs1]
  xor edx, edx
  mov r9d, r15d
  call fe_rd
  mov ecx, [t_fs2]
  mov edx, 1
  mov r9d, r15d
  call fe_rd
  call fe_mul
  cmp dword [t_fpp], 0
  je .mul_scalar
  cmp r12d, 0x24                                  ; stages by the source precision (h_fp)
  je .mul3
  cmp dword [t_fs], 0
  je .mul3
  call e_mpush2
  jmp .fast
.mul3:
  call e_push4
  jmp .fast
.mul_scalar:                                      ; (the result stays in the last stage)
  call e_last4
  call fe_put4
  jmp .fast

.addsub:                                          ; fadd / fsub, pfadd / pfsub
  call fe_ds
  jc .helper
  call fe_rm
  cmp dword [t_fpp], 0
  je .as_ops
  xor ecx, ecx
  call fe_pw
.as_ops:
  call fe_opkind
  mov r15d, eax
  mov ecx, [t_fs1]
  mov edx, 2
  mov r9d, r15d
  call fe_rd
  mov ecx, [t_fs2]
  mov edx, 3
  mov r9d, r15d
  call fe_rd
  mov eax, r12d
  and eax, 1                                      ; 0x31: subtract
  call fe_add
  jmp .acommit

.famov:                                           ; famov / pfamov: s1 converted (h_fp cvt)
  call fe_rm
  cmp dword [t_fpp], 0
  je .fm_op
  xor ecx, ecx
  call fe_pw
.fm_op:
  call fe_opkind
  mov r9d, eax
  mov ecx, [t_fs1]
  mov edx, 2
  call fe_rd
  cmp dword [t_fs], 0
  je .fm_s
  cmp dword [t_fr], 0
  jne .fm_d
  EMIT f_mov_ds                                   ; .ds: rounded once to single
  EMIT f_chkmov_ds
  jmp .acommit
.fm_s:
  cmp dword [t_fr], 0
  jne .fm_d
  EMIT f_mov
  EMIT f_chka_s
  jmp .acommit
.fm_d:                                            ; .sd (exact), .dd
  EMIT f_mov
  EMIT f_chka_d
.acommit:                                         ; the adder's result (xmm5)
  cmp dword [t_fpp], 0
  je .a_scalar
  call e_push5
  jmp .fast
.a_scalar:
  call e_last5
  call fe_put5
  jmp .fast

.cmp:                                             ; pfgt / pfle (0x34, R selects) and pfeq
  cmp dword [t_fpp], 0
  je .cmp_ops
  xor ecx, ecx
  call fe_pw
.cmp_ops:
  mov r15d, LK_S
  cmp dword [t_fs], 0
  je .cmp_k
  mov r15d, LK_D
.cmp_k:
  mov ecx, [t_fs1]
  xor edx, edx
  mov r9d, r15d
  call fe_rd
  mov ecx, [t_fs2]
  mov edx, 1
  mov r9d, r15d
  call fe_rd
  cmp dword [t_fs], 0
  jne .cmp_sel
  EMIT f_cmpchk_s
.cmp_sel:
  xor eax, eax                                    ; cmp_tab: [S][gt, le, eq]
  cmp r12d, 0x35
  je .cmp_eq
  mov eax, [t_fr]
  jmp .cmp_i
.cmp_eq:
  mov eax, 2
.cmp_i:
  mov ecx, [t_fs]
  lea ecx, [rcx + rcx*2]
  lea eax, [rax + rcx + f_pfgt_s_n]
  call emit
  cmp dword [t_fpp], 0
  je .fast
  call e_pushzero
  jmp .fast

.fxfr:                                            ; (no fallback: no checks)
  mov ecx, [t_fs1]
  call froff
  PATCH P_A, eax
  mov ecx, [t_fd]
  call woff
  PATCH P_D, eax
  EMIT f_fxfr
  jmp .fast

.frcp:                                            ; frcp: the multiplier's, always scalar
  mov r9d, LK_S
  cmp dword [t_fs], 0
  je .rcp_ld
  mov r9d, LK_D
.rcp_ld:
  mov ecx, [t_fs2]
  mov edx, 1
  call fe_rd
  cmp dword [t_fs], 0
  jne .rcp_d
  EMIT f_frcp_s
  jmp .rcp_r
.rcp_d:
  EMIT f_frcp_d
.rcp_r:
  cmp dword [t_fr], 0
  jne .rcp_c
  EMIT f_cvt4_s
.rcp_c:
  call e_last4
  call fe_put4
  jmp .fast

.dual:                                            ; pfam / pfsm (P = 1), pfmam / pfmsm (P = 0)
  call fe_ds
  jc .helper
  mov ecx, eax                                    ; (eax = op: the dpc in bits 3:0)
  and ecx, 0xf
  mov dword [t_fkk], ge_t.kr
  cmp ecx, 4                                      ; KI: 4-7, 0xc, 0xe (h_fp dualop)
  jb .d_base
  cmp ecx, 7
  jbe .d_ki
  cmp ecx, 0xc
  je .d_ki
  cmp ecx, 0xe
  jne .d_base
.d_ki:
  mov dword [t_fkk], ge_t.ki
  and ecx, ~4
.d_base:
  lea rdx, [dpc_table]
  lea rax, [rdx + rcx*8]
  cmp byte [rax], 0xff
  je .helper
  mov [t_fent], rax
  call fe_rm
  mov ecx, [t_fpp]                                ; the destination's pipeline: P ? A : M
  xor ecx, 1
  call fe_pw
  mov rax, [t_fent]                               ; the multiplier: src[mop1] x src[mop2]
  movzx ecx, byte [rax]
  xor edx, edx
  xor r8d, r8d
  call fe_src
  mov rax, [t_fent]
  movzx ecx, byte [rax + 1]
  mov edx, 1
  xor r8d, r8d
  call fe_src
  call fe_mul
  mov rax, [t_fent]                               ; the adder: src[aop1] +- src[aop2]
  movzx ecx, byte [rax + 2]
  mov edx, 2
  mov r8d, 1
  call fe_src
  mov rax, [t_fent]
  movzx ecx, byte [rax + 3]
  mov edx, 3
  mov r8d, 1
  call fe_src
  FIELD eax, r13d, 4, 1                           ; pfsm / pfmsm: subtract
  call fe_add
  mov rax, [t_fent]                               ; K load: K = s1, after both used the old K
  cmp byte [rax + 5], 0
  je .d_not
  mov ecx, [t_fs1]
  cmp dword [t_fs], 0
  je .d_k1
  and ecx, 30
.d_k1:
  call froff
  PATCH P_A, eax
  mov eax, [t_fkk]
  PATCH P_D, eax
  cmp dword [t_fs], 0
  jne .d_kd
  EMIT f_kload_s
  jmp .d_kk
.d_kd:
  EMIT f_kload_d
.d_kk:
  mov ecx, K_KR
  cmp dword [t_fkk], ge_t.kr
  je .d_kn
  mov ecx, K_KI
.d_kn:
  lea rdx, [t_k]
  mov eax, [t_fs]
  mov [rdx + rcx], al
.d_not:
  mov rax, [t_fent]                               ; T load: T = M, before the multiplier moves
  cmp byte [rax + 4], 0
  je .d_push
  mov ecx, 2
  call m_slot
  PATCH P_A, eax
  add eax, ge_val.kind
  PATCH P_B, eax
  mov al, [t_k + K_M2]
  cmp al, KU
  je .d_t
  cmp al, [t_k + K_T]
  jne .d_t
  EMIT f_tloadk
  jmp .d_tk
.d_t:
  EMIT f_tload
.d_tk:
  mov al, [t_k + K_M2]
  mov [t_k + K_T], al
.d_push:
  call e_push5
  cmp dword [t_fs], 0
  jne .d_m2
  call e_push4
  jmp .fast
.d_m2:
  call e_mpush2

.fast:                                            ; the translated form is out: the fallback
  cmp dword [t_nslow], 0
  je .out
  mov edx, r13d
  mov r8d, r14d
  mov r9d, H_FP
  call cold_add
.out:
  pop r15
  pop r14
  pop r13
  pop r12
  pop rbx
  ret

; static_gram(eax = a constant address, ecx = bytes) -> ZF set when they are in the GEF RAM's plain
; part (GRAMCHK's test, now), eax = ge_t's offset of them; keeps rcx, rdx, r8, r9
static_gram:
  push r10
  lea r10d, [rax - 0x100]
  cmp r10d, 0x2000 - 0x100
  jae .upper
  add r10d, ecx
  cmp r10d, 0x2000 - 0x100
  jbe .yes
  jmp .no
.upper:
  cmp eax, [t_glo]
  jb .no
  cmp eax, 0x8000                                 ; (a negative constant: not here, whatever its size)
  jae .no
  lea r10d, [rax + rcx]
  cmp r10d, 0x8000
  ja .no
.yes:
  add eax, ge_t.gram
  xor r10d, r10d                                  ; (ZF)
  pop r10
  ret
.no:
  or r10d, 1                                      ; (not ZF)
  pop r10
  ret

; k_forget(): no kind is known any more (the rotations are)
k_forget:
  mov rax, -1
  mov [t_k], rax
  mov dword [t_k + 8], eax
  ret
; k_apush(al = the result's kind), k_mpush3(), k_mpush2(): what the commits do, to the kinds (the
; multiplier's: t_fr) and the rotations: the oldest slot is stage 0 now
k_apush:
  mov cx, [t_k + K_A0]
  mov [t_k + K_A1], cx
  mov [t_k + K_A0], al
  mov al, [t_k + K_RA]
  add al, 2
  cmp al, 3
  jb .r
  sub al, 3
.r:
  mov [t_k + K_RA], al
  ret
k_mpush3:
  mov cx, [t_k + K_M0]
  mov [t_k + K_M1], cx
k_mpush_r:
  mov eax, [t_fr]
  mov [t_k + K_M0], al
  mov al, [t_k + K_RM]
  add al, 2
  cmp al, 3
  jb .r
  sub al, 3
.r:
  mov [t_k + K_RM], al
  ret
k_mpush2:
  mov cl, [t_k + K_M0]
  mov [t_k + K_M2], cl
  mov byte [t_k + K_M1], GV_DOUBLE
  jmp k_mpush_r

; cold_site(rdi = a rel32 to fix, esi = its entry's helper) -> rdi = a new cold entry with that one
; jump to it, the exit values of the unit being emitted and the rotations now.  Keeps all but rdx,
; rsi.  (A block has at most 64 units, 32 and a delay unit for each bla, of 2 instructions, each
; with a fallback, its status exit and two of its own: never more than COLD_MAX, or COLD_SITES
; jumps.)
cold_site:
  mov edx, [t_ncold]
  inc dword [t_ncold]
  imul edx, edx, cold_size
  push rcx
  mov rcx, [t_cold_ptr]
  add rdx, rcx
  mov [rdx + cold.helper], esi
  mov ecx, [t_unit_pc]
  mov [rdx + cold.upc], ecx
  mov ecx, [t_unit_mode]
  mov [rdx + cold.umode], ecx
  mov ecx, [t_unit_icnt]
  mov [rdx + cold.uicnt], ecx
  mov ecx, [t_pend]
  mov [rdx + cold.pend], ecx
  mov ecx, [t_ptgt]
  mov [rdx + cold.ptgt], ecx
  mov ecx, [t_k + K_RA]
  mov [rdx + cold.rots], ecx
  mov ecx, [t_ncsites]
  mov [rdx + cold.first], ecx
  mov dword [rdx + cold.n], 1
  inc dword [t_ncsites]
  mov rsi, [t_csites_ptr]
  mov [rsi + rcx*8], rdi
  mov rdi, rdx
  pop rcx
  ret

; e_rotate_exit(): the slots in order, on the way out (an exit's values are in place: set_exit)
e_rotate_exit:
  mov eax, [t_k + K_RA]
  jmp e_rots

; emit_exit(): an unconditional static exit (set_exit first)
emit_exit:
  call e_rotate_exit
  EMIT_EXIT f_exit
  ret

; cond_exit(cl = the condition (emit_jcc32) on which the branch is taken, edx = its target): after
; its compare; the exit itself goes after the block's code, so the fall-through runs straight on
cond_exit:
  push rdx
  call emit_jcc32
  mov rdi, rax
  mov esi, COLD_BRANCH
  call cold_site
  pop rdx
  mov [rdi + cold.upc], edx
  mov eax, [t_mode]
  mov [rdi + cold.umode], eax
  mov eax, [t_icnt]
  mov [rdi + cold.uicnt], eax
  ret

; cold_add(edx = word, r8d = pc, r9d = helper): the JSLOWs since t_nslow was cleared go to that
; helper's call for the whole instruction, emitted after the block's code (emit_cold); the fast
; path carries straight on here.
cold_add:
  mov eax, [t_ncold]
  inc dword [t_ncold]
  imul eax, eax, cold_size
  mov r10, [t_cold_ptr]
  add r10, rax
  mov [r10 + cold.word], edx
  mov [r10 + cold.pc], r8d
  mov [r10 + cold.helper], r9d
  mov eax, [t_unit_pc]
  mov [r10 + cold.upc], eax
  mov eax, [t_unit_mode]
  mov [r10 + cold.umode], eax
  mov eax, [t_unit_icnt]
  mov [r10 + cold.uicnt], eax
  mov eax, [t_pend]
  mov [r10 + cold.pend], eax
  mov eax, [t_ptgt]
  mov [r10 + cold.ptgt], eax
  mov eax, [t_rbefore]
  mov [r10 + cold.rots], eax
  mov eax, [t_k + K_RA]
  mov [r10 + cold.after], eax
  mov rax, [arena_ptr]
  mov [r10 + cold.resume], rax
  mov ecx, [t_ncsites]
  mov [r10 + cold.first], ecx
  mov edx, [t_nslow]
  mov [r10 + cold.n], edx
  add [t_ncsites], edx
  lea r8, [t_slow]
  mov r9, [t_csites_ptr]
  lea r9, [r9 + rcx*8]
  xor eax, eax
.copy:
  mov rcx, [r8 + rax*8]
  mov [r9 + rax*8], rcx
  inc eax
  cmp eax, edx
  jb .copy
  ret

; emit_cold(): what was put off, after the block's last exit.  An exit: the slots in order, and
; out.  A fallback: the slots in order, the helper's call (a status exit from it needs no more),
; the slots back in the fast path's order, and on.  The calls' status exits add to the list.
emit_cold:
  push rbx
  push r12
  sub rsp, 8
  xor r12d, r12d
.each:
  cmp r12d, [t_ncold]
  jae .done
  imul eax, r12d, cold_size
  mov rbx, [t_cold_ptr]
  add rbx, rax
  mov ecx, [rbx + cold.first]
  mov r8, [t_csites_ptr]
  lea r8, [r8 + rcx*8]
  lea r9, [t_slow]
  mov edx, [rbx + cold.n]
  mov [t_nslow], edx
  xor eax, eax
.copy:
  mov rcx, [r8 + rax*8]
  mov [r9 + rax*8], rcx
  inc eax
  cmp eax, edx
  jb .copy
  call fix_slow
  mov eax, [rbx + cold.upc]
  mov [t_unit_pc], eax
  mov eax, [rbx + cold.umode]
  mov [t_unit_mode], eax
  mov eax, [rbx + cold.uicnt]
  mov [t_unit_icnt], eax
  mov eax, [rbx + cold.pend]                      ; (status exits made here inherit it)
  mov [t_pend], eax
  mov eax, [rbx + cold.ptgt]
  mov [t_ptgt], eax
  mov eax, [rbx + cold.rots]
  call e_rots
  cmp dword [rbx + cold.helper], 0
  jl .exit
  mov dword [t_k + K_RA], 0
  mov edx, [rbx + cold.word]
  mov r8d, [rbx + cold.pc]
  mov r9d, [rbx + cold.helper]
  call emit_hcall
  mov eax, [rbx + cold.after]
  call e_unrots
  call emit_jmp32
  mov rdx, [rbx + cold.resume]
  sub rdx, rax
  sub rdx, 4
  mov [rax], edx
  jmp .next
.exit:
  call set_exit_here
  cmp dword [rbx + cold.helper], COLD_STATUS
  je .status
  EMIT_EXIT f_exit_snap
  jmp .next
.status:
  mov eax, [rbx + cold.pend]                      ; blocked in a delay unit: the unit runs again,
  test eax, eax                                   ; then the branch (MODE_PEND, the target in
  jz .plain                                       ; pend_t: from ptgt, from tmp for bri / calli, or
  cmp eax, 2                                      ; there already in a MODE_PEND block)
  je .pdyn
  ja .pmode
  mov eax, [rbx + cold.ptgt]
  PATCH P_IMM, eax
  EMIT f_pend_static
  jmp .pmode
.pdyn:
  EMIT f_pend_dyn
.pmode:
  mov eax, [rbx + cold.umode]
  or eax, MODE_PEND
  PATCH P_MODE, eax
.plain:
  EMIT f_exit_plain
.next:
  inc r12d
  jmp .each
.done:
  add rsp, 8
  pop r12
  pop rbx
  ret

; fe_rm(): the check of the FSR's RM, if it can be anything but nearest yet: g_ge_rmchk is set by
; the first st.c of another RM (h_stc), which drops every translation, and the block ends at any
; st.c, so nothing runs on from it without the check.
fe_rm:
  cmp dword [g_ge_rmchk], 0
  je .no
  EMIT f_rmchk
.no:
  ret

; fe_ds() -> CF set for double sources with a single result (two roundings: h_fp's); keeps eax
fe_ds:
  cmp dword [t_fs], 0
  je .no
  cmp dword [t_fr], 0
  jne .no
  stc
  ret
.no:
  clc
  ret

; fe_opkind() -> eax = the load of an operation's register operands: by S, made double for Rr
fe_opkind:
  mov eax, LK_D
  cmp dword [t_fs], 0
  jne .r
  mov eax, [t_fr]                                 ; (LK_S or LK_SD)
.r:
  ret

; fe_rd(ecx = n, edx = xmm, r9d = LK_S / LK_SD / LK_D): xmm = F(n) (a double: F(n & 30))
fe_rd:
  push rbx
  push r12
  mov ebx, edx
  mov r12d, r9d
  cmp r12d, LK_D
  jne .n
  and ecx, 30
.n:
  call froff
  PATCH P_A, eax
  lea eax, [rbx*8 + r12 + f_ld_s0_n]
  call emit
  pop r12
  pop rbx
  ret

; fe_lv(ecx = the ge_val's offset, edx = xmm, r9d = LV_*, r10b = its kind, if known): xmm = that
; value, as dualop reads it.  A kind known here that needs no conversion but the plain one is a
; plain load of the bits (the ge_val's first field), as a register's.
fe_lv:
  PATCH P_A, ecx
  cmp r10b, GV_SINGLE
  je .single
  cmp r10b, GV_DOUBLE
  jne .any
  mov eax, LK_D
  cmp r9d, LV_X
  je .plain
  cmp r9d, LV_TD
  je .plain
  jmp .any
.single:
  mov eax, LK_S
  cmp r9d, LV_S
  je .plain
  cmp r9d, LV_TS
  je .plain
  mov eax, LK_SD
  cmp r9d, LV_X
  je .plain
  cmp r9d, LV_TSD
  je .plain
.any:
  lea eax, [rdx*8 + r9 + f_lv_s0_n]
  jmp emit
.plain:
  lea eax, [rdx*8 + rax + f_ld_s0_n]
  jmp emit

; fe_src(ecx = a source code, edx = xmm, r8d = 0 for the multiplier / 1 for the adder)
fe_src:
  cmp ecx, 1
  jb .k
  cmp ecx, 3
  jb .reg
  je .t
  cmp ecx, 5
  je .m
  mov ecx, 2                                      ; A: P ? the adder's last stage : M
  call a_slot
  mov ecx, eax
  movzx r10d, byte [t_k + K_A2]
  cmp dword [t_fpp], 0
  jne .pipe
.m:
  mov ecx, 2
  call m_slot
  mov ecx, eax
  movzx r10d, byte [t_k + K_M2]
.pipe:
  mov r9d, LV_S
  cmp dword [t_fr], 0
  je fe_lv
  mov r9d, LV_X
  jmp fe_lv
.k:                                               ; K: at S (made a double for Rr)
  mov ecx, [t_fkk]
  movzx r10d, byte [t_k + K_KR]
  cmp ecx, ge_t.kr
  je .k_known
  movzx r10d, byte [t_k + K_KI]
.k_known:
  mov r9d, LV_TD
  cmp dword [t_fs], 0
  jne fe_lv
  mov r9d, LV_TS
  cmp dword [t_fr], 0
  je fe_lv
  mov r9d, LV_TSD
  jmp fe_lv
.t:                                               ; T: at Rr
  mov ecx, ge_t.t
  movzx r10d, byte [t_k + K_T]
  mov r9d, LV_TS
  cmp dword [t_fr], 0
  je fe_lv
  mov r9d, LV_TD
  jmp fe_lv
.reg:
  mov eax, [t_fs1]
  cmp ecx, 1
  je .reg_n
  mov eax, [t_fs2]
.reg_n:
  mov ecx, eax
  test r8d, r8d
  jnz .reg_a
  call fe_opkind                                  ; the multiplier: at S
  mov r9d, eax
  jmp fe_rd
.reg_a:
  mov r9d, LK_S                                   ; the adder: at Rr
  cmp dword [t_fr], 0
  je fe_rd
  mov r9d, LK_D
  jmp fe_rd

; fe_pw(ecx = 0 the adder / 1 the multiplier / 2 the graphics unit): a pipelined operation's prewrite, when d > 1
fe_pw:
  mov eax, [t_fd]
  cmp eax, 2
  jb .no
  lea edx, [rax*4 + ge_t.f]
  PATCH P_F0, edx
  lea edx, [rax*4 + ge_t.snap_f]
  PATCH P_F2, edx
  and eax, 30
  lea edx, [rax*4 + ge_t.f]
  PATCH P_F1, edx
  lea edx, [rax*4 + ge_t.snap_f]
  PATCH P_F3, edx
  cmp ecx, 2
  jne .am
  mov r8d, KU                                     ; the graphics unit's one stage
  mov eax, ge_t.gpipe
  jmp .slot
.am:
  movzx r8d, byte [t_k + K_A2]                    ; the last stage: where, and its kind if known
  test ecx, ecx
  mov ecx, 2
  jnz .m
  call a_slot
  jmp .slot
.m:
  movzx r8d, byte [t_k + K_M2]
  call m_slot
.slot:
  PATCH P_B, eax
  add eax, ge_val.kind
  PATCH P_A, eax
  mov eax, [t_snap]
  cmp r8d, GV_DOUBLE
  ja .any
  lea eax, [r8 + rax*2 + f_pwk_s_n]
  jmp emit
.any:
  add eax, f_pw_n
  jmp emit
.no:
  ret

; a_slot / m_slot / l_slot(ecx = a stage) -> eax = ge_t's offset of the slot it is in; keep rdx
a_slot:
  movzx eax, byte [t_k + K_RA]
  add eax, ecx
  cmp eax, 3
  jb .ok
  sub eax, 3
.ok:
  shl eax, 4
  add eax, ge_t.apipe
  ret
m_slot:
  movzx eax, byte [t_k + K_RM]
  add eax, ecx
  cmp eax, 3
  jb .ok
  sub eax, 3
.ok:
  shl eax, 4
  add eax, ge_t.mpipe
  ret
l_slot:
  movzx eax, byte [t_k + K_RL]
  add eax, ecx
  cmp eax, 3
  jb .ok
  sub eax, 3
.ok:
  imul eax, eax, ge_lval_size
  add eax, ge_t.lpipe
  ret

; e_rots(eax = rotations, a byte each: K_RA, K_RM, K_RL's order): put the slots back in order.
; e_unrots: the reverse, from in order to those rotations.  Keeps rbx, r12-r15
e_unrots:
  mov ecx, eax                                    ; a rotation of 1 undoes one of 2, and the reverse
  and ecx, 0x030303
  mov edx, ecx
  shr edx, 1
  or ecx, edx
  and ecx, 0x010101
  imul ecx, ecx, 3                                ; 3 where the byte isn't 0
  xor eax, ecx
e_rots:
  push r12
  push r13
  mov r12d, eax
  xor r13d, r13d
.each:
  movzx eax, r12b
  test eax, eax
  jz .next
  lea eax, [r13*2 + rax - 1 + f_rota1_n]
  call emit
.next:
  shr r12d, 8
  inc r13d
  cmp r13d, 3
  jb .each
  pop r13
  pop r12
  ret

; e_push5(), e_push4(): the adder's (xmm5) / the multiplier's (xmm4) result, of kind t_fr, into the
; pipeline's oldest slot; e_pushzero(): the adder's ZERO_S; e_mpush2(): the multiplier with double
; sources.  They tell t_k what happened.  e_last5, e_last4: a scalar result into the last stage.
e_push5:
  mov eax, [t_fr]
e_push5k:                                         ; (eax = the result's kind)
  mov [t_fkind], eax
  mov ecx, 2
  call a_slot
  PATCH P_A, eax
  mov eax, [t_fkind]
  cmp al, [t_k + K_A2]
  je .k
  PATCH P_IMM, eax
  EMIT f_push5
  jmp .t
.k:
  EMIT f_push5k
.t:
  mov eax, [t_fkind]
  jmp k_apush
e_pushzero:
  mov ecx, 2
  call a_slot
  PATCH P_A, eax
  EMIT f_pushzero
  xor eax, eax
  jmp k_apush
e_push4:
  mov ecx, 2
  call m_slot
  PATCH P_A, eax
  mov eax, [t_fr]
  cmp al, [t_k + K_M2]
  je .k
  PATCH P_IMM, eax
  EMIT f_push4
  jmp k_mpush3
.k:
  EMIT f_push4k
  jmp k_mpush3
e_mpush2:
  xor ecx, ecx
  call m_slot
  PATCH P_A, eax
  add eax, ge_val.kind
  PATCH P_D, eax
  mov ecx, 1
  call m_slot
  PATCH P_B, eax
  add eax, ge_val.kind
  PATCH P_D2, eax
  mov ecx, 2
  call m_slot
  PATCH P_F0, eax
  mov eax, [t_fr]
  PATCH P_IMM, eax
  EMIT f_mpush2
  jmp k_mpush2
e_last5:
  mov eax, [t_fr]
e_last5k:                                         ; (eax = the result's kind)
  PATCH P_IMM, eax
  mov [t_k + K_A2], al
  mov ecx, 2
  call a_slot
  PATCH P_A, eax
  add eax, ge_val.kind
  PATCH P_B, eax
  EMIT f_last5
  ret
e_last4:
  mov eax, [t_fr]
e_last4k:
  PATCH P_IMM, eax
  mov [t_k + K_M2], al
  mov ecx, 2
  call m_slot
  PATCH P_A, eax
  add eax, ge_val.kind
  PATCH P_B, eax
  EMIT f_last4
  ret

; fe_mul(): xmm4 = xmm0 x xmm1 at Rr, checked; fe_add(eax = 1 to subtract): xmm5 = xmm2 +- xmm3
fe_mul:
  cmp dword [t_fr], 0
  jne .d
  EMIT f_mul_s
  EMIT f_chkm_s
  ret
.d:
  EMIT f_mul_d
  EMIT f_chkm_d
  ret
fe_add:
  mov ecx, [t_fr]
  lea eax, [rax + rcx*2 + f_add_s_n]
  call emit
  cmp dword [t_fr], 0
  jne .d
  EMIT f_chka_s
  ret
.d:
  EMIT f_chka_d
  ret

; fe_put4() / fe_put5(): F(d) = xmm4 / xmm5 at Rr
fe_put4:
  mov r9d, f_put4s_n
  jmp fe_put
fe_put5:
  mov r9d, f_put5s_n
fe_put:
  mov ecx, [t_fd]
  cmp dword [t_fr], 0
  je .s
  and ecx, 30
  inc r9d                                         ; (f_put4d, f_put5d)
.s:
  call fwoff
  PATCH P_D, eax
  mov eax, r9d
  jmp emit

; emit_ea_ld(eax = op): eax = R(s2) + offset (op 1/5 immediate, op 0/4 register)
emit_ea_ld:
  push rax
  FIELD ecx, r13d, 21, 31
  call roff
  PATCH P_B, eax
  pop rax
  test eax, 1
  jz .reg
  movzx ecx, r13w
  cmp eax, 4
  jb .imm
  and ecx, 0xfffe
.imm:
  movsx ecx, cx
  PATCH P_IMM, ecx
  EMIT f_addr_i
  ret
.reg:
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  EMIT f_addr_r
  ret

; patch_gwords(eax = ge_t's offset of a constant address): P_A and P_W1-3 are its words; keeps rcx, r9
patch_gwords:
  PATCH P_A, eax
  lea edx, [rax + 4]
  PATCH P_W1, edx
  lea edx, [rax + 8]
  PATCH P_W2, edx
  lea edx, [rax + 12]
  PATCH P_W3, edx
  ret

; static_f(r13d = fld / fst / pfld, by an immediate) -> ZF set when its constant address (r0 + the
; immediate) is in the GEF RAM's plain part, eax = ge_t's offset of it
static_f:
  movzx eax, r13w
  mov edx, 0xfff8
  mov ecx, 8                                      ; .d
  test r13d, 2
  jz .mask
  mov edx, 0xfffc
  mov ecx, 4                                      ; .l
.mask:
  test r13d, 2
  jnz .sized
  test r13d, 4
  jz .sized
  mov ecx, 16                                     ; .q
.sized:
  and eax, edx
  movsx eax, ax
  jmp static_gram

; spec_addr(r13d = a load or store) -> t_sv = 1 and t_sa = the address it would use if it ran now,
; when no unit before it in the block writes its base or index (t_wr), else t_sv = 0.  A block runs
; as soon as it is translated, so the GE's registers now are the ones it will read then; for its
; later runs it is a guess, which the specialised fragments check (a site keeps to one region:
; docs/re-ge.md "Speed").  Its own autoincrement comes after (emit_ea_f): call this first.  Clobbers
; eax, ecx, edx, r8.
spec_addr:
  mov dword [t_sv], 0
  mov r8, [cur_ge]
  FIELD ecx, r13d, 21, 31                         ; the base (r0's value is 0: woff never writes it)
  bt dword [t_wr], ecx
  jc .no
  mov edx, [r8 + ge_t.r + rcx*4]
  mov eax, r13d
  shr eax, 26
  cmp eax, 3                                      ; st.b / st.s / st.l: the offset split over the
  je .st                                          ; d field and bits 10:0
  cmp eax, 7
  je .st
  test eax, 1
  jz .index
  movzx ecx, r13w                                 ; the immediate forms
  cmp eax, 1
  je .imm                                         ; ld.b: all 16 bits
  cmp eax, 5
  je .ls                                          ; ld.s / ld.l: bit 0 the size
  mov eax, 0xfff8                                 ; fld / fst / pfld / flush / pst: .l 4 bytes
  test r13d, 2                                    ; aligned, .d / .q 8
  jz .fm
  mov eax, 0xfffc
.fm:
  and ecx, eax
  jmp .imm
.ls:
  and ecx, 0xfffe
.imm:
  movsx ecx, cx
  jmp .add
.st:
  FIELD ecx, r13d, 5, 0xf800
  mov r8d, r13d
  and r8d, 0x7ff
  or ecx, r8d
  cmp eax, 7
  jne .st_sx
  and ecx, ~1
.st_sx:
  movsx ecx, cx
  jmp .add
.index:
  FIELD ecx, r13d, 11, 31                         ; + R(s1), unwritten too
  bt dword [t_wr], ecx
  jc .no
  mov r8, [cur_ge]
  mov ecx, [r8 + ge_t.r + rcx*4]
.add:
  add edx, ecx
  mov [t_sa], edx
  mov dword [t_sv], 1
.no:
  ret

; out_spec(r9d = bytes, 4 or 8) -> eax = 1 when the store being emitted takes the direct output
; path (f_sto32, f_fsto1, f_fsto2): its address now (spec_addr) on the output's raster side (and
; for 8 bytes not a high word), nothing logging (the log sees every store), the hooks set; else 0
out_spec:
  xor eax, eax
  cmp dword [t_sv], 0
  je .no
  cmp qword [g_ge_log], 0
  jne .no
  cmp qword [g_ge_ras], 0
  je .no
  cmp qword [g_ge_out64], 0
  je .no
  mov ecx, [t_sa]
  lea edx, [rcx - 0x2000000]
  cmp edx, 0x1000000
  jae .no
  mov edx, 0x10000
  cmp r9d, 8
  jne .side
  or edx, 4
.side:
  test ecx, edx
  jnz .no
  mov eax, 1
.no:
  ret

; k_dram(eax = a constant address, ecx = bytes) -> ZF set when all its bytes are in DRAM below the
; packet buffer.  Keeps every register but the flags.
k_dram:
  push rdx
  cmp eax, DRAM_BASE
  jb .no
  mov edx, PB_TOP
  sub edx, ecx
  cmp eax, edx
  ja .no
  xor edx, edx                                    ; (ZF)
  pop rdx
  ret
.no:
  or edx, 1                                       ; (not ZF)
  pop rdx
  ret

; k_page(eax = a DRAM address) -> eax = ge_t's offset of its page's code mark
k_page:
  sub eax, DRAM_BASE
  shr eax, 12
  add eax, ge_t.codepage
  ret

; gram_spec(r9d = bytes) -> eax = 1 when the load or store being emitted takes the GEF RAM-first
; form (f_ldr*, f_str*, f_fldr*, f_fstr*: GHICHK): its address now (spec_addr) in the GEF RAM's
; plain part above the packet slots, all its bytes (t_glo, P_GLO, to 0x7fff); else 0
gram_spec:
  xor eax, eax
  cmp dword [t_sv], 0
  je .no
  mov ecx, [t_sa]
  cmp ecx, [t_glo]
  jb .no
  mov edx, 0x8000
  sub edx, r9d
  cmp ecx, edx
  ja .no
  mov eax, 1
.no:
  ret

; emit_ea_f(): fld/fst/flush/pst address (+ autoincrement); immediate form for odd ops
emit_ea_f:
  FIELD ecx, r13d, 21, 31
  call roff
  PATCH P_B, eax
  mov eax, r13d
  shr eax, 26
  test eax, 1
  jz .reg
  movzx ecx, r13w
  mov edx, 0xfff8
  test r13d, 2
  jz .mask
  mov edx, 0xfffc
.mask:
  and ecx, edx
  movsx ecx, cx
  PATCH P_IMM, ecx
  EMIT f_addr_i
  jmp .inc
.reg:
  FIELD ecx, r13d, 11, 31
  call roff
  PATCH P_A, eax
  EMIT f_addr_r
.inc:
  test r13d, 1
  jz .out
  FIELD ecx, r13d, 21, 31
  call woff
  PATCH P_D2, eax
  EMIT f_autoinc
.out:
  ret

; emit_unit(): one unit at t_pc in mode t_mode: an instruction, or a pair in dual mode.  Updates
; t_icnt/t_mode the way i860.c unit() + tick_mode() do, and leaves the core instruction's branch
; info in t_br (the caller emits branches).  For a pair with the snapshot, t_snap stays 1 until
; the caller has emitted the branch reads (end_unit).
emit_unit:
  push rbx
  sub rsp, 32
  cmp dword [t_rec], 0
  je .norec
  mov rbx, [rec_ptr]                              ; {host offset, pc, word, core word, pair}
  mov rax, [arena_ptr]
  sub rax, [t_bstart]
  mov [rbx], eax
  mov ecx, [t_pc]
  mov [rbx + 4], ecx
  call fetch
  mov [rbx + 8], eax
  xor eax, eax
  mov dword [rbx + 16], 0
  test byte [t_mode], 1
  jz .rec1
  mov ecx, [t_pc]
  add ecx, 4
  call fetch
  mov dword [rbx + 16], 1
.rec1:
  mov [rbx + 12], eax
  add qword [rec_ptr], 20
  inc dword [t_nunit]
.norec:
  mov dword [t_br], BR_NONE
  mov eax, [t_pc]
  mov [t_unit_pc], eax
  mov eax, [t_mode]
  mov [t_unit_mode], eax
  mov eax, [t_icnt]
  mov [t_unit_icnt], eax
  test byte [t_mode], 1
  jnz .pair
  ; single: the D-bit rule (before the instruction runs: no effect on it)
  mov ecx, [t_pc]
  call mark_code
  mov ecx, [t_pc]
  call fetch
  mov ebx, eax
  mov dword [t_snap], 0
  mov ecx, eax
  shr ecx, 26
  cmp ecx, 0x12                                   ; (d.fnop, a core instruction, can't start
  jne .exec1                                      ;  dual mode: manual 8.6)
  bt ebx, 9
  jnc .exec1
  test dword [t_mode], 0xff00
  jnz .exec1
  or dword [t_mode], 2 << 8                       ; enter_dual = 2
.exec1:
  mov edx, ebx
  mov r8d, [t_pc]
  call emit_instr
  inc dword [t_icnt]
  call tick
  mov dword [t_size], 4
  jmp .out
.pair:
  mov ecx, [t_pc]
  test ecx, 7
  jz .aligned
  mov edx, 0                                      ; misaligned pair: i860.c asserts
  mov r8d, ecx
  call emit_halt
  mov dword [t_br], BR_END
  jmp .out
.aligned:
  call mark_code
  mov ecx, [t_pc]
  add ecx, 4
  call fetch                                      ; the core half: a load of the Command,
  call cmd_load                                   ; r0-relative?  Then the pair waits whole
  test eax, eax
  jz .nowait
  mov edx, [t_pc]
  call set_exit                                   ; (this unit, as it is before it runs)
  EMIT f_cmdwait
.nowait:
  mov ecx, [t_pc]
  call fetch
  mov ebx, eax                                    ; FP half
  mov ecx, [t_pc]
  add ecx, 4
  call fetch
  mov ecx, ebx
  mov edx, eax
  call pair_snap
  test eax, eax
  jz .nosnap
  mov dword [t_snap], 1
  EMIT f_snap
  jmp .fphalf
.nosnap:                                          ; (both halves read the registers live)
  mov dword [t_snap], 0
  mov ecx, [t_pc]
  add ecx, 4
  call fetch
  shr eax, 26
  cmp eax, 0x1c                                   ; bc, bc.t, bnc, bnc.t: the CC from before
  jb .fphalf
  cmp eax, 0x1f
  ja .fphalf
  EMIT f_snapcc
.fphalf:
  mov edx, ebx
  mov r8d, [t_pc]
  call emit_instr
  cmp dword [t_br], BR_NONE
  je .core
  cmp dword [t_br], BR_END
  je .out
  mov edx, ebx                                    ; a branch in the FP half: not supported
  mov r8d, [t_pc]
  call emit_halt
  mov dword [t_br], BR_END
  jmp .out
.core:
  mov eax, ebx                                    ; an FP compare (pfgt/pfle 0x34, pfeq 0x35)?
  shr eax, 26
  cmp eax, 0x12
  jne .nocmp
  mov eax, ebx
  and eax, 0x7f
  cmp eax, 0x34
  jb .nocmp
  cmp eax, 0x35
  ja .nocmp
  EMIT f_savecc
.nocmp:
  mov ecx, [t_pc]
  add ecx, 4
  call fetch
  mov edx, eax
  mov r8d, [t_pc]
  add r8d, 4
  call emit_instr
  mov eax, ebx
  shr eax, 26
  cmp eax, 0x12
  jne .nocmp2
  mov eax, ebx
  and eax, 0x7f
  cmp eax, 0x34
  jb .nocmp2
  cmp eax, 0x35
  ja .nocmp2
  EMIT f_restcc
.nocmp2:
  ; the D bit of the FP half decides leaving
  bt ebx, 9
  jc .pdone
  test dword [t_mode], 0xff0000
  jnz .pdone
  or dword [t_mode], 2 << 16                      ; leave_dual = 2
.pdone:
  add dword [t_icnt], 2
  call tick
  mov dword [t_size], 8
.out:
  add rsp, 32
  pop rbx
  ret

; ── the profiling image ─────────────────────────────────────────────────────────────────────────
; aot_find(ecx = pc, edx = mode) -> rax = the image's block for (pc, mode), or 0.  g_aot_tab is
; sorted by (pc, mode), 32 bytes an entry: {u32 pc, mode, units, index; u64 units; u64 code}, a
; unit {u32 pc, word, core word, pair}.  The block is taken only when every unit's words are still
; what DRAM holds (another ucode, or code the GE wrote, gets translated as ever); its pages are
; then marked as holding translated code, as translate marks them.  Pipe 0's only: an image
; block's exits are linked in place, so it can go on to one pipe's blocks and not to two's.
aot_find:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12d, ecx
  mov r13d, edx
  shl rcx, 32
  or rcx, rdx                                     ; the key
  xor esi, esi                                    ; [lo, hi)
  mov edi, [g_aot_n]
.search:
  cmp esi, edi
  jae .none
  lea eax, [rsi + rdi]
  shr eax, 1
  mov ebx, eax
  shl rbx, 5
  lea rax, [g_aot_tab]
  add rbx, rax                                    ; the entry
  mov eax, [rbx]
  shl rax, 32
  mov edx, [rbx + 4]
  or rax, rdx
  cmp rax, rcx
  je .found
  jb .up
  lea eax, [rsi + rdi]
  shr eax, 1
  mov edi, eax
  jmp .search
.up:
  lea eax, [rsi + rdi]
  shr eax, 1
  lea esi, [rax + 1]
  jmp .search
.found:
  mov rsi, [rbx + 16]                             ; the units
  mov edi, [rbx + 8]
.check:
  test edi, edi
  jz .mark
  mov ecx, [rsi]
  call fetch
  cmp eax, [rsi + 4]
  jne .none
  cmp dword [rsi + 12], 0
  je .next
  mov ecx, [rsi]
  add ecx, 4
  call fetch
  cmp eax, [rsi + 8]
  jne .none
.next:
  add rsi, 16
  dec edi
  jmp .check
.mark:
  mov rsi, [rbx + 16]
  mov edi, [rbx + 8]
.mk:
  test edi, edi
  jz .take
  mov ecx, [rsi]
  call mark_code
  add rsi, 16
  dec edi
  jmp .mk
.take:
  mov rax, [rbx + 24]
  jmp .out
.none:
  xor eax, eax
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; hash_find(ecx = pc, edx = mode) -> rax = the translation the hash holds for them, or 0
hash_find:
  mov eax, ecx
  shr eax, 2
  imul r8d, edx, 0x45d9f3b
  xor eax, r8d
  and eax, HASH_SIZE - 1
  mov r9, [hash]
.probe:
  mov r8d, eax
  shl r8, 4
  mov r10, [r9 + r8 + 8]
  test r10, r10
  jz .none
  cmp ecx, [r9 + r8]
  jne .next
  cmp edx, [r9 + r8 + 4]
  jne .next
  mov rax, r10
  ret
.next:
  inc eax
  and eax, HASH_SIZE - 1
  jmp .probe
.none:
  xor eax, eax
  ret

; void ge_aot_dump(char *path rcx): the blocks recorded (g_ge_rec) and still translated, for
; tools/re/geaot.py: "GEAOTD1\0", u32 blocks, then per block {u32 pc, mode, units, bytes}, the
; units {u32 host offset, pc, word, core word, pair}, the code, padded to 4 bytes
ge_aot_dump:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov r14, rcx
  cmp qword [rec_buf], 0
  je .out
  mov rcx, [rec_ptr]
  sub rcx, [rec_buf]
  add rcx, ARENA_SIZE + 64
  mov r12, rcx                                    ; (room for every record and the arena)
  call os_valloc
  test rax, rax
  jz .out
  mov r13, rax
  mov rdi, rax
  mov rax, 'GEAOTD1'
  mov [rdi], rax
  mov dword [rdi + 8], 0
  add rdi, 12
  mov rbx, [rec_buf]
.rec:
  cmp rbx, [rec_ptr]
  jae .write
  mov r12d, [rbx + 12]                            ; units
  cmp dword [rbx], 'GEBK'
  jne .skip
  test r12d, r12d
  jz .skip
  mov ecx, [rbx + 4]
  mov edx, [rbx + 8]
  call hash_find
  cmp rax, [rbx + 16]
  jne .skip                                       ; (not live any more)
  mov eax, [rbx + 4]
  mov [rdi], eax
  mov eax, [rbx + 8]
  mov [rdi + 4], eax
  mov [rdi + 8], r12d
  mov eax, [rbx + 24]
  mov [rdi + 12], eax
  add rdi, 16
  lea rsi, [rbx + 32]
  imul ecx, r12d, 20
  rep movsb                                       ; the units
  mov rsi, [rbx + 16]
  mov ecx, [rbx + 24]
  rep movsb                                       ; the code
  add rdi, 3
  and rdi, -4
  inc dword [r13 + 8]
.skip:
  imul eax, r12d, 20
  lea rbx, [rbx + rax + 32]
  jmp .rec
.write:
  mov rcx, r14
  mov rdx, r13
  mov r8, rdi
  sub r8, r13
  call os_write_file
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void ge_aot_report(char *path rcx): with an image linked, its counts: "GEAOTC1\0", u64
; dispatches into the image, u64 into the JIT's arena (window code included), u64 blocks, then
; each block's executions in g_aot_tab's order (tools/re/geaot.py report)
ge_aot_report:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  cmp dword [g_aot_n], 0
  je .out
  mov ecx, [g_aot_n]
  lea rcx, [rcx*8 + 32]
  call os_valloc
  test rax, rax
  jz .out
  mov rdi, rax
  mov rcx, 'GEAOTC1'
  mov [rdi], rcx
  mov rcx, [aot_img_n]
  mov [rdi + 8], rcx
  mov rcx, [aot_jit_n]
  mov [rdi + 16], rcx
  mov ecx, [g_aot_n]
  mov [rdi + 24], rcx
  push rdi
  lea rdi, [rdi + 32]
  lea rsi, [g_aot_cnt]
  rep movsq
  pop rdi
  mov rcx, rbx
  mov rdx, rdi
  mov r8d, [g_aot_n]
  lea r8, [r8*8 + 32]
  call os_write_file
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 pair_snap(ecx = the FP half, edx = the core half): 1 if the pair needs the snapshot, that
; is if the core half may read a register the FP half writes (the FP half runs first, and both
; read the registers as they were before the pair).  The FP half writes F(d) - 64 bits at most,
; the pair at d & 30, prewrites included - or for fxfr R(d); the core half reads R(s1), R(s2)
; (all it can: ld / st / branches / bla / ld.c / st.c / pfld / ixfr) and, for fst and pst.d,
; F(d) to F(d + 3).  Anything but an FP instruction in the FP half keeps the snapshot.  The FP
; half's own reads come before its writes either way.  A pipelined FP half writes F(d) only as its
; prewrite, which goes into the snapshot too, and its commit stores the same value again (h_fp:
; apush, mpush, gpush): the core half sees the same either way, so that needs no snapshot.
pair_snap:
  mov eax, ecx
  shr eax, 26
  cmp eax, 0x12
  jne .yes
  FIELD eax, ecx, 16, 31                          ; the FP half's d
  mov r8d, ecx
  and r8d, 0x7f
  cmp r8d, 0x40
  je .fxfr
  and eax, 30                                     ; F(d & 30), F(d | 1): none for f0 / f1
  jz .no
  mov r8d, ecx
  and r8d, 0x7f
  cmp r8d, 0x20                                   ; a dual operation: always pipelined
  jb .no
  test ecx, 1 << 10
  jz .scalar
  cmp r8d, 0x20                                   ; P, and prewrite's list (h_fp): fmul, pfmul3
  je .no
  cmp r8d, 0x24
  je .no
  cmp r8d, 0x30                                   ; the adder's
  jb .scalar
  cmp r8d, 0x35
  jbe .no
  cmp r8d, 0x3a
  je .no
  cmp r8d, 0x49                                   ; the graphics unit's
  je .no
  cmp r8d, 0x4d
  je .no
  cmp r8d, 0x50
  je .no
  cmp r8d, 0x51
  je .no
  cmp r8d, 0x57
  je .no
  cmp r8d, 0x5f
  je .no
  cmp r8d, 0x5a
  je .no
.scalar:
  mov r8d, edx
  shr r8d, 26
  cmp r8d, 0x0a                                   ; fst (0x0a, 0x0b), pst.d (0x0f)
  je .freads
  cmp r8d, 0x0b
  je .freads
  cmp r8d, 0x0f
  jne .no
.freads:
  mov r9d, edx
  shr r9d, 16                                     ; the core half's d
  xor r10d, r10d
.k:
  lea ecx, [r9 + r10]
  and ecx, 30                                     ; (the pair F(d + k) is in)
  cmp ecx, eax
  je .yes
  inc r10d
  cmp r10d, 4
  jb .k
  jmp .no
.fxfr:
  test eax, eax
  jz .no
  FIELD r8d, edx, 11, 31
  cmp r8d, eax
  je .yes
  FIELD r8d, edx, 21, 31
  cmp r8d, eax
  je .yes
.no:
  xor eax, eax
  ret
.yes:
  mov eax, 1
  ret

; u32 cmd_load(eax = an instruction): 1 if it is a 4-byte load from the Command register
; (0x2000, or 0 its alias) by an immediate offset from r0 - ld.l, fld.l, pfld.l (as i860.c
; abs_load; the packet-buffer alias at the top of memory can't be reached from r0 that way)
cmd_load:
  FIELD ecx, eax, 21, 31
  jnz .no                                         ; (src2 = r0 only)
  mov ecx, eax
  shr ecx, 26
  mov edx, eax
  movzx edx, dx
  cmp ecx, 5
  jne .fld
  test eax, 1
  jz .no                                          ; (ld.s)
  and edx, 0xfffe
  jmp .addr
.fld:
  cmp ecx, 9
  je .fsize
  cmp ecx, 0x19
  jne .no
.fsize:
  test eax, 2
  jz .no                                          ; (.d / .q)
  and edx, 0xfffc
.addr:
  movsx edx, dx
  test edx, edx
  jz .yes
  cmp edx, 0x2000
  jne .no
.yes:
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; end_unit(): close a pair's snapshot window
end_unit:
  cmp dword [t_snap], 0
  je .no
  EMIT f_unsnap
  mov dword [t_snap], 0
.no:
  ret


; emit_delay(): the delay unit of a delayed branch at t_pc (t_mode/t_icnt already past the
; branch).  Its own branch info must be none (i860.c asserts).
emit_delay:
  sub rsp, 8
  mov eax, 1                                      ; a block in the unit (cold_site / cold_add):
  cmp dword [t_dyn], 0                            ; MODE_PEND with the branch's target, t_save's,
  je .static                                      ; or tmp's for bri / calli (t_dyn)
  mov eax, 2
.static:
  mov [t_pend], eax
  mov eax, [t_save]
  mov [t_ptgt], eax
  call emit_unit
  mov dword [t_pend], 0
  mov dword [t_dyn], 0
  call end_unit
  cmp dword [t_br], BR_NONE
  je .ok
  cmp dword [t_br], BR_END
  je .ok
  mov edx, [t_br_w]                               ; a branch in a delay slot
  mov r8d, [t_br_pc]
  call emit_halt
.ok:
  mov eax, [t_size]
  add [t_pc], eax
  add rsp, 8
  ret

; u64 translate(ge_t *rcx): code for (pc, mode) of the ge -> rax
translate:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov [cur_ge], rcx
  mov eax, [rcx + ge_t.pc]
  mov [t_pc], eax
  mov eax, [rcx + ge_t.mode]
  mov [t_mode], eax
  mov dword [t_icnt], 0
  mov dword [t_units], 0
  mov dword [t_rec], 0
  mov dword [t_wlo], -1
  mov dword [t_whi], 0
  mov dword [t_wcmd], 0
  mov dword [t_ncold], 0
  mov dword [t_ncsites], 0
  mov dword [t_stc], 0
  mov dword [t_wr], 0
  call k_forget
  mov dword [t_k + K_RA], 0
  mov eax, 0x2008                                 ; (GRAMCHK)
  cmp qword [g_ge_log], 0
  je .glo
  mov eax, 0x2100
.glo:
  PATCH P_GLO, eax
  mov [t_glo], eax
  mov rax, [arena_ptr]                            ; the block's start, at 32 bytes, one fetch of
  add rax, 31                                     ; the processor's
  and rax, -32
  mov [arena_ptr], rax
  mov r15, rax
  mov [t_bstart], rax
  mov dword [t_pend], 0
  mov dword [t_dyn], 0
  mov dword [t_pendblk], 0
  test dword [t_mode], MODE_PEND
  jz .not_pend
  and dword [t_mode], ~MODE_PEND                  ; a delay unit that blocked: the unit alone, then
  mov dword [t_pend], 3                           ; the branch (f_exit_pend); blocking again keeps
  mov dword [t_pendblk], 1                        ; pend_t (3).  Not from the image
  jmp .unit
.not_pend:
  mov ecx, [t_pc]
  cmp ecx, DRAM_BASE
  jb .unit                                        ; (window code: neither)
  cmp dword [g_aot_n], 0
  je .rec
  cmp dword [g_pipe_no], 0                        ; (pipe 0's: aot_find)
  jne .rec
  cmp dword [g_ge_rmchk], 0                       ; (the image was made without the RM checks)
  jne .rec
  cmp dword [g_tcopy], 0                          ; (or the texture copy hooks)
  jne .rec
  mov edx, [t_mode]
  call aot_find
  test rax, rax
  jz .rec
  mov r15, rax                                    ; the image's block
  jmp .finish
.rec:
  cmp dword [g_ge_rec], 0
  je .unit
  mov rax, [rec_ptr]
  test rax, rax
  jz .unit
  mov rcx, [rec_buf]
  add rcx, REC_SIZE - REC_BLOCK_MAX
  cmp rax, rcx
  ja .unit                                        ; (full: no more records)
  mov [rec_cur], rax
  mov dword [rax], 'GEBK'
  mov ecx, [t_pc]
  mov [rax + 4], ecx
  mov ecx, [t_mode]
  mov [rax + 8], ecx
  mov [rax + 16], r15
  add rax, 32
  mov [rec_ptr], rax
  mov dword [t_rec], 1
  mov dword [t_nunit], 0
.unit:
  ; outside DRAM and the GEF window: halt there
  mov eax, [t_pc]
  cmp eax, DRAM_BASE
  jae .in_dram
  cmp eax, GRAM_SIZE
  jb .in_dram
  mov [t_unit_pc], eax
  mov ecx, [t_mode]
  mov [t_unit_mode], ecx
  mov ecx, [t_icnt]
  mov [t_unit_icnt], ecx
  xor edx, edx
  mov r8d, eax
  call emit_halt
  jmp .finish
.in_dram:
  cmp dword [g_tcopy], 0                          ; (texture copies skipped: a hook before this
  je .no_tc                                       ; unit?)
  call tc_hook
.no_tc:
  cmp dword [t_stc], 0
  jne .limit
  mov eax, [g_ge_units]
  cmp [t_units], eax
  jb .more
.limit:
  mov edx, [t_pc]
  call set_exit
  call emit_exit
  jmp .finish
.more:
  inc dword [t_units]
  call emit_unit
  cmp dword [t_pendblk], 0
  jne .pend_exit
  mov eax, [t_size]
  mov r13d, [t_pc]
  add r13d, eax                                   ; r13d = the next unit's pc
  mov eax, [t_br]
  JUMP rax, rcx, .br_table
.br_table:
  JUMPS translate.br_none                            ; BR_NONE
  JUMPS translate.br_cond, translate.br_cond         ; EQ NE
  JUMPS translate.br_cond, translate.br_cond         ; BC BNC
  JUMPS translate.br_delayed, translate.br_delayed   ; BR CALL
  JUMPS translate.br_delayed, translate.br_delayed   ; BRI CALLI
  JUMPS translate.br_condt, translate.br_condt       ; BCT BNCT
  JUMPS translate.br_bla                             ; BLA
  JUMPS translate.br_end                             ; END
  JUMPS translate.br_trap                            ; TRAP

.br_none:
  call end_unit
  mov [t_pc], r13d
  jmp .unit
.pend_exit:                                       ; MODE_PEND: the unit, then the branch taken
  call end_unit                                   ; before it (ge_t.pend_t)
  xor edx, edx
  call set_exit
  call e_rotate_exit
  EMIT f_exit_pend
  jmp .finish
.br_end:
  call end_unit
  jmp .finish
.br_trap:                                         ; trap: h_trap has run (FIR, the PSR); on at
  call end_unit                                   ; the handler, not delayed
  mov edx, GE_TRAP_HANDLER
  call set_exit
  call emit_exit
  jmp .finish

.br_cond:                                          ; bte / btne / bc / bnc: not delayed
  mov eax, [t_br]
  cmp eax, BR_BC
  jae .br_cc
  cmp dword [t_word], 0
  je .bt_r
  EMIT f_lda_i
  jmp .bt_c
.bt_r:
  EMIT f_lda_r
.bt_c:
  EMIT f_bt_test
  mov ecx, [t_br_w]
  call branch_target16
  mov edx, eax
  mov cl, 4                                       ; bte: taken when equal (je)
  cmp dword [t_br], BR_EQ
  je .bt_x
  mov cl, 5                                       ; btne (jne)
.bt_x:
  call cond_exit
  jmp .br_none
.br_cc:
  test byte [t_unit_mode], 1
  jnz .bc_pair
  EMIT f_cc_test
  jmp .bc_t
.bc_pair:                                         ; (in a pair: the CC from before it)
  EMIT f_cc_test_p
.bc_t:
  mov ecx, [t_br_w]
  call branch_target26
  mov edx, eax
  mov cl, 5                                       ; bc: taken when CC isn't 0 (jne)
  cmp dword [t_br], BR_BC
  je .bc_x
  mov cl, 4                                       ; bnc (je)
.bc_x:
  call cond_exit
  jmp .br_none

.br_delayed:                                      ; br / call / bri / calli
  mov eax, [t_br]
  cmp eax, BR_CALL
  je .call
  cmp eax, BR_CALLI
  je .calli
  cmp eax, BR_BRI
  je .bri
  ; br
  call end_unit
  mov ecx, [t_br_w]
  call branch_target26
  mov [t_save], eax
  jmp .static_delay
.call:
  call end_unit
  call ret_addr
  PATCH P_IMM, eax
  EMIT f_setr1
  or dword [t_wr], 2
  mov ecx, [t_br_w]
  call branch_target26
  mov [t_save], eax
.static_delay:
  mov [t_pc], r13d
  call emit_delay
  mov edx, [t_save]
  call set_exit
  call emit_exit
  jmp .finish
.calli:
  call ret_addr                                   ; r1 first: i860.c reads R(s1) after setR(1)
  PATCH P_IMM, eax
  EMIT f_setr1
  or dword [t_wr], 2
  EMIT f_savetgt                                  ; (reads the snapshot in a pair)
  call end_unit
  jmp .dyn_delay
.bri:
  EMIT f_savetgt
  call end_unit
.dyn_delay:
  mov [t_pc], r13d
  mov dword [t_dyn], 1                            ; (the target is in tmp: emit_delay)
  call emit_delay
  xor edx, edx
  call set_exit
  call e_rotate_exit
  cmp dword [g_ge_chain], 0
  je .dyn_plain
  imul eax, [t_mode], MODE_HASH
  PATCH P_IMM, eax
  EMIT f_exit_probe
  jmp .finish
.dyn_plain:
  EMIT f_exit_dyn
  jmp .finish

.br_condt:                                        ; bc.t / bnc.t
  call end_unit
  mov ecx, [t_br_w]
  call branch_target26
  mov [t_save], eax
  test byte [t_unit_mode], 1
  jnz .ct_pair
  EMIT f_cc_test
  jmp .ct_done
.ct_pair:
  EMIT f_cc_test_p                                ; (in a pair: the CC from before it)
.ct_done:
  mov cl, 4                                       ; bc.t: not taken when cc == 0 -> je (cc 4)
  cmp dword [t_br], BR_BCT
  je .ct
  mov cl, 5                                       ; bnc.t: not taken when cc != 0 -> jne
.ct:
  call emit_jcc32
  mov r14, rax
  ; the branch state after it (both paths start here)
  mov eax, [t_mode]
  mov [t_save + 4], eax
  mov eax, [t_icnt]
  mov [t_save + 8], eax
  mov rax, [t_k]
  mov [t_ksave], rax
  mov rax, [t_k + 8]
  mov [t_ksave + 8], rax
  ; taken: the delay unit, then the target
  mov [t_pc], r13d
  call emit_delay
  mov edx, [t_save]
  call set_exit
  call emit_exit
  mov rax, r14
  call fix_jcc32
  ; not taken: the next unit is skipped (i860.c unit_skip: tick, then 8 if dual else 4)
  mov rax, [t_ksave]
  mov [t_k], rax
  mov rax, [t_ksave + 8]
  mov [t_k + 8], rax
  mov eax, [t_save + 4]
  mov [t_mode], eax
  mov eax, [t_save + 8]
  mov [t_icnt], eax
  call tick
  mov edx, r13d
  add edx, 4
  test byte [t_mode], 1
  jz .skip4
  add edx, 4
.skip4:
  call set_exit
  call emit_exit
  jmp .finish

.br_bla:
  EMIT f_bla
  call end_unit
  mov ecx, [t_br_w]
  call branch_target16
  mov [t_save], eax
  mov cl, 4                                       ; ZF: old LCC == 0 -> not taken
  call emit_jcc32
  mov r14, rax
  mov eax, [t_mode]
  mov [t_save + 4], eax
  mov eax, [t_icnt]
  mov [t_save + 8], eax
  mov eax, [t_units]
  mov [t_save + 12], eax
  mov rax, [t_k]
  mov [t_ksave], rax
  mov rax, [t_k + 8]
  mov [t_ksave + 8], rax
  mov [t_pc], r13d
  call emit_delay
  mov edx, [t_save]
  call set_exit
  call emit_exit
  mov rax, r14
  call fix_jcc32
  ; not taken: carry on with the next instruction as an ordinary one
  mov rax, [t_ksave]
  mov [t_k], rax
  mov rax, [t_ksave + 8]
  mov [t_k + 8], rax
  mov eax, [t_save + 4]
  mov [t_mode], eax
  mov eax, [t_save + 8]
  mov [t_icnt], eax
  mov [t_pc], r13d
  jmp .unit

.finish:
  call emit_cold
  cmp dword [t_rec], 0
  je .done
  mov rax, [rec_cur]
  mov ecx, [t_nunit]
  mov [rax + 12], ecx
  mov rcx, [arena_ptr]
  sub rcx, r15
  mov [rax + 24], ecx
  mov dword [t_rec], 0
.done:
  mov rax, r15
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; branch_target16(ecx = word) -> eax = pc + 4 + sx16(split offset) * 4 (t_br_pc is the pc)
branch_target16:
  FIELD eax, ecx, 5, 0xf800
  and ecx, 0x7ff
  or eax, ecx
  movsx eax, ax
  shl eax, 2
  add eax, [t_br_pc]
  add eax, 4
  ret
; branch_target26(ecx = word) -> eax = pc + 4 + sx26 * 4
branch_target26:
  mov eax, ecx
  shl eax, 6
  sar eax, 6
  shl eax, 2
  add eax, [t_br_pc]
  add eax, 4
  ret
; ret_addr() -> eax = r1 for call / calli: pc + 8, or pc + 12 when the branch is in a pair
ret_addr:
  mov eax, [t_br_pc]
  add eax, 8
  test byte [t_unit_mode], 1
  jz .r
  add eax, 4
.r:
  ret

section .text

; ══ the dispatcher ══════════════════════════════════════════════════════════════════════════════

HOT
; void ge_init(ge_t *rcx, void *dram rdx)
ge_init:
  push rdi
  push rsi
  sub rsp, 40
  mov rsi, rcx
  mov rdi, rcx
  mov ecx, ge_t_size
  xor eax, eax
  rep stosb
  mov [rsi + ge_t.dram], rdx
  xor eax, eax                                    ; (one of the GEs sharing the translations)
.known:
  cmp eax, [n_ges]
  jae .add
  lea rcx, [all_ges]
  cmp [rcx + rax*8], rsi
  je .listed
  inc eax
  jmp .known
.add:
  cmp eax, GE_MAX
  jae .listed
  lea rcx, [all_ges]
  mov [rcx + rax*8], rsi
  inc dword [n_ges]
.listed:
  mov dword [rsi + ge_t.cr + 5*4], EPSR_ID
  mov dword [rsi + ge_t.gef + 0x8], 8             ; GEF reset values (the diags' GEFRegs
  mov dword [rsi + ge_t.gef + 0x18], 0x180        ; table, as tools/re/repipe/ge.c GEF_RESET): Mode,
  mov dword [rsi + ge_t.gef + 0x24], 1            ; DRAM Control, DRAM Fifo Length,
  mov dword [rsi + ge_t.gef + 0x1024], 0x3000000  ; DRAM Fifo Write Pointer
  cmp qword [arena], 0
  jne .have
  MEM_GET ARENA_SIZE, MEM_CODE, "GEs' translated code"
  mov [arena], rax
  MEM_GET HASH_SIZE * 16, 0, "GEs' translations' table"
  mov [hash], rax
.have:
  cmp dword [g_ge_rec], 0
  je .norec
  cmp qword [rec_buf], 0
  jne .norec
  MEM_GET REC_SIZE, 0, "GEs' blocks recorded"
  mov [rec_buf], rax
.norec:
  cmp dword [g_aot_n], 0                          ; (a profiling image's blocks chain too)
  je .noimage
  lea rcx, [g_aot_lo]
  lea rdx, [g_aot_hi]
  sub rdx, rcx
  mov r8d, 0x40                                   ; PAGE_EXECUTE_READWRITE
  lea r9, [rsp + 32]
  call VirtualProtect
  cmp qword [aot_links], 0
  jne .noimage
  MEM_GET AOT_LINKS * 8, 0, "GEs' image's links"
  mov [aot_links], rax
.noimage:
  call flush_all
  call clear_marks
  add rsp, 40
  pop rsi
  pop rdi
  ret

; flush_world(rbx = the GE): drop every translation (flush_all, clear_marks), and the GE's link.
; With the GEs on threads of their own (gfx/gework.asm), only while no other GE runs:
; gw_flush_begin waits for that, or finds another GE has just flushed, which serves this one's
; reason too.  Keeps rbx, rsi, rdi, r12-r15.
flush_world:
  mov qword [rbx + ge_t.link], 0
  cmp dword [g_gw_on], 0
  jne .gated
  call flush_all
  jmp clear_marks
.gated:
  sub rsp, 40
  call gw_flush_begin
  test eax, eax
  jz .done
  call flush_all
  call clear_marks
  call gw_flush_end
.done:
  add rsp, 40
  ret

; tr_enter() / tr_leave(): with the GEs on threads of their own, the translation lock around making
; a translation (gfx/gework.asm); nothing otherwise.  Keep every register (the window paths call
; them with values live).
tr_enter:
  cmp dword [g_gw_on], 0
  je .ret
  push rax
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  sub rsp, 32
  call gw_tr_lock
  add rsp, 32
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
.ret:
  ret
tr_leave:
  cmp dword [g_gw_on], 0
  je .ret
  push rax
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  sub rsp, 32
  call gw_tr_unlock
  add rsp, 32
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
.ret:
  ret

; flush_all(): drop every translation
flush_all:
  push rdi
  mov rax, [rec_buf]                              ; (the record goes with the translations)
  mov [rec_ptr], rax
  mov rax, [arena]
  mov [arena_ptr], rax
  mov rdi, [hash]
  mov ecx, HASH_SIZE * 2
  xor eax, eax
  rep stosq                                       ; (the chains between blocks go with the arena)
  mov rdi, [w_cache_ptr]
  mov ecx, GRAM_SIZE / 4
  rep stosq
  mov ecx, [aot_nlinks]                           ; those from a profiling image don't: its exits
  test ecx, ecx                                   ; fall through again, as translated, or a block
  jz .out                                         ; aot_find still takes would go on to one it
  mov rdi, [aot_links]                            ; wouldn't, or to the arena's old contents
  mov dword [aot_nlinks], 0
.unlink:
  mov rax, [rdi + rcx*8 - 8]
  mov dword [rax - 4], 0
  dec ecx
  jnz .unlink
.out:
  pop rdi
  ret

; void ge_load(ge_t *rcx, u32 addr edx, void *src r8, u32 bytes r9d)
ge_load:
  push rsi
  push rdi
  mov rdi, [rcx + ge_t.dram]
  lea eax, [rdx + DRAM_SIZE]
  add rdi, rax
  mov rsi, r8
  push rcx
  mov ecx, r9d
  rep movsb
  pop rcx
  ; any translated page touched: drop everything (GE loads only happen at bring-up)
  shr eax, 12
  lea edx, [rax + r9]
  mov r8d, r9d
  add r8d, 4095
  shr r8d, 12
  add r8d, eax
.pg:
  cmp eax, r8d
  ja .done
  cmp eax, DRAM_SIZE / 4096
  jae .done
  cmp byte [rcx + ge_t.codepage + rax], 0
  jne .flush
  inc eax
  jmp .pg
.flush:
  mov dword [rcx + ge_t.flush], 1
.done:
  pop rdi
  pop rsi
  ret

; void ge_start(ge_t *rcx, u32 pc edx)
ge_start:
  mov [rcx + ge_t.pc], edx
  mov dword [rcx + ge_t.mode], 0
  mov dword [rcx + ge_t.status], GE_STATUS_RUN
  ret

; u32 ge_send(ge_t *rcx, u32 cmd edx, u32 *words r8, u32 mask r9d, u32 its stream entries r10d, u32 the
; default command r11d): 0 ok, 1 queue full.
; words[i] goes to slot i for each bit i of mask; the packet buffer keeps the other slots.
ge_send:
  push rsi
  push rdi
  cmp dword [rcx + ge_t.qn], GE_QMAX
  jae .full
  mov eax, [rcx + ge_t.qtail]
  imul eax, eax, GE_PKT_WORDS * 4
  lea rdi, [rcx + ge_t.queue + rax]
  mov [rdi], edx
  mov [rdi + 4], r9d
  lea rdi, [rdi + 8]
  mov rsi, r8
  push rcx
  mov ecx, 32
  rep movsd
  pop rcx
  mov [rdi], r10d
  mov [rdi + 4], r11d
  mov eax, [rcx + ge_t.qtail]
  inc eax
  and eax, GE_QMAX - 1
  mov [rcx + ge_t.qtail], eax
  inc dword [rcx + ge_t.qn]
  xor eax, eax
  jmp .out
.full:
  mov eax, 1
.out:
  pop rdi
  pop rsi
  ret

; HASH_PUT slot, code: ge_t's pc and mode and their code into the hash's empty slot at r13 + slot.
; The code first, then pc and mode in one store, so that a GE on another thread (gfx/gework.asm)
; that finds them finds the code: f_exit_probe compares them, then jumps to the code.  (Until
; 2026-12-11 the code went in last, and a bri that came in between jumped to 0.)  ge_run's look
; reads the code first: at worst it finds a code not yet with its pc, goes on, and looks again
; under the translation lock.  Clobbers rax.
%macro HASH_PUT 2
  mov [r13 + %1 + 8], %2
  mov rax, [rbx + ge_t.pc]                        ; (and ge_t.mode, the dword after it)
  mov [r13 + %1], rax
%endmacro
%if ge_t.mode != ge_t.pc + 4
%error ge_t.mode follows ge_t.pc
%endif

; u32 ge_run(ge_t *rcx): run until blocked with nothing queued, halted or stop_pc; returns the
; status.  While a block runs: rbx = ge, r12 = DRAM - DRAM_BASE, r13 = the hash, r15 = helpers.
; Blocks mostly go on to the next block themselves (CHAIN_EXIT, f_exit_probe); what comes back
; here is what they couldn't: a first exit, a new block, the GEF window, a stop.
ge_run:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r15
  sub rsp, 56                                     ; (keeps rsp 16-aligned at the block call)
  vstmxcsr [rsp + 40]                             ; MXCSR = round to nearest, no FTZ / DAZ, all
  mov dword [rsp + 44], 0x1f80                    ; masked, while the GE runs: fround's fast path
  vldmxcsr [rsp + 44]                             ; (the R3000 leaves the R3010's mode in it)
  mov rbx, rcx
  mov r12, [rbx + ge_t.dram]
  mov eax, DRAM_BASE
  sub r12, rax
  mov r13, [hash]
  lea r15, [helpers]
  mov qword [rbx + ge_t.link], 0                  ; (it may be from before another GE's flush)
.loop:
  mov eax, [rbx + ge_t.status]
  cmp eax, GE_STATUS_BLOCKED
  jne .not_blocked
  cmp dword [rbx + ge_t.qn], 0
  je .out
  mov dword [rbx + ge_t.status], GE_STATUS_RUN
  cmp dword [rbx + ge_t.tc_jmp], 0                ; (a texture copy's rows skipped: on after them)
  je .tc_no
  mov rcx, rbx
  call tc_resume
.tc_no:
  xor eax, eax
.not_blocked:
  test eax, eax
  jnz .out
  mov eax, [rbx + ge_t.pc]
  cmp eax, [rbx + ge_t.stop_pc]
  jne .go
  cmp dword [rbx + ge_t.stop_pc], 0
  je .go
  mov eax, GE_STATUS_STOP
  jmp .ret
.go:
  mov rax, [g_ge_step]
  test rax, rax
  jz .nostep
  mov rcx, rbx
  call rax                                        ; (debugging: getest -s)
.nostep:
  cmp dword [rbx + ge_t.flush], 0
  je .lookup
  mov dword [rbx + ge_t.flush], 0
  call flush_world
.lookup:
  mov eax, [rbx + ge_t.pc]
  cmp eax, DRAM_BASE
  jae .hash
  cmp eax, GRAM_SIZE
  jb .window
.hash:
  ; hash (pc, mode)
  mov eax, [rbx + ge_t.pc]
  mov ecx, [rbx + ge_t.mode]
  mov edx, eax
  shr edx, 2
  imul ecx, ecx, MODE_HASH
  xor edx, ecx
  and edx, HASH_SIZE - 1
.probe:
  shl rdx, 4
  mov r8, [r13 + rdx + 8]
  test r8, r8
  jz .miss
  cmp eax, [r13 + rdx]
  jne .next
  mov ecx, [rbx + ge_t.mode]
  cmp ecx, [r13 + rdx + 4]
  jne .next
  jmp .run
.next:
  shr rdx, 4
  inc edx
  and edx, HASH_SIZE - 1
  jmp .probe
.miss:
  cmp dword [g_gw_on], 0
  jne .miss_mt
  mov rdi, rdx
  ; room in the arena?
  mov rax, [arena_ptr]
  sub rax, [arena]
  cmp rax, ARENA_SIZE - ARENA_SLACK
  jb .room
  call flush_world
  jmp .lookup
.room:
  mov rcx, rbx
  call translate
  mov r8, rax
  HASH_PUT rdi, r8
.run:
  mov rax, [rbx + ge_t.link]
  test rax, rax
  jnz .link
.linked:
  mov dword [rbx + ge_t.snapon], 0
  cmp dword [g_aot_n], 0
  jne .count
.call:
  call r8
  jmp .loop
.count:                                           ; (a profiling image: in it, or the JIT's?)
  lea rax, [g_aot_lo]
  cmp r8, rax
  jb .jit
  lea rax, [g_aot_hi]
  cmp r8, rax
  jae .jit
  inc qword [aot_img_n]
  jmp .call
.jit:
  inc qword [aot_jit_n]
  jmp .call
.link:                                            ; the exit that brought us here goes straight to
  mov qword [rbx + ge_t.link], 0                  ; this block from now on (not in a recording, whose
  cmp dword [g_ge_chain], 0                       ; bytes are kept; not out of rel32's reach: the
  je .linked                                      ; profiling image to the arena)
  cmp dword [g_ge_rec], 0
  jne .linked
  mov rcx, r8
  sub rcx, rax
  movsxd rdx, ecx
  cmp rdx, rcx
  jne .linked
  cmp dword [g_aot_n], 0
  je .patch
  lea rdx, [g_aot_lo]                             ; an exit in the image: flush_all undoes it
  cmp rax, rdx                                    ; (the table full: it stays unlinked)
  jb .patch
  lea rdx, [g_aot_hi]
  cmp rax, rdx
  jae .patch
  mov edx, [aot_nlinks]
  cmp edx, AOT_LINKS
  jae .linked
  mov r9, [aot_links]
  mov [r9 + rdx*8], rax
  inc dword [aot_nlinks]
.patch:
  cmp dword [g_gw_on], 0                          ; with the GEs on threads of their own another
  je .patch_now                                   ; GE may be running this exit: only a rel32 inside
  lea rdx, [rax - 4]                              ; eight aligned bytes is read whole (EMIT_EXIT)
  and edx, 7
  cmp edx, 4
  ja .linked
.patch_now:
  mov [rax - 4], ecx
  jmp .linked
.miss_mt:                                         ; the GEs on threads of their own: under the
  call gw_tr_lock                                 ; translation lock, look again (another GE may
  mov eax, [rbx + ge_t.pc]                        ; have just made it)
  mov ecx, [rbx + ge_t.mode]
  mov edx, eax
  shr edx, 2
  imul ecx, ecx, MODE_HASH
  xor edx, ecx
  and edx, HASH_SIZE - 1
.mt_probe:
  shl rdx, 4
  mov r8, [r13 + rdx + 8]
  test r8, r8
  jz .mt_miss
  cmp eax, [r13 + rdx]
  jne .mt_next
  mov ecx, [rbx + ge_t.mode]
  cmp ecx, [r13 + rdx + 4]
  jne .mt_next
  mov rsi, r8
  call gw_tr_unlock
  mov r8, rsi
  jmp .run
.mt_next:
  shr rdx, 4
  inc edx
  and edx, HASH_SIZE - 1
  jmp .mt_probe
.mt_miss:
  mov rdi, rdx
  mov rax, [arena_ptr]
  sub rax, [arena]
  cmp rax, ARENA_SIZE - ARENA_SLACK
  jb .mt_room
  call gw_tr_unlock                               ; (a flush waits for the other GEs, which may
  call flush_world                                ; want the lock)
  jmp .lookup
.mt_room:
  mov rcx, rbx
  call translate
  mov rsi, rax
  HASH_PUT rdi, rsi
  call gw_tr_unlock
  mov r8, rsi
  jmp .run
.window:                                          ; GEF window code
  mov qword [rbx + ge_t.link], 0
  test eax, (GRAM_SIZE - 1) & ~0x2000
  jnz .w_kept                                     ; (the command is at 0 and 0x2000)
  cmp dword [rbx + ge_t.qn], 0                    ; address 0: the next command is the instruction
  jne .w_pop
  mov dword [rbx + ge_t.status], GE_STATUS_BLOCKED
  jmp .loop
.w_pop:
  call ge_pop
  mov [rbx + ge_t.fcmd], eax
  ; A command that is a br or a call runs here without a translation: its delay slot is the Nop
  ; at 4, so it is one jump and two units.  Not in dual mode, and not while something watches
  ; the GE (g_ge_log, g_ge_step, g_ge_units).  These are the packet-buffer programs' commands
  ; (0x6800001f, 0x68000027: 15.4 M of the 1.006 G commands in 78 recorded traces; ge.u reads the
  ; rest through the Command register), and each was a translation of its own, which GEs on
  ; threads of their own can only make one at a time (gfx/gework.asm).
  mov ecx, eax
  shr ecx, 27
  cmp ecx, 0x1a >> 1                              ; br 0x1a, call 0x1b
  jne .w_translate
  cmp dword [rbx + ge_t.mode], 0
  jne .w_translate
  cmp qword [g_ge_log], 0
  jne .w_translate
  cmp qword [g_ge_step], 0
  jne .w_translate
  cmp dword [g_ge_units], BLOCK_UNITS
  jne .w_translate
  mov ecx, [rbx + ge_t.pc]                        ; (0 or 0x2000: the window has it at both)
  bt eax, 26
  jnc .w_br
  lea edx, [rcx + 8]                              ; call: r1 = its pc + 8
  mov [rbx + ge_t.r + 4], edx
.w_br:
  shl eax, 6                                      ; the target: pc + 4 + the offset, sign-extended
  sar eax, 6
  lea eax, [rcx + rax*4 + 4]
  mov [rbx + ge_t.pc], eax
  add qword [rbx + ge_t.icount], 2
  cmp dword [g_aot_n], 0
  je .loop
  inc qword [aot_jit_n]
  jmp .loop
.w_translate:                                     ; translated for this one run
  call tr_enter
.w_tcheck:
  mov rax, [arena_ptr]
  sub rax, [arena]
  cmp rax, ARENA_SIZE - ARENA_SLACK
  jb .w_room
  call tr_leave
  call flush_world
  call tr_enter
  jmp .w_tcheck
.w_room:
  mov rdi, [arena_ptr]                            ; given back after the block has run (it may have
  mov rcx, rbx                                    ; chained on: nothing is translated till it's back)
  call translate
  mov r8, rax
.w_once:
  call tr_leave
  mov dword [rbx + ge_t.snapon], 0
  cmp dword [g_aot_n], 0
  je .w_call
  inc qword [aot_jit_n]
.w_call:
  call r8
  cmp dword [g_gw_on], 0                          ; (with the GEs on threads of their own it stays:
  jne .w_kept_code                                ; others may have translated after it)
  mov [arena_ptr], rdi
.w_kept_code:
  mov qword [rbx + ge_t.link], 0                  ; (its exit is about to go)
  jmp .loop
.w_kept:                                          ; elsewhere: the block kept for this pc, if the
  shr eax, 2                                      ; words it was made from are still there
  mov rcx, [w_cache_ptr]
  lea rsi, [rcx + rax*8]
  mov rdx, [rsi]
  test rdx, rdx
  jz .w_new
  mov eax, [rbx + ge_t.mode]
  cmp eax, [rdx + WB_MODE]
  jne .w_miss
  mov ecx, [rdx + WB_N]
  mov eax, [rdx + WB_LO]
  lea r8, [rbx + rax + ge_t.gram]
.w_cmp:
  mov eax, [r8 + rcx*4 - 4]
  cmp eax, [rdx + WB_WORDS + rcx*4 - 4]
  jne .w_miss
  dec ecx
  jnz .w_cmp
  cmp dword [rdx + WB_MISS], 0                    ; (written only when it changes: every GE's thread
  je .w_hit                                       ; reads this line)
  mov dword [rdx + WB_MISS], 0
.w_hit:
  mov r8, [rdx + WB_CODE]
.w_run:
  mov dword [rbx + ge_t.snapon], 0
  cmp dword [g_aot_n], 0
  je .w_call2
  inc qword [aot_jit_n]
.w_call2:
  call r8
  jmp .loop                                       ; (its exit may be linked: the block stays)
.w_miss:                                          ; not those words: this once, unless the old ones
  inc dword [rdx + WB_MISS]                       ; have stopped coming.  Each replacement waits twice
  mov ecx, [rdx + WB_GEN]                         ; as long, so words that always change can't fill
  cmp ecx, 24                                     ; the arena
  jbe .w_gen
  mov ecx, 24
.w_gen:
  mov eax, 4
  shlx eax, eax, ecx
  cmp [rdx + WB_MISS], eax
  jb .w_translate
.w_new:
  call tr_enter
.w_ncheck:
  mov rax, [arena_ptr]
  sub rax, [arena]
  cmp rax, ARENA_SIZE - ARENA_SLACK
  jb .w_nroom
  call tr_leave
  call flush_world                                ; (empties the slot too)
  call tr_enter
  jmp .w_ncheck
.w_nroom:
  mov rdi, [arena_ptr]
  mov rcx, rbx
  call translate
  mov r8, rax
  mov eax, [t_wlo]                                ; can it be kept?  Not with the Command or the Nop,
  mov ecx, [t_whi]                                ; not across the 0x100 where the addresses part
  cmp dword [t_wcmd], 0
  jne .w_once
  test eax, 3
  jnz .w_once
  cmp eax, 0x100
  setb dl
  cmp ecx, 0x100
  setb dh
  cmp dl, dh
  jne .w_once
  sub ecx, eax
  shr ecx, 2
  inc ecx                                         ; ecx = the words
  cmp ecx, WB_MAX
  ja .w_once
  cmp eax, 0x100
  jae .w_canon
  or eax, 0x2000
.w_canon:
  mov rdx, [arena_ptr]                            ; the record, after the code
  add rdx, 7
  and rdx, -8
  mov [rdx + WB_CODE], r8
  mov r9d, [rbx + ge_t.mode]
  mov [rdx + WB_MODE], r9d
  mov [rdx + WB_N], ecx
  mov [rdx + WB_LO], eax
  mov dword [rdx + WB_MISS], 0
  mov r9, [rsi]                                   ; the block it replaces, or 0
  test r9, r9
  jz .w_first
  mov r9d, [r9 + WB_GEN]
  inc r9d
.w_first:
  mov [rdx + WB_GEN], r9d
  lea r9, [rbx + rax + ge_t.gram]
.w_copy:
  mov eax, [r9 + rcx*4 - 4]
  mov [rdx + WB_WORDS + rcx*4 - 4], eax
  dec ecx
  jnz .w_copy
  mov eax, [rdx + WB_N]
  lea rax, [rdx + WB_WORDS + rax*4]
  mov [arena_ptr], rax
  mov [rsi], rdx
  call tr_leave
  jmp .w_run
.out:
  mov eax, [rbx + ge_t.status]
.ret:
  vldmxcsr [rsp + 40]                             ; (the caller's, flags and all)
  add rsp, 56
  pop r15
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ══ helpers (Win64; rcx = ge_t) ═════════════════════════════════════════════════════════════════

; log_access(rcx = ge, edx = kind | size << 8, r8d = addr, r9d = value): g_ge_log, if set
log_access:
  mov rax, [g_ge_log]
  test rax, rax
  jz .no
  mov ecx, edx
  mov edx, r8d
  mov r8d, r9d
  jmp rax
.no:
  ret

; ── texture copies skipped (2026-11-26, Ty: "Try skipping the GEs' texel loops") ───────────────
; IRIX 6.2's frame-buffer-to-texture copy (shad's shadow maps: docs/re-cp.md "Frame buffer to texture
; memory") is the 0x220 handler of the master's 1998 ge.u, sub_FFECC7E0.  Every GE sets the copy up,
; has sub_FFEC9D90 build two threaded programs, and runs the rows in the handler's loop at TC_ARM:
; each row calls both programs, which take its 16 0x2C4 packets (0xFFE7C600 skips a packet,
; 0xFFE62880 makes the GE's own columns' texels, written as 32-word download chunks) and count the
; row in TC_ROWS; the loop runs while the last row (TC_LAST) is past them.  After it (TC_RESUME) GE 0
; ends the download, and every GE's tail pops the 0x2C8 (0xFFECD174).  The texels are stand-ins the
; raster stage replaces with the frame buffer's depths on the GPU (docs/re-raster.md), so the CP may
; skip the rows (cp.asm h_tcopy: no 0x2C4 at all, the 0x2C8 at once), and then every GE skips them:
;   at TC_ARM (the loop's start), f_tc 0: tc_arm = 1, the registers saved (r, f, then cr .. tmp);
;   at TC_RESUME (its exit), f_tc 1: tc_arm = 0 (the rows ran);
;   the GE's first pop of the Command while armed (h_ld): with a 0x2C8 next the CP skipped, so no
;     pop: blocked, tc_jmp = 1, and ge_run resumes it at TC_RESUME with the saved registers and the
;     loop's count as it leaves it (tc_resume); the tail pops the 0x2C8 as before.  A 0x2C4 next:
;     the CP runs the rows itself (h_tcopy falls back), and so does the GE.
; What the rows would have left in DRAM isn't made: the texel buffers, the programs' stack frames and
; a buffer pointer, nothing that the handler or a later command reads.  The pipelines aren't saved
; (they are rotated inside a block, and hold nothing the C code after the loop uses).
; The hooks are made only where DRAM holds ge.u's words (tc_sig) and only with g_tcopy set.

; tc_hook (translate, before a unit in DRAM, g_tcopy set): at TC_ARM or TC_RESUME, where DRAM holds
; the words tc_sig has, f_tc (0 there, 1 here) before the unit's own code.  Keeps rbx, r12-r15.
tc_hook:
  mov eax, [t_pc]
  xor edx, edx
  cmp eax, TC_ARM
  je .sig
  mov edx, 1
  cmp eax, TC_RESUME
  jne .no
.sig:
  push rsi
  push rdi
  mov rcx, [cur_ge]
  mov rsi, [rcx + ge_t.dram]
  add rsi, TC_SIG_PC - DRAM_BASE
  lea rdi, [tc_sig]
  mov ecx, TC_SIG_N
  repe cmpsd
  jne .out
  PATCH P_IMM, edx
  EMIT f_tc
.out:
  pop rdi
  pop rsi
.no:
  ret

; h_tc(ge rcx, u32 end edx): f_tc's helper: a texture copy's start (0: armed, the registers saved for
; tc_resume) or the end of its rows (1)
h_tc:
  test edx, edx
  jnz .end
  push rsi
  push rdi
  mov dword [rcx + ge_t.tc_arm], 1
  mov dword [rcx + ge_t.tc_jmp], 0
  lea rsi, [rcx + ge_t.r]                         ; r and f
  lea rdi, [rcx + ge_t.tc_save]
  mov edx, 256 / 8
  xchg rcx, rdx
  rep movsq
  lea rsi, [rdx + ge_t.cr]                        ; then cr .. tmp (ge_t.pc follows)
  mov ecx, (ge_t.pc - ge_t.cr) / 8
  rep movsq
  pop rdi
  pop rsi
  ret
.end:
  mov dword [rcx + ge_t.tc_arm], 0
  ret

; tc_resume(ge rcx) (ge_run): the CP skipped a texture copy's rows and so did the GE (h_ld): its
; registers back as h_tc saved them and the loop's as it leaves them, its GEF output register as the
; last chunk leaves it, and on at TC_RESUME; GE 0 of the copy tells the raster stage the copy.  Keeps
; rbx, r12-r15.
tc_resume:
  push rsi
  push rdi
  mov dword [rcx + ge_t.tc_jmp], 0
  mov dword [rcx + ge_t.tc_arm], 0
  lea rsi, [rcx + ge_t.tc_save]
  lea rdi, [rcx + ge_t.r]
  mov edx, 256 / 8
  xchg rcx, rdx
  rep movsq
  lea rdi, [rdx + ge_t.cr]
  mov ecx, (ge_t.pc - ge_t.cr) / 8
  rep movsq
  mov rcx, rdx
  mov dword [rcx + ge_t.r + 1*4], TC_RESUME - 8   ; r1: the last calli's return, as the loop leaves
  mov rax, [rcx + ge_t.dram]                      ; it, and the rows done (the loop runs while the
  mov edx, [rax + TC_LAST - DRAM_BASE]            ; last row is past them)
  inc edx
  mov [rax + TC_ROWS - DRAM_BASE], edx
  mov dword [rcx + ge_t.pc], TC_RESUME
  mov dword [rcx + ge_t.mode], 0
  mov dword [rcx + ge_t.snapon], 0
  mov qword [rcx + ge_t.link], 0
  push rbx                                        ; its GEF output register as the rows' last chunk
  mov rbx, rcx                                    ; leaves it (its 0x48 sends 0): 0, nothing
  cmp qword [rbx + ge_t.gw], 0                    ; pending.  On its worker (gw_gef_reset), or the
  je .serial                                      ; pipe thread's, the running GE's (gef_select)
  call gw_gef_reset
  jmp .reset
.serial:
  call gef_reset
.reset:
  mov rax, [rbx + ge_t.dram]                      ; GE 0 of the copy sends the raster stage the
  cmp dword [rax + TC_GE_NUM - DRAM_BASE], 0      ; download whole (raster.asm tc_bulk), where its
  jne .not0                                       ; chunks would have begun: the chunks' 0x3010
  mov edx, [rax + TC_TEXADDR - DRAM_BASE]         ; (0x600000 | the texture's place), then x0 |
  or edx, 0x600000                                ; chunks << 16 from the CP (cp.asm h_tcopy)
  mov ecx, RW_TC_BASE
  call tc_word_out
  mov edx, [g_tc_chunks]
  shl edx, 16
  or edx, [g_tc_x0]
  mov ecx, RW_TC_COPY
  call tc_word_out
.not0:
  pop rbx
  pop rdi
  pop rsi
  ret

; tc_word_out(rbx = ge, ecx = register, edx = the word): a raster word from the GE itself, past the GEF
; conversion: to its worker's records (gw_ge_word), or the pipe thread's g_gef_word past the output
; bus (gef_word)
tc_word_out:
  sub rsp, 40
  mov edx, edx
  cmp qword [rbx + ge_t.gw], 0
  je .serial
  call gw_ge_word
  jmp .out
.serial:
  call gef_word
.out:
  add rsp, 40
  ret

; ge_pop(rbx = ge) -> eax = the next packet's command (one must be queued): its slots go into
; the packet buffer, the ones it didn't set keep what they had.  Preserves rsi, rdi.
ge_pop:
  push rsi
  push rdi
  mov eax, [rbx + ge_t.qhead]
  imul eax, eax, GE_PKT_WORDS * 4
  lea rsi, [rbx + ge_t.queue + rax]
  mov eax, [rsi]
  mov [rbx + ge_t.cmd], eax
  mov edx, [rsi + 4]                              ; the slot mask
  add rsi, 8
  lea rdi, [rbx + ge_t.gram + 0x2080]             ; the slots, 0x2080 + 4 n
  xor ecx, ecx
.slot:
  bt edx, ecx
  jnc .skip
  mov eax, [rsi + rcx*4]
  mov [rdi + rcx*4], eax
.skip:
  inc ecx
  cmp ecx, 32
  jb .slot
  mov eax, [rsi + 32*4]                           ; its stream entries, and the default command
  mov [rbx + ge_t.gram + 0x2010], eax             ; (the header)
  mov eax, [rsi + 33*4]
  mov [rbx + ge_t.gef + 0x1000], eax
  mov eax, [rbx + ge_t.cmd]
  mov [rbx + ge_t.gram + 0x2008], eax             ; the command latch at 0x2008
  mov eax, [rbx + ge_t.qhead]
  inc eax
  and eax, GE_QMAX - 1
  mov [rbx + ge_t.qhead], eax
  dec dword [rbx + ge_t.qn]
  mov eax, [rbx + ge_t.cmd]
  cmp eax, 0x220                                  ; a copy into texture memory (tc_info)
  je .tcopy
.ret:
  pop rdi
  pop rsi
  ret
.tcopy:
  sub rsp, 8
  call tc_info
  add rsp, 8
  mov eax, 0x220
  jmp .ret

; tc_info(rbx = ge): the command was 0x220, a copy of the frame buffer into texture memory (u.hi 60
; then u.hi FF: OpenGL's glCopyTexSubImage2DEXT, IRIS GL's fbsubtexload; ge.u's handler is 6.2's
; sub_FFECC7E0; docs/re-cp.md "Frame buffer to texture memory").  The CP sends the GEs stand-ins
; for the pixels (cp.asm h_rbword), so the raster stage makes the texels from the frame buffer
; (raster.asm tc_word), and the stand-ins say which column a texel is; what kind of texel, and
; where in the texture the copy starts, they can't.  GE 0 of a copy that is made (slot 0, the GE's
; number in the copy, 0; slot 0x0F, the command's first word, 0: anything else makes none, INFERRED
; by injection 2026-12-06) sends them first, before anything it sends for the copy (the read among
; them): RW_TC_KIND, the kind (slot 8, venice.h DST_TEXEL_*) | its components (slot 0x10) << 4 |
; the texture's W (slot 6) << 8 | H (slot 7) << 20, then RW_TC_ORG, s0 (slot 9) | t0 (slot 0x0A)
; << 16, then RW_TC_END, s1 (slot 0x0B) | t1 (slot 0x0C) << 16: the texels asked for, from which
; the raster stage places the read's pixels as ge.u does (raster.asm tc_flush; the slots INFERRED by
; injection into 6.2's ge.u, 2026-12-06: which words of u.hi 60 move what; docs/re-cp.md).
; Clobbers rax, rcx, rdx, r8-r11.
tc_info:
  sub rsp, 40
  cmp dword [rbx + ge_t.gram + 0x2080], 0
  jne .out
  cmp dword [rbx + ge_t.gram + 0x2080 + 0x0f*4], 0
  jne .out
  mov edx, [rbx + ge_t.gram + 0x2080 + 8*4]
  and edx, 15
  mov eax, [rbx + ge_t.gram + 0x2080 + 0x10*4]
  and eax, 15
  shl eax, 4
  or edx, eax
  mov eax, [rbx + ge_t.gram + 0x2080 + 6*4]
  and eax, 0xfff
  shl eax, 8
  or edx, eax
  mov eax, [rbx + ge_t.gram + 0x2080 + 7*4]
  and eax, 0xfff
  shl eax, 20
  or edx, eax
  mov ecx, RW_TC_KIND
  call tc_word_out
  mov edx, [rbx + ge_t.gram + 0x2080 + 9*4]
  movzx edx, dx
  mov eax, [rbx + ge_t.gram + 0x2080 + 0x0a*4]
  shl eax, 16
  or edx, eax
  mov ecx, RW_TC_ORG
  call tc_word_out
  mov edx, [rbx + ge_t.gram + 0x2080 + 0x0b*4]
  movzx edx, dx
  mov eax, [rbx + ge_t.gram + 0x2080 + 0x0c*4]
  shl eax, 16
  or edx, eax
  mov ecx, RW_TC_END
  call tc_word_out
.out:
  add rsp, 40
  ret

; u32 h_ld(ge, u32 addr edx, u32 size r8d): a load the fragment's inline paths didn't take
h_ld:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rbx, rcx
  lea eax, [rdx + (0x100000000 - GE_HEAP_BASE)]   ; the windows: through ge.u's page tables
  cmp eax, GE_HEAP_TOTAL_SIZE                     ; (win_xlat)
  jae .not_win
  call win_xlat
.not_win:
  lea eax, [rdx - GE_TABLE_BASE]                  ; the lookup tables: the DRAM under them (gfx.inc)
  cmp eax, GE_TABLE_SIZE
  jae .not_ring
  and eax, GE_TABLE_MASK
  add eax, GE_TABLE_DRAM
  mov edx, eax
.not_ring:
  mov esi, edx
  mov edi, r8d
  cmp edx, PB_TOP
  jb .not_pb
  test byte [rbx + ge_t.gef + 8], 8               ; (while GEF Mode bit 3 is set: tools/re/repipe/ge.c)
  jz .not_pb
  lea esi, [rdx + 0x2080 + 0x80]                  ; the packet buffer, also at the very top (the
                                                  ; low word: addr - PB_TOP + 0x2080)
  jmp .gram                                       ; (tools/re/repipe/ge.c; PB_PIO Random Packet)
.not_pb:
  cmp edx, DRAM_BASE
  jb .mmio
  mov rax, [rbx + ge_t.dram]
  lea ecx, [rdx + DRAM_SIZE]
  cmp edi, 4
  je .d4
  cmp edi, 2
  je .d2
  movzx eax, byte [rax + rcx]
  jmp .out
.d2:
  movzx eax, word [rax + rcx]
  jmp .out
.d4:
  mov eax, [rax + rcx]
  jmp .out
.mmio:
  cmp esi, GRAM_SIZE
  jb .gram
  lea ecx, [rsi - GEF_BASE]
  cmp ecx, GEF_SIZE
  jb .gef
.unknown:
  xor eax, eax
  jmp .log
.gef:                                             ; GEF control registers: what was written
  cmp edi, 4
  je .gef4
  cmp edi, 2
  je .gef2
  movzx eax, byte [rbx + ge_t.gef + rcx]
  jmp .log
.gef2:
  movzx eax, word [rbx + ge_t.gef + rcx]
  jmp .log
.gef4:
  mov eax, [rbx + ge_t.gef + rcx]
  jmp .log
.gram:                                            ; the GEF RAM
  mov ecx, esi
  cmp ecx, 0x100
  jae .canon
  or ecx, 0x2000                                  ; ecx = the canonical address
.canon:
  cmp edi, 4
  jne .gram_rd
  cmp ecx, 0x2000
  je .cmd
  cmp ecx, 0x2004
  jne .gram_rd
  mov eax, GRAM_NOP
  jmp .g_log
.gram_rd:
  cmp edi, 4
  je .g4
  cmp edi, 2
  je .g2
  movzx eax, byte [rbx + ge_t.gram + rcx]
  jmp .g_log
.g2:
  movzx eax, word [rbx + ge_t.gram + rcx]
  jmp .g_log
.g4:
  mov eax, [rbx + ge_t.gram + rcx]
.g_log:
  lea r8d, [rcx - GRAM_LOGGED]
  cmp r8d, 0x100
  jb .log                                         ; the command/slot area: logged
  jmp .out                                        ; ge.u's variables: not
.cmd:
  cmp dword [rbx + ge_t.qn], 0
  jne .pop
  mov dword [rbx + ge_t.status], GE_STATUS_BLOCKED
  xor eax, eax
  jmp .out                                        ; (not logged: i860.c raises before logging)
.pop:
  cmp dword [rbx + ge_t.tc_arm], 0                ; in a texture copy (tc_hook): its first pop.  A
  je .pop_go                                      ; 0x2C8 next: the CP skipped the rows, so this
  mov dword [rbx + ge_t.tc_arm], 0                ; GE does too (blocked, no pop, and ge_run goes
  mov eax, [rbx + ge_t.qhead]                     ; on after them: tc_resume); anything else (the
  imul eax, eax, GE_PKT_WORDS * 4                 ; rows' 0x2C4): the GE runs them
  cmp dword [rbx + ge_t.queue + rax], TC_END_CMD
  jne .pop_go
  mov dword [rbx + ge_t.tc_jmp], 1
  mov dword [rbx + ge_t.status], GE_STATUS_BLOCKED
  xor eax, eax
  jmp .out
.pop_go:
  call ge_pop
.log:
  mov [rsp + 32], eax
  mov rcx, rbx
  mov edx, edi
  shl edx, 8                                      ; kind 0 = read
  mov r8d, esi
  mov r9d, eax
  call log_access
  mov eax, [rsp + 32]
.out:
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

; void h_st(ge, u32 addr edx, u32 value r8d, u32 size r9d)
h_st:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  lea eax, [rdx + (0x100000000 - GE_HEAP_BASE)]   ; the windows: through ge.u's page tables
  cmp eax, GE_HEAP_TOTAL_SIZE                     ; (win_xlat)
  jae .not_win
  call win_xlat
.not_win:
  lea eax, [rdx - GE_TABLE_BASE]                  ; the lookup tables: the DRAM under them
  cmp eax, GE_TABLE_SIZE                          ; (gfx.inc), code page check and all
  jae .not_ring
  and eax, GE_TABLE_MASK
  add eax, GE_TABLE_DRAM
  mov edx, eax
.not_ring:
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  cmp edx, PB_TOP
  jb .not_pb
  test byte [rbx + ge_t.gef + 8], 8               ; (while GEF Mode bit 3 is set: tools/re/repipe/ge.c)
  jz .not_pb
  lea esi, [rdx + 0x2080 + 0x80]                  ; the packet buffer, also at the very top (the
                                                  ; low word: addr - PB_TOP + 0x2080)
  jmp .mmio
.not_pb:
  cmp edx, DRAM_BASE
  jb .mmio
  mov rax, [rbx + ge_t.dram]
  lea ecx, [rdx + DRAM_SIZE]
  cmp r12d, 4
  je .d4
  cmp r12d, 2
  je .d2
  mov [rax + rcx], dil
  jmp .code
.d2:
  mov [rax + rcx], di
  jmp .code
.d4:
  mov [rax + rcx], edi
.code:
  shr ecx, 12
  cmp byte [rbx + ge_t.codepage + rcx], 0
  je .out
  mov dword [rbx + ge_t.flush], 1                 ; it wrote code: re-translate (next block)
  jmp .out
.mmio:
  cmp esi, GRAM_SIZE
  jae .mmio_log
  mov ecx, esi                                    ; the GEF RAM
  cmp ecx, 0x100
  jae .canon
  or ecx, 0x2000                                  ; the canonical address
.canon:
  cmp r12d, 4
  je .g4
  cmp r12d, 2
  je .g2
  mov [rbx + ge_t.gram + rcx], dil
  jmp .g_done
.g2:
  mov [rbx + ge_t.gram + rcx], di
  jmp .g_done
.g4:
  mov [rbx + ge_t.gram + rcx], edi
.g_done:
  lea eax, [rcx - GRAM_LOGGED]
  cmp eax, 0x100
  jae .out                                        ; ge.u's variables: not logged
.mmio_log:
  lea ecx, [rsi - GEF_BASE]
  cmp ecx, GEF_SIZE
  jae .mmio_log2
  cmp r12d, 4                                     ; GEF control registers: kept
  je .gef4
  cmp r12d, 2
  je .gef2
  mov [rbx + ge_t.gef + rcx], dil
  jmp .mmio_log2
.gef2:
  mov [rbx + ge_t.gef + rcx], di
  jmp .mmio_log2
.gef4:
  mov [rbx + ge_t.gef + rcx], edi
.mmio_log2:
  mov rcx, rbx
  mov edx, r12d
  shl edx, 8
  or edx, 1                                       ; kind 1 = write
  mov r8d, esi
  mov r9d, edi
  call log_access
  lea eax, [rsi - 0x2000000]
  cmp eax, 0x1000000
  jae .out
  mov eax, esi                                    ; MPG-side 0x72 (Output Control) reads back
  and eax, 0x10000 | 0x7f << 3                    ; at GEF register 0xc (tools/re/repipe/ge.c)
  cmp eax, 0x10000 | 0x72 << 3
  jne .not_outctl
  mov eax, edi
  and eax, 0x77f0f
  mov [rbx + ge_t.gef + 0xc], eax
.not_outctl:
  mov rax, [g_ge_out]
  test rax, rax
  jz .out
  mov ecx, esi
  mov edx, edi
  call rax
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void h_fldx(ge, u32 addr edx, u32 words r8d, u32 d r9d): fld through h_ld word by word
h_fldx:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  xor r13d, r13d
.w:
  mov rcx, rbx
  lea edx, [rsi + r13*4]
  mov r8d, 4
  call h_ld
  cmp dword [rbx + ge_t.status], 0
  jne .out
  lea ecx, [r12 + r13]
  and ecx, 31
  cmp ecx, 1
  jbe .skip
  mov [rbx + ge_t.f + rcx*4], eax
.skip:
  inc r13d
  cmp r13d, edi
  jb .w
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void h_fstx(ge, u32 addr edx, u32 words r8d, u32 d r9d).  The GE's output first: a word or a
; 64-bit store on the raster side, with nothing logging it, goes straight to the GEF.
h_fstx:
  lea eax, [rdx - 0x2000000]
  cmp eax, 0x1000000
  jae .any
  test edx, 0x10000
  jnz .any
  cmp qword [g_ge_log], 0
  jne .any
  cmp qword [g_ge_out64], 0
  je .any
  lea r10, [rcx + ge_t.f]
  cmp dword [rcx + ge_t.snapon], 0
  je .regs0
  lea r10, [rcx + ge_t.snap_f]
.regs0:
  and r9d, 31
  cmp r8d, 1
  jne .two
  mov eax, [r10 + r9*4]
  mov ecx, edx
  mov edx, eax
  jmp [g_ge_ras]
.two:
  cmp r8d, 2
  jne .any
  test edx, 4
  jnz .any
  mov eax, [r10 + r9*4]
  inc r9d
  and r9d, 31
  mov r8d, [r10 + r9*4]
  shl r8, 32
  or r8, rax
  mov ecx, edx
  mov rdx, r8
  jmp [g_ge_out64]
.any:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  xor r13d, r13d
  lea eax, [rsi - 0x2000000]                      ; the GE's output, with nothing logging it: its
  cmp eax, 0x1000000                              ; 64-bit stores in one go
  jae .w
  cmp qword [g_ge_out64], 0
  je .w
  cmp qword [g_ge_log], 0
  jne .w
.pair:
  lea eax, [r13 + 1]
  cmp eax, edi
  jae .w                                          ; (a last word alone)
  lea eax, [rsi + r13*4]
  test eax, 0x10004                               ; (the MPG side's, or a high word: one at a time)
  jnz .w
  lea ecx, [r12 + r13]
  and ecx, 31
  mov r8d, ge_t.f
  cmp dword [rbx + ge_t.snapon], 0
  je .regs
  mov r8d, ge_t.snap_f
.regs:
  add r8, rbx
  mov eax, [r8 + rcx*4]
  inc ecx
  and ecx, 31
  mov edx, [r8 + rcx*4]
  shl rdx, 32
  or rdx, rax
  lea ecx, [rsi + r13*4]
  call [g_ge_out64]
  add r13d, 2
  cmp r13d, edi
  jb .pair
  jmp .done
.w:
  lea ecx, [r12 + r13]
  and ecx, 31
  call fread
  mov r8d, eax
  mov rcx, rbx
  lea edx, [rsi + r13*4]
  mov r9d, 4
  call h_st
  inc r13d
  cmp r13d, edi
  jb .w
.done:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; h_ras / h_out64: the direct output stores' way to the conversion (f_sto32, f_fsto1, f_fsto2): rcx
; = the address, rdx = the value (out64: 64 bits), rbx = the GE, as h_fstx's fast path jumps to
; g_ge_ras / g_ge_out64 (the GE workers' hooks find their worker through rbx).  The hooks change
; while the GEs run (gfx/gework.asm), so these read them each time.  With none set (out_spec only
; translates the direct stores while they are, but a kept translation may outlive that) the stores
; go through h_st, word by word, as h_fstx sends them then.
h_ras:
  mov rax, [g_ge_ras]
  test rax, rax
  jz .none
  jmp rax
.none:
  mov r8d, edx
  mov edx, ecx
  mov rcx, rbx
  mov r9d, 4
  jmp h_st
h_out64:
  mov rax, [g_ge_out64]
  test rax, rax
  jz .none
  jmp rax
.none:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, ecx
  mov rdi, rdx
  mov r8d, edx
  mov edx, esi
  mov rcx, rbx
  mov r9d, 4
  call h_st
  lea edx, [rsi + 4]
  mov r8, rdi
  shr r8, 32
  mov rcx, rbx
  mov r9d, 4
  call h_st
  add rsp, 40
  pop rdi
  pop rsi
  ret

; fread(rbx = ge, ecx = n) -> eax = F(n) (the snapshot while a pair runs); rread likewise
fread:
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [rbx + ge_t.snapon], 0
  je .r
  add eax, ge_t.snap_f - ge_t.f
.r:
  mov eax, [rbx + rax]
  ret
rread:
  lea eax, [rcx*4 + ge_t.r]
  cmp dword [rbx + ge_t.snapon], 0
  je .r
  add eax, ge_t.snap_r - ge_t.r
.r:
  mov eax, [rbx + rax]
  ret

; void h_halt(ge, u32 word edx, u32 pc r8d)
h_halt:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov dword [rbx + ge_t.status], GE_STATUS_HALT
  mov [rbx + ge_t.halt_w], edx
  mov [rbx + ge_t.halt_pc], r8d
  LOG "ge: halted at ", HEX32 dword [rbx + ge_t.halt_pc], " on ", HEX32 dword [rbx + ge_t.halt_w], \
      NL
  add rsp, 32
  pop rbx
  ret

; void h_trap(ge, word edx, pc r8d): the trap instruction, as tools/re/repipe/i860.c exec1 has it:
; U and IM saved in PU and PIM and cleared, IT set, FIR = its pc.  The block then goes on at
; GE_TRAP_HANDLER (BR_TRAP).  cc, lcc and sc are kept apart (h_ldc): the trap leaves them.
h_trap:
  mov [rcx + ge_t.cr], r8d                        ; fir
  mov eax, [rcx + ge_t.cr + 4]                    ; psr
  mov edx, eax
  and edx, 0x50                                   ; IM (0x10), U (0x40)
  add edx, edx                                    ;   -> PIM (0x20), PU (0x80)
  and eax, ~0xf0
  or eax, edx
  or eax, 0x100                                   ; IT
  mov [rcx + ge_t.cr + 4], eax
  ret

; win_xlat(rbx = ge, edx = an address in the windows, GE_HEAP_BASE) -> edx = the DRAM address ge.u's
; page tables give it, or the address itself; uses eax, ecx, r10.  As tools/re/repipe/ge.c
; window(): DIRBASE's ATE, the directory entry (0x80: a 4 MiB page), else the table's entry, each
; present and in DRAM; a page that isn't DRAM (physical page 0 until GE_PAGEKEY maps it) stays a
; window address, which reads 0 (docs/re-ge.md "ge.u's page tables").
win_xlat:
  mov eax, [rbx + ge_t.cr + 8]                    ; dirbase
  test al, 1                                      ; ATE
  jz .out
  mov r10, [rbx + ge_t.dram]
  and eax, ~0xfff
  mov ecx, edx
  shr ecx, 22
  lea eax, [rax + rcx*4]                          ; the directory entry's address
  cmp eax, DRAM_BASE
  jb .out
  add eax, DRAM_SIZE                              ; (its offset in DRAM)
  mov eax, [r10 + rax]
  test al, 1                                      ; present
  jz .out
  test al, 0x80
  jnz .big
  and eax, ~0xfff
  FIELD ecx, edx, 12, 0x3ff
  lea eax, [rax + rcx*4]                          ; the table entry's address
  cmp eax, DRAM_BASE
  jb .out
  add eax, DRAM_SIZE
  mov eax, [r10 + rax]
  test al, 1
  jz .out
  and eax, ~0xfff
  mov ecx, edx
  and ecx, 0xfff
  or eax, ecx
  jmp .pa
.big:                                             ; a 4 MiB page
  and eax, 0xffc00000
  mov ecx, edx
  and ecx, 0x3fffff
  or eax, ecx
.pa:
  cmp eax, DRAM_BASE
  jb .out
  mov edx, eax
.out:
  ret

; psr composition: (cr1 & ~(cc | lcc | sc)) | cc << 2 | lcc << 3 | sc << 17
; void h_ldc(ge, word edx): R(d) = psr() if s2 == 1 else cr[s2]
h_ldc:
  push rbx
  mov rbx, rcx
  FIELD ecx, edx, 21, 31
  cmp ecx, 1
  je .psr
  cmp ecx, 12
  jae .zero
  mov eax, [rbx + ge_t.cr + rcx*4]
  jmp .store
.zero:
  xor eax, eax
  jmp .store
.psr:
  mov eax, [rbx + ge_t.cr + 4]
  and eax, ~((1 << 2) | (1 << 3) | (0x1f << 17))
  mov ecx, [rbx + ge_t.cc]
  shl ecx, 2
  or eax, ecx
  mov ecx, [rbx + ge_t.lcc]
  shl ecx, 3
  or eax, ecx
  mov ecx, [rbx + ge_t.sc]
  shl ecx, 17
  or eax, ecx
.store:
  shr edx, 16
  and edx, 31
  jz .out
  mov [rbx + ge_t.r + rdx*4], eax
.out:
  pop rbx
  ret

; void h_stc(ge, word edx): cr[s2] = R(s1); psr also sets cc / lcc / sc
h_stc:
  push rbx
  mov rbx, rcx
  FIELD ecx, edx, 11, 31
  call rread
  FIELD ecx, edx, 21, 31
  cmp ecx, 12
  jae .out
  cmp ecx, 5
  jne .not_epsr
  and eax, ~EPSR_RO                               ; epsr: type and stepping are read-only
  or eax, EPSR_ID
.not_epsr:
  mov [rbx + ge_t.cr + rcx*4], eax
  cmp ecx, 4                                      ; the FSR, with an RM other than nearest for the
  jne .not_fsr                                    ; first time: all the translations go (fe_rm)
  test eax, 0xc
  jz .not_fsr
  cmp dword [g_ge_rmchk], 0
  jne .not_fsr
  mov dword [g_ge_rmchk], 1
  mov dword [rbx + ge_t.flush], 1
.not_fsr:
  cmp ecx, 1
  jne .out
  FIELD ecx, eax, 2, 1
  mov [rbx + ge_t.cc], ecx
  FIELD ecx, eax, 3, 1
  mov [rbx + ge_t.lcc], ecx
  shr eax, 17
  and eax, 0x1f
  mov [rbx + ge_t.sc], eax
.out:
  pop rbx
  ret

; ── floating point (i860.c fp / dualop / pipelines) ───────────────────────────────────────────
; h_fp: a whole FP instruction, for what emit_fp leaves to it and as the fallback of what it
; translates.  The stages it looks at are in order (translated code sees to it: emit_fp, emit_cold),
; and it shifts them as i860.c does.  A value being computed: xmm0 = the double; a result: rax = its
; bits, edx = its kind.  ge_val operands: rcx -> struct.

; fget(rbx = ge, ecx = n, edx = double?) -> xmm0
fget:
  test edx, edx
  jz .s
  and ecx, 30
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [rbx + ge_t.snapon], 0
  je .d
  add eax, ge_t.snap_f - ge_t.f
.d:
  vmovsd xmm0, [rbx + rax]
  ret
.s:
  call fread
  jmp s2d

; s2d(eax = single bits) -> xmm0 = its value (rax clobbered).  Exponent field 255 is an ordinary
; number, 1.f x 2^128: the i860 makes no infinities or NaNs (tools/re/repipe/i860.c b2f)
s2d:
  push rdx
  mov edx, eax
  and edx, 0x7f800000
  cmp edx, 0x7f800000
  je .big
  vmovd xmm0, eax
  vcvtss2sd xmm0, xmm0, xmm0
  pop rdx
  ret
.big:
  mov edx, eax                                    ; sign | (1023 + 128) << 52 | f << 29
  shr edx, 31
  shl rdx, 63
  and eax, 0x7fffff
  shl rax, 29
  or rax, rdx
  mov rdx, 0x47f0000000000000
  or rax, rdx
  vmovq xmm0, rax
  pop rdx
  ret

; fround(rbx = ge, xmm0 = a, xmm1 = b, ecx = FR_ADD / FR_SUB / FR_MUL / FR_MOV (a itself),
; edx = 1 for a double result) -> rax = bits, edx = kind.  IEEE rounding by the FSR, as
; tools/re/repipe/i860.c arith / cvt: RM (FSR bits 3:2) is MXCSR.RC (the same encoding), FZ (bit 0)
; is MXCSR.FTZ.  A single result is rounded once: the double operation runs toward zero and an
; inexact result gets its low bit set (round to odd: exact enough for the second rounding), then
; the conversion rounds by RM.  An exact zero is redone by RM for its sign.  Preserves all but
; rax, rdx, xmm0-xmm2.
FR_ADD          equ 0
FR_SUB          equ 1
FR_MUL          equ 2
FR_MOV          equ 3
;
; The fast path (docs/re-ge.md "The FP instructions"): with RM = round to nearest (FSR bits 3:2 = 0,
; every operation ideas makes), the native operation under ge_run's MXCSR (round to nearest, no FTZ)
; gives the same bits, as long as the result is a normal number or an exact zero:
;   - a single result: both operands exactly singles of the normal range (or zero), so the
;     double product is exact and the double sum's rounding is innocuous (53 >= 2 x 24 + 2:
;     double rounding can't change a correctly rounded +, -, x); then the one conversion.  A
;     move (FR_MOV) is the conversion alone;
;   - a double result: the operation itself;
;   - a zero is exact for a sum (a cancellation) and a move, and for a product only with a zero
;     operand (a single product can't underflow in double).  The sign is IEEE's for round to
;     nearest, as the slow path's redo by RM gives.
; Anything else - another RM, an operand out of the single's normal range, a tiny result (FZ,
; the underflow wraps), an overflow (the exponent wraps) - goes to the exact path below with the
; operands as they came.  That path is slow: five MXCSR accesses, a further pass for an exact zero
; (the figures: docs/re-ge.md "Speed").
%macro FS_EXACT 0                                ; rax = a double's bits: on unless it is a
  mov rdx, rax                                    ; single of the normal range or a zero
  btr rdx, 63
  test rdx, rdx
  jz %%ok
  test eax, 0x1fffffff
  jnz .slow_s
  shr rdx, 52
  cmp edx, 1023 - 126
  jb .slow_s
  cmp edx, 1023 + 127
  ja .slow_s
%%ok:
%endmacro
fround:
  test dword [rbx + ge_t.cr + 4*4], 0xc           ; (RM: fsr bits 3:2)
  jnz .slow
  vmovapd xmm2, xmm0                              ; (a, for the slow path)
  test edx, edx
  jnz .f_double
  cmp ecx, FR_MOV
  je .f_cvt
  vmovq rax, xmm0
  FS_EXACT
  vmovq rax, xmm1
  FS_EXACT
  call .op
.f_cvt:
  vcvtsd2ss xmm0, xmm0, xmm0
  vmovd eax, xmm0
  mov edx, eax
  and edx, 0x7f800000
  jz .f_szero
  cmp edx, 0x7f800000
  je .slow_s                                      ; (an overflow)
  mov edx, GV_SINGLE
  ret
.f_szero:                                         ; a zero: exact for a sum (two singles of the
  test eax, 0x7fffffff                            ; normal range differ by 2^-149 at least, a
  jnz .slow_s                                     ; denormal: tiny, the slow path's); a product's
  cmp ecx, FR_MUL                                 ; and a move's only from a zero operand (a
  jb .f_sdone                                     ; tiny double could round to it)
  vmovq rdx, xmm2
  add rdx, rdx
  jz .f_sdone
  cmp ecx, FR_MOV
  je .slow_s
  vmovq rdx, xmm1
  add rdx, rdx
  jnz .slow_s
.f_sdone:
  mov edx, GV_SINGLE
  ret
.f_double:
  call .op
  vmovq rax, xmm0
  mov rdx, rax
  shr rdx, 52
  and edx, 0x7ff
  jz .f_dzero
  cmp edx, 0x7ff
  je .slow_d                                      ; (an overflow)
  mov edx, GV_DOUBLE
  ret
.f_dzero:
  mov rdx, rax
  add rdx, rdx
  jnz .slow_d                                     ; (tiny: FZ, the underflow)
  cmp ecx, FR_MUL
  jne .f_ddone
  vmovq rdx, xmm2
  add rdx, rdx
  jz .f_ddone
  vmovq rdx, xmm1
  add rdx, rdx
  jnz .slow_d
.f_ddone:
  mov edx, GV_DOUBLE
  ret
.slow_s:                                          ; (the operands as they came, the precision
  vmovapd xmm0, xmm2                              ; again: the checks used edx)
  xor edx, edx
  jmp .slow
.slow_d:
  vmovapd xmm0, xmm2
  mov edx, 1
.slow:
  push rcx
  push r8
  push r9
  push r10
  sub rsp, 32
  vstmxcsr [rsp]                                  ; the host's MXCSR, restored at the end
  vmovsd [rsp + 8], xmm0
  vmovsd [rsp + 16], xmm1
  mov r8d, [rsp]
  and r8d, ~0xe03f                                ; RC, FTZ and the flags cleared
  mov r9d, [rbx + ge_t.cr + 4*4]                  ; fsr
  mov r10d, r9d
  shr r9d, 2
  and r9d, 3
  shl r9d, 13                                     ; RC = RM
  and r10d, 1
  shl r10d, 15                                    ; FTZ = FZ
  test edx, edx
  jz .single
  mov eax, r8d
  or eax, r9d
  or eax, r10d
  mov [rsp + 4], eax
  vldmxcsr [rsp + 4]
  call .op
  vmovq rax, xmm0
  mov rdx, rax                                    ; an overflow (finite operands): no infinity,
  btr rdx, 63                                     ; the true mantissa with the low-order bits of
  mov r9, 0x7ff0000000000000                      ; the exponent (i860.c ieee_round; manual
  cmp rdx, r9                                     ; 9.3.2): redone scaled by 2^-1022 (or 2^-2044)
  jne .dnovf
  mov rdx, [rsp + 8]
  btr rdx, 63
  cmp rdx, r9
  jae .dnovf
  mov rdx, [rsp + 16]
  btr rdx, 63
  cmp rdx, r9
  jae .dnovf
  vmovsd xmm0, [rsp + 8]
  vmovsd xmm1, [rsp + 16]
  mov r9d, 1022
  cmp ecx, FR_MUL
  je .dmul
  vmulsd xmm0, xmm0, [d_2pm1022]                  ; (a sum: both scaled by 2^-1022, exact)
  vmulsd xmm1, xmm1, [d_2pm1022]
  call .op
  jmp .dwrap
.dmul:
  mov rdx, [rsp + 8]                              ; (a product: the larger operand scaled; both,
  btr rdx, 63                                     ;  2^-2044 in all, when that still overflows)
  mov r8, [rsp + 16]
  btr r8, 63
  cmp rdx, r8
  jb .dm2
  vmulsd xmm0, xmm0, [d_2pm1022]
  jmp .dm3
.dm2:
  vmulsd xmm1, xmm1, [d_2pm1022]
.dm3:
  call .op
  vmovq rax, xmm0
  mov rdx, rax
  btr rdx, 63
  mov r8, 0x7ff0000000000000
  cmp rdx, r8
  jne .dwrap
  vmovsd xmm0, [rsp + 8]
  vmovsd xmm1, [rsp + 16]
  vmulsd xmm0, xmm0, [d_2pm1022]
  vmulsd xmm1, xmm1, [d_2pm1022]
  call .op
  mov r9d, 2044
.dwrap:
  vmovq rax, xmm0
  mov rdx, rax
  shr rdx, 52
  and edx, 0x7ff
  add edx, r9d
  and edx, 0x7ff
  cmp edx, 0x7ff
  je .dinf                                        ; (field 2047: an infinity, as i860.c)
  shl rdx, 52
  mov r8, 0x800fffffffffffff
  and rax, r8
  or rax, rdx
  jmp .dput
.dinf:
  mov rdx, 0x8000000000000000
  and rax, rdx
  mov rdx, 0x7ff0000000000000
  or rax, rdx
  jmp .dput
.dnovf:
  cmp ecx, FR_MUL                                 ; a product that underflows without FZ:
  jne .dput                                       ; the exponent wraps, times 2^2048
  test r10d, r10d                                 ; (tools/re/repipe/i860.c arith; the sim suite)
  jnz .dput
  mov rdx, rax
  shr rdx, 52
  test edx, 0x7ff
  jnz .dput                                       ; (normal)
  mov r8, [rsp + 8]
  add r8, r8
  jz .dput                                        ; (a zero operand: a true zero)
  mov r9, [rsp + 16]
  add r9, r9
  jz .dput
  vmovsd xmm0, [rsp + 8]                          ; the smaller operand (< 2^-511) times 2^1023,
  vmovsd xmm1, [rsp + 16]                         ; then the one rounding, then exact scalings
  cmp r8, r9
  jbe .small
  vmovsd xmm2, xmm0, xmm0
  vmovsd xmm0, xmm1, xmm1
  vmovsd xmm1, xmm2, xmm2
.small:
  vmulsd xmm0, xmm0, [d_2p1023]
  vmulsd xmm0, xmm0, xmm1
  vmulsd xmm0, xmm0, [d_2p1023]
  vmulsd xmm0, xmm0, [d_four]
  vmovq rax, xmm0
.dput:
  mov edx, GV_DOUBLE
  jmp .done
.single:
  mov eax, r8d
  or eax, 3 << 13                                 ; toward zero
  mov [rsp + 4], eax
  vldmxcsr [rsp + 4]
  call .op
  cmp ecx, FR_MUL                                 ; a single product that underflows without
  jne .snw                                        ; FZ: times 2^256 (exact here; GUESS by
  test r10d, r10d                                 ; analogy with the doubles)
  jnz .snw
  vmovq rax, xmm0
  btr rax, 63
  test rax, rax
  jz .snw
  cmp rax, [d_tiny_s]
  jae .snw
  vmulsd xmm0, xmm0, [d_2p256]
.snw:
  vstmxcsr [rsp + 4]
  vmovq rax, xmm0
  test dword [rsp + 4], 0x20                      ; inexact: round to odd
  jz .exact
  or rax, 1
  vmovq xmm0, rax
  jmp .cvt
.exact:
  mov rdx, rax
  add rdx, rdx
  jnz .cvt                                        ; (not a zero)
  mov eax, r8d                                    ; an exact zero: again by RM for its sign
  or eax, r9d
  mov [rsp + 4], eax
  vldmxcsr [rsp + 4]
  vmovsd xmm0, [rsp + 8]
  vmovsd xmm1, [rsp + 16]
  call .op
.cvt:
  mov eax, r8d
  or eax, r9d
  or eax, r10d
  mov [rsp + 4], eax
  vldmxcsr [rsp + 4]
  vmovsd [rsp + 24], xmm0
  vcvtsd2ss xmm0, xmm0, xmm0
  vmovd eax, xmm0
  mov edx, eax                                    ; an overflow: the exponent wraps (as for
  and edx, 0x7fffffff                             ; doubles above): converted again scaled by
  cmp edx, 0x7f800000                             ; 2^-128 (or 2^-256), the field put back
  jne .sok
  mov rdx, [rsp + 24]
  btr rdx, 63
  mov rcx, 0x7ff0000000000000
  cmp rdx, rcx
  jae .sok                                        ; (an infinite double: stays)
  vmovsd xmm0, [rsp + 24]
  vmulsd xmm0, xmm0, [d_2pm128]
  vcvtsd2ss xmm0, xmm0, xmm0
  vmovd eax, xmm0
  mov ecx, 128
  mov edx, eax
  and edx, 0x7fffffff
  cmp edx, 0x7f800000
  jne .swrap
  vmovsd xmm0, [rsp + 24]
  vmulsd xmm0, xmm0, [d_2pm256]
  vcvtsd2ss xmm0, xmm0, xmm0
  vmovd eax, xmm0
  mov ecx, 256
.swrap:
  mov edx, eax
  shr edx, 23
  add edx, ecx
  movzx edx, dl
  shl edx, 23
  and eax, 0x807fffff
  or eax, edx
.sok:
  mov edx, GV_SINGLE
.done:
  vldmxcsr [rsp]
  add rsp, 32
  pop r10
  pop r9
  pop r8
  pop rcx
  ret
.op:                                              ; xmm0 = xmm0 op xmm1 (ecx)
  cmp ecx, FR_SUB
  jb .add
  je .sub
  cmp ecx, FR_MUL
  jne .mov
  vmulsd xmm0, xmm0, xmm1
  ret
.add:
  vaddsd xmm0, xmm0, xmm1
  ret
.sub:
  vsubsd xmm0, xmm0, xmm1
.mov:
  ret

; fread64(rbx = ge, ecx = even n) -> rax = F(n) | F(n + 1) << 32 (the snapshot while a pair runs)
fread64:
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [rbx + ge_t.snapon], 0
  je .r
  add eax, ge_t.snap_f - ge_t.f
.r:
  mov rax, [rbx + rax]
  ret

; gpush(rbx = ge, ecx = d, r8 = bits, r9d = kind): the graphics unit's one-stage pipeline,
; dest <- the previous result (tools/re/repipe/i860.c gpush)
gpush:
  mov rax, [rbx + ge_t.gpipe + ge_val.bits]
  mov edx, [rbx + ge_t.gpipe + ge_val.kind]
  mov [rbx + ge_t.gpipe + ge_val.bits], r8
  mov [rbx + ge_t.gpipe + ge_val.kind], r9d
  test ecx, ecx
  jz .out
  jmp fput
.out:
  ret

; u64 gfxop(ge rcx, u32 op edx, u64 a r8, u64 b r9): faddp (0x50), faddz (0x51), fzchkl (0x57),
; fzchks (0x5f), form (0x5a) - tools/re/repipe/i860.c, after MAME's i860 core
gfxop:
  push rbx
  push rsi
  push rdi
  mov rbx, rcx
  cmp edx, 0x5a
  je .form
  cmp edx, 0x57
  je .zl
  cmp edx, 0x5f
  je .zs
  lea rax, [r8 + r9]                              ; faddp / faddz: the 64-bit sum
  mov rsi, [rbx + ge_t.merge]
  cmp edx, 0x51
  je .faddz
  FIELD ecx, [rbx + ge_t.cr + 4], 22, 3           ; psr: PS = bits 23:22
  mov rdi, 0xff00ff00ff00ff00                     ; PS 0: 8-bit pixels
  mov edx, 8
  cmp ecx, 1
  jne .ps_not1
  mov rdi, 0xfc00fc00fc00fc00                     ; PS 1: 16-bit
  mov edx, 6
.ps_not1:
  cmp ecx, 2
  jb .merge
  mov rdi, 0xff000000ff000000                     ; PS 2 (and 3): 32-bit
  mov edx, 8
.merge:
  mov ecx, edx
  shr rsi, cl
  andn rsi, rdi, rsi                              ; (merge >> sh) & ~m
  mov rcx, rax
  and rcx, rdi
  or rsi, rcx                                     ; | (sum & m)
  mov [rbx + ge_t.merge], rsi
  jmp .out
.faddz:
  mov rdi, 0xffff0000ffff0000
  shr rsi, 16
  andn rsi, rdi, rsi
  mov rcx, rax
  and rcx, rdi
  or rsi, rcx
  mov [rbx + ge_t.merge], rsi
  jmp .out
.form:
  mov rax, r8
  or rax, [rbx + ge_t.merge]
  mov qword [rbx + ge_t.merge], 0
  jmp .out
.zs:                                              ; 4 x 16-bit: PM >>= 4, pixel i -> PM bit 4 + i
  movzx esi, byte [rbx + ge_t.cr + 4 + 3]
  shr esi, 4
  xor eax, eax
  xor ecx, ecx                                    ; i * 16
.zs_px:
  mov rdx, r8
  shr rdx, cl
  movzx edx, dx                                   ; z1
  mov rdi, r9
  shr rdi, cl
  movzx edi, di                                   ; z2
  push rcx
  shr ecx, 4
  add ecx, 4                                      ; the PM bit
  cmp edi, edx
  ja .zs_old
  bts esi, ecx
  mov edx, edi
  jmp .zs_put
.zs_old:
  btr esi, ecx
.zs_put:
  pop rcx
  shl rdx, cl
  or rax, rdx
  add ecx, 16
  cmp ecx, 64
  jb .zs_px
  jmp .z_done
.zl:                                              ; 2 x 32-bit: PM >>= 2, pixel i -> PM bit 6 + i
  movzx esi, byte [rbx + ge_t.cr + 4 + 3]
  shr esi, 2
  mov edx, r8d                                    ; pixel 0
  mov edi, r9d
  cmp edi, edx
  ja .zl0_old
  bts esi, 6
  mov eax, edi
  jmp .zl1
.zl0_old:
  btr esi, 6
  mov eax, edx
.zl1:
  mov rdx, r8                                     ; pixel 1
  shr rdx, 32
  mov rdi, r9
  shr rdi, 32
  cmp edi, edx
  ja .zl1_old
  bts esi, 7
  shl rdi, 32
  or rax, rdi
  jmp .z_done
.zl1_old:
  btr esi, 7
  shl rdx, 32
  or rax, rdx
.z_done:
  mov [rbx + ge_t.cr + 4 + 3], sil                ; PM
  mov qword [rbx + ge_t.merge], 0
.out:
  pop rdi
  pop rsi
  pop rbx
  ret

; void h_pst(ge, u32 addr edx, u32 d r8d): pst.d - the pixels of F(d):F(d+1) that PM selects (bit
; 0 = the lowest address), by PS (8 / 16 / 32 bits); PM shifts right by the pixel count first
; (tools/re/repipe/i860.c pstd).  The stores go through h_st.
h_pst:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, rcx
  mov r12d, edx
  and r12d, ~7                                    ; the address
  mov ecx, r8d
  and ecx, 30
  call fread64
  mov r13, rax                                    ; the 64 bits
  movzx esi, byte [rbx + ge_t.cr + 4 + 3]         ; PM
  FIELD ecx, [rbx + ge_t.cr + 4], 22, 3           ; PS
  mov edi, 8                                      ; pixels
  mov r14d, 1                                     ; bytes each
  cmp ecx, 1
  jne .ps2
  mov edi, 4
  mov r14d, 2
.ps2:
  cmp ecx, 2
  jne .ps_ok
  mov edi, 2
  mov r14d, 4
.ps_ok:
  mov eax, esi
  mov ecx, edi
  shr eax, cl
  mov [rbx + ge_t.cr + 4 + 3], al                 ; PM >>= pixels
  xor ecx, ecx                                    ; pixel i
.px:
  bt esi, ecx
  jnc .next
  mov [rsp + 32], ecx                             ; (pixel i, across the call)
  mov eax, ecx
  imul eax, r14d                                  ; the byte offset
  lea edx, [r12 + rax]                            ; the address
  lea ecx, [rax*8]                                ; the pixel's shift
  mov r8, r13
  shr r8, cl                                      ; the pixel (h_st stores its low bytes)
  mov rcx, rbx
  mov r9d, r14d
  call h_st
  mov ecx, [rsp + 32]
.next:
  inc ecx
  cmp ecx, edi
  jb .px
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; mk(xmm0 = x, ecx = double?) -> rax = bits, edx = kind  (single: rounded to single, by the MXCSR)
mk:
  test ecx, ecx
  jz .s
  vmovq rax, xmm0
  mov edx, GV_DOUBLE
  ret
.s:
  vcvtsd2ss xmm1, xmm0, xmm0
  vmovd eax, xmm1
  mov edx, GV_SINGLE
  ret

; fput(rbx = ge, ecx = n, rax = bits, edx = kind)
fput:
  and ecx, 31
  test edx, 1
  jz .w32
  and ecx, 30
  cmp ecx, 2
  jb .out
  mov [rbx + ge_t.f + rcx*4], rax
  ret
.w32:
  cmp ecx, 2
  jb .out
  mov [rbx + ge_t.f + rcx*4], eax
.out:
  ret

; rekind(rcx = ge_val *, edx = 1 for a double use): a single used as a double, or a double as a
; single, keeps its bits (T / KR / KI hold singles unconverted, manual 8.4).  Clobbers rax, r8-r10.
rekind:
  mov eax, [rcx + ge_val.kind]
  cmp eax, GV_SINGLE
  je .s
  cmp eax, GV_DOUBLE
  jne .ret
  test edx, edx
  jnz .ret
  mov rax, [rcx + ge_val.bits]                    ; double -> single: s | e[7:0] << 23 | f >> 29
  mov r8, rax
  shr r8, 63
  shl r8d, 31
  mov r9, rax
  shr r9, 52
  movzx r9d, r9b
  shl r9d, 23
  mov r10, rax
  shr r10, 29
  and r10d, 0x7fffff
  or r8d, r9d
  or r8d, r10d
  mov [rcx + ge_val.bits], r8
  mov dword [rcx + ge_val.kind], GV_SINGLE
  ret
.s:
  test edx, edx
  jz .ret
  mov eax, [rcx + ge_val.bits]                    ; single -> double: s << 63 | e << 52 | f << 29
  mov r8d, eax
  shr r8d, 31
  shl r8, 63
  FIELD r9d, eax, 23, 0xff
  shl r9, 52
  mov r10d, eax
  and r10d, 0x7fffff
  shl r10, 29
  or r8, r9
  or r8, r10
  mov [rcx + ge_val.bits], r8
  mov dword [rcx + ge_val.kind], GV_DOUBLE
.ret:
  ret

; gx(rcx = ge_val *) -> xmm0 = its value as an operand (raw kinds read 0.0)
gx:
  mov eax, [rcx + ge_val.kind]
  cmp eax, GV_DOUBLE
  je .d
  cmp eax, GV_SINGLE
  je .s
  vxorpd xmm0, xmm0, xmm0
  ret
.d:
  vmovsd xmm0, [rcx + ge_val.bits]
  ret
.s:
  mov eax, [rcx + ge_val.bits]
  jmp s2d

; apush(rbx, r8 = bits, r9d = kind, ecx = d): out = apipe[2]; shift; apipe[0] = new; fput(d, out)
apush:
  push rsi
  mov rsi, [rbx + ge_t.apipe + 2 * ge_val_size]
  mov r10d, [rbx + ge_t.apipe + 2 * ge_val_size + ge_val.kind]
  vmovdqu xmm0, [rbx + ge_t.apipe + ge_val_size]
  vmovdqu [rbx + ge_t.apipe + 2 * ge_val_size], xmm0
  vmovdqu xmm0, [rbx + ge_t.apipe]
  vmovdqu [rbx + ge_t.apipe + ge_val_size], xmm0
  mov [rbx + ge_t.apipe], r8
  mov [rbx + ge_t.apipe + ge_val.kind], r9d
  test ecx, ecx
  jz .out
  mov rax, rsi
  mov edx, r10d
  call fput
.out:
  pop rsi
  ret

; mshift(rbx, edx = stages 2 or 3): the multiplier's stages move on, stage 1 then the caller's
; to fill: single precision 1 -> 2 -> 3, double precision 1 -> 3 with stage 2 a double 0
; (tools/re/repipe/i860.c mshift: the sim suite's .ss after .dd).  Preserves all but xmm0.
mshift:
  cmp edx, 2
  je .two
  vmovdqu xmm0, [rbx + ge_t.mpipe + ge_val_size]
  vmovdqu [rbx + ge_t.mpipe + 2 * ge_val_size], xmm0
  vmovdqu xmm0, [rbx + ge_t.mpipe]
  vmovdqu [rbx + ge_t.mpipe + ge_val_size], xmm0
  ret
.two:
  vmovdqu xmm0, [rbx + ge_t.mpipe]
  vmovdqu [rbx + ge_t.mpipe + 2 * ge_val_size], xmm0
  vpxor xmm0, xmm0, xmm0
  vmovdqu [rbx + ge_t.mpipe + ge_val_size], xmm0
  mov dword [rbx + ge_t.mpipe + ge_val_size + ge_val.kind], GV_DOUBLE
  ret

; mpush(rbx, r8 = bits, r9d = kind, ecx = d, edx = stages 2 or 3): the result leaving is always
; the last stage (mshift)
mpush:
  push rsi
  push rdi
  mov rsi, [rbx + ge_t.mpipe + 2 * ge_val_size]
  mov edi, [rbx + ge_t.mpipe + 2 * ge_val_size + ge_val.kind]
  call mshift
  mov [rbx + ge_t.mpipe], r8
  mov [rbx + ge_t.mpipe + ge_val.kind], r9d
  test ecx, ecx
  jz .out
  mov rax, rsi
  mov edx, edi
  call fput
.out:
  pop rdi
  pop rsi
  ret

; prewrite(rbx = ge, esi = an FP word): a pipelined op stores the result leaving its pipeline
; before it reads its sources (tools/re/repipe/i860.c fp, GUESS from ge.u's sine range reduction); in a
; pair the snapshot gets it too, so the op's own sources see it.  The op itself stores the same
; value again later.
prewrite:
  FIELD ecx, esi, 16, 31                          ; d
  cmp ecx, 2
  jb .no
  mov eax, esi
  and eax, 0x7f
  lea r8, [rbx + ge_t.apipe + 2 * ge_val_size]
  lea r9, [rbx + ge_t.mpipe + 2 * ge_val_size]
  cmp eax, 0x20
  jae .single_op
  test esi, 1 << 10                               ; a dual op: P ? adder : multiplier
  cmovz r8, r9
  jmp .have
.single_op:
  test esi, 1 << 10
  jz .no                                          ; (not pipelined)
  cmp eax, 0x20
  je .mul
  cmp eax, 0x24
  je .mul
  cmp eax, 0x30
  jb .no
  cmp eax, 0x35
  jbe .have                                       ; 0x30-0x35: the adder
  cmp eax, 0x3a
  je .have
  lea r8, [rbx + ge_t.gpipe]
  cmp eax, 0x49
  je .have
  cmp eax, 0x4d
  je .have
  cmp eax, 0x50
  je .have
  cmp eax, 0x51
  je .have
  cmp eax, 0x57
  je .have
  cmp eax, 0x5f
  je .have
  cmp eax, 0x5a
  je .have
  jmp .no
.mul:
  mov r8, r9
.have:
  mov rax, [r8 + ge_val.bits]
  mov edx, [r8 + ge_val.kind]
  push rcx
  push rdx
  call fput
  pop rdx
  pop rcx
  cmp dword [rbx + ge_t.snapon], 0
  je .no
  test edx, 1
  jz .snap1
  and ecx, 30
  mov rax, [rbx + ge_t.f + rcx*4]
  mov [rbx + ge_t.snap_f + rcx*4], rax
  ret
.snap1:
  mov eax, [rbx + ge_t.f + rcx*4]
  mov [rbx + ge_t.snap_f + rcx*4], eax
.no:
  ret

; void h_fp(ge, word edx, pc r8d)
h_fp:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 56
  mov rbx, rcx
  mov esi, edx                                    ; the word
  mov r14d, r8d
  call prewrite
  mov eax, esi
  and eax, 0x7f
  mov r12d, eax                                   ; o
  cmp eax, 0x20
  jb .dual
  ; x1 = fget(s1, S), x2 = fget(s2, S) into [rsp + 32], [rsp + 40]
  FIELD ecx, esi, 11, 31
  FIELD edx, esi, 8, 1
  call fget
  vmovsd [rsp + 32], xmm0
  FIELD ecx, esi, 21, 31
  FIELD edx, esi, 8, 1
  call fget
  vmovsd [rsp + 40], xmm0
  FIELD r13d, esi, 7, 1                           ; Rr
  mov eax, r12d
  cmp eax, 0x20
  je .fmul
  cmp eax, 0x24
  je .fmul
  cmp eax, 0x21
  je .fmlow
  cmp eax, 0x22
  je .frcp
  cmp eax, 0x23
  je .frsqr
  cmp eax, 0x30
  je .fadd
  cmp eax, 0x31
  je .fsub
  cmp eax, 0x33
  je .famov
  cmp eax, 0x32
  je .fix
  cmp eax, 0x3a
  je .ftrunc
  cmp eax, 0x34
  je .fcmp
  cmp eax, 0x35
  je .fcmp
  cmp eax, 0x40
  je .fxfr
  cmp eax, 0x49
  je .fiadd
  cmp eax, 0x4d
  je .fiadd
  cmp eax, 0x50
  je .gfx
  cmp eax, 0x51
  je .gfx
  cmp eax, 0x57
  je .gfx
  cmp eax, 0x5f
  je .gfx
  cmp eax, 0x5a
  je .gfx
  jmp .halt

.fmul:
  vmovsd xmm0, [rsp + 32]
  vmovsd xmm1, [rsp + 40]
  mov ecx, FR_MUL
  mov edx, r13d
  call fround
  test esi, 1 << 10                               ; P
  jz .mscalar
  mov r8, rax
  mov r9d, edx
  mov edx, 3                                      ; stages by the SOURCE precision (manual
  cmp r12d, 0x24                                  ; 8.1.3; i860.c)
  je .mstages
  test esi, 1 << 8
  jz .mstages
  mov edx, 2
.mstages:
  FIELD ecx, esi, 16, 31
  call mpush
  jmp .out
.mscalar:                                         ; a scalar product stays in the last stage
  mov [rbx + ge_t.mpipe + 2 * ge_val_size], rax   ; (the sim suite's 0x8f)
  mov [rbx + ge_t.mpipe + 2 * ge_val_size + ge_val.kind], edx
.put:                                             ; rax = bits, edx = kind -> F(d)
  FIELD ecx, esi, 16, 31
  call fput
  jmp .out

.fmlow:                                           ; low 53 bits of the 53-bit product, bit 53 = its top
  FIELD ecx, esi, 11, 30
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [rbx + ge_t.snapon], 0
  je .ml1
  add eax, ge_t.snap_f - ge_t.f
.ml1:
  mov r8, [rbx + rax]
  FIELD ecx, esi, 21, 30
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [rbx + ge_t.snapon], 0
  je .ml2
  add eax, ge_t.snap_f - ge_t.f
.ml2:
  mov rax, [rbx + rax]
  mov r9, (1 << 53) - 1
  and rax, r9
  and r8, r9
  mul r8                                          ; rdx:rax = the 106-bit product
  and rax, r9
  bt rdx, 41                                      ; product bit 105
  jnc .ml3
  bts rax, 53
.ml3:
  mov edx, GV_RAW64
  jmp .mlast

.frcp:
  vmovsd xmm1, [rsp + 40]
  vxorpd xmm2, xmm2, xmm2
  vucomisd xmm1, xmm2
  jne .rcp_div
  jp .rcp_div
  vmovsd xmm0, [d_2p127]                          ; 0: the table's answer for exponent field 0,
  test r13d, r13d                                 ; 1 / 2^-127 or 1 / 2^-1023 (i860.c)
  jz .rcp_sign
  vmovsd xmm0, [d_2p1023]
.rcp_sign:
  vmovq rax, xmm1                                 ; (the zero's sign)
  shr rax, 63
  shl rax, 63
  vmovq xmm2, rax
  vorpd xmm0, xmm0, xmm2
  jmp .mk_put
.rcp_div:
  vmovsd xmm0, [d_one]
  vdivsd xmm0, xmm0, xmm1
  jmp .mk_put
.frsqr:
  vmovsd xmm1, [rsp + 40]
  vxorpd xmm2, xmm2, xmm2
  vucomisd xmm1, xmm2
  jp .rsq_nan
  jne .rsq_abs
  vmovsd xmm1, [d_2pm127]                         ; 0: as exponent field 0 (i860.c), 2^-127
  test r13d, r13d                                 ; or 2^-1023
  jz .rsq_pos
  vmovsd xmm1, [d_2pm1023]
  jmp .rsq_pos
.rsq_nan:
  vmovsd xmm0, [d_nan]
  jmp .mk_put
.rsq_abs:
  vandpd xmm1, xmm1, [d_absmask]                  ; (a negative: its magnitude)
.rsq_pos:
  vsqrtsd xmm1, xmm1, xmm1
  vmovsd xmm0, [d_one]
  vdivsd xmm0, xmm0, xmm1
.mk_put:
  mov ecx, r13d
  call mk
.mlast:                                           ; a scalar multiplier operation passes through
  mov [rbx + ge_t.mpipe + 2 * ge_val_size + ge_val.bits], rax     ; every stage: its result is the
  mov [rbx + ge_t.mpipe + 2 * ge_val_size + ge_val.kind], edx     ; last stage's (manual 8.1.4)
  jmp .put

.fadd:
  mov ecx, FR_ADD
  jmp .adder
.fsub:
  mov ecx, FR_SUB
  jmp .adder
.famov:
  mov ecx, FR_MOV
.adder:
  vmovsd xmm0, [rsp + 32]
  vmovsd xmm1, [rsp + 40]
  mov edx, r13d
  call fround
.adder_v:                                         ; rax/edx = v: pipelined -> apush, else F(d)
  test esi, 1 << 10
  jnz .apiped
  mov [rbx + ge_t.apipe + 2 * ge_val_size], rax   ; (scalar: the result stays in the last stage)
  mov [rbx + ge_t.apipe + 2 * ge_val_size + ge_val.kind], edx
  jmp .put
.apiped:
  mov r8, rax
  mov r9d, edx
  FIELD ecx, esi, 16, 31
  call apush
  jmp .out
.fix:                                             ; by the FSR's rounding mode
  vstmxcsr [rsp + 48]
  mov eax, [rsp + 48]
  and eax, ~0x6000
  FIELD ecx, [rbx + ge_t.cr + 4*4], 2, 3
  shl ecx, 13
  or eax, ecx
  mov [rsp + 52], eax
  vldmxcsr [rsp + 52]
  vcvtsd2si rax, [rsp + 32]
  vldmxcsr [rsp + 48]
  jmp .fixr
.ftrunc:
  vcvttsd2si rax, [rsp + 32]
.fixr:
  mov edx, GV_RAW64
  test r13d, r13d
  jnz .adder_v
  mov eax, eax
  mov edx, GV_RAW32
  jmp .adder_v
.fcmp:
  vmovsd xmm0, [rsp + 32]                         ; a
  vmovsd xmm1, [rsp + 40]                         ; b
  xor eax, eax
  cmp r12d, 0x35
  je .feq
  test r13d, r13d
  jnz .fle
  vucomisd xmm0, xmm1                             ; a > b (false if unordered)
  seta al
  jmp .fcc
.fle:                                            ; pfle: CC CLEARED when a <= b, else set
  vucomisd xmm1, xmm0                             ; (MAME i860dec.hxx insn_fcmp; ge.u's clip
  setae al                                        ; tests need it: "pfle min, v; bnc inside")
  xor al, 1                                       ; (unordered: set)
  jmp .fcc
.feq:
  vucomisd xmm0, xmm1
  sete al
  setnp cl
  and al, cl
.fcc:
  mov [rbx + ge_t.cc], eax
  test esi, 1 << 10
  jz .out
  xor r8d, r8d                                    ; pipelined: ZERO_S goes in
  xor r9d, r9d
  FIELD ecx, esi, 16, 31
  call apush
  jmp .out
.fxfr:
  FIELD ecx, esi, 11, 31
  call fread
  mov [rbx + ge_t.gpipe + ge_val.bits], rax       ; (the graphics unit's: its stage is lost,
  mov dword [rbx + ge_t.gpipe + ge_val.kind], GV_RAW32    ; manual 8.5.3; i860.c)
  FIELD ecx, esi, 16, 31
  jz .out
  mov [rbx + ge_t.r + rcx*4], eax
  jmp .out
.fiadd:                                           ; 64-bit if S or Rr, else 32-bit; raw
  FIELD eax, esi, 7, 3                            ; S:R
  jz .fi32
  FIELD ecx, esi, 11, 30
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [rbx + ge_t.snapon], 0
  je .fi1
  add eax, ge_t.snap_f - ge_t.f
.fi1:
  mov r8, [rbx + rax]
  FIELD ecx, esi, 21, 30
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [rbx + ge_t.snapon], 0
  je .fi2
  add eax, ge_t.snap_f - ge_t.f
.fi2:
  mov rax, [rbx + rax]
  cmp r12d, 0x49
  jne .fisub64
  add rax, r8
  jmp .fi64
.fisub64:
  sub r8, rax
  mov rax, r8
.fi64:
  mov edx, GV_RAW64
  jmp .gput
.fi32:
  FIELD ecx, esi, 11, 31
  call fread
  mov r8d, eax
  FIELD ecx, esi, 21, 31
  call fread
  cmp r12d, 0x49
  jne .fisub32
  add eax, r8d
  jmp .fi32o
.fisub32:
  sub r8d, eax
  mov eax, r8d
.fi32o:
  mov edx, GV_RAW32
.gput:                                            ; graphics unit: pipelined -> gpush, else F(d)
  test esi, 1 << 10
  jnz .gpiped
  mov [rbx + ge_t.gpipe + ge_val.bits], rax       ; (scalar: the result is the stage's, 8.1.4)
  mov [rbx + ge_t.gpipe + ge_val.kind], edx
  jmp .put
.gpiped:
  mov r8, rax
  mov r9d, edx
  FIELD ecx, esi, 16, 31
  call gpush
  jmp .out

.gfx:                                             ; faddp faddz fzchkl fzchks form (64-bit raw)
  FIELD ecx, esi, 11, 30
  call fread64
  mov r8, rax                                     ; a = F(s1) pair
  FIELD ecx, esi, 21, 30
  call fread64
  mov r9, rax                                     ; b = F(s2) pair
  mov rcx, rbx
  mov edx, r12d
  call gfxop
  mov edx, GV_RAW64
  jmp .gput

.dual:
  mov rcx, rbx
  mov edx, esi
  call dualop
  test eax, eax
  jnz .halt
  jmp .out
.halt:
  mov rcx, rbx
  mov edx, esi
  mov r8d, r14d
  call h_halt
.out:
  add rsp, 56
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 dualop(ge rcx, word edx): pfam / pfsm (P = 1, dest <- adder) and pfmam / pfmsm (P = 0,
; dest <- multiplier); 0 = done, 1 = a DPC the table doesn't have
; Sources: 0 K, 1 s1, 2 s2, 3 T, 4 A, 5 M (dpc_table)
dualop:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 160
  mov rbx, rcx
  mov esi, edx
  mov eax, esi
  and eax, 0xf                                    ; dpc
  mov ecx, eax
  xor r12d, r12d                                  ; kk: 0 = KR, 1 = KI
  cmp eax, 4
  jb .base
  cmp eax, 7
  jbe .ki
  cmp eax, 0xc
  je .ki
  cmp eax, 0xe
  je .ki
  jmp .base
.ki:
  mov r12d, 1
  and ecx, ~4
.base:
  lea rdx, [dpc_table]
  lea rdi, [rdx + rcx*8]                          ; 6 bytes used per entry
  cmp byte [rdi], 0xff
  je .bad
  ; nM = 3 if !S else 2 (the multiplier's depth: its source precision, manual 8.1.3)
  FIELD r13d, esi, 7, 1                           ; Rr
  FIELD r14d, esi, 8, 1
  neg r14d
  add r14d, 3                                     ; nM
  ; the source values into a table of ge_vals at [rsp + 32 + 16 i], i = 0 K, 1 s1, 2 s2, 3 T, 4 A, 5 M
  ; s1, s2: fget with S, kind = S
  FIELD ecx, esi, 11, 31
  FIELD edx, esi, 8, 1
  call fget
  vmovsd [rsp + 32 + 16], xmm0
  FIELD eax, esi, 8, 1
  mov [rsp + 32 + 16 + 8], eax
  FIELD ecx, esi, 21, 31
  FIELD edx, esi, 8, 1
  call fget
  vmovsd [rsp + 32 + 32], xmm0
  FIELD eax, esi, 8, 1
  mov [rsp + 32 + 32 + 8], eax
  ; (an S = 0 operand was converted to double by fget; keep it as a double value of kind
  ;  "single": gx below must not re-read it as float bits, so store kind DOUBLE for the value)
  mov dword [rsp + 32 + 16 + 8], GV_DOUBLE
  mov dword [rsp + 32 + 32 + 8], GV_DOUBLE
  ; T
  vmovdqu xmm0, [rbx + ge_t.t]
  vmovdqu [rsp + 32 + 48], xmm0
  ; Mout = the last stage (both precisions: mshift)
  vmovdqu xmm0, [rbx + ge_t.mpipe + 2 * ge_val_size]
  vmovdqu [rsp + 32 + 80], xmm0                   ; M
  ; A: P ? apipe[2] : Mout
  vmovdqu xmm1, [rbx + ge_t.apipe + 2 * ge_val_size]
  vmovdqu [rsp + 144], xmm1                       ; Aout (kept for the destination)
  test esi, 1 << 10
  jnz .a_is_a
  vmovdqu xmm1, xmm0
.a_is_a:
  vmovdqu [rsp + 32 + 64], xmm1                   ; A
  ; K (the old value: the K load below comes after it)
  lea rcx, [rbx + ge_t.kr]
  test r12d, r12d
  jz .k_r2
  lea rcx, [rbx + ge_t.ki]
.k_r2:
  vmovdqu xmm0, [rcx]
  vmovdqu [rsp + 32], xmm0                        ; K
  lea rcx, [rsp + 32]                             ; T / KR / KI keep a single's bits unconverted
  FIELD edx, esi, 8, 1                            ; (manual 8.4): K at the multiplier's source
                                                  ; precision, T at the result precision, a
                                                  ; value of the other kind read by its bits
  call rekind                                     ; (i860.c rekind)
  lea rcx, [rsp + 32 + 48]
  mov edx, r13d
  call rekind
  ; K load: KR / KI = s1 (as a value: kind S), after the copy above: this instruction's multiply
  ; uses K's old value (i860.c dualop; the manual's graphics transform, example 12-22 step 14)
  cmp byte [rdi + 5], 0
  je .no_kload
  FIELD ecx, esi, 11, 31
  FIELD edx, esi, 8, 1
  ; store s1 as its own precision: re-fetch the raw bits
  test edx, edx
  jz .k_single
  and ecx, 30
  lea eax, [rcx*4 + ge_t.f]
  cmp dword [rbx + ge_t.snapon], 0
  je .k_d
  add eax, ge_t.snap_f - ge_t.f
.k_d:
  mov rax, [rbx + rax]
  mov edx, GV_DOUBLE
  jmp .k_store
.k_single:
  call fread
  mov edx, GV_SINGLE
.k_store:
  lea rcx, [rbx + ge_t.kr]
  test r12d, r12d
  jz .k_r
  lea rcx, [rbx + ge_t.ki]
.k_r:
  mov [rcx + ge_val.bits], rax
  mov [rcx + ge_val.kind], edx
.no_kload:
  ; mres = mk(src[mop1] * src[mop2], Rr)
  movzx eax, byte [rdi]
  shl eax, 4
  lea rcx, [rsp + 32 + rax]
  call gx
  vmovsd [rsp + 128], xmm0
  movzx eax, byte [rdi + 1]
  shl eax, 4
  lea rcx, [rsp + 32 + rax]
  call gx
  vmovapd xmm1, xmm0                              ; mop2
  vmovsd xmm0, [rsp + 128]                        ; mop1 (first: its NaN wins, as i860.c arith)
  mov ecx, FR_MUL
  mov edx, r13d
  call fround
  mov r15, rax                                    ; mres bits
  mov [rsp + 136], edx                            ; mres kind
  ; the adder reads s1 / s2 at the result precision (i860.c dualop: ge.u's triangle setup
  ; adds each edge's x term, a double from pfmul.sd, with r2p1.sd)
  FIELD ecx, esi, 11, 31
  mov edx, r13d
  call fget
  vmovsd [rsp + 32 + 16], xmm0
  FIELD ecx, esi, 21, 31
  mov edx, r13d
  call fget
  vmovsd [rsp + 32 + 32], xmm0
  ; ares = mk(src[aop1] +- src[aop2], Rr)
  movzx eax, byte [rdi + 2]
  shl eax, 4
  lea rcx, [rsp + 32 + rax]
  call gx
  vmovsd [rsp + 128], xmm0
  movzx eax, byte [rdi + 3]
  shl eax, 4
  lea rcx, [rsp + 32 + rax]
  call gx
  vmovapd xmm1, xmm0                              ; aop2
  vmovsd xmm0, [rsp + 128]                        ; aop1
  mov ecx, FR_ADD
  test esi, 0x10                                  ; pfsm / pfmsm: subtract
  jz .ares
  mov ecx, FR_SUB
.ares:
  mov edx, r13d
  call fround
  ; T load: T = Mout
  cmp byte [rdi + 4], 0
  je .no_t
  vmovdqu xmm0, [rsp + 32 + 80]
  vmovdqu [rbx + ge_t.t], xmm0
.no_t:
  ; apipe = [ares, a0, a1]
  vmovdqu xmm0, [rbx + ge_t.apipe + ge_val_size]
  vmovdqu [rbx + ge_t.apipe + 2 * ge_val_size], xmm0
  vmovdqu xmm0, [rbx + ge_t.apipe]
  vmovdqu [rbx + ge_t.apipe + ge_val_size], xmm0
  mov [rbx + ge_t.apipe + ge_val.bits], rax
  mov [rbx + ge_t.apipe + ge_val.kind], edx
  ; mpipe = [mres, m1, m2] (nM = 3) or [mres, 0.0 double, m1] (nM = 2)
  mov edx, r14d
  call mshift
  mov [rbx + ge_t.mpipe + ge_val.bits], r15
  mov eax, [rsp + 136]
  mov [rbx + ge_t.mpipe + ge_val.kind], eax
  ; if d: fput(d, P ? Aout : Mout)
  FIELD ecx, esi, 16, 31
  jz .done
  mov rax, [rsp + 144]                            ; Aout
  mov edx, [rsp + 144 + 8]
  test esi, 1 << 10
  jnz .dest
  mov rax, [rsp + 32 + 80]                        ; Mout
  mov edx, [rsp + 32 + 80 + 8]
.dest:
  call fput
.done:
  xor eax, eax
  jmp .out
.bad:
  mov eax, 1
.out:
  add rsp, 160
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void h_pfld(ge, word edx, pc r8d): pfld.l/.d/.q through the 3-stage load pipeline
h_pfld:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov rbx, rcx
  mov esi, edx
  ; address: R(s2) + (imm, masked) or R(s1)
  FIELD ecx, esi, 21, 31
  call rread
  mov edi, eax
  test esi, 1 << 26                               ; op 0x19: immediate
  jz .reg
  movzx eax, si
  mov ecx, 0xfff8
  test esi, 2
  jz .m
  mov ecx, 0xfffc
.m:
  and eax, ecx
  movsx eax, ax
  add edi, eax
  jmp .addr
.reg:
  FIELD ecx, esi, 11, 31
  call rread
  add edi, eax
.addr:
  ; words
  mov r12d, 1
  test esi, 2
  jnz .w
  mov r12d, 2
  test esi, 4
  jz .w
  mov r12d, 4
.w:
  ; load the new words into [rsp + 32 .. 47]
  xor r13d, r13d
.ld:
  mov rcx, rbx
  lea edx, [rdi + r13*4]
  mov r8d, 4
  call h_ld
  cmp dword [rbx + ge_t.status], 0
  jne .out                                        ; it blocked (the Command): nothing changes, the
  mov [rsp + 32 + r13*4], eax                     ; pfld runs again whole when a packet comes
  inc r13d
  cmp r13d, r12d
  jb .ld
  test esi, 1                                     ; autoincrement (after the loads)
  jz .noinc
  FIELD ecx, esi, 21, 31
  jz .noinc
  mov [rbx + ge_t.r + rcx*4], edi
.noinc:
  ; out = lpipe[2]; lpipe = [new, l0, l1]
  vmovdqu xmm0, [rbx + ge_t.lpipe + 2 * ge_lval_size]
  vmovdqu [rsp + 16], xmm0                        ; (out words, in the shadow area's top)
  mov eax, [rbx + ge_t.lpipe + 2 * ge_lval_size + ge_lval.n]
  mov [rsp + 12], eax
  vmovdqu xmm0, [rbx + ge_t.lpipe + ge_lval_size]
  vmovdqu [rbx + ge_t.lpipe + 2 * ge_lval_size], xmm0
  mov eax, [rbx + ge_t.lpipe + ge_lval_size + ge_lval.n]
  mov [rbx + ge_t.lpipe + 2 * ge_lval_size + ge_lval.n], eax
  vmovdqu xmm0, [rbx + ge_t.lpipe]
  vmovdqu [rbx + ge_t.lpipe + ge_lval_size], xmm0
  mov eax, [rbx + ge_t.lpipe + ge_lval.n]
  mov [rbx + ge_t.lpipe + ge_lval_size + ge_lval.n], eax
  vmovdqu xmm0, [rsp + 32]
  vmovdqu [rbx + ge_t.lpipe], xmm0
  mov [rbx + ge_t.lpipe + ge_lval.n], r12d
  ; write the words that came out
  mov r8d, [rsp + 12]
  test r8d, r8d
  jz .out
  FIELD ecx, esi, 16, 31
  xor r9d, r9d
.wr:
  lea eax, [rcx + r9]
  and eax, 31
  cmp eax, 1
  jbe .wskip
  mov edx, [rsp + 16 + r9*4]
  mov [rbx + ge_t.f + rax*4], edx
.wskip:
  inc r9d
  cmp r9d, r8d
  jb .wr
.out:
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

section .rdata
align 8
d_one:      dq 1.0
d_nan:      dq 0x7ff8000000000000
d_2p1023:   dq 0x7fe0000000000000                 ; 2^1023 - an underflowing product without FZ:
d_four:     dq 4.0                                ;          times 2^2048 (fround)
d_2p256:    dq 0x4ff0000000000000                 ; 2^256: the same for a single
d_tiny_s:   dq 0x3810000000000000                 ; 2^-126, the smallest normal single
d_2pm128:   dq 0x37f0000000000000                 ; 2^-128 / 2^-256 / 2^-1022: an overflowing
d_2pm256:   dq 0x2ff0000000000000                 ;   result scaled into range (fround)
d_2pm1022:  dq 0x0010000000000000
d_2p127:    dq 0x47e0000000000000                 ; frcp / frsqr of zero (exponent field 0)
d_2pm127:   dq 0x3800000000000000
d_2pm1023:  dq 0x0008000000000000
d_absmask:  dq 0x7fffffffffffffff
; DPC table, 8 bytes per base: mop1, mop2, aop1, aop2, T load, K load (0xff = not a base)
; sources: 0 K, 1 s1, 2 s2, 3 T, 4 A, 5 M   (tools/re/repipe/i860.c DPC, validated on the divide)
dpc_table:
  db 0, 2, 1, 5, 0, 0, 0, 0                       ; 0 r2p1
  db 0, 2, 3, 5, 0, 1, 0, 0                       ; 1 r2pt
  db 0, 2, 1, 4, 1, 0, 0, 0                       ; 2 r2ap1
  db 0, 2, 3, 4, 1, 1, 0, 0                       ; 3 r2apt
  db 0xff, 0, 0, 0, 0, 0, 0, 0                    ; 4-7: KI forms of 0-3
  db 0xff, 0, 0, 0, 0, 0, 0, 0
  db 0xff, 0, 0, 0, 0, 0, 0, 0
  db 0xff, 0, 0, 0, 0, 0, 0, 0
  db 0, 4, 1, 2, 1, 0, 0, 0                       ; 8 rat1p2
  db 1, 2, 4, 5, 0, 0, 0, 0                       ; 9 m12apm
  db 0, 4, 1, 2, 0, 0, 0, 0                       ; a ra1p2
  db 1, 2, 3, 4, 1, 0, 0, 0                       ; b m12ttpa
  db 0xff, 0, 0, 0, 0, 0, 0, 0                    ; c: KI form of 8
  db 1, 2, 3, 5, 0, 0, 0, 0                       ; d m12tpm
  db 0xff, 0, 0, 0, 0, 0, 0, 0                    ; e: KI form of a
  db 1, 2, 3, 4, 0, 0, 0, 0                       ; f m12tpa

PIPE_STATE_FITS PS_JIT
