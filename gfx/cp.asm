;
; cp.asm - the RealityEngine Command Processor: its microcode translated to x86-64
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The semantics are tools/re/repipe/cp.c's (inferred from the textport ucode; the oracle is
;  tools/re/repipe via getest -t).  The CP takes FIFO entries (tag, data), dispatches each
;  command through the dispatch table at the bottom of its RAM, and its handler builds GE
;  packets:
;
;    dispatch    tag < 0x100 (user lo): halfword (state_lo << 8) | cmd; otherwise
;                0x4000 | state_hi << 10 | tag (region = tag bits 9:8).  Halfword e is in RAM
;                word e / 2, low half first; uop a is RAM word a (cpdisasm's layout).
;    00  NOP / MOV reg, imm / POP reg / DEC reg / INC reg / FLAGS / SHSWAP, SHCOPY, SHPUSH (the
;        shadow stages) (STATE = hi[9:6] : lo[5:0]);
;        the mode flags 0x08-0x0f (RGBMODE 0x0c ...) are bits 0-7 of FLAGSRC 0x10 (GUESS,
;        tools/re/repipe/cp.c): a WR.D of FLAGSRC reads them (c_flagsrc), a MOV / POP sets them
;        (c_flagset)
;    01  BR / BEQ reg, val / BNE reg, val, with one delay slot; .I (bit 22): taken, it annuls
;        the delay slot (the ide's CP2 Branch Invalidate; X's "BEQ.I RGBMODE, 1, discard")
;    10  WR.I [slot], imm (SHL16: imm << 16); .26 on slot 1 = close the packet with command imm
;    11  WR.D [slot], POP (bit 18) or a register (bits 10:8 = 7: register bit 7 << 6 | bits
;        6:1, the context save's reads of 0x53/0x54 and 0x60-0x6d; 6:1 = 0x2a: SWMODE), else
;        the next data word without consuming it (a peek; tools/re/repipe/cp.c; 4/5/6: the slot's
;        shadow stage 0/1/2, see wr_dest); .26 on
;        slot 1 = close the packet with that word as the command
;    WR.D conversion of a FIFO word (POP, or a peek with bits 10:8 = 0): bits 17:11 as
;        tools/re/repipe/cp.c conv() has them (fitted to the ide CP2_func tables): 8/16/32-bit
;        integers to singles, unsigned or signed, scaled or normalised, rounded towards zero;
;        singles with denormals flushed; doubles (two words) to singles; the word as it is.
;        Done in place on the written word by c_conv (h_conv) after the WR.D's own fragment.
;    WR destinations: bit 20 (cpdisasm's OUT) = the GE packet slot, bit 19 (SH) its shadow
;        (see wr_dest); neither = the CP's latch.  (Names: tools/re/cpdis.py.)  WR.I bit 18 ORs the latch into the value.  INFERRED from the packet-buffer
;        handlers (cp.c has the reasoning): "WR.I [00], SHL16, 0x6800; WR.I.26 [01], 18, 0x1f"
;        sends command 0x6800001f, an i860 `br` the GE runs its packet buffer with.
;    The packet goes to the GE with the mask of the slots written; the GE's packet buffer keeps
;    the others (ge_send).
;    STOP (bit 29, classes 00/10/11): the command ends after one more uop (the next to run: a
;    taken branch's target when the STOP is its delay slot)
;    POP: the command entry's own data word first; with the FIFO empty the handler waits
;         there.  One that finds a command (GUESS, tools/re/repipe/cp.c has the evidence): a
;         privileged one interrupts the handler (register PC = the POP, and with it in the
;         registers the context switch saves all that the handler was in the middle of: h_suspend;
;         "MOV RESTART, 3" resumes it there: c_restart; RESTART reads 3 for the interrupting
;         command alone, the kernel's cp_restart flag, and POP RESTART, p.hi FD, ends the handler,
;         resuming at PC with 3: c_poprestart), a user one jumps to PBEND if set (clearing it),
;         but from a privileged command's handler only if that set it (cp_t.priv), else
;         the handler is abandoned (logged).  A user command's dispatch clears PBEND unless the
;         handler that ran last set it and never went there (GUESS: X's text sets it in u.hi C2
;         for u.lo E1; a readback row's end goes there and keeps it for the handler's next rows
;         alone: cp.c's header has the 2026-12-07 evidence)
;    Columns of POP.SW fields (GUESS, tools/re/repipe/cp.c has the reasoning): "MOV [0][17], 1" arms
;         the pixel buffer: register 0x68 + 1 columns of 0x69 + 1 pixels; with PBCOUNT 3 a
;         WR.D POP.SW takes one field of a pixel (the float path: [3][00] bits 31:28 + 1 fields,
;         field k [3][05] byte k bits, cut from the top of the FIFO's words after the swap modes
;         and repeated to fill 32 bits), and the uop that takes a column's last goes on at
;         PBCONTINUE, the rest of its word dropped, or after the last column at PBEND, with no
;         command needed (h_pbpop, c_colend).  X's text sends its bitmap a column per packet
;         that way (one 32-bit field: a word), slot 0 = 0x68; OpenGL's glTexImage2D (u.hi 5F)
;         its texels as 8-bit components, 32 a packet (0x2C4) to every GE
;    A counted stream (GUESS for the mechanism, tools/re/repipe/cp.c has the evidence): with PBCOUNT 2
;         and armed, a WR.D POP.SW on slot 0, not to all GEs, starts a packet, counted in 0x68; when
;         they run out the handler goes on at PBEND, with no command needed (h_pbchunk).  u.hi 5e's
;         close: without it, a GL program switched out after its texture's last IDMA lost its DEACT
;         message to the GEs' loop, and the kernel killed every graphics process
;    A data word at an idle CP is a command (GUESS, tools/re/repipe/cp.c: the context restore, p.hi
;         19, IDMA'd by the kernel): its low 10 bits are the tag, the words after it the data
;
;  Translation: copy-and-patch like gfx/i860jit.asm.  A block starts at (uop, resume state) -
;  a handler can stop at any POP and resume inside a STOP's or a branch's delay slot - and runs
;  to the end of the command, a taken branch, or BLOCK_UOPS.  Translated code: rbx = cp_t,
;  r15 = the helper table.
;
;  The GEs (tools/re/repipe/cp.c has the reasoning; names are cpdis.py's):
;    The CP builds a packet per GE.  The current GE's is cp_t.slots / mask / strm, where the
;    translated code writes; the others wait in cp_t.pkts.  .ALL (bit 28) copies a slot into
;    every GE's packet (h_all); .NEXT (bit 27) puts the current packet away and takes the next
;    GE's out (h_step), after the write, or after the send on an .END (.26 on slot 01).  An
;    .END sends the current packet, or with .ALL every GE's - starting with the oldest GE dealt
;    to since the last such send, so the GEs run in the order the packets were dealt (GUESS:
;    ge.u's image rows need it), and their output takes turns on the output bus in that order
;    (gfx/pipe.asm).  Each GE runs as soon as it is sent a packet, until it waits again, with
;    its own GEF output register (gef_select; g_ge_cur says which).  With the GEs on workers
;    (gfx/gework.asm) a broadcast whose packets are all the same, of a command on the safe
;    list, is dealt once (gw_send_all), and the merge keeps that order.  With n or more dealt,
;    the next GE in line has a chunk to finish as well as the broadcast's output, which on the
;    hardware waits for the bus to come round after its Give Bus (INFERRED; cp.c has the why:
;    read rows were landing after ge.u's end-of-read block): the output bus does that.  Without
;    it (getest GETEST_NOBUS, g_bus_on 0) that GE gets GE_END_ACTIVATE first, ge.u's empty
;    command (0x30, sub_FFE98458), so it finishes the chunk and waits, and the broadcast last
;    (the hold; it made ge.u's texture-load loop end twice, cp.c).
;    CTR0 and CTR1 keep 8 bits (they saturate at 0xff; u.hi 83 counts rows - 1 >> 8 in CTR1).
;  Streams (GUESS, cp.c): a WR.D [s], OUT, POP in the raw format (bits 17:11 = 1110101: 17:13
;    raw, 11 the stream) fills the current packet's next 64-bit entry, slots s + 2k, s + 2k + 1
;    (h_stream); .NEXT on it sends the packet with the stream command (WR.I.26 [02] sets it; how
;    many entries the packet has is .26 [08]: h_strm; neither writes a slot, and the GE has both
;    in its own registers: ge_send) and steps, so the stream goes out in chunks of 16, chunk c to
;    GE c mod n.  Its words: with bit 9 the raster's readback (cp_readback: rectangles, row by row,
;    downwards when y0 > y1 (y signed), each row leftwards when x0 > x1, [0x25] + 1 pixels from
;    [0x24] into the first leap; a word is a reference, 0xfff << 4 | y << 20 : x << 4 | 0xffe <<
;    20, which the GE passes through to the raster for a copy and rearranges for the packer for
;    a host read, keeping x there in pieces (field 0's all ones show what a read's stage cuts
;    from it: sys/mpg.asm pk_ref); but a depth or stencil read's (the read's kind, gfx/raster.asm
;    raster_read_kind) are the pixel's values (raster_read_entry), since the GEs compute with
;    them: their depth stage turned a reference into a float of nothing (2026-12-08: ogl's
;    copydepth cell, 272 pixels); the row ends with the uop that takes its last pixel,
;    and the CP goes to PBEND, kept, after that uop: rb_take, c_rowend), else the
;    unpacker's next pixel (cp.c unpack; INFERRED 2026-12-03): the POPped words one stream of
;    bits, cut MSB first into pixels of [3][05] bits (up to 64), the command's first [3][00]
;    bits 20:16 in, each row of [3][09] + 1 pixels followed by [3][17] (0x77) bits of pad
;    ([3][08] + 1 rows; a row ends mid-word only while rows are left); the order word [3][01]
;    makes a pixel the entry's four 16-bit slots R, G, B, A (an index in S0), slot j from 4 x
;    nibble 4 + j bits in from the pixel's first bit, by the code in nibble j (6 a byte b << 8,
;    0 16 bits, 1 an 8-bit index v << 4, 2 a 1-bit one v << 4, 3 none: 0, 4 one: 0xffff); a
;    row's end goes to PBCONTINUE unless a command is next in the FIFO; the last row's goes to
;    PBEND with no command needed, as a column's (INFERRED 2026-12-16: the RE2's driver waits
;    for the GEs' answer after an image and sends nothing more: docs/re-cp.md).
;  The readback outside streams (GUESS, cp.c rbword; 2026-11-15): any other WR.D whose source
;    has bit 9 reads the readback too, a POP taking the pixel and a PEEK (source 2) leaving it:
;    one word of the pixel's 64-bit entry, the second when the selector's bit 1 (uop bit 12) is
;    set, for the conversion to cut its field from (h_rbword).  6.2's u.hi 83 copies the frame
;    buffer into texture memory so (IRIS GL fbsubtexload; shad): 32 such POPs (or PEEKs and a
;    POP a pixel, for 2 or 4 components) into every GE's packet, sent as 0x2C4, a row of 512 in
;    16 packets because PBEND sends the last.  The words are references here too, a depth
;    copy's as well, so the texels are only stand-ins (the raster stage makes the real ones
;    from the frame buffer: gfx/raster.asm tc_word).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)
%include "pstat.inc"
%include "mem.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern log_str, log_hex32, log_nl
PIPE_EXTERN g_pps                                 ; (gfx/pstat.asm)

global cp_init, cp_reset, cp_fifo, cp_run, cp_load, cp_readback, g_ge_cur, g_ge_cmd
extern ge_send, ge_run, gef_flush, gef_select
extern bus_held, bus_unstick, bus_check, g_bus_verbose, g_bus_on ; (gfx/pipe.asm: the output bus)
extern gw_send_run, gw_busy, gw_drain             ; (gfx/gework.asm: the GEs on threads of their own)
PIPE_EXTERN g_gw_on
extern gw_publish
extern g_tcopy                                    ; (gfx/i860jit.asm: texture copies skipped)
extern frag_put                                   ; (... a fragment copied and patched)
global g_tc_x0, g_tc_chunks
extern gw_send_all, gw_safe

ARENA_SIZE      equ 4 << 20
HASH_BITS       equ 14
HASH_SIZE       equ 1 << HASH_BITS
BLOCK_UOPS      equ 64
GE_END_ACTIVATE equ 0x30                          ; ge.u's empty command (h_end; the header).  SGI's
                                                  ; name (gecmds.h: "SINGLE NO ENDPKT"; INFERRED for
                                                  ; this ge.u); GE_HOLD here until 2026-11-30

P_A             equ 0x71717101                    ; disp: register / slot
P_B             equ 0x71717102                    ; disp: source register
P_N             equ 0x71717103                    ; imm32: c_rbrun's uops, conversion << 8
P_IMM           equ 0x71717104                    ; imm32
P_PC            equ 0x71717105                    ; exit: next uop
P_PST           equ 0x71717106                    ; exit: resume state (static bits)
P_TGT           equ 0x71717107                    ; exit: pending branch target
P_DLY           equ 0x71717108                    ; imm32: 1 if the uop is in a branch delay slot
P_HELP          equ 0x7171710D
NPATCH          equ 15

C_POP           equ 0 * 8
C_END           equ 1 * 8
C_PEEK          equ 2 * 8
C_CONV          equ 3 * 8
C_SWAP          equ 4 * 8
C_ALL           equ 5 * 8
C_STEP          equ 6 * 8
C_STREAM        equ 7 * 8
C_PBPOP         equ 8 * 8
C_PBCHUNK       equ 9 * 8
C_RBWORD        equ 10 * 8
C_RBRUN         equ 11 * 8
C_TCOPY         equ 12 * 8
C_COLEND        equ 13 * 8
C_STRM          equ 14 * 8
C_RESUME        equ 15 * 8

REG_PBEND       equ 0x1b                          ; the CP registers cp_run / c_restart use
REG_PBCONTINUE  equ 0x1c
REG_CTR0        equ 0x13
REG_CTR1        equ 0x14
REG_PC          equ 0x38
REG_RESTART     equ 0x39
REG_PBARM       equ 0x17                          ; the pixel buffer's columns (c_pbarm, h_pbpop)
REG_PBCOUNT     equ 0x1a
REG_PBCOL       equ 0x68                          ; (= REG_PBCOLS: the count counts down)
REG_FLAGSRC     equ 0x10
REG_PBCOLS      equ 0x68
REG_PBROWS      equ 0x69
REG_PU0         equ 0x53                          ; a caught handler's state, for the context switch
REG_PU1         equ 0x54                          ; (h_suspend, h_resume)
REG_PU2         equ 0x6c
REG_PU3         equ 0x6d

TC_CP           equ 0x4E24                        ; IRIX 6.2's cp.u, u.hi 83's depth copy after its POP
TC_CP_LOOP      equ 0x4E2F                        ; CTR1: the packets' loop, the row's end (PBEND) and
TC_CP_PBEND     equ 0x4E52                        ; the 0x2C8's uops after the last row (h_tcopy)
TC_CP_DONE      equ 0x4E57

section .cjt rdata align=16                       ; the fragments: their own section, code's bytes
align 16                                          ; as .text's are (tools/perf/build_id.py)

%include "frag.inc"
; exit while waiting at this uop: the resume state includes the branch outcome when the uop is
; in a delay slot
%macro WAIT_EXIT 0
  cmp dword [rbx + cp_t.status], 0
  je %%ok
  mov dword [rbx + cp_t.pc], P_PC
  mov eax, [rbx + cp_t.tmp]
  and eax, P_DLY
  shl eax, 1
  or eax, P_PST
  mov [rbx + cp_t.pst], eax
  mov dword [rbx + cp_t.ptgt], P_TGT
  ret
%%ok:
%endmacro
%macro HCALL 1
  mov rcx, rbx
  sub rsp, 40
  call [r15 + %1]
  add rsp, 40
%endmacro

FRAG c_mov
  mov dword [rbx + P_A], P_IMM
FEND c_mov
FRAG c_pop
  HCALL C_POP
  WAIT_EXIT
  mov [rbx + P_A], eax
FEND c_pop
FRAG c_shadow                                     ; WR with 19 + OUT: the slot's shadow too
  mov eax, [rbx + P_A]                            ; (P_IMM = its stage-0 offset)
  mov [rbx + P_IMM], eax
FEND c_shadow
FRAG c_a0a                                        ; the shadow stages: 1 -> 2, 0 -> 1
  vmovdqu ymm0, [rbx + cp_t.shadow + 128]
  vmovdqu ymm1, [rbx + cp_t.shadow + 160]
  vmovdqu ymm2, [rbx + cp_t.shadow + 192]
  vmovdqu ymm3, [rbx + cp_t.shadow + 224]
  vmovdqu [rbx + cp_t.shadow + 256], ymm0
  vmovdqu [rbx + cp_t.shadow + 288], ymm1
  vmovdqu [rbx + cp_t.shadow + 320], ymm2
  vmovdqu [rbx + cp_t.shadow + 352], ymm3
FEND c_a0a
FRAG c_a09                                        ; 0 -> 1 (after c_a0a too)
  vmovdqu ymm0, [rbx + cp_t.shadow]
  vmovdqu ymm1, [rbx + cp_t.shadow + 32]
  vmovdqu ymm2, [rbx + cp_t.shadow + 64]
  vmovdqu ymm3, [rbx + cp_t.shadow + 96]
  vmovdqu [rbx + cp_t.shadow + 128], ymm0
  vmovdqu [rbx + cp_t.shadow + 160], ymm1
  vmovdqu [rbx + cp_t.shadow + 192], ymm2
  vmovdqu [rbx + cp_t.shadow + 224], ymm3
  vzeroupper
FEND c_a09
FRAG c_a08                                        ; swap 1 and 2
  vmovdqu ymm0, [rbx + cp_t.shadow + 128]
  vmovdqu ymm1, [rbx + cp_t.shadow + 160]
  vmovdqu ymm2, [rbx + cp_t.shadow + 192]
  vmovdqu ymm3, [rbx + cp_t.shadow + 224]
  vmovdqu ymm4, [rbx + cp_t.shadow + 256]
  vmovdqu ymm5, [rbx + cp_t.shadow + 288]
  vmovdqu [rbx + cp_t.shadow + 128], ymm4
  vmovdqu [rbx + cp_t.shadow + 160], ymm5
  vmovdqu ymm4, [rbx + cp_t.shadow + 320]
  vmovdqu ymm5, [rbx + cp_t.shadow + 352]
  vmovdqu [rbx + cp_t.shadow + 192], ymm4
  vmovdqu [rbx + cp_t.shadow + 224], ymm5
  vmovdqu [rbx + cp_t.shadow + 256], ymm0
  vmovdqu [rbx + cp_t.shadow + 288], ymm1
  vmovdqu [rbx + cp_t.shadow + 320], ymm2
  vmovdqu [rbx + cp_t.shadow + 352], ymm3
  vzeroupper
FEND c_a08
FRAG c_flags                                      ; FLAGS n (GUESS, see translate): P_IMM = n,
  mov eax, [rbx + cp_t.reg + 0x10 * 4]            ; P_B = 1 << (n & 3)
  mov ecx, P_IMM
  shr eax, cl
  and eax, 1
  neg eax
  and eax, P_B                                    ; FLAGSRC bit n, at bit n & 3
  mov ecx, [rbx + cp_t.reg + 0x12 * 4]
  mov edx, P_B
  not edx
  and ecx, edx
  or ecx, eax
  mov [rbx + cp_t.reg + 0x12 * 4], ecx            ; -> FLAGSET
  not ecx
  and ecx, 0xf
  mov [rbx + cp_t.reg + 0x11 * 4], ecx            ; FLAGCLR = its clear low bits
FEND c_flags
FRAG c_flags7                                     ; FLAGS 7 also sets TEXTURING
  FIELD eax, [rbx + cp_t.reg + 0x10 * 4], 7, 1
  mov [rbx + cp_t.reg + 0x0f * 4], eax
FEND c_flags7
FRAG c_dec                                        ; (the counters saturate: 0 ..
  mov eax, [rbx + P_A]
  sub eax, 1
  adc eax, 0                                      ; (0 stays 0)
  mov [rbx + P_A], eax
FEND c_dec
FRAG c_inc                                        ; .. 0xff, the ide's CP2 Counter Ops)
  mov eax, [rbx + P_A]
  inc eax
  mov ecx, 0xff
  cmp eax, ecx
  cmova eax, ecx
  mov [rbx + P_A], eax
FEND c_inc
FRAG c_br_always
  mov dword [rbx + cp_t.tmp], 1
FEND c_br_always
FRAG c_br_never
  mov dword [rbx + cp_t.tmp], 0
FEND c_br_never
FRAG c_beq
  xor eax, eax
  cmp dword [rbx + P_A], P_IMM
  sete al
  mov [rbx + cp_t.tmp], eax
FEND c_beq
FRAG c_bne
  xor eax, eax
  cmp dword [rbx + P_A], P_IMM
  setne al
  mov [rbx + cp_t.tmp], eax
FEND c_bne
FRAG c_taken                                      ; (a resumed delay slot: the branch was taken)
  mov dword [rbx + cp_t.tmp], 1
FEND c_taken
FRAG c_wri
  mov dword [rbx + P_A], P_IMM
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_wri
FRAG c_end                                        ; (P_B: 1 = to every GE)
  mov edx, P_IMM
  mov r8d, P_B
  HCALL C_END
FEND c_end
FRAG c_wri_or                                     ; WR.I with bit 18: imm | latch
  mov eax, P_IMM
  or eax, [rbx + cp_t.latch]
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_wri_or
FRAG c_end_or
  mov edx, P_IMM
  or edx, [rbx + cp_t.latch]
  mov r8d, P_B
  HCALL C_END
FEND c_end_or
FRAG c_shcmd                                     ; .END [01] with SH (19): the command into slot 1's
  mov dword [rbx + cp_t.shadow + 4], P_IMM        ; shadow too (cp.c: the strip hand-off resends
FEND c_shcmd                                      ; the vertices with their commands, SH1 / SH2)
FRAG c_shcmd_or
  mov eax, P_IMM
  or eax, [rbx + cp_t.latch]
  mov [rbx + cp_t.shadow + 4], eax
FEND c_shcmd_or
FRAG c_shcmd_d
  mov eax, [rbx + cp_t.dval]
  mov [rbx + cp_t.shadow + 4], eax
FEND c_shcmd_d
FRAG c_end_dval                                   ; WR.D.26 [01]: the word it wrote is the command
  mov edx, [rbx + cp_t.dval]
  mov r8d, P_B
  HCALL C_END
FEND c_end_dval
FRAG c_all                                        ; .ALL: slot P_IMM into every GE's packet
  mov edx, P_IMM
  HCALL C_ALL
FEND c_all
FRAG c_step                                       ; .NEXT: the next GE
  HCALL C_STEP
FEND c_step
FRAG c_scmd                                       ; WR.I.26 [02]: the stream command
  mov dword [rbx + cp_t.scmd], P_IMM
FEND c_scmd
FRAG c_strm                                       ; WR.I.26 [08]: the packet's stream entries
  mov edx, P_IMM                                  ; (P_B: 1 = every GE's)
  mov r8d, P_B
  HCALL C_STRM
FEND c_strm
FRAG c_strm_d                                     ; WR.D.26 [08]: the same, the word it wrote
  mov edx, [rbx + cp_t.dval]
  mov r8d, P_B
  HCALL C_STRM
FEND c_strm_d
FRAG c_stream                                     ; a stream write (P_IMM = the uop)
  mov edx, P_IMM
  HCALL C_STREAM
  WAIT_EXIT
FEND c_stream
FRAG c_ctr8                                       ; CTR0 / CTR1 keep 8 bits
  and dword [rbx + P_A], 0xff
FEND c_ctr8
FRAG c_pbarm                                      ; MOV [0][17], not 0: arm the columns, a
  mov eax, [rbx + cp_t.reg + REG_PBCOLS * 4]      ; column 0x69 + 1 pixels of [3][00] bits
  mov [rbx + cp_t.reg + REG_PBCOL * 4], eax       ; 31:28 + 1 fields (at most 4), + 1
  mov ecx, [rbx + cp_t.reg + 0x60 * 4]
  shr ecx, 28
  cmp ecx, 3
  jbe .fields
  mov ecx, 3
.fields:
  inc ecx
  mov eax, [rbx + cp_t.reg + REG_PBROWS * 4]
  inc eax
  imul eax, ecx
  inc eax
  mov [rbx + cp_t.pbn], eax
  xor eax, eax
  mov [rbx + cp_t.fbits], eax
  mov [rbx + cp_t.fk], eax
  mov [rbx + cp_t.colend], eax
FEND c_pbarm
FRAG c_pbnew                                      ; MOV PBEND: kept over the next dispatch
  mov dword [rbx + cp_t.pbnew], 1
FEND c_pbnew
FRAG c_wrd_pbpop                                  ; a WR.D POP.SW (P_IMM = the uop): armed with
  mov edx, P_IMM                                  ; PBCOUNT 3, the pixel buffer's next field,
  HCALL C_PBPOP                                   ; else the next word, through the swap modes
  WAIT_EXIT                                       ; (h_pbpop); c_colend after the uop
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_wrd_pbpop
FRAG c_colend                                     ; after a WR.D POP.SW: when it took a column's
  cmp dword [rbx + cp_t.colend], 0                ; last field, the CP goes on at PBCONTINUE, or
  je .on                                          ; after the last column at PBEND (h_colend; the
  HCALL C_COLEND                                  ; pending branch dropped, as c_rowend's); 0:
  test eax, eax                                   ; neither is set, on here
  jz .on
  mov [rbx + cp_t.pc], eax
  mov dword [rbx + cp_t.status], CP_STATUS_COLEND
  ret
.on:
FEND c_colend
FRAG c_pbchunk                                    ; before a WR.D POP.SW on slot 0: the packet (h_pbchunk)
  HCALL C_PBCHUNK
  WAIT_EXIT
FEND c_pbchunk
FRAG c_wrd_pop
  HCALL C_POP
  WAIT_EXIT
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_wrd_pop
FRAG c_wrd_rbpop                                  ; a WR.D POP with bit 9 (P_IMM = the uop): the
  mov edx, P_IMM                                  ; readback's next pixel's word (h_rbword), the
  mov r8d, 1                                      ; pixel taken
  HCALL C_RBWORD
  WAIT_EXIT
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_wrd_rbpop
FRAG c_wrd_rbpeek                                 ; a WR.D PEEK with bit 9: the same word, the
  mov edx, P_IMM                                  ; pixel left for the next access
  xor r8d, r8d
  HCALL C_RBWORD
  WAIT_EXIT
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_wrd_rbpeek
FRAG c_rbrun                                      ; a run of WR.D.ALL [s], OUT, POP with bit 9 on
  mov edx, P_IMM                                  ; consecutive slots (translate rbrun_try): h_rbrun
  mov r8d, P_N                                    ; does what their own fragments did.  Stopped at
  HCALL C_RBRUN                                   ; uop eax with no pixel: waiting there, as
  mov ecx, [rbx + cp_t.status]                    ; WAIT_EXIT (none of them is a delay slot's);
  test ecx, ecx                                   ; ROWEND: cp_run goes to PBEND
  jz .on
  cmp ecx, CP_STATUS_ROWEND
  je .ret
  add eax, P_PC
  mov [rbx + cp_t.pc], eax
  mov dword [rbx + cp_t.pst], P_PST
  mov dword [rbx + cp_t.ptgt], P_TGT
.ret:
  ret
.on:
FEND c_rbrun
FRAG c_tcopy                                      ; u.hi 83's depth copy at TC_CP: h_tcopy skips its
  HCALL C_TCOPY                                   ; rows (on at TC_CP_DONE), falls back to them, or
  cmp dword [rbx + cp_t.status], 0                ; the read isn't queued yet: this uop waits
  je .ret
  mov dword [rbx + cp_t.pc], P_PC
  mov dword [rbx + cp_t.pst], P_PST
  mov dword [rbx + cp_t.ptgt], P_TGT
.ret:
  ret
FEND c_tcopy
FRAG c_rowend                                     ; after a uop that took readback pixels: when it
  cmp dword [rbx + cp_t.rowend], 0                ; took a row's last (rb_take), the CP goes to
  je .on                                          ; PBEND now (cp_run: the pending branch dropped)
  mov dword [rbx + cp_t.rowend], 0
  mov dword [rbx + cp_t.colend], 0                ; (a column's end with it: none seen)
  mov dword [rbx + cp_t.status], CP_STATUS_ROWEND
  ret
.on:
FEND c_rowend
FRAG c_swap                                       ; a POP with bit 8: the swap modes (h_swap)
  mov edx, [rbx + P_A]
  HCALL C_SWAP
  mov [rbx + P_A], eax
FEND c_swap
FRAG c_swmode                                     ; register SWMODE: the swap modes
  mov eax, [rbx + cp_t.reg + 0x72 * 4]
  and eax, 0xf
  shl eax, 4
  mov ecx, [rbx + cp_t.reg + 0x71 * 4]
  and ecx, 0xf
  or eax, ecx
  shl eax, 4
  mov ecx, [rbx + cp_t.reg + 0x70 * 4]
  and ecx, 0xf
  or eax, ecx
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_swmode
FRAG c_swset                                      ; a MOV / POP of 0x2a or 0x6a: the swap modes
  mov eax, [rbx + P_A]                            ; from SWMODE's layout (tools/re/repipe/cp.c
  mov edx, eax                                    ; swset: INFERRED from IRIX 6.2's glyphs)
  and edx, 0xf
  mov [rbx + cp_t.reg + 0x70 * 4], edx            ; SWEN
  FIELD edx, eax, 4, 0xf
  mov [rbx + cp_t.reg + 0x71 * 4], edx            ; SWBYTE
  shr eax, 8
  and eax, 0xf
  mov [rbx + cp_t.reg + 0x72 * 4], eax            ; SWSEL
FEND c_swset
FRAG c_wrd_peek
  HCALL C_PEEK
  WAIT_EXIT
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_wrd_peek
FRAG c_wrd_reg
  mov eax, [rbx + P_IMM]
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_wrd_reg
FRAG c_flagsrc                                    ; register FLAGSRC: the mode flags 0x08-0x0f
  mov eax, [rbx + cp_t.reg + REG_FLAGSRC * 4]     ; in its low 8 bits
  and eax, ~0xff
%assign i 0
%rep 8
  mov edx, [rbx + cp_t.reg + (8 + i) * 4]
  and edx, 1
  shl edx, i
  or eax, edx
%assign i i + 1
%endrep
  mov [rbx + P_A], eax
  or dword [rbx + cp_t.mask], P_B                ; (the slot's bit)
FEND c_flagsrc
FRAG c_flagset                                    ; a MOV / POP of FLAGSRC sets the mode flags
  mov eax, [rbx + cp_t.reg + REG_FLAGSRC * 4]
%assign i 0
%rep 8
  FIELD edx, eax, i, 1
  mov [rbx + cp_t.reg + (8 + i) * 4], edx
%assign i i + 1
%endrep
FEND c_flagset
FRAG c_scmd_d                                     ; WR.D.26 [02]: the word it wrote is the
  mov eax, [rbx + P_A]                            ; stream command (p.hi 19 restores it)
  mov [rbx + cp_t.scmd], eax
FEND c_scmd_d
; the WR.D conversion, on the word just written (P_A = the slot, latch or dval; P_IMM = the uop)
FRAG c_conv
  mov edx, P_IMM
  mov r8d, [rbx + P_A]
  HCALL C_CONV
  mov [rbx + P_A], eax
FEND c_conv
FRAG c_after_delay                                ; the delay slot ran: a taken branch goes now
  cmp dword [rbx + cp_t.tmp], 0
  je .skip
  mov dword [rbx + cp_t.pc], P_PC
  mov dword [rbx + cp_t.pst], 0
  ret
.skip:
FEND c_after_delay
FRAG c_after_delay_stop                           ; ... and the delay slot was a STOP: the target
  cmp dword [rbx + cp_t.tmp], 0                   ; is the command's last uop (cp.c)
  je .skip
  mov dword [rbx + cp_t.pc], P_PC
  mov dword [rbx + cp_t.pst], 1
  ret
.skip:
FEND c_after_delay_stop
FRAG c_done                                       ; the command is finished
  mov dword [rbx + cp_t.running], 0
  mov dword [rbx + cp_t.pst], 0
  ret
FEND c_done
FRAG c_restart                                    ; MOV RESTART, 3: back to the interrupted
  movzx eax, word [rbx + cp_t.reg + REG_PC * 4]   ; handler's POP (its two NOPs skipped)
  mov [rbx + cp_t.pc], eax
  mov dword [rbx + cp_t.reg + REG_PU3 * 4], 0
  mov eax, [rbx + cp_t.ipst]
  mov [rbx + cp_t.pst], eax
  mov eax, [rbx + cp_t.iptgt]
  mov [rbx + cp_t.ptgt], eax
  mov eax, [rbx + cp_t.ipriv]
  mov [rbx + cp_t.priv], eax
  mov dword [rbx + cp_t.first_ok], 0
  ret
FEND c_restart
FRAG c_poprestart                                 ; POP RESTART (p.hi FD: cp_pc, cp_restart; no
  cmp dword [rbx + cp_t.reg + REG_RESTART * 4], 3 ; STOP): the handler ends, resuming at PC with
  jne .idle                                       ; 3, idle otherwise; PC 0 is the dispatch table
  cmp word [rbx + cp_t.reg + REG_PC * 4], 0       ; (tools/re/repipe/cp.c)
  je .idle
  HCALL C_RESUME
  ret
.idle:
  mov dword [rbx + cp_t.running], 0
  mov dword [rbx + cp_t.pst], 0
  ret
FEND c_poprestart
FRAG c_exit                                       ; continue at a uop, nothing pending
  mov dword [rbx + cp_t.pc], P_PC
  mov dword [rbx + cp_t.pst], 0
  ret
FEND c_exit
FRAGS_END cfrags

section .data
align 8
helpers:    ADDRS h_pop, h_end, h_peek, h_conv, h_swap, h_all, h_step, h_stream, h_pbpop, h_pbchunk, h_rbword
            ADDRS h_rbrun, h_tcopy, h_colend, h_strm, h_resume

section .rdata
s_abandon:  db "cp: a POP met a command; handler abandoned (hypothesis)", 0

PIPE_STATE cp
g_ge_cur:   resd 1
g_ge_cmd:   resd 1                                ; the command of its send (the output bus's log)
alignb 64
arena:      resq 1                                ; the translations' code
arena_ptr:  resq 1
patch:      resd NPATCH + 1                       ; (frag_put: behind arena_ptr)
ge_endact:  resd PKT_DW                           ; GE_END_ACTIVATE's packet: no slots, always zero
cur:        resq 1
t_pc:       resd 1
t_stop:     resd 1                                ; the uop being emitted is a STOP's delay slot
t_dly:      resd 1                                ; ... a branch's delay slot
t_dend:     resd 1                                ; ... a WR.D.26 [01]: send after it
t_scmd:     resd 1                                ; ... a WR.D.26: 1 [02], the stream command;
                                                  ; 2 [08], the packet's stream entries
t_rb:       resd 1                                ; ... takes readback pixels: c_rowend after it
t_col:      resd 1                                ; ... is a WR.D POP.SW: c_colend after it
t_tgt:      resd 1                                ; the target of the branch t_dly speaks of
g_tc_x0:    resd 1                                ; a skipped copy's first texel's pixel and its chunks, for
g_tc_chunks: resd 1                               ; GE 0's word to the raster (i860jit.asm tc_resume)
t_n:        resd 1
t_br:       resd 1
t_ib:       resd 1                                ; the uop is a .I branch ...
t_itgt:     resd 1                                ; ... to this target
hash_ptr:   array HASH_SIZE * 24                  ; the translations: {u32 pc, u32 pst, u32 tgt, u32 0,
                                                  ; u64 code}
fifo_ptr:   array CP_FIFO_MAX * 8                 ; what the CP hasn't taken: {u32 tag, u32 data}, a
                                                  ; ring (cp_t.fhead, .ftail, .fn)
PIPE_STATE_END

%include "cold.inc"                               ; (sys/: the translator)
; emit(eax = a fragment's number): copied and patched, as in gfx/i860jit.asm
emit:
  lea rsi, [cfrags]
  lea rdx, [arena_ptr]
  jmp frag_put

; the wait-exit values for the uop at t_pc
set_wait:
  mov eax, [t_pc]
  PATCH P_PC, eax
  mov eax, [t_stop]
  PATCH P_PST, eax
  mov eax, [t_dly]
  PATCH P_DLY, eax
  mov eax, [t_tgt]
  PATCH P_TGT, eax
  ret

; note(ecx = bit, edx = uop): log an unexplained field once
note:
  mov rax, [cur]
  bts dword [rax + cp_t.seen], ecx
  jc .no
  push rdx
  sub rsp, 32
  LOG "cp: field not modelled, uop ", HEX32 dword [rsp + 32], NL
  add rsp, 32
  pop rdx
.no:
  ret

; u64 translate(cp_t *rcx) -> rax = code for (pc, pst, ptgt)
translate:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov [cur], rcx
  mov rbx, rcx
  mov eax, [rbx + cp_t.pc]
  mov [t_pc], eax
  mov eax, [rbx + cp_t.pst]
  mov ecx, eax
  and ecx, 1
  mov [t_stop], ecx
  shr eax, 1
  and eax, 1
  mov [t_dly], eax
  mov eax, [rbx + cp_t.ptgt]
  mov [t_tgt], eax
  mov dword [t_n], 0
  mov dword [t_rb], 0
  mov dword [t_col], 0
  mov r14, [arena_ptr]
  cmp dword [t_dly], 0
  je .uop
  EMIT c_taken                                    ; resuming in a taken branch's delay slot
.uop:
  inc dword [t_n]
  mov eax, [t_pc]
  and eax, CP_RAM_WORDS - 1
  mov r12d, [rbx + cp_t.ram + rax*4]              ; the uop
  call set_wait
  cmp dword [g_tcopy], 0                          ; a depth copy's rows, skipped (h_tcopy)?
  je .no_tc
  cmp dword [t_pc], TC_CP
  jne .no_tc
  call tc_cp_sig
  test eax, eax
  jz .no_tc
  EMIT c_tcopy
  jmp .finish
.no_tc:
  mov eax, r12d
  shr eax, 30
  cmp eax, 1
  je .c1
  cmp eax, 2
  je .c2
  cmp eax, 3
  je .c3
  ; class 00
  FIELD eax, r12d, 25, 0xf                        ; op
  FIELD ecx, r12d, 18, 0x7f
  lea ecx, [rcx*4 + cp_t.reg]
  PATCH P_A, ecx
  movzx edx, r12w
  PATCH P_IMM, edx
  cmp eax, 1
  je .mov
  cmp eax, 2
  je .pop
  cmp eax, 3
  je .dec
  cmp eax, 4
  je .inc
  test eax, eax
  jz .after
  cmp eax, 5
  je .flags
  cmp eax, 8
  je .a08
  cmp eax, 9
  je .a09
  cmp eax, 10
  je .a0a
  mov ecx, 0
  mov edx, r12d
  call note                                       ; the other ops: A06, A07, A0B-A0F
  jmp .after
.mov:
  EMIT c_mov
  call ctr8
  FIELD eax, r12d, 18, 0x7f
  mov ecx, eax
  and ecx, 0x3f
  cmp ecx, 0x2a
  jne .mov_not_sw
  EMIT c_swset                                    ; 0x2a / 0x6a: the swap modes
  jmp .after
.mov_not_sw:
  cmp eax, REG_FLAGSRC
  jne .not_flagsrc
  EMIT c_flagset
  jmp .after
.not_flagsrc:
  cmp eax, REG_PBEND
  jne .not_pbend
  EMIT c_pbnew
  jmp .after
.not_pbend:
  cmp eax, REG_PBARM
  jne .not_pbarm
  test r12w, r12w
  jz .after
  EMIT c_pbarm
  jmp .after
.not_pbarm:
  cmp eax, REG_RESTART
  jne .after
  cmp r12w, 3
  jne .after
  EMIT c_restart                                  ; (the block ends: the handler resumes)
  jmp .finish
.a0a:                                             ; the shadow stages
  EMIT c_a0a
.a09:
  EMIT c_a09
  jmp .after
.a08:
  EMIT c_a08
  jmp .after
.flags:   ; FLAGS n (GUESS fitted to the ide's CP2 Flag Ops alone; X's cp.u has none): FLAGSRC
          ; bit n -> FLAGSET bit n & 3, FLAGCLR = FLAGSET's clear low bits, FLAGS 7 -> TEXTURING
  FIELD eax, r12d, 18, 7
  PATCH P_IMM, eax
  mov ecx, eax
  and ecx, 3
  mov edx, 1
  shl edx, cl
  PATCH P_B, edx
  EMIT c_flags
  FIELD eax, r12d, 18, 7
  cmp eax, 7
  jne .after
  EMIT c_flags7
  jmp .after
.pop:
  EMIT c_pop
  call ctr8
  FIELD eax, r12d, 18, 0x7f
  mov ecx, eax
  and ecx, 0x3f
  cmp ecx, 0x2a
  jne .pop_not_sw
  EMIT c_swset                                    ; 0x2a / 0x6a: the swap modes
  jmp .after
.pop_not_sw:
  cmp eax, REG_RESTART
  jne .pop_not_restart
  EMIT c_poprestart                               ; (the block ends: resumed or idle)
  jmp .finish
.pop_not_restart:
  cmp eax, REG_FLAGSRC
  jne .after
  EMIT c_flagset
  jmp .after
.dec:
  EMIT c_dec
  jmp .after
.inc:
  EMIT c_inc
  jmp .after

.c1:                                              ; branches
  FIELD eax, r12d, 28, 3
  FIELD ecx, r12d, 22, 1
  mov [t_ib], ecx                                 ; .I
  FIELD ecx, r12d, 23, 0x1f
  lea ecx, [rcx*4 + cp_t.reg]
  PATCH P_A, ecx
  FIELD ecx, r12d, 16, 0x3f
  PATCH P_IMM, ecx
  cmp eax, 0
  je .br
  cmp eax, 1
  je .beq
  cmp eax, 2
  je .bne
  mov ecx, 2
  mov edx, r12d
  call note                                       ; B03
  EMIT c_br_never
  jmp .branch
.br:
  EMIT c_br_always
  jmp .branch
.beq:
  EMIT c_beq
  jmp .branch
.bne:
  EMIT c_bne
.branch:
  movzx eax, r12w
  mov r13d, eax                                   ; the target, for after the delay slot
  cmp dword [t_ib], 0
  je .after_branch
  mov [t_itgt], eax                               ; .I: taken, it goes now (the delay slot
  xor r13d, r13d                                  ; annulled); not taken, the slot just runs
  mov dword [t_br], 0
  jmp .follow

.c2:                                              ; WR.I
  cmp r12d, 0x90000000
  je .after
  cmp r12d, 0xb0000000
  je .after                                       ; SYNC
  test r12d, 1 << 16
  jz .c2_ok
  mov ecx, 3
  mov edx, r12d
  call note
.c2_ok:
  movzx edx, r12w
  test r12d, 1 << 17
  jz .noshl
  shl edx, 16
.noshl:
  PATCH P_IMM, edx
  FIELD ecx, r12d, 21, 0x1f
  test r12d, 1 << 26
  jz .wri
  cmp ecx, 2
  je .scmd
  cmp ecx, 8
  je .strm
  cmp ecx, 1
  jne .wri
  FIELD eax, r12d, 28, 1                          ; .END (.ALL: to every GE)
  PATCH P_B, eax
  test r12d, 1 << 18
  jnz .end_or
  test r12d, 1 << 19
  jz .end_plain
  EMIT c_shcmd
.end_plain:
  EMIT c_end
  jmp .end_next
.end_or:
  test r12d, 1 << 19
  jz .end_or_plain
  EMIT c_shcmd_or
.end_or_plain:
  EMIT c_end_or
.end_next:
  call wr_next
  jmp .after
.scmd:
  EMIT c_scmd                                     ; .26 [02]: the stream command, no slot (cp.c)
  call wr_next
  jmp .after
.strm:
  FIELD eax, r12d, 28, 1                          ; .26 [08]: the packet's stream entries, no slot
  PATCH P_B, eax
  EMIT c_strm
  call wr_next
  jmp .after
.wri:
  call wr_dest
  test r12d, 1 << 18
  jnz .wri_or
  EMIT c_wri
  jmp .wri_sh
.wri_or:
  EMIT c_wri_or
.wri_sh:
  call wr_all
  call wr_shadow
  call wr_next
  jmp .after

.c3:                                              ; WR.D
  call rbrun_try                                  ; a run of the copies' readback POPs: one call
  test eax, eax
  jnz .after
  mov eax, r12d                                   ; a stream write: POP + OUT, not .ALL, raw
  and eax, 1 << 18 | 1 << 20 | 1 << 28 | 0x7f << 11   ; with bit 11 (see the header)
  cmp eax, 1 << 18 | 1 << 20 | 0x75 << 11
  jne .c3_plain
  PATCH P_IMM, r12d
  EMIT c_stream
  test r12d, 1 << 9                               ; (from the readback: PBEND after it when it
  jz .after                                       ; took a row's last pixel, c_rowend)
  mov dword [t_rb], 1
  jmp .after
.c3_plain:
  FIELD ecx, r12d, 21, 0x1f
  test r12d, 1 << 26
  jz .c3_dest
  cmp ecx, 1
  jne .c3_note
  mov dword [t_dend], 1                           ; .26 [01]: the word is the command
  PATCH P_B, 0
  PATCH P_A, cp_t.dval
  jmp .c3_src
.c3_note:
  mov eax, 1                                      ; .26 [02]: the stream command; [08]: the packet's
  cmp ecx, 2                                      ; stream entries; no slot (cp.c)
  je .c3_ctl
  inc eax
  cmp ecx, 8
  jne .c3_note26
.c3_ctl:
  mov [t_scmd], eax
  PATCH P_B, 0
  PATCH P_A, cp_t.dval
  jmp .c3_src
.c3_note26:
  mov ecx, 4
  mov edx, r12d
  call note
  FIELD ecx, r12d, 21, 0x1f
.c3_dest:
  call wr_dest
.c3_src:
  test r12d, 1 << 18
  jnz .wrd_pop
  FIELD eax, r12d, 8, 7
  cmp eax, 7
  jne .wrd_src
  FIELD ecx, r12d, 1, 0x3f
  cmp ecx, 0x2a
  je .wrd_swmode
  test r12d, 1 << 7
  jz .wrd_lo
  or ecx, 0x40                                    ; (bit 7: 0x40-0x7f)
.wrd_lo:
  cmp ecx, REG_FLAGSRC
  je .wrd_flagsrc
  lea ecx, [rcx*4 + cp_t.reg]
  PATCH P_IMM, ecx
  EMIT c_wrd_reg
  jmp .c3_done
.wrd_swmode:
  EMIT c_swmode                                   ; SWMODE: the swap modes
  jmp .c3_done
.wrd_flagsrc:
  EMIT c_flagsrc                                  ; FLAGSRC: with the mode flags
  jmp .c3_done
.wrd_src:
  cmp eax, 4
  jb .wrd_zero
  FIELD ecx, r12d, 21, 0x1f                       ; 4/5/6: the slot's shadow, stage 0/1/2
  shl eax, 5
  lea ecx, [rax + rcx - 4 * 32]
  lea ecx, [rcx*4 + cp_t.shadow]
  PATCH P_IMM, ecx
  EMIT c_wrd_reg
  jmp .c3_done
.wrd_zero:                                        ; neither POP nor a register: a peek; with
  test r12d, 1 << 9                               ; bit 9 (source 2), of the readback's pixel
  jnz .wrd_rbpeek                                 ; (h_rbword: the texture copies' loops)
  EMIT c_wrd_peek
  jmp .c3_done
.wrd_rbpeek:
  PATCH P_IMM, r12d
  EMIT c_wrd_rbpeek
  jmp .c3_done
.wrd_pop:
  test r12d, 1 << 8
  jz .wrd_pop1
  test r12d, (0x1f << 21) | (1 << 28)
  jnz .wrd_pbpop
  EMIT c_pbchunk                                  ; on slot 0, not to all: a counted stream's packet
.wrd_pbpop:                                       ; POP.SW: the pixel buffer's field or the word,
  PATCH P_IMM, r12d                               ; through the swap modes (h_pbpop), and the
  EMIT c_wrd_pbpop                                ; column's end after the uop (c_colend)
  mov dword [t_col], 1
  test r12d, 1 << 9                               ; (from the readback: none seen; PBEND after
  jz .c3_done                                     ; it when it took a row's last, c_rowend)
  mov dword [t_rb], 1
  jmp .c3_done
.wrd_pop1:
  test r12d, 1 << 9
  jnz .wrd_rbpop
  EMIT c_wrd_pop
  jmp .c3_done
.wrd_rbpop:                                       ; POP + bit 9: the readback's next pixel, not
  PATCH P_IMM, r12d                               ; the FIFO (h_rbword: u.hi 83's texture loops;
  EMIT c_wrd_rbpop                                ; tools/re/repipe/cp.c rbword), PBEND after the
  mov dword [t_rb], 1                             ; uop when it took a row's last (c_rowend)
.c3_done:
  ; the conversion of a FIFO word (P_A still names the destination), or of a readback word
  test r12d, 1 << 18
  jnz .cv_fifo
  FIELD eax, r12d, 8, 7
  jz .cv_fifo                                     ; a PEEK
  cmp eax, 2
  jne .cv_done                                    ; (a register, a shadow stage: not the FIFO; 2 is
                                                  ; a PEEK of the readback, converted as a POP)
.cv_fifo:
  FIELD eax, r12d, 15, 7
  cmp eax, 7
  jne .cv_int
  mov eax, r12d
  and eax, 15 << 11
  cmp eax, 6 << 11
  je .cv_emit                                     ; 111 + 13 + 12: a raw double's second word
  test r12d, 1 << 13
  jz .cv_nraw
  test r12d, 1 << 14
  jnz .cv_emit                                    ; 111 + 14 + 13: a 16-bit integer packed
  jmp .cv_done                                    ; 111 + 13: the word as it is
.cv_nraw:
  test r12d, 3 << 11 | 1 << 14
  jz .cv_done                                     ; 111 alone: as it is
  jmp .cv_emit
.cv_int:                                          ; integers: always
.cv_emit:
  PATCH P_IMM, r12d
  EMIT c_conv
.cv_done:
  cmp dword [t_scmd], 0
  je .no_scmd
  cmp dword [t_scmd], 1
  jne .strm_d
  EMIT c_scmd_d                                   ; (P_A is dval)
  jmp .ctl_done
.strm_d:
  FIELD eax, r12d, 28, 1
  PATCH P_B, eax
  EMIT c_strm_d
.ctl_done:
  mov dword [t_scmd], 0
  call wr_next
  jmp .after
.no_scmd:
  cmp dword [t_dend], 0
  jne .c3_end
  call wr_all
  call wr_shadow
  call wr_next
  jmp .after
.c3_end:
  mov dword [t_dend], 0
  FIELD eax, r12d, 28, 1                          ; (.ALL: to every GE)
  PATCH P_B, eax
  test r12d, 1 << 19
  jz .c3_end_plain
  EMIT c_shcmd_d
.c3_end_plain:
  EMIT c_end_dval
  call wr_next

.after:                                           ; what follows this uop
  xor r13d, r13d                                  ; (not a branch)
  mov dword [t_br], 0
  mov dword [t_ib], 0
  jmp .follow
.after_branch:
  mov dword [t_br], 1
.follow:
  ; the uop took readback pixels: if it took a row's last, PBEND now (before a delay slot's
  ; branch or a STOP: cp.c cp_run, rowend)
  cmp dword [t_rb], 0
  je .no_rb
  mov dword [t_rb], 0
  EMIT c_rowend
.no_rb:
  ; a WR.D POP.SW: if it took a pixel-buffer column's last field, PBCONTINUE or PBEND now (the
  ; same way: cp.c cp_run, colend)
  cmp dword [t_col], 0
  je .no_col
  mov dword [t_col], 0
  EMIT c_colend
.no_col:
  ; the uop ran in a STOP's delay slot: the command ends here
  cmp dword [t_stop], 0
  je .no_stop
  EMIT c_done
  jmp .finish
.no_stop:
  ; in a branch's delay slot: a taken branch goes now (a STOP in the slot ends the command
  ; after the target's uop, not the next address's: cp.c)
  cmp dword [t_dly], 0
  je .no_dly
  mov eax, [t_tgt]
  PATCH P_PC, eax
  FIELD eax, r12d, 29, 7
  mov ecx, 0b10100010
  bt ecx, eax
  jc .dly_stop
  EMIT c_after_delay
  jmp .dly_done
.dly_stop:
  EMIT c_after_delay_stop
.dly_done:
  mov dword [t_dly], 0
.no_dly:
  ; a .I branch: taken, to its target now, nothing pending (its condition is in cp_t.tmp;
  ; a branch sits in a delay slot only after an untaken .I one, so none is pending here)
  cmp dword [t_ib], 0
  je .no_ib
  mov eax, [t_itgt]
  PATCH P_PC, eax
  EMIT c_after_delay
  mov dword [t_ib], 0
.no_ib:
  ; this uop's own STOP / branch apply to the next one
  FIELD eax, r12d, 29, 7
  mov ecx, 0b10100010
  bt ecx, eax
  setc al
  movzx eax, al
  mov [t_stop], eax
  cmp dword [t_br], 0
  je .next
  mov dword [t_dly], 1
  mov [t_tgt], r13d
.next:
  inc dword [t_pc]
  cmp dword [t_n], BLOCK_UOPS
  jb .uop
  mov eax, [t_pc]                                 ; (only between uops with nothing pending)
  cmp dword [t_stop], 0
  jne .uop
  cmp dword [t_dly], 0
  jne .uop
  PATCH P_PC, eax
  EMIT c_exit
.finish:
  mov rax, r14
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; rbrun_try (translate, at a WR.D: r12d = the uop) -> eax = 1 when it made the uops from t_pc one
; c_rbrun: WR.D.ALL [s], OUT, POP with bit 9 (the readback's pixels: u.hi 83's frame-buffer copies,
; 32 a packet) and nothing else - no SH, .NEXT, .26, STOP or POP.SW - on slots s, s + 1, ... in
; consecutive uops, two or more, the first neither a delay slot's nor a STOP's.  t_pc and t_n are
; then at the run's last uop.  Each of them would have been c_wrd_rbpop, c_conv (when the format
; converts: .cv_fifo's test), c_all and c_rowend, three helper calls a pixel (shad: 262,144 a copy).
HOT
rbrun_try:
  xor eax, eax
  cmp dword [t_dly], 0
  jne .no
  cmp dword [t_stop], 0
  jne .no
  mov ecx, r12d
  and ecx, 3 << 30 | 1 << 29 | 1 << 28 | 1 << 27 | 1 << 26 | 1 << 20 | 1 << 19 | 1 << 18 | 1 << 9 | 1 << 8
  cmp ecx, 3 << 30 | 1 << 28 | 1 << 20 | 1 << 18 | 1 << 9
  jne .no
  mov r8d, [t_pc]
  mov r9d, r12d
  mov edx, 1                                      ; the run so far
  mov r10, [cur]
.more:
  FIELD ecx, r9d, 21, 0x1f
  cmp ecx, 31
  jae .counted                                    ; (slot 31 is the last)
  add r9d, 1 << 21                                ; the next slot's uop, next in the RAM?
  lea ecx, [r8 + rdx]
  and ecx, CP_RAM_WORDS - 1
  cmp [r10 + cp_t.ram + rcx*4], r9d
  jne .counted
  inc edx
  jmp .more
.counted:
  cmp edx, 2
  jb .no
  mov r11d, 1                                     ; the conversion: .cv_fifo's test, for a POP
  FIELD eax, r12d, 15, 7
  cmp eax, 7
  jne .conv                                       ; an integer: always
  mov eax, r12d
  and eax, 15 << 11
  cmp eax, 6 << 11
  je .conv                                        ; a raw double's second word
  test r12d, 1 << 13
  jz .nraw
  test r12d, 1 << 14
  jnz .conv                                       ; a 16-bit integer packed
  jmp .noconv                                     ; the word as it is
.nraw:
  test r12d, 3 << 11 | 1 << 14
  jnz .conv
.noconv:
  xor r11d, r11d
.conv:
  push rdx
  push rsi
  push rdi
  shl r11d, 8
  or r11d, edx
  PATCH P_N, r11d
  PATCH P_IMM, r12d
  EMIT c_rbrun                                    ; (P_PC / P_PST / P_TGT: set_wait's, the first's)
  pop rdi
  pop rsi
  pop rdx
  dec edx
  add [t_pc], edx                                 ; (translate's .next steps past the last)
  add [t_n], edx
  mov eax, 1
.no:
  ret

; u32 h_rbrun(cp_t *rcx, u32 uop edx, u32 n | conv << 8 r8d): c_rbrun - for each of the n uops
; from uop on (slot + 1 each), what c_wrd_rbpop, c_conv (when conv), c_all and c_rowend did: the
; readback's next pixel's word (h_rbword, taken) into the slot and its mask bit, its conversion
; (h_conv), the slot into every GE's packet (h_all), and the row's end.  -> eax = the uops done;
; status set when it stopped: NEEDDATA / ROWEND from h_rbword at uop eax (not done), or ROWEND
; when uop eax - 1 took a row's last pixel.
h_rbrun:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, rcx
  mov r12d, edx                                   ; the uop
  movzx r13d, r8b                                 ; n
  shr r8d, 8
  mov r14d, r8d                                   ; conv
  xor esi, esi                                    ; the uops done
.uop:
  mov rcx, rbx
  mov edx, r12d
  mov r8d, 1
  call h_rbword
  cmp dword [rbx + cp_t.status], 0
  jne .out                                        ; (no pixel: this uop waits)
  FIELD edi, r12d, 21, 0x1f                       ; its slot
  mov [rbx + cp_t.slots + rdi*4], eax
  mov ecx, 1
  shlx ecx, ecx, edi
  or [rbx + cp_t.mask], ecx
  test r14d, r14d
  jz .all
  mov rcx, rbx
  mov edx, r12d
  mov r8d, eax
  call h_conv
  mov [rbx + cp_t.slots + rdi*4], eax
.all:
  mov rcx, rbx
  mov edx, edi
  call h_all
  inc esi
  cmp dword [rbx + cp_t.rowend], 0
  jne .rowend
  add r12d, 1 << 21
  cmp esi, r13d
  jb .uop
  jmp .out
.rowend:                                          ; (c_rowend)
  mov dword [rbx + cp_t.rowend], 0
  mov dword [rbx + cp_t.status], CP_STATUS_ROWEND
.out:
  mov eax, esi
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ── texture copies skipped (2026-11-26, Ty: "Try skipping the GEs' texel loops"; gfx/i860jit.asm
; tc_hook has the GE side) ────────────────────────────────────────────────────────────────────────
; u.hi 83 with one component and [0][05] set is the depth copy into texture memory (shad's shadow maps:
; docs/re-cp.md "Frame buffer to texture memory").  Its loop turns every pixel of the read into a
; stand-in and broadcasts 16 packets a row of them (8,192 for 512 x 512); the GEs pack the stand-ins
; into texels, and the raster stage makes the real ones from the frame buffer's depths on the GPU
; (raster.asm tc_word).  With g_tcopy set, where the CP RAM holds IRIX 6.2's uops (tc_cp_sig), the
; loop's rows are skipped: the read taken off the queue row by row as the loop would have taken it,
; the registers and packets as its last send left them, and on to the 0x2C8.  The GEs, who are inside
; their own rows already, see the 0x2C8 where the first row's packet would be, and skip theirs
; (i860jit.asm tc_hook); GE 0's tells the raster stage the copy (tc_bulk).  Anything but one whole
; fresh read of the loop's rows runs the loop itself, and the GEs then run theirs.

; u32 h_tcopy(cp_t *rcx): c_tcopy's helper.  The uops it stands for first (MOV PBCOUNT, 2; MOV PBEND,
; loc_4e52).  status NEEDDATA: the read isn't queued yet (the merge queues it as it replays GE 0).
; Else cp_t.pc is where to go on: TC_CP_DONE (rows skipped) or the loop's BR with its delay slot.
h_tcopy:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov dword [rbx + cp_t.reg + REG_PBCOUNT * 4], 2
  mov dword [rbx + cp_t.reg + REG_PBEND * 4], TC_CP_PBEND
  cmp dword [rbx + cp_t.rbn], 0
  jne .have
  cmp dword [g_gw_on], 0                          ; (as rb_take: with the GEs on threads of their
  je .wait                                        ; own, a send not merged yet may queue it)
  call gw_busy
  test rax, rax
  jz .wait
  call gw_drain
  cmp dword [rbx + cp_t.rbn], 0
  jne .have
.wait:
  call bus_unstick                                ; (a read waiting for the output bus: pipe.asm)
  test eax, eax
  jz .need
  cmp dword [rbx + cp_t.rbn], 0
  jne .have
.need:
  mov dword [rbx + cp_t.status], CP_STATUS_NEEDDATA
  jmp .out
.have:
  mov esi, [rbx + cp_t.reg + REG_CTR1 * 4]        ; the loop's rows: CTR0 + 1, then 256 for each
  shl esi, 8                                      ; CTR1
  add esi, [rbx + cp_t.reg + REG_CTR0 * 4]
  inc esi
  cmp dword [rbx + cp_t.rbn], 1                   ; one read, at its first pixel, of those rows
  jne .loop
  mov eax, [rbx + cp_t.rbh]
  shl eax, RBQ_SH
  lea r10, [rbx + cp_t.rbq + rax]
  mov eax, [rbx + cp_t.rbx]
  cmp eax, [r10]
  jne .loop
  mov eax, [rbx + cp_t.rby]
  cmp eax, [r10 + 8]
  jne .loop
  mov eax, [r10 + 12]
  sub eax, [r10 + 8]
  mov ecx, eax                                    ; |y1 - y0| + 1
  sar ecx, 31
  xor eax, ecx
  sub eax, ecx
  inc eax
  cmp eax, esi
  jne .loop
  mov eax, [r10]                                  ; rightwards from the screen, as wide as it is high
  test eax, eax                                   ; (the raster's strips are N x N: tc_word), whole
  js .loop                                        ; chunks
  cmp eax, [r10 + 4]
  jg .loop
  mov ecx, [rbx + cp_t.reg + 0x25 * 4]
  inc ecx
  cmp ecx, esi
  jne .loop
  imul ecx, esi
  test ecx, 63
  jnz .loop
  shr ecx, 6
  mov [g_tc_chunks], ecx                          ; 64 texels a chunk
  add eax, [rbx + cp_t.reg + 0x24 * 4]            ; x0: the row starts [0x24] pixels in (rb_take)
  mov [g_tc_x0], eax
  mov edi, esi
.row:                                             ; the rows taken, the read off the queue after
  mov eax, [rbx + cp_t.rbh]                       ; the last (rb_nextrow)
  shl eax, RBQ_SH
  lea r10, [rbx + cp_t.rbq + rax]
  call rb_nextrow
  dec edi
  jnz .row
  mov dword [rbx + cp_t.rowend], 0
  mov dword [rbx + cp_t.reg + REG_CTR0 * 4], 0    ; the counts run out
  mov dword [rbx + cp_t.reg + REG_CTR1 * 4], 0
  cmp esi, 1
  jbe .packets
  mov dword [rbx + cp_t.reg + 0x18 * 4], 1        ; [0][18]: set before every row but the first
.packets:
  lea rdi, [rbx + cp_t.pkts]                      ; as the last send leaves them (h_end): every
  mov ecx, [rbx + cp_t.nge]                       ; GE's packet empty, and the current one
  imul ecx, ecx, PKT_DW
  xor eax, eax
  rep stosd
  lea rdi, [rbx + cp_t.slots]
  mov ecx, PKT_DW
  rep stosd
  mov dword [rbx + cp_t.pc], TC_CP_DONE
  mov dword [rbx + cp_t.pst], 0
  mov dword [rbx + cp_t.ptgt], 0
  jmp .out
.loop:                                            ; the loop after all: BR loc_4e2f, its SYNC in
  mov dword [rbx + cp_t.pc], TC_CP + 3            ; the delay slot
  mov dword [rbx + cp_t.pst], 2
  mov dword [rbx + cp_t.ptgt], TC_CP_LOOP
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; tc_cp_sig (translate: rbx = cp_t) -> eax = 1 when the CP RAM holds IRIX 6.2's depth copy loop from
; TC_CP - 1 on (tc_cp_words); rcx, rdx, r8 scratch
tc_cp_sig:
  xor ecx, ecx
.w:
  lea eax, [rcx + TC_CP - 1]
  and eax, CP_RAM_WORDS - 1
  mov edx, [rbx + cp_t.ram + rax*4]
  lea r8, [tc_cp_words]
  cmp edx, [r8 + rcx*4]
  jne .no
  inc ecx
  cmp ecx, TC_CP_N
  jb .w
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret
section .rdata
align 4
tc_cp_words:                                      ; IRIX 6.2's cp.u from 0x4E23 to 0x4E5B
            dd 0x04500000, 0x02680002, 0x026C4E52, 0x40004E2F, 0x90000000, 0x02600001, 0x024C00FF
            dd 0x40004E2F, 0x90000000, 0x02600001, 0x064C0000, 0x90000000, 0xD0153A00, 0xD0353A00
            dd 0xD0553A00, 0xD0753A00, 0xD0953A00, 0xD0B53A00, 0xD0D53A00, 0xD0F53A00, 0xD1153A00
            dd 0xD1353A00, 0xD1553A00, 0xD1753A00, 0xD1953A00, 0xD1B53A00, 0xD1D53A00, 0xD1F53A00
            dd 0xD2153A00, 0xD2353A00, 0xD2553A00, 0xD2753A00, 0xD2953A00, 0xD2B53A00, 0xD2D53A00
            dd 0xD2F53A00, 0xD3153A00, 0xD3353A00, 0xD3553A00, 0xD3753A00, 0xD3953A00, 0xD3B53A00
            dd 0xD3D53A00, 0xD3F53A00, 0x943002C4, 0x40004E2F, 0x90000000, 0x90000000, 0x943002C4
            dd 0x69C04E2C, 0x6A004E28, 0x06500000, 0x90000000, 0x90100001, 0x80100000, 0xB0000000
            dd 0x943002C8
TC_CP_N     equ ($ - tc_cp_words) / 4
section .text

; wr_dest(r12d = a WR uop, ecx = its slot): P_A / P_B for where it writes - the packet slot
; (OUT, bit 20: with its mask bit), else the slot's shadow stage 0 (bit 19 alone), else the
; latch.  wr_shadow: after it, a WR with 19 + OUT copies the slot to its shadow.
wr_dest:
  test r12d, 1 << 20
  jnz .slot
  test r12d, 1 << 19
  jnz .shadow
  PATCH P_B, 0                                    ; no destination bits: the latch
  PATCH P_A, cp_t.latch
  ret
.shadow:
  PATCH P_B, 0
  lea ecx, [rcx*4 + cp_t.shadow]
  PATCH P_A, ecx
  ret
.slot:
  mov eax, 1
  shl eax, cl
  PATCH P_B, eax
  lea ecx, [rcx*4 + cp_t.slots]
  PATCH P_A, ecx
  ret
; wr_all: after a WR with OUT and .ALL, the slot into every GE's packet.  wr_next: after a WR
; with .NEXT, the next GE.  ctr8: after a MOV / POP into CTR0 or CTR1, 8 bits of it.
wr_all:
  mov eax, r12d
  and eax, 1 << 28 | 1 << 20
  cmp eax, 1 << 28 | 1 << 20
  jne .no
  FIELD eax, r12d, 21, 0x1f
  PATCH P_IMM, eax
  EMIT c_all
.no:
  ret
wr_next:
  test r12d, 1 << 27
  jz .no
  EMIT c_step
.no:
  ret
ctr8:
  FIELD eax, r12d, 18, 0x7f
  cmp eax, REG_CTR0
  je .yes
  cmp eax, REG_CTR1
  jne .no
.yes:
  EMIT c_ctr8                                     ; (P_A is still the register)
.no:
  ret
wr_shadow:
  mov eax, r12d
  and eax, 3 << 19
  cmp eax, 3 << 19
  jne .no
  FIELD ecx, r12d, 21, 0x1f
  lea eax, [rcx*4 + cp_t.slots]
  PATCH P_A, eax
  lea eax, [rcx*4 + cp_t.shadow]
  PATCH P_IMM, eax
  EMIT c_shadow
.no:
  ret

; ── runtime ─────────────────────────────────────────────────────────────────────────────────────

; void cp_init(cp_t *rcx, ge_t **ges rdx, u32 n r8d)
cp_init:
  push rdi
  push rsi
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov rdi, rcx
  mov rcx, cp_t_size
  xor eax, eax
  rep stosb
  mov [rbx + cp_t.nge], r8d
  lea rdi, [rbx + cp_t.ges]
  mov ecx, r8d
  rep movsq
  cmp qword [arena], 0
  jne .have
  MEM_GET ARENA_SIZE, MEM_CODE, "CP's translated code"
  mov [arena], rax
.have:
  call flush_all
  add rsp, 32
  pop rbx
  pop rsi
  pop rdi
  ret

; flush_all(): drop every translation (the arena from its start, the hash empty)
flush_all:
  push rdi
  mov rax, [arena]
  mov [arena_ptr], rax
  mov rdi, [hash_ptr]
  mov ecx, HASH_SIZE * 3
  xor eax, eax
  rep stosq
  pop rdi
  ret

; void cp_load(cp_t *rcx, u32 word addr edx, u32 *words r8, u32 n r9d)
cp_load:
  push rsi
  push rdi
  and edx, CP_RAM_WORDS - 1
  lea rdi, [rcx + cp_t.ram + rdx*4]
  mov rsi, r8
  mov eax, CP_RAM_WORDS
  sub eax, edx
  cmp r9d, eax
  jbe .n
  mov r9d, eax
.n:
  push rcx
  mov ecx, r9d
  rep movsd
  pop rcx
  mov dword [rcx + cp_t.loaded], 1
  mov dword [rcx + cp_t.flush], 1
  pop rdi
  pop rsi
  ret

; void cp_fifo(cp_t *rcx, u32 tag edx, u32 data r8d)
cp_fifo:
  cmp dword [rcx + cp_t.fn], CP_FIFO_MAX
  jae .full
  mov eax, [rcx + cp_t.ftail]
  mov r9, [fifo_ptr]
  mov [r9 + rax*8], edx
  mov [r9 + rax*8 + 4], r8d
  inc eax
  and eax, CP_FIFO_MAX - 1
  mov [rcx + cp_t.ftail], eax
  inc dword [rcx + cp_t.fn]
.full:
  ret

; u32 h_pop(cp_t *rcx): the next data word (status NEEDDATA / ABANDON when there is none)
h_pop:
  cmp dword [rcx + cp_t.first_ok], 0
  je .fifo
  mov dword [rcx + cp_t.first_ok], 0
  mov eax, [rcx + cp_t.first]
  ret
.fifo:
  cmp dword [rcx + cp_t.fn], 0
  jne .have
  mov dword [rcx + cp_t.status], CP_STATUS_NEEDDATA
  xor eax, eax
  ret
.have:
  mov eax, [rcx + cp_t.fhead]
  mov rdx, [fifo_ptr]
  cmp dword [rdx + rax*8], 0
  je .data
  mov dword [rcx + cp_t.status], CP_STATUS_ABANDON
  xor eax, eax
  ret
.data:
  mov edx, [rdx + rax*8 + 4]
  inc eax
  and eax, CP_FIFO_MAX - 1
  mov [rcx + cp_t.fhead], eax
  dec dword [rcx + cp_t.fn]
  mov eax, edx
  ret

; u32 h_pbpop(cp_t *rcx, u32 uop edx): a WR.D POP.SW (see the header).  With bit 9 the readback's
; next pixel's word (h_rbword; none seen), else the FIFO's: while the pixel buffer is armed with
; PBCOUNT 3, the float path's next field (tools/re/repipe/cp.c pbfield; docs/re-cp.md "The float
; path's fields"): field k (cp_t.fk) reads [3][05] byte k bits at the stream's place - cp_t.fword's
; low cp_t.fbits bits, then the FIFO's next words, through the swap modes (h_swap) - and moves the
; place on [3][06] byte k bits (each past 64 taken as 64, logged once), every word it needs there
; before any is taken (status NEEDDATA / ABANDON as h_pop, nothing taken: the uop retries); byte
; j of its value by nibble j of its order word [3][01 + k]: code 1 the field's 8 bits from 4 x
; nibble (4 + j) bits after its first, 3 zero, 4 / 5 [3][00] bits 7:0 / 15:8, others zero (logged
; once).  k counts to [3][00] bits 31:28 (at most 3).  INFERRED 2026-12-04 from IRIX 6.2
; libGLcore's float-path table; until then a field was [3][05] bits (at most 32) cut from one
; word, repeated down to bit 0, and gt4's GLperf texture (one 64-bit field a texel) hung the pipe.
; Not a field, with [3][0a] bit 21 set (.pair: u.lo AF's two-word rows, glBitmap under a skip that
; isn't a whole word; tools/re/repipe/cp.c pbpair, docs/re-cp.md, INFERRED 2026-12-04): the next
; two words through the swap modes, both there before either is taken, and the 32 bits [3][00]
; bits 20:16 into them (before, a word: gt5's GLperf bitmaps hung the pipe).
; Otherwise the next word.  Armed with PBCOUNT 3 each counts in the column, and the column's last
; sets cp_t.colend (c_colend after the uop).  X's text: 1 field of 32 bits, order word 0x02461111,
; a word; u.hi 5F (glTexImage2D, RGBA bytes): 4 of 8, 0x1111.
h_pbpop:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx                                    ; (the uop)
  xor edi, edi                                    ; edi: armed with PBCOUNT 3
  cmp dword [rbx + cp_t.pbn], 0
  je .src
  cmp dword [rbx + cp_t.reg + REG_PBCOUNT * 4], 3
  jne .src
  mov edi, 1
.src:
  test esi, 1 << 9
  jnz .rb
  test edi, edi
  jnz .field
  test dword [rbx + cp_t.reg + 0x6a * 4], 1 << 21
  jnz .pair
  mov rcx, rbx                                    ; the next word
  call h_pop
  cmp dword [rbx + cp_t.status], 0
  jne .out
.swap:
  mov rcx, rbx
  mov edx, eax
  call h_swap
  jmp .count
.rb:
  mov rcx, rbx
  mov edx, esi
  mov r8d, 1
  call h_rbword
  cmp dword [rbx + cp_t.status], 0
  jne .out
  jmp .swap
.field:                                           ; r15 k, r12 its bits w, r13 its move a
  mov r15d, [rbx + cp_t.fk]
  lea ecx, [r15 * 8]
  FIELD r12d, [rbx + cp_t.reg + 0x65 * 4], cl, 0xff
  FIELD r13d, [rbx + cp_t.reg + 0x66 * 4], cl, 0xff
  cmp r12d, 64
  ja .f_big
  cmp r13d, 64
  jbe .f_sized
.f_big:
  mov ecx, F_SEEN_BIG
  mov edx, r12d
  shl edx, 8
  or edx, r13d                                    ; (logged as w << 8 | a)
  call f_note
  mov eax, 64
  cmp r12d, eax
  cmova r12d, eax
  cmp r13d, eax
  cmova r13d, eax
.f_sized:
  mov eax, r12d                                   ; the words wanted past cp_t.fword's bits for
  cmp eax, r13d                                   ; max(w, a) bits: data in the FIFO (the command's
  cmovb eax, r13d                                 ; first word one of them), or nothing is taken
  sub eax, [rbx + cp_t.fbits]
  jbe .f_have
  add eax, 31
  shr eax, 5
  sub eax, [rbx + cp_t.first_ok]
  jbe .f_have
  xor ecx, ecx
  mov r8d, [rbx + cp_t.fhead]
.f_need:
  cmp ecx, [rbx + cp_t.fn]
  jae .f_needdata
  lea edx, [r8 + rcx]
  and edx, CP_FIFO_MAX - 1
  shl edx, 3
  add rdx, [fifo_ptr]
  cmp dword [rdx], 0
  jne .f_abandon
  inc ecx
  cmp ecx, eax
  jb .f_need
  jmp .f_have
.f_needdata:
  mov dword [rbx + cp_t.status], CP_STATUS_NEEDDATA
  jmp .out
.f_abandon:
  mov dword [rbx + cp_t.status], CP_STATUS_ABANDON
  jmp .out
.pair:                                            ; [3][0a] bit 21: u.lo AF's two-word rows (see
  mov eax, 2                                      ; the header): two words through the swap modes,
  sub eax, [rbx + cp_t.first_ok]                  ; both there before either is taken, and the
  xor ecx, ecx                                    ; 32 bits [3][00] bits 20:16 into them
  mov r8d, [rbx + cp_t.fhead]
.p_need:
  cmp ecx, eax
  jae .p_have
  cmp ecx, [rbx + cp_t.fn]
  jae .f_needdata
  lea edx, [r8 + rcx]
  and edx, CP_FIFO_MAX - 1
  shl edx, 3
  add rdx, [fifo_ptr]
  cmp dword [rdx], 0
  jne .f_abandon
  inc ecx
  jmp .p_need
.p_have:
  mov rcx, rbx
  call h_pop
  mov rcx, rbx
  mov edx, eax
  call h_swap
  mov r12d, eax                                   ; (the first word: bits 63:32)
  mov rcx, rbx
  call h_pop
  mov rcx, rbx
  mov edx, eax
  call h_swap
  mov eax, eax
  shl r12, 32
  or rax, r12
  FIELD ecx, [rbx + cp_t.reg + 0x60 * 4], 16, 31
  shl rax, cl
  shr rax, 32
  jmp .count
.f_have:                                          ; r14: the field from bit 63; r9d its bits so
  xor r14d, r14d                                  ; far, r10d the next word ahead (h_swap keeps
  xor r9d, r9d                                    ; r9-r11)
  xor r10d, r10d
  mov eax, [rbx + cp_t.fbits]
  test eax, eax
  jz .f_word
  mov edx, [rbx + cp_t.fword]                     ; first cp_t.fword's bits, from the top
  mov ecx, 32
  sub ecx, eax
  shl edx, cl
  mov r11d, eax
  jmp .f_chunk
.f_word:
  cmp r9d, r12d
  jae .f_got
  mov eax, r10d                                   ; word r10 ahead: the command's first word,
  cmp dword [rbx + cp_t.first_ok], 0              ; then the FIFO's
  je .f_fifo
  test eax, eax
  jnz .f_later
  mov edx, [rbx + cp_t.first]
  jmp .f_swap
.f_later:
  dec eax
.f_fifo:
  add eax, [rbx + cp_t.fhead]
  and eax, CP_FIFO_MAX - 1
  mov rdx, [fifo_ptr]
  mov edx, [rdx + rax*8 + 4]
.f_swap:
  mov rcx, rbx
  call h_swap
  mov edx, eax
  inc r10d
  mov r11d, 32
.f_chunk:                                         ; edx: bits from its top, r11d of them; take
  mov eax, r12d                                   ; t = min(r11d, w - r9d)
  sub eax, r9d
  jbe .f_got
  cmp eax, r11d
  cmova eax, r11d
  mov ecx, 32
  sub ecx, eax
  shr edx, cl
  mov ecx, 64
  sub ecx, r9d
  sub ecx, eax
  shl rdx, cl
  or r14, rdx
  add r9d, eax
  jmp .f_word
.f_got:
  mov r9d, r13d                                   ; the place moves on a bits (every word is there)
.f_move:
  test r9d, r9d
  jz .f_value
  cmp dword [rbx + cp_t.fbits], 0
  jne .f_mv
  mov rcx, rbx
  call h_pop
  mov rcx, rbx
  mov edx, eax
  call h_swap
  mov [rbx + cp_t.fword], eax
  mov dword [rbx + cp_t.fbits], 32
.f_mv:
  mov eax, [rbx + cp_t.fbits]
  cmp eax, r9d
  cmova eax, r9d
  sub [rbx + cp_t.fbits], eax
  sub r9d, eax
  jmp .f_move
.f_value:                                         ; the value's bytes by the order word (r8d)
  mov r8d, [rbx + cp_t.reg + 0x61 * 4 + r15 * 4]
  xor eax, eax
  xor r10d, r10d                                  ; r10d: j
.f_byte:
  lea r11d, [r10 * 4]
  mov ecx, r11d
  FIELD edx, r8d, cl, 15                          ; its code
  cmp edx, 1
  je .f_c1
  cmp edx, 4
  je .f_c4
  cmp edx, 5
  je .f_c5
  cmp edx, 3
  je .f_c3
  mov ecx, F_SEEN_CODE
  mov edx, r8d
  call f_note
.f_c3:
  xor edx, edx
  jmp .f_put
.f_c1:
  lea ecx, [r11 + 16]                             ; the field's 8 bits from 4 x nibble (4 + j)
  FIELD edx, r8d, cl, 15
  lea ecx, [rdx * 4]
  mov rdx, r14
  shl rdx, cl
  shr rdx, 56
  jmp .f_put
.f_c4:
  movzx edx, byte [rbx + cp_t.reg + 0x60 * 4]
  jmp .f_put
.f_c5:
  movzx edx, byte [rbx + cp_t.reg + 0x60 * 4 + 1]
.f_put:
  lea ecx, [r10 * 8]
  shl edx, cl
  or eax, edx
  inc r10d
  cmp r10d, 4
  jb .f_byte
.next_field:
  mov ecx, [rbx + cp_t.reg + 0x60 * 4]            ; k + 1, mod [3][00] bits 31:28 + 1 (at most 4)
  shr ecx, 28
  cmp ecx, 3
  jbe .nf
  mov ecx, 3
.nf:
  mov edx, [rbx + cp_t.fk]
  inc edx
  cmp edx, ecx
  jbe .nf_ok
  xor edx, edx
.nf_ok:
  mov [rbx + cp_t.fk], edx
.count:
  test edi, edi
  jz .out
  dec dword [rbx + cp_t.pbn]
  cmp dword [rbx + cp_t.pbn], 1
  jne .out
  mov dword [rbx + cp_t.colend], 1
.out:
  add rsp, 32
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; f_note(rbx = cp_t, ecx = cp_t.seen bit, edx = the value): u_note's, for the float path's fields
; (h_pbpop): a field past 64 bits (bit F_SEEN_BIG, w << 8 | a) or an order word code not 1, 3, 4
; or 5 (bit F_SEEN_CODE, the order word); every register kept
F_SEEN_BIG              equ 25
F_SEEN_CODE             equ 26
f_note:
  bts dword [rbx + cp_t.seen], ecx
  jc .no
  push rax
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  sub rsp, 32
  ; (the value)
  LOG "cp: float path case not modelled (a field past 64 bits, taken as 64; or an order word ", \
      "code not 1, 3-5, taken as 3): ", HEX32 dword [rsp + 64], NL
  add rsp, 32
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
.no:
  ret

; u32 h_colend(cp_t *rcx): a WR.D POP.SW took a pixel-buffer column's last field (h_pbpop, c_colend):
; the rest of its word is padding.  After the last column (0x68 = 0) the CP goes on at PBEND, which
; clears, and the columns disarm; otherwise 0x68 counts down, the next column starts, and PBCONTINUE.
; Returns where (0: not set, on at the next uop)
h_colend:
  xor eax, eax
  mov [rcx + cp_t.colend], eax
  mov [rcx + cp_t.fbits], eax
  mov [rcx + cp_t.fk], eax
  cmp [rcx + cp_t.reg + REG_PBCOL * 4], eax
  jne .next
  mov [rcx + cp_t.pbn], eax
  mov [rcx + cp_t.pbnew], eax
  mov edx, eax
  mov eax, [rcx + cp_t.reg + REG_PBEND * 4]
  mov [rcx + cp_t.reg + REG_PBEND * 4], edx
  ret
.next:
  dec dword [rcx + cp_t.reg + REG_PBCOL * 4]
  mov edx, [rcx + cp_t.reg + 0x60 * 4]            ; (as c_pbarm)
  shr edx, 28
  cmp edx, 3
  jbe .fields
  mov edx, 3
.fields:
  inc edx
  mov eax, [rcx + cp_t.reg + REG_PBROWS * 4]
  inc eax
  imul eax, edx
  inc eax
  mov [rcx + cp_t.pbn], eax
  mov eax, [rcx + cp_t.reg + REG_PBCONTINUE * 4]
  ret

; void h_strm(cp_t *rcx, u32 entries edx, u32 all r8d): WR.26 [08], the stream entries that the current
; GE's packet has (or every GE's): the end of the context restore (p.hi 19)
h_strm:
  and edx, 31
  mov [rcx + cp_t.strm], edx
  test r8d, r8d
  jz .done
  xor eax, eax
.ge:
  cmp eax, [rcx + cp_t.nge]
  jae .done
  imul r10d, eax, PKT_DW * 4
  mov [rcx + r10 + cp_t.pkts + 33 * 4], edx       ; (after the slots and their mask)
  inc eax
  jmp .ge
.done:
  ret

; void h_suspend(cp_t *rcx): a privileged command interrupts the handler at a POP.  What it has
; besides the registers goes into the ones that the context switch saves (p.hi 15) and restores
; (p.hi 19), for the command may be that and other contexts' commands follow: cp.c, suspend, has the
; reasoning and the layout.  h_resume takes it back
h_suspend:
  mov eax, [rcx + cp_t.pc]                        ; PC: the POP's uop; its high half the target of
  test dword [rcx + cp_t.pst], 2                  ; a taken branch in whose delay slot it is
  jz .pc
  mov edx, [rcx + cp_t.ptgt]
  shl edx, 16
  or eax, edx
.pc:
  mov [rcx + cp_t.reg + REG_PC * 4], eax
  movzx eax, word [rcx + cp_t.pbn]                ; the column's fields left + 1; the rows unpacked
  mov edx, [rcx + cp_t.urows]
  shl edx, 16
  or eax, edx
  mov [rcx + cp_t.reg + REG_PU0 * 4], eax
  movzx eax, word [rcx + cp_t.ucol]               ; the row's pixels unpacked; the rows' pad
  mov edx, [rcx + cp_t.reg + 0x77 * 4]
  shl edx, 16
  or eax, edx
  mov [rcx + cp_t.reg + REG_PU1 * 4], eax
  mov r8d, [rcx + cp_t.uword]                     ; the word being cut and its bits left: the
  mov edx, [rcx + cp_t.ubits]                     ; unpacker's, or a field's
  movzx eax, word [rcx + cp_t.uskip]
  test edx, edx
  jnz .word
  mov r8d, [rcx + cp_t.fword]
  mov edx, [rcx + cp_t.fbits]
  bts eax, 25
.word:
  mov [rcx + cp_t.reg + REG_PU2 * 4], r8d
  shl edx, 16
  or eax, edx
  mov edx, [rcx + cp_t.fk]                        ; the pixel's next field; no pixel unpacked yet
  shl edx, 22
  or eax, edx
  mov edx, [rcx + cp_t.ustart]
  shl edx, 24
  or eax, edx
  bts eax, 31                                     ; (there is one)
  mov [rcx + cp_t.reg + REG_PU3 * 4], eax
  ret

; void h_resume(cp_t *rcx): POP RESTART took 3 (p.hi FD): the handler caught by the context switch
; goes on at PC, with what h_suspend put away.  Traces recorded before 2026-12-23 have nothing there:
; as before, a counted stream goes on armed and the rest starts afresh
h_resume:
  xor r9d, r9d
  mov eax, [rcx + cp_t.reg + REG_PC * 4]
  movzx edx, ax
  mov [rcx + cp_t.pc], edx
  shr eax, 16                                     ; (a taken branch pending)
  mov [rcx + cp_t.ptgt], eax
  setnz al
  movzx eax, al
  add eax, eax
  mov [rcx + cp_t.pst], eax
  mov [rcx + cp_t.priv], r9d
  mov [rcx + cp_t.first_ok], r9d
  mov eax, [rcx + cp_t.reg + REG_PU3 * 4]
  mov [rcx + cp_t.reg + REG_PU3 * 4], r9d
  test eax, eax
  jns .old
  mov edx, [rcx + cp_t.reg + REG_PU0 * 4]
  movzx r8d, dx
  mov [rcx + cp_t.pbn], r8d
  shr edx, 16
  mov [rcx + cp_t.urows], edx
  mov edx, [rcx + cp_t.reg + REG_PU1 * 4]
  movzx r8d, dx
  mov [rcx + cp_t.ucol], r8d
  shr edx, 16
  mov [rcx + cp_t.reg + 0x77 * 4], edx
  mov edx, [rcx + cp_t.reg + REG_PU2 * 4]
  mov [rcx + cp_t.uword], edx
  mov [rcx + cp_t.fword], edx
  movzx edx, ax
  mov [rcx + cp_t.uskip], edx
  FIELD edx, eax, 22, 3
  mov [rcx + cp_t.fk], edx
  FIELD edx, eax, 24, 1
  mov [rcx + cp_t.ustart], edx
  FIELD edx, eax, 16, 0x3f                        ; the bits left: the field's or the unpacker's
  mov [rcx + cp_t.fbits], edx
  mov [rcx + cp_t.ubits], r9d
  bt eax, 25
  jc .out
  mov [rcx + cp_t.fbits], r9d
  mov [rcx + cp_t.ubits], edx
.out:
  ret
.old:
  cmp dword [rcx + cp_t.reg + REG_PBCOUNT * 4], 2
  jne .out
  mov eax, [rcx + cp_t.reg + REG_PBROWS * 4]
  add eax, 2
  mov [rcx + cp_t.pbn], eax
  ret

; void h_pbchunk(cp_t *rcx): before a WR.D POP.SW on slot 0, not to all GEs, while the pixel buffer is
; armed with PBCOUNT 2 (see the header): a packet of a counted stream.  When 0x68 has run out, the status
; is PBDONE: on at PBEND.  Otherwise the packet is counted (not when the POP will fail: it retries)
h_pbchunk:
  cmp dword [rcx + cp_t.pbn], 0
  je .out                                         ; (unarmed)
  cmp dword [rcx + cp_t.reg + REG_PBCOUNT * 4], 2
  jne .out
  cmp dword [rcx + cp_t.reg + REG_PBCOL * 4], -1
  je .done
  cmp dword [rcx + cp_t.first_ok], 0
  jne .take
  cmp dword [rcx + cp_t.fn], 0
  je .out
  mov edx, [rcx + cp_t.fhead]
  shl edx, 3
  add rdx, [fifo_ptr]
  cmp dword [rdx], 0
  jne .out
.take:
  dec dword [rcx + cp_t.reg + REG_PBCOL * 4]
.out:
  ret
.done:
  mov dword [rcx + cp_t.status], CP_STATUS_PBDONE
  ret

; u32 h_peek(cp_t *rcx): the word the next POP would return, left in place (status NEEDDATA /
; ABANDON as h_pop)
h_peek:
  cmp dword [rcx + cp_t.first_ok], 0
  je .fifo
  mov eax, [rcx + cp_t.first]
  ret
.fifo:
  cmp dword [rcx + cp_t.fn], 0
  jne .have
  mov dword [rcx + cp_t.status], CP_STATUS_NEEDDATA
  xor eax, eax
  ret
.have:
  mov eax, [rcx + cp_t.fhead]
  shl eax, 3
  add rax, [fifo_ptr]
  cmp dword [rax], 0
  je .data
  mov dword [rcx + cp_t.status], CP_STATUS_ABANDON
  xor eax, eax
  ret
.data:
  mov eax, [rax + 4]
  ret

; u32 h_swap(cp_t *rcx, u32 word edx): a POP with bit 8 (tools/re/repipe/cp.c swap): with SWEN
; bit 0, SWSEL bit 0 reverses the bits, bit 1 swaps the bytes, bit 2 the halves; then SWBYTE
; bit 0 swaps the bytes.  (Each tested alone by the ide's CP2 Special Unpacking; together in
; this order: GUESS.)
h_swap:
  mov eax, edx
  test byte [rcx + cp_t.reg + 0x70 * 4], 1
  jz .bytes
  mov r8d, [rcx + cp_t.reg + 0x72 * 4]
  test r8d, 1
  jz .nrev
  bswap eax                                       ; bit reverse = byte swap + each byte's bits
  FIELD edx, eax, 1, 0x55555555
  and eax, 0x55555555
  add eax, eax
  or eax, edx
  FIELD edx, eax, 2, 0x33333333
  and eax, 0x33333333
  shl eax, 2
  or eax, edx
  FIELD edx, eax, 4, 0x0f0f0f0f
  and eax, 0x0f0f0f0f
  shl eax, 4
  or eax, edx
.nrev:
  test r8d, 2
  jz .nbs
  bswap eax
.nbs:
  test r8d, 4
  jz .bytes
  rol eax, 16
.bytes:
  test byte [rcx + cp_t.reg + 0x71 * 4], 1
  jz .done
  bswap eax
.done:
  ret

; u32 h_conv(cp_t *rcx, u32 uop edx, u32 word r8d): the WR.D conversion (tools/re/repipe/cp.c conv:
; bits 17:15 format (7 floats and raw, else 16:15 the width: 8, 12, 16, 32 bits, and 17 the swap),
; 14 signed, 13 normalised, 12:11 part / scale).  Integers go to singles
; rounded towards zero.  Normalised (divided by D = 2^n - 1, 2^(n-1) - 1 signed): 8/12/16-bit as
; a 0.24 fixed-point quotient, truncated and one less when exact (D -> 1 - 2^-24); 32-bit times
; a truncated 1/D, rounded towards zero again.  Scaled by 2^-k: (|x| + min(|x|, D) / D) / 2^k,
; D = 2^k - 1, the quotient with 24 - k fraction bits.  Bit 17 with CVSWAP bit 0: the other
; byte / half.
; Denormal results are flushed (MXCSR RZ + FTZ for the duration).
;
; Only while a result can round: an integer of more than 24 bits to a single, the 32-bit
; normalised product, a double to a single (RZ_ON; .out puts MXCSR back).  An integer of 24 bits
; or fewer is exact as a single, and so is a power of two times it, never a denormal here (the
; least is 2^-24), so it doesn't matter what MXCSR says, and no flag is raised.  8/12/16-bit
; normalised values are such (at most 2^24 before the scaling): shad's frame-buffer copy
; converts 786,432 of them a frame, and the two MXCSR writes each took 15% of the pipe thread
; (2026-11-26, docs/re-threads.md "Broadcasts dealt once").
%macro RZ_ON 1                                    ; %1: a 32-bit scratch register
  vstmxcsr [rsp]
  mov %1, [rsp]
  or %1, 3 << 13 | 1 << 15                        ; round towards zero, flush to zero
  mov [rsp + 4], %1
  vldmxcsr [rsp + 4]
  mov dword [rsp + 12], 1                         ; (.out: put it back)
%endmacro
section .rdata
align 4
cv_recip:   dd 0x2f800000, 0x30000000             ; 1/(2^32-1), 1/(2^31-1) (32-bit, truncated)
cv_2m24:    dd 0x33800000                         ; 2^-24
align 8
d_2p128:    dq 0x47f0000000000000                 ; 2^128: a double this big is infinity
section .text
h_conv:
  sub rsp, 24                                     ; ([rsp] MXCSR as it was, [rsp + 4] RZ_ON's,
  mov dword [rsp + 12], 0                         ; [rsp + 8] CLAMP, [rsp + 12] 1: RZ_ON ran)
  FIELD r9d, edx, 15, 7                           ; the format
  cmp r9d, 7
  je .float
  FIELD r10d, edx, 11, 3                          ; 12:11
  test edx, 1 << 17                               ; 17 + the swap (CVSWAP bit 0): 8-bit takes
  jz .noswap                                      ; byte 3 - n, 16-bit the other half
  test byte [rcx + cp_t.reg + 0x50 * 4], 1
  jz .noswap
  xor r10d, 3
.noswap:
  mov eax, [rcx + cp_t.reg + 0x52 * 4]            ; CLAMP bit 0: clamp signed normalised
  and eax, 1                                      ; results at -1.0
  mov [rsp + 8], eax
  test r9d, 3
  jz .b8
  cmp r9d, 3
  je .b32
  mov eax, r9d
  and eax, 3
  cmp eax, 1
  je .b12
  ; 16-bit: the half by 11
  mov eax, r8d
  test r10d, 1
  jz .h_lo
  shr eax, 16
.h_lo:
  movzx eax, ax
  test edx, 1 << 14
  jz .h_u
  movsx eax, ax
.h_u:
  movsxd r9, eax
  FIELD ecx, edx, 12, 3                           ; 13:12 = 0 integer, 1 = 1/256, 2 = 1/4096,
                                                  ; 3 normalised
  jz .int
  cmp ecx, 3
  je .h_norm
  mov r10d, 255                                   ; 1/256: D = 255, 16 fraction bits
  cmp ecx, 1
  mov ecx, 16
  je .scaled
  mov r10d, 4095                                  ; 1/4096: D = 4095, 12
  mov ecx, 12
  jmp .scaled
.h_norm:
  mov r10d, 65535
  jmp .norm
.b8:                                              ; 8-bit: byte 12:11
  lea ecx, [r10*8]
  mov eax, r8d
  shr eax, cl
  movzx eax, al
  test edx, 1 << 14
  jz .b_u
  movsx eax, al
.b_u:
  movsxd r9, eax
  test edx, 1 << 13
  jz .int
  mov r10d, 255
.norm:                                            ; 8/12/16-bit normalised: |x| / D, 24 bits
  test edx, 1 << 14
  jz .n_u
  shr r10d, 1                                     ; (signed: 2^(n-1) - 1)
.n_u:
  mov ecx, 24
  xor r8d, r8d
  jmp .fix
.b12:                                             ; 12-bit: the field by 11 (bits 11:0, 23:12)
  mov eax, r8d
  test r10d, 1
  jz .t_lo
  shr eax, 12
.t_lo:
  and eax, 0xfff
  test edx, 1 << 14
  jz .t_u
  shl eax, 20
  sar eax, 20
.t_u:
  movsxd r9, eax
  test edx, 1 << 13
  jz .int
  mov r10d, 4095
  jmp .norm
.b32:
  mov r9d, r8d                                    ; (zero-extended: unsigned)
  test edx, 1 << 14
  jz .w_u
  movsxd r9, r8d
.w_u:
  test edx, 1 << 13
  jnz .w_norm
  test r10d, r10d
  jz .int
  lea ecx, [r10*4 + 4]                            ; 12:11 = 1/2/3: k = 8/12/16, D = 2^k - 1,
  mov eax, 1                                      ; 24 - k fraction bits
  shl eax, cl
  dec eax
  neg ecx
  add ecx, 24
  mov r10d, eax
.scaled:                                          ; (|x| + min(|x|, D) / D) / 2^k
  mov r8d, 1
.fix:   ; r9 = x, r10 = D, ecx = the quotient's fraction bits, r8d = 1: scaled (clamped, plus |x|)
  mov rax, r9
  neg rax
  cmovs rax, r9                                   ; |x|
  mov r11, rax
  test r8d, r8d
  jz .unclamped
  cmp rax, r10
  cmova rax, r10
.unclamped:
  shl rax, cl
  xor edx, edx
  div r10                                         ; rax = the quotient, rdx = the remainder
  test rdx, rdx
  jnz .inexact
  test rax, rax
  jz .inexact
  dec rax                                         ; exact: one less
.inexact:
  test r8d, r8d
  jnz .plus
  cmp dword [rsp + 8], 0                          ; normalised, clamping: no more than 1.0
  je .signed                                      ; (only -2^(n-1) / D can be)
  cmp rax, 1 << 24
  jbe .signed
  mov eax, 1 << 24
  jmp .signed
.plus:
  shl r11, cl
  add rax, r11
.signed:
  test r9, r9
  jns .fixed
  neg rax
.fixed:
  mov r10, rax                                    ; more than 24 bits: it rounds (towards zero)
  neg r10
  cmovs r10, rax
  cmp r10, 1 << 24
  jbe .fix_exact
  RZ_ON r10d
.fix_exact:
  vcvtsi2ss xmm0, xmm0, rax                       ; times 2^-24: exact
  vmulss xmm0, xmm0, [cv_2m24]
  jmp .done
.w_norm:                                          ; 32-bit normalised: times the truncated
  RZ_ON r10d
  vcvtsi2ss xmm0, xmm0, r9                        ; 1/(2^32 - 1), 1/(2^31 - 1)
  FIELD ecx, edx, 14, 1
  lea r11, [cv_recip]
  vmulss xmm0, xmm0, [r11 + rcx*4]
  jmp .done
.int:
  mov r10, r9                                     ; more than 24 bits: it rounds (towards zero)
  neg r10
  cmovs r10, r9
  cmp r10, 1 << 24
  jbe .int_exact
  RZ_ON r10d
.int_exact:
  vcvtsi2ss xmm0, xmm0, r9
.done:
  vmovd eax, xmm0
.out:
  cmp dword [rsp + 12], 0
  je .kept
  vldmxcsr [rsp]
.kept:
  add rsp, 24
  ret
.float:
  mov eax, r8d
  test edx, 1 << 13
  jz .notraw
  test edx, 1 << 14
  jnz .pack
  mov eax, [rcx + cp_t.latch]                     ; 13 + 12, 11 clear (the only raw one emitted):
  mov [rcx + cp_t.reg], r8d                       ; the latched first word out, this one to TEMP
  jmp .out                                        ; (GUESS: the ide's p.hi 61)
.pack:                                            ; 14 + 13: the low 16 bits by 12:11 (unswapped)
  movzx eax, ax
  test edx, 1 << 12
  jnz .pack1x
  test edx, 1 << 11
  jz .out                                         ; 00: as they are
  shl eax, 16                                     ; 01: shifted up 16
  jmp .out
.pack1x:
  test edx, 1 << 11
  jnz .pack11
  or eax, [rcx + cp_t.latch]                      ; 10: ORed into the latch
  jmp .out
.pack11:
  movsx eax, ax                                   ; 11: sign-extended
  jmp .out
.notraw:
  test edx, 1 << 14
  jz .dbl
  test eax, 0x7f800000                            ; a single: denormals flushed
  jnz .out
  and eax, 0x80000000
  jmp .out
.dbl:
  test edx, 1 << 12
  jz .out
  test edx, 1 << 11
  jz .out                                         ; (the high word: kept as it is, in the latch)
  mov eax, [rcx + cp_t.latch]                     ; a double: latch (high) : word (low), or
  test byte [rcx + cp_t.reg + 0x51 * 4], 1        ; the other way round with F64SWAP bit 0
  jz .dbl_hl
  xchg eax, r8d
.dbl_hl:
  shl rax, 32
  or rax, r8
  vmovq xmm0, rax
  mov rcx, rax
  btr rcx, 63
  mov r11, 0x7ff0000000000000
  cmp rcx, r11
  jae .nan
  cmp rcx, [d_2p128]
  jae .inf
  RZ_ON r10d                                      ; (rounds, and may be a denormal: flushed)
  vcvtsd2ss xmm0, xmm0, xmm0
  jmp .done
.nan:                                             ; infinity or NaN: 0x7fffffff, signed
  shr rax, 32
  or eax, 0x7fffffff
  jmp .out
.inf:                                             ; too big for a single: infinity
  shr rax, 32
  and eax, 0x80000000
  or eax, 0x7f800000
  jmp .out

; void h_end(cp_t *rcx, u32 cmd edx, u32 all r8d): send the current GE's packet (the slots
; written), or every GE's (oldest dealt to first: see the header), each GE running at once.  On
; the GE workers, every GE's packet the same and the command on gw_safe's list: dealt once, as
; one entry (gw_send_all), the merge keeping this order.  (The compare is 33 dwords a GE, the
; words a send takes; shad's frame-buffer copy, 8,192 broadcasts a 512 x 512 copy, is all such.)
h_end:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, rcx
  mov r12d, edx
  cmp dword [g_bus_verbose], 0                    ; (GETEST_BUSLOG: is the bus where the CP deals?)
  je .nochk
  mov r13d, r8d
  mov ecx, [rbx + cp_t.cur]
  mov r9d, [rbx + cp_t.dealt]
  call bus_check
  mov r8d, r13d
.nochk:
  test r8d, r8d
  jnz .all
  inc dword [rbx + cp_t.dealt]
  mov esi, [rbx + cp_t.cur]
  lea r13, [rbx + cp_t.slots]
  call send_run
  lea rdi, [rbx + cp_t.slots]                     ; the next packet starts empty
  mov ecx, PKT_DW
  xor eax, eax
  rep stosd
  jmp .out
.all:
  mov eax, [rbx + cp_t.cur]                       ; (every packet in pkts for the loop)
  imul eax, eax, PKT_DW * 4
  lea rdi, [rbx + cp_t.pkts + rax]
  lea rsi, [rbx + cp_t.slots]
  mov ecx, PKT_DW
  rep movsd
  mov eax, [rbx + cp_t.dealt]                     ; first = cur - min(dealt, n), mod n
  mov ecx, [rbx + cp_t.nge]
  cmp eax, ecx
  cmova eax, ecx
  mov esi, [rbx + cp_t.cur]
  add esi, ecx
  sub esi, eax
  cmp esi, ecx
  jb .first
  sub esi, ecx
.first:
  cmp dword [g_bus_on], 0                         ; (with the output bus modelled, that GE's
  jne .no_hold                                    ; broadcast output waits for the bus: no hold)
  cmp dword [rbx + cp_t.dealt], ecx               ; n or more dealt: esi = cur, a chunk to finish
  jb .no_hold                                     ; and the broadcast's output too.  It gets
  mov r14d, r12d                                  ; GE_END_ACTIVATE first and the broadcast last
  mov r12d, GE_END_ACTIVATE                       ; (see the header; a packet of no slots)
  lea r13, [ge_endact]
  call send_run
  mov r12d, r14d
  inc esi
  mov ecx, [rbx + cp_t.nge]
  cmp esi, ecx
  jb .no_hold
  xor esi, esi
.no_hold:
  mov dword [rbx + cp_t.dealt], 0
  cmp dword [g_gw_on], 0                          ; GE workers: a broadcast of one packet is
  je .separate                                    ; dealt once (gw_send_all), if the command is
  mov ecx, r12d                                   ; on the safe list and every GE's packet is the
  call gw_safe                                    ; same: slots and mask, the words a send takes
  test eax, eax
  jz .separate
  mov eax, esi
  imul eax, eax, PKT_DW * 4
  lea r13, [rbx + cp_t.pkts + rax]                ; (the first GE's)
  xor ecx, ecx
.same:
  imul eax, ecx, PKT_DW * 4
  lea rdx, [rbx + cp_t.pkts + rax]
  vmovdqu ymm0, [rdx]
  vpxor ymm0, ymm0, [r13]
  vmovdqu ymm1, [rdx + 32]
  vpxor ymm1, ymm1, [r13 + 32]
  vpor ymm0, ymm0, ymm1
  vmovdqu ymm1, [rdx + 64]
  vpxor ymm1, ymm1, [r13 + 64]
  vpor ymm0, ymm0, ymm1
  vmovdqu ymm1, [rdx + 96]
  vpxor ymm1, ymm1, [r13 + 96]
  vpor ymm0, ymm0, ymm1
  vptest ymm0, ymm0
  jnz .differ
  mov eax, [rdx + 128]                            ; (the mask)
  cmp eax, [r13 + 128]
  jne .differ
  inc ecx
  cmp ecx, [rbx + cp_t.nge]
  jb .same
  vzeroupper
  call gw_send_all
  lea rdi, [rbx + cp_t.pkts]                      ; every packet starts empty again
  mov ecx, [rbx + cp_t.nge]
  imul ecx, ecx, PKT_DW
  xor eax, eax
  rep stosd
  jmp .sent
.differ:
  vzeroupper
.separate:
  mov r14d, [rbx + cp_t.nge]
.each:
  mov eax, esi
  imul eax, eax, PKT_DW * 4
  lea r13, [rbx + cp_t.pkts + rax]
  call send_run
  mov rdi, r13
  mov ecx, PKT_DW
  xor eax, eax
  rep stosd
  inc esi
  cmp esi, [rbx + cp_t.nge]
  jb .wrap
  xor esi, esi
.wrap:
  dec r14d
  jnz .each
.sent:
  lea rdi, [rbx + cp_t.slots]                     ; (the current GE's is empty too)
  mov ecx, PKT_DW
  xor eax, eax
  rep stosd
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; send_run(rbx = cp_t, esi = GE, r13 = its packet, r12d = command): send it, run the GE until it
; waits again.  (pstat: the packets, per GE, and one run in PS_SAMPLE timed: gfx/pstat.asm.  A
; packet is about half a microsecond (3.27 M of them in ideas1.mpgtrace's 1.7 s of GE runs), and
; timing every one cost 3% of the pipe.)
send_run:
  cmp dword [g_gw_on], 0                          ; the GEs on threads of their own: the worker runs
  jne gw_send_run                                 ; it (gfx/gework.asm)
  sub rsp, 56                                     ; ([rsp + 32] the TSC, [rsp + 40] the units)
  mov rcx, [rbx + cp_t.ges + rsi*8]
  mov edx, r12d
  mov r8, r13
  mov r9d, [r13 + 128]                            ; (the mask)
  mov r10d, [r13 + 132]                           ; (its stream entries)
  mov r11d, [rbx + cp_t.scmd]
  call ge_send
  mov [g_ge_cur], esi
  mov [g_ge_cmd], r12d
  call bus_held                                   ; (its words past the output bus: gef.asm)
  mov ecx, esi
  call gef_select
  inc qword [g_pps + PS_SENDS]
  lea rax, [g_pps + PS_GEN]
  inc qword [rax + rsi*8]
  mov rcx, [rbx + cp_t.ges + rsi*8]
  mov rax, [rcx + ge_t.icount]
  mov [rsp + 40], rax
  inc dword [g_pps + PS_GESAMP]
  cmp dword [g_pps + PS_GESAMP], PS_SAMPLE
  jb .untimed
  mov dword [g_pps + PS_GESAMP], 0
  PS_TSC
  mov [rsp + 32], rax
  mov rcx, [rbx + cp_t.ges + rsi*8]
  call ge_run
  call gef_flush                                  ; (the end of the GE's run)
  PS_TSC
  sub rax, [rsp + 32]
  add [g_pps + PS_GE], rax
  jmp .units
.untimed:
  mov rcx, [rbx + cp_t.ges + rsi*8]
  call ge_run
  call gef_flush
.units:                                           ; (the run's units, added once it is over: a
  mov rcx, [rbx + cp_t.ges + rsi*8]               ; report on another thread never sees half)
  mov rax, [rcx + ge_t.icount]
  sub rax, [rsp + 40]
  add [g_pps + PS_UNITS], rax
  lea rdx, [g_pps + PS_UNITN]
  add [rdx + rsi*8], rax
  add rsp, 56
  ret

; void h_all(cp_t *rcx, u32 slot edx): .ALL - the current packet's slot into every GE's packet
h_all:
  mov r8d, [rcx + cp_t.slots + rdx*4]
  mov r9d, 1
  shlx r9d, r9d, edx
  xor eax, eax
.ge:
  cmp eax, [rcx + cp_t.nge]
  jae .done
  imul r10d, eax, PKT_DW * 4
  lea r10, [rcx + cp_t.pkts + r10]
  mov [r10 + rdx*4], r8d
  or [r10 + 128], r9d
  inc eax
  jmp .ge
.done:
  ret

; void h_step(cp_t *rcx): .NEXT - the current packet put away, the next GE's taken out
h_step:
  push rsi
  push rdi
  mov r8, rcx
  mov eax, [r8 + cp_t.cur]
  imul eax, eax, PKT_DW * 4
  lea rdi, [r8 + cp_t.pkts + rax]
  lea rsi, [r8 + cp_t.slots]
  mov ecx, PKT_DW
  rep movsd
  mov eax, [r8 + cp_t.cur]
  inc eax
  cmp eax, [r8 + cp_t.nge]
  jb .ok
  xor eax, eax
.ok:
  mov [r8 + cp_t.cur], eax
  imul eax, eax, PKT_DW * 4
  lea rsi, [r8 + cp_t.pkts + rax]
  lea rdi, [r8 + cp_t.slots]
  mov ecx, PKT_DW
  rep movsd
  pop rdi
  pop rsi
  ret

; void cp_readback(cp_t *rcx, i32 x0 edx, i32 x1 r8d, i32 y0 r9d, i32 y1 [rsp + 40], u32 kind
; [rsp + 48], u32 seq [rsp + 56]): the raster read the rectangle for the stream (dropped when the
; queue is full), its pixels references or, for a depth or stencil read (kind, gfx/raster.asm
; raster_read_kind), values (raster_read_entry, seq g_draw_seq at the read); y0 > y1 reads the rows
; downwards, x0 > x1 each row leftwards (X's 0x4194 = 0xD, 0xE, 0xF: moves over themselves).  x and
; y are signed (raster.asm raster_unx, and .read: the 25-bit field), so a read from a column left of
; the screen goes rightwards and one from a row below it upwards: newtoy's 1280 x 406 read from -1
; to 404 (2026-12-01).  Compared unsigned, 0xFFF to 404 went down 3,692 rows: the rectangle never ran
; out, and every later read took its rows from it (all black).
cp_readback:
  cmp dword [rcx + cp_t.rbn], RBQ_MAX
  jae .full
  mov eax, [rcx + cp_t.rbt]
  shl eax, RBQ_SH
  lea r10, [rcx + cp_t.rbq + rax]
  mov [r10], edx
  mov [r10 + 4], r8d
  mov [r10 + 8], r9d
  mov eax, [rsp + 40]
  mov [r10 + 12], eax
  mov eax, [rsp + 48]
  mov [r10 + 16], eax                             ; (kind)
  mov eax, [rsp + 56]
  mov [r10 + 20], eax                             ; (seq)
  cmp dword [rcx + cp_t.rbn], 0
  jne .queued
  mov [rcx + cp_t.rbx], edx                       ; (the head: its first pixel)
  mov [rcx + cp_t.rby], r9d
.queued:
  mov eax, [rcx + cp_t.rbt]
  inc eax
  and eax, RBQ_MAX - 1
  mov [rcx + cp_t.rbt], eax
  inc dword [rcx + cp_t.rbn]
.full:
  ret

; rb_take (internal: rbx = cp_t, r8d bit 0 takes the pixel (a POP, a stream write), clear leaves
; it for the next access (a PEEK); bit 1, a stream write's: a depth or stencil read's pixel is its
; values): the readback's next pixel as its 64-bit entry, esi = low word, edi = high word: a
; reference, or with bit 1 and a read of kind RK_DEPTH or RK_STENCIL the pixel's values (gfx/
; raster.asm raster_read_entry; u.hi 83's texture copies, h_rbword, keep references: the raster
; stage makes their texels); or status NEEDDATA (none queued) or ROWEND (the row was done: the next
; one).  Taking a row's last pixel moves the rectangle on to its next row and sets cp_t.rowend, and
; c_rowend sends the CP to PBEND after the uop (tools/re/repipe/cp.c rbentry: INFERRED from u.hi
; 83's texture loops, X's copies the same either way).  rax, rcx, rdx, r8-r11 are scratch.
rb_take:
  sub rsp, 56
  mov [rsp + 32], r8
  cmp dword [rbx + cp_t.rbn], 0
  jne .have
  cmp dword [g_gw_on], 0                          ; none queued: with the GEs on threads of their
  je .none                                        ; own, a send not merged yet may queue it (the
  call gw_busy                                    ; raster asks at the merge: gfx/gework.asm)
  test rax, rax
  jz .none
  call gw_drain
  cmp dword [rbx + cp_t.rbn], 0
  jne .have
.none:
  call bus_unstick                                ; (a read waiting for the output bus: pipe.asm)
  test eax, eax
  jz .need
  cmp dword [rbx + cp_t.rbn], 0
  jne .have
.need:
  mov dword [rbx + cp_t.status], CP_STATUS_NEEDDATA
  jmp .out
.have:
  mov eax, [rbx + cp_t.rbh]
  shl eax, RBQ_SH
  lea r10, [rbx + cp_t.rbq + rax]
  mov ecx, [rbx + cp_t.rbx]
  mov edx, [r10]
  mov eax, [r10 + 4]
  cmp edx, eax                                    ; (x signed: cp_readback)
  jg .left                                        ; x0 > x1: the row goes leftwards (cp.c rbentry)
  cmp ecx, eax
  jg .row
  mov eax, ecx
  sub eax, edx
  jmp .len
.left:
  mov r11d, edx
  sub r11d, eax
  mov eax, edx
  sub eax, ecx
  cmp eax, r11d
  ja .row
.len:                                             ; eax = the pixels done.  [0x25] + 1 make a row,
  cmp eax, [rbx + cp_t.reg + 0x25 * 4]            ; within the leaps (u.hi 86-89's width - 1)
  jbe .pixel
.row:                                             ; the row was done (a pixel taken ends it now,
  call rb_nextrow                                 ; below: this is for one left done otherwise)
  mov dword [rbx + cp_t.status], CP_STATUS_ROWEND
  jmp .out
.pixel:
  mov r9d, ecx                                    ; (x)
  cmp edx, [r10 + 4]
  jg .pleft
  add ecx, [rbx + cp_t.reg + 0x24 * 4]            ; the row starts [0x24] pixels in (cp.c rbentry:
  jmp .word                                       ; u.hi 83's x mod 10)
.pleft:
  lea eax, [rdx + 5120]                           ; leftwards: x - x0 mod 10 + [0x24], which is
  xor edx, edx                                    ; counted from the leap's left end either way
  mov r11d, 10                                    ; (x0 -2560 at the least: 512 leaps make it positive)
  div r11d
  sub ecx, edx
  add ecx, [rbx + cp_t.reg + 0x24 * 4]
.word:
  test byte [rsp + 32], 2                         ; a stream write's pixel of a depth or stencil
  jz .ref                                         ; read: its values, at the place the reference
  cmp dword [r10 + 16], RK_REF                    ; would name (raster_read_entry)
  je .ref
  mov [rsp + 40], r9
  mov [rsp + 48], r10
  mov edx, [rbx + cp_t.rby]
  mov r8, r10
  call raster_read_entry
  mov r9, [rsp + 40]
  mov r10, [rsp + 48]
  mov esi, eax
  shr rax, 32
  mov edi, eax
  jmp .took
.ref:
  mov eax, ecx                                    ; (a pixel left of the screen: 0xF00 | x[7:0], past
  movzx eax, al                                   ; any screen's right edge, so that nothing takes it
  or eax, 0xf00                                   ; for one on it, and not a form pk_ref knows as a
  test ecx, ecx                                   ; stage's; its x[3:0] as it is: h_rbword)
  cmovs ecx, eax
  shl ecx, 4                                      ; 0xfff << 4 | y << 20 : x << 4 | 0xffe << 20
  mov edi, ecx                                    ; (field 0 all ones: a GE stage's cut of it
  or edi, 0xffe << 20                             ; shows there, sys/mpg.asm pk_ref)
  mov eax, [rbx + cp_t.rby]
  and eax, 0xfff
  shl eax, 20
  or eax, 0xfff << 4
  mov esi, eax
.took:
  test byte [rsp + 32], 1
  jz .out                                         ; (a PEEK: left)
  mov edx, [r10]                                  ; taken: x + 1, or - 1 leftwards; the row ends
  mov eax, [r10 + 4]                              ; with it when it was the last
  cmp edx, eax
  jg .tleft
  lea ecx, [r9 + 1]
  mov [rbx + cp_t.rbx], ecx
  cmp ecx, eax
  jg .last                                        ; past x1
  sub ecx, edx
  cmp ecx, [rbx + cp_t.reg + 0x25 * 4]
  ja .last                                        ; or [0x25] + 1 done
  jmp .out
.tleft:
  lea ecx, [r9 - 1]
  mov [rbx + cp_t.rbx], ecx
  mov r11d, edx
  sub r11d, eax                                   ; (the span)
  mov eax, edx
  sub eax, ecx
  cmp eax, r11d
  ja .last
  cmp eax, [rbx + cp_t.reg + 0x25 * 4]
  ja .last
  jmp .out
.last:
  call rb_nextrow
  mov dword [rbx + cp_t.rowend], 1
.out:
  add rsp, 56
  ret

; rb_nextrow (internal: rbx = cp_t, r10 = the head rectangle): the readback's next row, upwards,
; or downwards when y0 > y1 (GUESS: X's 0x4194 = 0xD reads rows 991 down to 8), y signed (rows
; below the screen are negative: cp_readback); after the last, the next rectangle.  rax, rcx, rdx,
; r10 are scratch.
rb_nextrow:
  mov ecx, [r10]
  mov [rbx + cp_t.rbx], ecx
  mov eax, [rbx + cp_t.rby]
  mov edx, [r10 + 8]
  cmp edx, [r10 + 12]
  jg .down
  inc eax
  mov [rbx + cp_t.rby], eax
  cmp eax, [r10 + 12]
  jle .done
  jmp .rect
.down:
  dec eax
  mov [rbx + cp_t.rby], eax
  cmp eax, [r10 + 12]
  jge .done
.rect:
  mov eax, [rbx + cp_t.rbh]
  inc eax
  and eax, RBQ_MAX - 1
  mov [rbx + cp_t.rbh], eax
  dec dword [rbx + cp_t.rbn]
  jz .done
  shl eax, RBQ_SH
  lea r10, [rbx + cp_t.rbq + rax]
  mov ecx, [r10]
  mov [rbx + cp_t.rbx], ecx
  mov ecx, [r10 + 8]
  mov [rbx + cp_t.rby], ecx
.done:
  ret

; u32 h_rbword(cp_t *rcx, u32 uop edx, u32 take r8d): a WR.D whose source has bit 9, not a stream
; write: the word of the readback's next pixel its conversion cuts a field from (tools/re/repipe/
; cp.c rbword: the entry's second word when the selector's bit 1 (uop bit 12) is set, but for an
; 8-bit conversion, and then with the pixel's x[3:0] in its 16-bit field 3's low 4 bits; for a 12-bit
; one fields 0 and 2 x[3:0] x 0x111 and field 3 0xE00 + x[3:0] x 0x11), the pixel taken when take;
; status NEEDDATA / ROWEND when there is none
h_rbword:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov r12d, edx
  call rb_take
  xor eax, eax
  cmp dword [rbx + cp_t.status], 0
  jne .out
  mov eax, esi
  FIELD ecx, r12d, 15, 3                          ; formats 0 / 4: 8-bit, the low word
  jz .out
  FIELD edx, edi, 4, 15                           ; x[3:0] (cp.c rbword: a texture copy's texels say
                                                  ; which column they came from)
  cmp ecx, 1                                      ; formats 1 / 5: 12-bit
  jne .w16
  bt r12d, 12
  jc .hi12
  imul edx, edx, 0x111                            ; the low word: field 0 x[3:0] x 0x111
  and eax, ~0xfff
  or eax, edx
  jmp .out
.hi12:
  mov eax, edi                                    ; the high word: field 2 x[3:0] x 0x111, field 3
  and eax, 0xffff0000                             ; 0xE00 + x[3:0] x 0x11 (bits 15:0 x[3:0] x 0x1111,
  mov ecx, edx                                    ; bits 19:16 x[3:0])
  shl ecx, 16
  or eax, ecx
  imul edx, edx, 0x1111
  or eax, edx
  jmp .out
.w16:
  bt r12d, 12
  jnc .out
  mov eax, edi                                    ; the high word, its 16-bit field 3 carrying
  shl edx, 16                                     ; x[3:0] in its low 4 bits
  or eax, edx
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u_note(rbx = cp_t, ecx = cp_t.seen bit, edx = the value): log what the unpacker doesn't model,
; once (bits a pixel past 64: bit U_SEEN_BIG; an order word with a code not 0-4 or 6: bit 8 + the
; code); every register kept
U_SEEN_BIG              equ 24
u_note:
  bts dword [rbx + cp_t.seen], ecx
  jc .no
  push rax
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  sub rsp, 32
  ; (the value)
  LOG "cp: unpacker case not modelled (pixel bits past 64; or an order word code not 0-4 or ", \
      "6, taken as 3): ", HEX32 dword [rsp + 64], NL
  add rsp, 32
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
.no:
  ret

; u32 u_take(rbx = cp_t, ecx = n (0-32), r12d = the uop): the unpacker stream's next n bits, MSB
; first, its words POPped (through the swap modes for POP.SW) as they run out; h_stream has made
; sure they are there.  Keeps rbx, rsi, rdi, r12-r15; clobbers rax, rcx, rdx, r8-r11.
u_take:
  push rsi
  push rdi
  mov esi, ecx
  xor edi, edi                                    ; rdi: the bits so far
.loop:
  test esi, esi
  jz .done
  cmp dword [rbx + cp_t.ubits], 0
  jne .have
  mov rcx, rbx
  call h_pop
  test r12d, 1 << 8
  jz .noswap
  mov rcx, rbx
  mov edx, eax
  call h_swap
.noswap:
  mov [rbx + cp_t.uword], eax
  mov dword [rbx + cp_t.ubits], 32
.have:
  mov r10d, [rbx + cp_t.ubits]
  cmp esi, r10d
  cmovb r10d, esi                                 ; k: the bits wanted, at most the word's
  mov ecx, 32
  sub ecx, r10d
  mov eax, [rbx + cp_t.uword]
  mov edx, eax
  shr edx, cl                                     ; its top k bits
  mov ecx, r10d
  shl rdi, cl
  or rdi, rdx
  shl rax, cl                                     ; the rest at the top (all of it taken: 0)
  mov [rbx + cp_t.uword], eax
  sub [rbx + cp_t.ubits], r10d
  sub esi, r10d
  jmp .loop
.done:
  mov eax, edi
  pop rdi
  pop rsi
  ret

; void h_stream(cp_t *rcx, u32 uop edx): a stream write (see the header); status NEEDDATA /
; ABANDON / ROWEND / ROWCONT when there is no entry
h_stream:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, rcx
  mov r12d, edx
  test r12d, 1 << 9
  jz .unpack
  mov r8d, 3                                      ; the readback: the head rectangle's next pixel,
  call rb_take                                    ; taken, a depth or stencil read's as its values
                                                  ; (status NEEDDATA / ROWEND: none)
  cmp dword [rbx + cp_t.status], 0
  jne .out
  jmp .put
.unpack:                                          ; the unpacker (tools/re/repipe/cp.c unpack):
  mov r13d, [rbx + cp_t.reg + 0x65 * 4]           ; r13 the bits a pixel, [3][05] (0 as 8, past
  test r13d, r13d                                 ; 64 as 64)
  jnz .u_b1
  mov r13d, 8
.u_b1:
  cmp r13d, 64
  jbe .u_b2
  mov ecx, U_SEEN_BIG
  mov edx, r13d
  call u_note
  mov r13d, 64
.u_b2:
  cmp dword [rbx + cp_t.ustart], 0                ; the command's first pixel: [3][00] bits 20:16
  je .u_row                                       ; to skip first
  FIELD eax, [rbx + cp_t.reg + 0x60 * 4], 16, 0x1f
  mov [rbx + cp_t.uskip], eax
  mov dword [rbx + cp_t.ustart], 0
.u_row:
  mov ecx, [rbx + cp_t.reg + 0x69 * 4]            ; the row length: [3][09] + 1 pixels
  inc rcx
  mov eax, [rbx + cp_t.ucol]
  cmp rax, rcx
  jb .u_pixel
  xor r14d, r14d                                  ; the row is done; r14: rows are left
  mov eax, [rbx + cp_t.urows]
  cmp eax, [rbx + cp_t.reg + 0x68 * 4]            ; ([3][08] + 1 of them)
  jae .u_last
  inc r14d
  mov eax, [rbx + cp_t.uskip]                     ; and the next pixel is in this word (GL rows
  mov edx, [rbx + cp_t.reg + 0x77 * 4]            ; that end mid-word): no FIFO check
  add rax, rdx
  add rax, r13
  mov edx, [rbx + cp_t.ubits]
  cmp rax, rdx
  jbe .u_rowok
  jmp .u_data
.u_last:                                          ; the last one: with the pixel buffer armed and
  cmp dword [rbx + cp_t.pbn], 0                   ; PBCOUNT 3 the image is whole, so on at PBEND
  je .u_data
  cmp dword [rbx + cp_t.reg + REG_PBCOUNT * 4], 3
  jne .u_data
  cmp dword [rbx + cp_t.reg + REG_PBEND * 4], 0
  je .u_data
  mov dword [rbx + cp_t.status], CP_STATUS_PBDONE
  jmp .out
.u_data:
  cmp dword [rbx + cp_t.fn], 0                    ; else on only if data follows
  jne .u_next
  mov dword [rbx + cp_t.status], CP_STATUS_NEEDDATA
  jmp .out
.u_next:
  mov eax, [rbx + cp_t.fhead]
  shl eax, 3
  add rax, [fifo_ptr]
  cmp dword [rax], 0
  je .u_rowok
  mov dword [rbx + cp_t.status], CP_STATUS_ABANDON
  jmp .out
.u_rowok:
  mov dword [rbx + cp_t.ucol], 0
  test r14d, r14d
  jz .u_fresh
  inc dword [rbx + cp_t.urows]                    ; the next row, past [3][17]'s pad
  mov eax, [rbx + cp_t.reg + 0x77 * 4]
  add [rbx + cp_t.uskip], eax
  jmp .u_cont
.u_fresh:
  xor eax, eax                                    ; the rows done: the word's rest dropped, on as
  mov [rbx + cp_t.urows], eax                     ; a new command's stream
  mov [rbx + cp_t.ubits], eax
  FIELD eax, [rbx + cp_t.reg + 0x60 * 4], 16, 0x1f
  mov [rbx + cp_t.uskip], eax
.u_cont:
  cmp dword [rbx + cp_t.reg + REG_PBCONTINUE * 4], 0  ; GUESS: no PBCONTINUE set, no jump - the
  je .u_pixel                                     ; stream goes on (the diagnostics' GEF_ODMA
  mov dword [rbx + cp_t.status], CP_STATUS_ROWCONT  ; "PB Pixel Regs", p.hi 29)
  jmp .out
.u_pixel:
  mov eax, [rbx + cp_t.uskip]                     ; the skip's and the pixel's bits must all be
  add rax, r13                                    ; there before any is taken, so that a retried
  mov edx, [rbx + cp_t.ubits]                     ; uop finds the stream as it left it: whole
  cmp rax, rdx                                    ; data words in the FIFO for what the word
  jbe .u_have                                     ; lacks
  sub rax, rdx
  add rax, 31
  shr rax, 5
  mov ecx, [rbx + cp_t.first_ok]
  sub rax, rcx
  jbe .u_have
  xor ecx, ecx
  mov r8d, [rbx + cp_t.fhead]
.u_need:
  cmp ecx, [rbx + cp_t.fn]
  jae .u_needdata
  lea edx, [r8 + rcx]
  and edx, CP_FIFO_MAX - 1
  shl edx, 3
  add rdx, [fifo_ptr]
  cmp dword [rdx], 0
  jne .u_abandon
  inc ecx
  cmp rcx, rax
  jb .u_need
  jmp .u_have
.u_needdata:
  mov dword [rbx + cp_t.status], CP_STATUS_NEEDDATA
  jmp .out
.u_abandon:
  mov dword [rbx + cp_t.status], CP_STATUS_ABANDON
  jmp .out
.u_have:
  mov esi, [rbx + cp_t.uskip]                     ; the skip dropped
.u_skip:
  test esi, esi
  jz .u_cut
  mov ecx, 32
  cmp esi, ecx
  cmovb ecx, esi
  sub esi, ecx
  call u_take
  jmp .u_skip
.u_cut:
  mov dword [rbx + cp_t.uskip], 0
  xor r14d, r14d                                  ; r14: the pixel
  mov ecx, r13d
  cmp ecx, 32
  jbe .u_low
  sub ecx, 32                                     ; past 32 bits: its top first
  call u_take
  mov r14d, eax
  shl r14, 32
  mov ecx, 32
.u_low:
  call u_take
  or r14, rax
  inc dword [rbx + cp_t.ucol]
  mov ecx, 64                                     ; the pixel from its first bit, as in memory
  sub ecx, r13d
  shl r14, cl
  mov r8d, [rbx + cp_t.reg + 0x61 * 4]            ; the order word [3][01]: slot j from 4 x
  xor r10d, r10d                                  ; nibble 4 + j bits in, by the code in nibble
  mov r11d, 3                                     ; j; r10 = S3:S2:S1:S0, made from S3 down
.u_field:
  lea ecx, [r11*4 + 16]
  FIELD eax, r8d, cl, 15
  lea ecx, [rax*4]
  mov rdx, r14
  shl rdx, cl                                     ; the slot's bits at the top
  lea ecx, [r11*4]
  FIELD eax, r8d, cl, 15                          ; the code
  cmp eax, 6
  je .u_byte
  test eax, eax
  jz .u_16
  cmp eax, 1
  je .u_8
  cmp eax, 2
  je .u_1
  cmp eax, 4
  je .u_one
  cmp eax, 3
  je .u_none
  lea ecx, [rax + 8]                              ; another: logged once, taken as 3 (GUESS)
  mov edx, r8d
  call u_note
.u_none:
  xor edx, edx                                    ; 3: none
  jmp .u_f
.u_one:
  mov edx, 0xffff                                 ; 4: one (GUESS: all ones)
  jmp .u_f
.u_1:
  shr rdx, 63                                     ; 2: a 1-bit index, v << 4 (GUESS)
  shl edx, 4
  jmp .u_f
.u_8:
  shr rdx, 56                                     ; 1: an 8-bit index, v << 4
  shl edx, 4
  jmp .u_f
.u_byte:
  shr rdx, 56                                     ; 6: a byte, b << 8
  shl edx, 8
  jmp .u_f
.u_16:
  shr rdx, 48                                     ; 0: 16 bits as they are
.u_f:
  shl r10, 16
  or r10, rdx
  dec r11d
  jns .u_field
  mov esi, r10d                                   ; low word S1:S0, high word S3:S2
  shr r10, 32
  mov edi, r10d
.put:   ; the entry esi : edi at slots s + 2k, s + 2k + 1
  FIELD ecx, r12d, 21, 0x1f
  mov eax, [rbx + cp_t.strm]
  lea ecx, [rcx + rax*2]
  cmp ecx, 31
  jae .sent                                       ; (no room: dropped)
  mov [rbx + cp_t.slots + rcx*4], esi
  mov [rbx + cp_t.slots + rcx*4 + 4], edi
  mov eax, 3
  shl eax, cl
  or [rbx + cp_t.mask], eax
  inc dword [rbx + cp_t.strm]
.sent:
  test r12d, 1 << 27
  jz .out
  mov rcx, rbx                                    ; .NEXT: send it, the next GE
  mov edx, [rbx + cp_t.scmd]
  xor r8d, r8d
  call h_end
  mov rcx, rbx
  call h_step
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void cp_reset(cp_t *rcx): MPG RESET - the CP starts over (registers, FIFO, the packet being
; built, the latch) but its microcode RAM keeps what was loaded, and so do the translations
; (the RE diagnostics load cpdiags.u, reset the MPG, then use it).  cp_t.flush stays too: a load
; arrives with no cp_run after it (pipe_fifo .direct_word), so the reset may come before anything
; has dropped what the old ucode translated, and a translation is found by uop and resume state:
; nothing compares it with the RAM.
cp_reset:
  push rdi
  mov r8d, [rcx + cp_t.loaded]
  mov r9d, [rcx + cp_t.flush]
  mov r10d, [rcx + cp_t.seen]
  mov rdi, rcx
  mov rdx, rcx
  mov ecx, cp_t.nge                               ; (the GEs and the RAM, after it, stay)
  xor eax, eax
  rep stosb
  mov [rdx + cp_t.loaded], r8d
  mov [rdx + cp_t.flush], r9d
  mov [rdx + cp_t.seen], r10d
  pop rdi
  ret

; void cp_run(cp_t *rcx): dispatch and run until a handler needs data or the FIFO is empty (with no
; ucode: the FIFO is emptied).  Acts on what a block's status says (see the header).
cp_run:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r15
  sub rsp, 40
  mov rbx, rcx
  lea r15, [helpers]
  cmp dword [rbx + cp_t.loaded], 0
  jne .loop
  mov dword [rbx + cp_t.fn], 0                    ; a dead pipe: commands are dropped
  mov dword [rbx + cp_t.fhead], 0
  mov dword [rbx + cp_t.ftail], 0
  jmp .out
.loop:
  cmp dword [rbx + cp_t.flush], 0
  je .noflush
  mov dword [rbx + cp_t.flush], 0
  call flush_all
.noflush:
  cmp dword [rbx + cp_t.running], 0
  jne .lookup
  ; dispatch the next command
  cmp dword [rbx + cp_t.fn], 0
  je .out
  mov eax, [rbx + cp_t.fhead]
  mov rdx, [fifo_ptr]
  mov ecx, [rdx + rax*8]                          ; tag
  mov edx, [rdx + rax*8 + 4]
  inc eax
  and eax, CP_FIFO_MAX - 1
  mov [rbx + cp_t.fhead], eax
  dec dword [rbx + cp_t.fn]
  xor eax, eax                                    ; RESTART: 3 only for the command that
  cmp [rbx + cp_t.intr], eax                      ; interrupted a handler (tools/re/repipe/cp.c)
  jne .intr_kept
  mov [rbx + cp_t.reg + REG_RESTART * 4], eax
.intr_kept:
  mov [rbx + cp_t.intr], eax
  mov [rbx + cp_t.first], edx
  mov dword [rbx + cp_t.first_ok], 1
  test ecx, ecx
  jnz .tagged
  mov ecx, edx                                    ; a data word: a command in-band, its low
  and ecx, 0x3ff                                  ; 10 bits the tag (see the header)
  mov dword [rbx + cp_t.first_ok], 0
.tagged:
  cmp ecx, 0x200
  jb .user_disp
  mov dword [rbx + cp_t.pbnew], 0                 ; a privileged command: the next user command
  mov dword [rbx + cp_t.priv], 1                  ; clears PBEND (tools/re/repipe/cp.c)
  jmp .unpacker_kept
.user_disp:
  xor eax, eax                                    ; a user command: the unpacker starts afresh
  mov [rbx + cp_t.priv], eax
  mov [rbx + cp_t.ucol], eax                      ; (its [3][00] skip taken at its first pixel),
  mov [rbx + cp_t.urows], eax                     ; the columns disarm and PBEND is unset unless
  mov [rbx + cp_t.ubits], eax                     ; the last handler set it (tools/re/repipe/cp.c)
  mov [rbx + cp_t.uskip], eax
  mov dword [rbx + cp_t.ustart], 1
  mov [rbx + cp_t.pbn], eax
  mov [rbx + cp_t.colend], eax
  mov [rbx + cp_t.fbits], eax
  mov [rbx + cp_t.fk], eax
  cmp [rbx + cp_t.pbnew], eax
  jne .pbend_kept
  mov [rbx + cp_t.reg + REG_PBEND * 4], eax
.pbend_kept:
  mov [rbx + cp_t.pbnew], eax
.unpacker_kept:
  mov eax, [rbx + cp_t.reg + 0x1d * 4]            ; STATE
  cmp ecx, 0x100
  jae .hi
  and eax, 0x3f                                   ; state_lo
  shl eax, 8
  or eax, ecx
  jmp .entry
.hi:
  shr eax, 6
  and eax, 0xf                                    ; state_hi
  shl eax, 10
  and ecx, 0x3ff
  or eax, ecx
  or eax, 0x4000
.entry:
  mov ecx, eax
  shr ecx, 1
  mov edx, [rbx + cp_t.ram + rcx*4]
  test eax, 1
  jz .lowhalf
  shr edx, 16
.lowhalf:
  movzx edx, dx
  mov [rbx + cp_t.pc], edx
  mov dword [rbx + cp_t.pst], 0
  mov dword [rbx + cp_t.ptgt], 0
  mov dword [rbx + cp_t.running], 1
.lookup:
  mov eax, [rbx + cp_t.pc]
  mov ecx, [rbx + cp_t.pst]
  mov r8d, [rbx + cp_t.ptgt]
  mov edx, eax
  imul ecx, ecx, 0x45d9f3b
  xor edx, ecx
  xor edx, r8d
  and edx, HASH_SIZE - 1
  mov rsi, [hash_ptr]
.probe:
  imul rdi, rdx, 24
  mov r9, [rsi + rdi + 16]
  test r9, r9
  jz .miss
  cmp eax, [rsi + rdi]
  jne .next
  mov ecx, [rbx + cp_t.pst]
  cmp ecx, [rsi + rdi + 4]
  jne .next
  cmp r8d, [rsi + rdi + 8]
  jne .next
  jmp .run
.next:
  inc edx
  and edx, HASH_SIZE - 1
  jmp .probe
.miss:
  mov r12, rdi
  mov rax, [arena_ptr]
  sub rax, [arena]
  cmp rax, ARENA_SIZE - 65536
  jb .room
  call flush_all
  jmp .lookup
.room:
  mov rcx, rbx
  call translate
  mov r9, rax
  mov rsi, [hash_ptr]
  mov eax, [rbx + cp_t.pc]
  mov [rsi + r12], eax
  mov eax, [rbx + cp_t.pst]
  mov [rsi + r12 + 4], eax
  mov eax, [rbx + cp_t.ptgt]
  mov [rsi + r12 + 8], eax
  mov [rsi + r12 + 16], r9
.run:
  call r9
  mov eax, [rbx + cp_t.status]
  test eax, eax
  jz .loop
  mov dword [rbx + cp_t.status], CP_STATUS_OK
  cmp eax, CP_STATUS_NEEDDATA
  je .out                                         ; resume when more arrives
  cmp eax, CP_STATUS_ROWEND
  je .rowend
  cmp eax, CP_STATUS_ROWCONT
  je .rowcont
  cmp eax, CP_STATUS_PBDONE
  je .pbdone
  cmp eax, CP_STATUS_COLEND
  je .colend
  ; a POP met a command (see the header): privileged, it interrupts the handler (PC = the
  ; POP, its resume state kept for c_restart); a user one ends it at PBEND, or abandons it
  mov eax, [rbx + cp_t.fhead]
  shl eax, 3
  add rax, [fifo_ptr]
  cmp dword [rax], 0x200
  jb .user
  mov rcx, rbx
  call h_suspend
  mov dword [rbx + cp_t.reg + REG_RESTART * 4], 3 ; (the cp_restart flag)
  mov dword [rbx + cp_t.intr], 1
  mov eax, [rbx + cp_t.pst]
  mov [rbx + cp_t.ipst], eax
  mov eax, [rbx + cp_t.ptgt]
  mov [rbx + cp_t.iptgt], eax
  mov eax, [rbx + cp_t.priv]
  mov [rbx + cp_t.ipriv], eax
  mov dword [rbx + cp_t.running], 0
  jmp .loop
.user:
  mov eax, [rbx + cp_t.reg + REG_PBEND * 4]
  test eax, eax
  jz .abandon
  cmp dword [rbx + cp_t.priv], 0                  ; (a privileged command's handler: only a PBEND
  je .user_end                                    ; it set itself, not one a read left)
  cmp dword [rbx + cp_t.pbnew], 0
  je .abandon
.user_end:
  mov [rbx + cp_t.pc], eax
  mov dword [rbx + cp_t.reg + REG_PBEND * 4], 0
  mov dword [rbx + cp_t.pst], 0
  mov dword [rbx + cp_t.ptgt], 0
  jmp .lookup
.pbdone:                                          ; a counted stream's or an image's end: PBEND,
                                                  ; not kept
  mov eax, [rbx + cp_t.reg + REG_PBEND * 4]
  mov [rbx + cp_t.pc], eax
  mov dword [rbx + cp_t.reg + REG_PBEND * 4], 0
  mov dword [rbx + cp_t.pbnew], 0
  mov dword [rbx + cp_t.pbn], 0
  mov dword [rbx + cp_t.pst], 0
  mov dword [rbx + cp_t.ptgt], 0
  jmp .lookup
.colend:                                          ; a pixel-buffer column's end: on at cp_t.pc
  mov dword [rbx + cp_t.pst], 0                   ; (c_colend: PBCONTINUE, or PBEND after the
  mov dword [rbx + cp_t.ptgt], 0                  ; last column), nothing pending
  jmp .lookup
.rowend:                                          ; a readback row's end: PBEND, kept for the
  mov dword [rbx + cp_t.pbnew], 0                 ; handler's next rows, not over the next
  mov eax, [rbx + cp_t.reg + REG_PBEND * 4]       ; dispatch (cp.c, rowend)
  jmp .row
.rowcont:                                         ; an unpacked row's end: PBCONTINUE
  mov eax, [rbx + cp_t.reg + REG_PBCONTINUE * 4]
.row:
  mov [rbx + cp_t.pc], eax
  mov dword [rbx + cp_t.pst], 0
  mov dword [rbx + cp_t.ptgt], 0
  jmp .lookup
.abandon:
  mov dword [rbx + cp_t.running], 0
  lea rcx, [s_abandon]
  call log_once_abandon
  jmp .loop
.out:
  call gw_publish                                 ; (a repeated broadcast still open: gfx/gework.asm)
  add rsp, 40
  pop r15
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; log_once_abandon(rcx = the message, rbx = cp_t): s_abandon, once (cp_t.seen bit 31)
log_once_abandon:
  bts dword [rbx + cp_t.seen], 31
  jc .no
  sub rsp, 40
  call log_str
  call log_nl
  add rsp, 40
.no:
  ret

PIPE_STATE_FITS PS_CP
