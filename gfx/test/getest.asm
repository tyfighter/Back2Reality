;
; getest.asm - getest.exe: the emulator's GE / CP translators against the reference model
;
;   getest GE8prom.u script.bin out.bin     the i860 JIT alone
;   getest -t trace.mpgtrace out.bin        the whole pipe: an emulator MPG trace -> CP -> GE
;   getest -t trace.mpgtrace -              ... the result records' SHA-256 instead of their file:
;                                           "results N bytes, SHA-256 HEX" (hash_start; what
;                                           tools/re/regress.py compares with the replay's)
;   getest -t trace.mpgtrace out.bin st.bin   ... and GE 0's r and f (64 words) before each
;                                           FIFO command, for repipe --states (finding where
;                                           the JIT and the model part)
;   getest -s trace.mpgtrace out.bin K       ... one unit per block, no chaining, and from FIFO
;                                           command K on (decimal, counted as -t's states) the
;                                           running GE's state before each unit in steps.bin,
;                                           200000 at most: {u64 units since command K (GE 0's
;                                           count then), u32 pc, 0, r[32], f[32], apipe[3],
;                                           mpipe[3]} (debugging, against repipe --steps, a one-GE
;                                           walk: only a one-GE trace lines up)
;   getest -g vectors.bin                   the GEF output conversion (gfx/gef.asm) against
;                                           repipe --gefvec's stores and expected words
;   getest -r trace.mpgtrace out.rast [BYTE]  the fast way from a trace to a raster stream, for
;                                           gfxview / rerast: the whole pipe as the GEs run live,
;                                           the .rast streamed to disk as it comes, stopping (if
;                                           given) at that byte of the trace (tracescan's positions)
;   getest -c trace.mpgtrace out.rast BYTE,BYTE,...  -r with cuts: one replay for the frames at
;                                           many places (tools/re/hlesweep.py, ntgold.py; until
;                                           2026-12-02 a replay and a stream each).  The bytes
;                                           ascending, CUT_MAX at most.  A cut is made just before
;                                           the first tagged FIFO store at or after its byte
;                                           (gfx/pipe.asm pipe_cut: the frame a replay stopped
;                                           there ends on, the rest of the stream unchanged), as
;                                           an 0x09 record; the replay stops at the last.  Each is
;                                           logged, "getest: cut N at byte B (asked A)", with
;                                           ", venice HLE's command 0xTAG in progress" where a
;                                           replay stopped there would have carried one out and
;                                           the frame here lacks it (pipe_cut says when).  For
;                                           -r and -c, out.rast "-" is standard output, a pipe:
;                                           getest -c TRACE - BYTES | gfxview - (the replay and
;                                           the draw at once, and no file; the log is stderr's)
;
; -r's .rast has two record forms (docs/re-renderer.md).  repipe --rast writes the GEs' stores, this
; the words they turned into, so the GEF conversion isn't run again and neither tool's GEF state
; matters:
;     0x0D000000 | reg << 16 | bits 47:32, bits 31:0   a Triangle Bus word (raster side), one record:
;                                         half the room of the 0x0E form, and this is most of the file
;     0x0F000000 | VC address, value      a CPU VC write (the trace's kind 4), or a GE's MPG-side
;                                         0x41 / 0x42 pair: (value, VC address), which is what
;                                         gfx_mpg_vc and rerast's word() make of it
; and -c's marks: 0x09000000 | N, the trace's record (byte / 8) the cut was made before: cut N's
; frame is the one there (gfxview -F / -W, rerast --cut: the N-th of each)
; No frame buffer or draw list is wanted, so raster_word doesn't run: word_r keeps only what comes
; back into the pipe, a read for the CP (passthrough 0x4194 with bit 3, 0x4196 = 1: repipe's fb_word
; does just this too, and raster.asm .read is the same test).  Checked: the words equal -t's with
; GETEST_WORDS (full raster_word), and repipe --rast draws the same screen and planes (docs/tools.md).
;
; Profiling the GEs (docs/re-ge.md "Speed"), as B2R's -j / -k: GETEST_GEDUMP=FILE records the
; translations and writes those still live to FILE at exit (tools/re/geaot.py image);
; GETEST_GECOUNT=FILE writes a profiling image's counts (getest_aot.exe) to FILE.
; GETEST_NOLOG=1: -t without the GEF accesses' log, as the GEs run live (the JIT's paths and the
; time without the logging; out.bin then has the marker and the final state alone, which must
; still match).
; GETEST_THREAD=1: plain -t through the pipe thread (gfx/pipe.asm pipe_start, b2r -H): the
; FIFO stores go into its ring and it runs them; out.bin must still equal repipe's.
; GETEST_ONE=1: with GETEST_HLE and without the thread, the stores one by one.  Without it, -r and -t
; hand them to venice HLE in runs, as the pipe thread does (gfx/pipe.asm pipe_run), and it joins
; neighbouring primitives in one draw record; one by one each has a record of its own, and both must
; draw the same (tools/re/joinchk.py).  One by one anyway: with GETEST_HLESEQ, GETEST_RECS,
; GETEST_WORDS, GETEST_MPGF or GETEST_TL, with -s, and with GETEST_TWIN (but for GETEST_THREAD's).
; GETEST_PUB=1 (with GETEST_THREAD, 2026-11-30): the stores published in batches, as B2R's run
; loop has them (g_pipe_pub = 1024, gfx/pipe.asm "Batches"); with no rounds here the rest go at
; each RESET's pipe_sync, at a full ring (room) and at the end (pipe_stop).
; GETEST_WORDS=1: every word the GEF sends the raster in out.bin too: 0xFFFFFFFC, reg, low, high;
; and before each tagged FIFO command a marker, 0xFFFFFFFB, tag, its word, 0 (tools/re/hlewords.py),
; but with GETEST_THREAD, whose pipe thread writes the words (until 2026-12-09 this thread wrote the
; markers all the same: records lost, and now and then a crash).
; GETEST_RECS=FILE: -t's draw records, as vk_draw would get them, into FILE, with a marker record
; (0xFFFF0000 | tag, its word) before each tagged FIFO command: the JIT's, or venice HLE's with
; GETEST_HLE (tools/re/hlerecs.py compares two runs).
; GETEST_GW=1: -t with the GEs on threads of their own (gfx/gework.asm, as B2R runs them);
; with GETEST_NOLOG only (the log is the GEs' order).  -r and -c too (2026-12-02: dm1's JIT
; replay 23.9 s on one thread, 14.9 s so; tools/re/cutdraw.py sets it): the merge is drained
; before each record that isn't a GE's (rast_order), so the .rast is the same byte for byte.
; GETEST_NOBUS=1: the GEs' output without the output bus (gfx/pipe.asm g_bus_on 0): as it comes.
; GETEST_BUSLOG=1: each hand-off of the output bus logged, and each GE's first store that waits,
; and (gfx/pipe.asm bus_check) the first 64 broadcasts the CP makes, with every GE finished and
; nothing waiting, while the bus is at another GE than the CP's next.  GETEST_BUSLOG=2: and every
; packet the CP sends (its GE, command, the GEs dealt to, and how much waits in each GE's queue)
; and every record that waits (no tool in the tree reads them).
; GETEST_MPGW=1: and every GE store to the MPG side (g_pipe_mpg): 0xFFFFFFFD, reg, value, high |
; code << 8 | the storing GE << 16 (g_ge_cur; the bus's queues deliver as their GE).  With
; GETEST_NOLOG, the two are the pipe's whole output in its order, which the GEs on threads of their
; own (GETEST_GW, gfx/gework.asm) must keep.
; The words of a run with the log and one without must be the same (the paths only the live
; emulator takes otherwise).
; GETEST_TCOPY=1: IRIX 6.2's depth copies into texture memory skipped (gfx/i860jit.asm tc_hook).
; GETEST_HLE=1: venice HLE (gfx/hle.asm, as B2R by default) has the pipe for a cp.u / ge.u pair
; it knows; GETEST_HLESEQ=FILE: every command it decoded, as repipe --cmdseq writes them
; (tools/re/hleseq.py compares the two).  With -r, the HLE's draw records go into the .rast
; (0x0C records: gfxview draws them), its texture downloads too (0x0B: gfxview puts them in
; texture memory), its DG2 writes as the GEs' do.
; GETEST_VOF=FILE: the video format the trace ran in (SGI's dg2/vof/*.u, as gfxview's and B2R's
; --vof): the multisample store's size (gfx/vof.asm vof_set), which venice HLE's multisampled records
; carry (gfx/hlegl.asm ms_on) and raster.asm's DRAW_MSST records too; without it 1280x1024_60's,
; none on one RM (and venice HLE draws every context single-sampled).  A file unread, or not a
; format the display takes, is an error.
; GETEST_RMS=N: the RM count the trace ran with, 1 (the default), 2 or 4 (as B2R's and gfxview's
; --rms: gfx/vof.asm recfg_rms, which sizes the multisample store for 1280x1024_60 at that count:
; 8 samples on two RMs, 16 on four), read before GETEST_VOF; another is an error.
; GETEST_RMTYPE=T: the RM boards' type the trace ran with, 4 (the default) or 5 (as B2R's and
; gfxview's --rmtype: gfx/vof.asm recfg_rmt, an RM5's texture memory, 4 times an RM4's); another is
; an error.
; GETEST_SPLICE=BYTE,FILE: the trace up to BYTE (tracescan's positions), then FILE's records (its
; own form, as tools/re/splice.py makes them) in place of the rest: tools/re/hleprobe.py's probes,
; whose commands go in at the end of up to a gigabyte of a program's (copies of the traces until
; 2026-12-10).  FILE's bytes count on from BYTE (-c's cuts).  -t's out.bin has what the pipe sent
; from there on only.  Not with GETEST_THREAD.
; GETEST_FAKEFB=1: host reads (vk_read_fb: there's no GPU) get made-up pixels that say where they
; are (x, y and the buffer: see vk_read_fb), so venice HLE's answers to reads (GETEST_HLESEQ's MPG
; stores) can be checked offline, and venice JIT's depth and stencil reads, whose values the CP
; sends the GEs (gfx/raster.asm raster_read_entry: GETEST_MPGF's packer stores); without it, zeros.
; What a depth or stencil copy (glCopyPixels) draws depends on them; nothing else drawn does.
; GETEST_MPGF=FILE: -r keeps every GE store to the MPG side (g_pipe_mpg), as GETEST_MPGW's
; records (0xFFFFFFFD, reg, value, high | code << 8), with GETEST_WORDS's marker before each tagged
; FIFO command (0xFFFFFFFB, tag, its word, 0), and writes them to FILE at the end: what -t can't
; show of a host read, whose pixels come back only through the raster stage (word_r): the packer's
; stores (0x20-0x31) with the CP's readback references, which sys/mpg.asm resolves and packs.
; tools/re/regress.py reads FILE ("gt3 JIT reads"); gt3's packer settings were read from it by hand
; (2026-12-04, docs/re/hle-opengl.md "glReadPixels").
; GETEST_PSTAT=1: at -t's end, the performance counters (gfx/pstat.asm, as B2R prints at exit):
; the packets and each GE's units, the GE runs' time, GEF words, raster records.  With
; GETEST_THREAD, the pipe thread's stage times too.  (docs/tuning.md)
; GETEST_TWIN=N: -t's trace into N RealityEngine pipes at once, 1 or 2 (gfx/pipes.asm), pipe 1's
; TWIN_LAG records behind pipe 0's, and what each pipe puts out (the GEF's words, the GEs' MPG-side
; stores, the draw records) counted and hashed, "getest: pipe 0: words N, MPG stores N, draws N,
; hash HEX": every line of every run must be the same, or two pipes share something that each
; should have of its own (tools/re/regress.py "twin").  No result records (GETEST_NOLOG is
; implied); with GETEST_HLE, GETEST_THREAD, GETEST_PUB and GETEST_GW as elsewhere here,
; but not GETEST_SPLICE.
; GETEST_TL=FILE: -t's progress to FILE at the end, as b2r -L writes its timeline (gfx/pstat.asm):
; every 4096th FIFO store's number (as pstat_queued, kind 1) with its time, so tools/perf/replay.py
; can find how long the replay took over any stretch of the trace's stores.  Not with GETEST_THREAD.
;
; Script mode loads the textport GE code from GE8prom.u, boots it, then runs the script and writes
; every GEF access, the markers and the final state:
;   script.bin: u32 records.  Before the first record the GE boots (runs from the entry until it
;   waits for a command).  Then:
;     1 cmd n w[n]   queue a packet, run until the GE waits again
;     2 a b          r22 = a, r23 = b, r1 = 0xFFE00000, pc = 0xFFE26980 (the runtime's signed
;                    divide), mode = 0; run until pc = 0xFFE00000
;     0              end
;   out.bin: 16-byte records, little-endian u32s
;     kind | size << 8, addr, value, GE      every GEF access g_ge_log sees (kind 0 read, 1 write),
;                                            in order; GE = g_ge_cur
;     0xFFFFFFFF, icount (low 32), pc, mode  after the boot and after each packet
;     0xFFFFFFFD, r22, icount (low 32), pc   after each divide
;     0xFFFFFFFE, 0, 0, 0                    then r[32], f[32], cc, lcc, sc, 0 (the final state)
; (Script mode has no generator or oracle in the tree: the trace mode exercises the JIT far more
; widely.)  Trace mode
; feeds the trace's FIFO stores and RESETs to gfx/pipe.asm, which gets its CP and GE code from
; the trace itself, and writes every GEF access, then one marker and the final state (GE 0's);
; out.bin must equal repipe's output.
;

%include "gfx.inc"
%include "pstat.inc"

default rel
bits 64

extern cpu_start, mem_start
extern GetCommandLineA, WriteFile, CloseHandle, GetStdHandle
extern VirtualAlloc, ExitProcess, GetEnvironmentVariableA
extern VirtualFree, CreateEventA, SetEvent, WaitForSingleObject
extern os_valloc, os_read_file, os_map_file, os_create, os_create_seq, os_write, os_write_file
extern os_thread, os_token, os_dec                ; (sys/osutil.asm)
extern AddVectoredExceptionHandler, VirtualQuery, GetModuleHandleA   ; (crash_report)
extern BCryptCreateHash, BCryptHashData, BCryptFinishHash   ; (bcrypt.dll: -t's "-", hash_start)
extern g_ge_rec, ge_aot_dump, ge_aot_report
extern g_tcopy
extern vof_load, recfg_rms, recfg_rmt             ; (gfx/vof.asm: GETEST_VOF, GETEST_RMS,
                                                  ; GETEST_RMTYPE)
PIPE_EXTERN g_recfg
PIPE_EXTERN g_draw_batch                          ; (gfx/raster.asm: lists sent, for its fog records)
extern g_hle, g_hle_seq, g_hle_apart, g_hle_draw, g_hle_texw, g_hle_tcopy, hle_finish   ; (gfx/hle.asm: venice HLE)
PIPE_EXTERN g_draw_cur, g_draw_n                  ; (gfx/raster.asm: the list vk_draw gets)
PIPE_EXTERN g_draw_seq                            ; (gfx/raster.asm: the draws recorded so far)
extern raster_rdx                                 ; (gfx/raster.asm: a read's first and last column)
extern raster_word                                ; (gfx/raster.asm)
extern log_str, log_nl, log_flush, log_hex32, log_hex64, log_dec
extern pstat_init, pstat_report, pstat_tl_open, pstat_queued, pstat_finish, g_ps ; (gfx/pstat.asm)
extern gef_store, gef_flush
PIPE_EXTERN g_gef_word, ges_ptr, cp_ptr, g_ge_cur
extern pipe_init, pipe_fifo, pipe_run, pipe_reset, g_pipe_nge, pipe_cut
extern g_fcg
extern g_bus_on, g_bus_verbose
PIPE_EXTERN g_pipe_no
extern pipe_start, pipe_stop, pipe_sync, pipe_unlock, pipe_workers, g_pipe_pub
extern gw_drain                                   ; (gfx/gework.asm: -r / -c's rast_order)
PIPE_EXTERN g_gw_on
section .rdata
ge_counts:  db 1, 1, 1, 1, 1, 2, 4, 8               ; UBUS_STATUS bits 2:0 -> GEs (sys/mpg.asm)
fcg_counts: db 1, 1, 2, 4, 6, 8, 10, 12             ; an FCG's 0xa818 bits 6:4 (sys/fcg.asm)
section .text

global main, vk_draw, vk_send, vk_tex, vk_read_fb, g_rb_gen, vk_lut, g_vk_dirty, vk_tcopy, vk_read_tm

OUT_MAX         equ 1 << 30                       ; the -t states / -s steps buffers
OUT_RESERVE     equ 64 << 30                      ; the result records: address space reserved,
OUT_CHUNK       equ 256 << 20                     ; committed a chunk at a time as put needs it
                                                  ; (ideas' trace writes 2.3 GiB; the regression
                                                  ; runs a dozen getests at once)
RAST_BUF        equ 16 << 20                      ; -r: the .rast goes out this much at a time,
RAST_PIPE       equ 1 << 20                       ; in writes of this much at most into a pipe
                                                  ; ("-"; tools/re/inproc.py's hold 1 MiB):
                                                  ; 16 MiB ones from a regression's getests
                                                  ; failed while the machine's commit was
                                                  ; spent (2026-12-14, 0xC000009A; INFERRED:
                                                  ; the kernel holds what the pipe can't take
                                                  ; until it is read)
CUT_MAX         equ 64                            ; -c: cuts at most
TWIN_LAG        equ 5000                          ; GETEST_TWIN: pipe 1's records behind pipe 0's
DIVIDE          equ 0xFFE26980
SENTINEL        equ 0xFFE00000

section .rdata
s_usage:  db "usage: getest GE8prom.u script.bin out.bin | -t trace out.bin [st.bin] | -r trace out.rast|- [byte] | -c trace out.rast|- byte,byte,... | -s trace out.bin K | -g vectors.bin", 0
s_cut:    db "getest: cut ", 0
s_cut_at: db " at byte ", 0
s_cut_ask: db " (asked ", 0
s_cut_left: db "), venice HLE's command 0x", 0
s_cut_left2: db " in progress", 0
s_cut_end: db ")", 0
s_gwords: db "getest: GEF words ", 0
s_gexp:   db ", expected ", 0
s_gbad:   db ", mismatches ", 0
s_noread: db "getest: cannot read ", 0
s_nowr:   db "getest: cannot write the output", 0
s_full:   db "getest: cannot commit more memory for the result records", 0
s_halted: db "getest: the GE halted", 0
s_rfull:  db "getest: cannot write the .rast", 0
s_rdone:  db "getest: raster words ", 0
s_cpw:    db "getest: the CP waits in a command: pc, resume state, its target, entries, PBEND, PBCONTINUE, PBCOUNT, columns, rows, fields left:", 0
s_cpw_sp: db " ", 0
align 4
cpw:      dd cp_t.pc, cp_t.pst, cp_t.ptgt, cp_t.fn, cp_t.reg + 0x1b * 4, cp_t.reg + 0x1c * 4, cp_t.reg + 0x1a * 4
          dd cp_t.reg + 0x68 * 4, cp_t.reg + 0x69 * 4, cp_t.pbn, -1
s_rvc:    db ", VC writes ", 0
s_results: db "results ", 0
s_sha256: db " bytes, SHA-256 ", 0
s_nohash: db "getest: the result records' SHA-256 failed (bcrypt)", 0

section .data
align 8
gep:      dq ge                                   ; the GE being tested
cut_at:   dq -1                                   ; -c: the next cut's record (-1: none, or not -c)
s_dash_t: db "-t", 0
s_env_dump:  db "GETEST_GEDUMP", 0
s_env_count: db "GETEST_GECOUNT", 0
s_env_nolog: db "GETEST_NOLOG", 0
s_env_thread: db "GETEST_THREAD", 0
s_env_one: db "GETEST_ONE", 0
s_env_pub:   db "GETEST_PUB", 0
s_env_words: db "GETEST_WORDS", 0
s_env_mpgw:  db "GETEST_MPGW", 0
s_env_nobus: db "GETEST_NOBUS", 0
s_env_buslog: db "GETEST_BUSLOG", 0
s_env_gw:    db "GETEST_GW", 0
s_env_tcopy: db "GETEST_TCOPY", 0
s_env_pstat: db "GETEST_PSTAT", 0
s_env_tl:    db "GETEST_TL", 0
s_env_hle:   db "GETEST_HLE", 0
s_env_hleseq: db "GETEST_HLESEQ", 0
s_env_recs:  db "GETEST_RECS", 0
s_env_fakefb: db "GETEST_FAKEFB", 0
s_env_mpgf:  db "GETEST_MPGF", 0
s_env_vof:   db "GETEST_VOF", 0
s_novof:     db "getest: GETEST_VOF: unreadable, or not a video format file the display takes (the RM count's, progressive): ", 0
s_env_rms:   db "GETEST_RMS", 0
s_norms:     db "getest: GETEST_RMS: not 1, 2 or 4: ", 0
s_env_rmt:   db "GETEST_RMTYPE", 0
s_normt:     db "getest: GETEST_RMTYPE: not 4 or 5: ", 0
s_env_splice: db "GETEST_SPLICE", 0
s_env_twin:  db "GETEST_TWIN", 0
s_tw_pipe:   db "getest: pipe ", 0
s_tw_words:  db ": words ", 0
s_tw_mpg:    db ", MPG stores ", 0
s_tw_draws:  db ", draws ", 0
s_tw_hash:   db ", hash ", 0
s_nosplice:  db "getest: GETEST_SPLICE: not BYTE,FILE, or no such file: ", 0
s_steps:  db "steps.bin", 0

section .bss
alignb 8
gw_buf:   resq 1
gw_n:     resd 1
          resd 1
alignb 64
ge:       resb ge_t_size
alignb 8
argv:     resq 4
env_dump:  resb 264                              ; GETEST_GEDUMP / GETEST_GECOUNT's paths
env_count: resb 264
env_tl:    resb 264                               ; GETEST_TL's path
env_hleseq: resb 264                              ; GETEST_HLESEQ's path
env_splice: resb 296                              ; GETEST_SPLICE
env_nolog: resb 8                                 ; GETEST_NOLOG: nothing logged (as live), for timing
nolog:     resd 1
twin:      resd 1                                 ; GETEST_TWIN: the pipes the trace goes into (0:
                                                  ; the plain replay)
fakefb:    resd 1                                 ; GETEST_FAKEFB: vk_read_fb's made-up pixels
fakefb_buf: resq 1                                ; ... their room (VirtualAlloc, at the first read)
thread:    resd 1                                 ; GETEST_THREAD: -t through the pipe thread
runs:      resd 1                                 ; the stores go to the pipe in runs (pipe_run)
one:       resd 1                                 ; GETEST_ONE: one by one
alignb 8
RUN_MAX    equ 1024
run_buf:   resq RUN_MAX                           ; a run of them
pstat_on:  resd 1                                 ; GETEST_PSTAT: the counters at -t's end
tl_on:     resd 1                                 ; GETEST_TL: the replay's progress to a file
           resd 1
words_to:  resq 1                                 ; GETEST_WORDS: where the raster's words were going
rfile:     resq 1                                 ; -r: the .rast's handle (0: not -r)
mpgf_h:    resq 1                                 ; GETEST_MPGF: -r's MPG-side stores' file (0: none)
rbuf:      resq 1                                 ; ... what is waiting to go to it
rlen:      resq 1
rpiece:    resq 1                                 ; ... a write's bytes at most (RAST_BUF/PIPE)
rstop:     resq 1                                 ; ... the trace's records to feed (0: all)
splice:    resq 1                                 ; GETEST_SPLICE: the records to come (0: none, or
splice_n:  resq 1                                 ; begun), how many, the trace's record they follow
splice_at: resq 1
cut_b:     resq CUT_MAX                           ; -c: the cuts' bytes as asked, ascending
cut_n:     resq 1                                 ; ... how many
cut_i:     resq 1                                 ; ... the next one's index
rwords:    resq 1                                 ; ... raster words, VC writes so far
rvcs:      resq 1
rvc_lo:    resd 1                                 ; ... the low word of a GE's 0x41 / 0x42 store
rpt:       resd 7                                 ; ... passthrough 0x4190 .. 0x4196 (word_r)
rpt_8005:  resd 1                                 ; ... and 0x8005, 0x8040 (word_r: a read's kind)
rpt_8040:  resd 1
dram:     resq 1
outbuf:   resq 1
outlen:   resq 1
outcap:   resq 1                                  ; the result records' committed bytes
hash_on:  resd 1                                  ; -t TRACE -: the records hashed (hash_start)
hdone:    resd 1                                  ; ... the last mark is published
hfail:    resd 1                                  ; ... bcrypt failed on the hasher's thread
          resd 1
hmark:    resq 1                                  ; ... the records before it are written
hhash:    resq 1                                  ; ... bcrypt's hash, the event, the thread
hevent:   resq 1
hthread:  resq 1
digest:   resb 32
stbuf:    resq 1                                  ; -t states (0: none)
stlen:    resq 1
stepbuf:  resq 1                                  ; -s steps (0: none)
steplen:  resq 1
steplo:   resq 1                                  ; -s: icount at command K
stepk:    resq 1
stepn:    resq 1                                  ; FIFO commands so far
image:    resq 1
script:   resq 1
iobuf:    resq 2
fsize:    resq 1

PIPE_STATE vk                                     ; (in gfx/vk.asm's part, which isn't linked here)
vk_lut:     resq 1                                ; no display tables (raster.asm gfx_vc skips)
g_vk_dirty: resd 1
g_rb_gen:   resd 1
tw_to:      resq 1                                ; GETEST_TWIN: where the raster's words were going
tw_h:       resq 1                                ; ... what the pipe has put out, hashed (twin_mix),
tw_words:   resq 1                                ; ... the raster words in it,
tw_mpg:     resq 1                                ; ... the GEs' MPG-side stores,
tw_draws:   resq 1                                ; ... the draw records
PIPE_STATE_END

; read_file(rcx = path) -> rax = the file's bytes (os_read_file: zeros after them), 0 when it can't
; be read whole ("getest: cannot read PATH" logged)
read_file:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call os_read_file
  lea rcx, [rax + 1]
  cmp rcx, 1
  ja .out
  lea rcx, [s_noread]
  call log_str
  mov rcx, rbx
  call log_str
  call log_nl
  xor eax, eax
.out:
  add rsp, 32
  pop rbx
  ret

; map_file(rcx = path) -> rax = the file mapped for reading (os_map_file: a trace can be well over
; 4 GB, and over the memory), fsize its size; 0 when it can't be (logged, as read_file)
map_file:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call os_map_file
  mov [fsize], rdx
  test rax, rax
  jnz .out
  lea rcx, [s_noread]
  call log_str
  mov rcx, rbx
  call log_str
  call log_nl
  xor eax, eax
.out:
  add rsp, 32
  pop rbx
  ret

; put(ecx, edx, r8d, r9d): one 16-byte result record (keeping 512 bytes spare after it for the
; final state).  Preserves every general register but rax, r10.
put:
  mov r10, [outlen]
  lea rax, [r10 + 16 + 512]
  cmp rax, [outcap]
  ja .grow
.room:
  mov rax, [outbuf]
  mov [rax + r10], ecx
  mov [rax + r10 + 4], edx
  mov [rax + r10 + 8], r8d
  mov [rax + r10 + 12], r9d
  add r10, 16
  mov [outlen], r10
  ret
.grow:                                            ; commit the next chunk of the reservation
  push rbp                                        ; (aligning the stack itself: the GE log
  mov rbp, rsp                                    ; reaches put through tail jumps from JIT
  push rcx                                        ; helpers)
  push rdx
  push r8
  push r9
  push r11
  and rsp, -16
  sub rsp, 32
  mov rcx, [outbuf]
  add rcx, [outcap]
  mov edx, OUT_CHUNK
  mov r8d, 0x1000                                 ; MEM_COMMIT
  mov r9d, 4                                      ; PAGE_READWRITE
  call VirtualAlloc
  test rax, rax
  jz .full
  add qword [outcap], OUT_CHUNK
  cmp dword [hash_on], 0
  je .grown
  mov rax, [outlen]                               ; -t TRACE -: the hasher may take every record
  mov [hmark], rax                                ; so far (a chunk's worth since the last mark)
  mov rcx, [hevent]
  call SetEvent
.grown:
  lea rsp, [rbp - 40]
  pop r11
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rbp
  mov r10, [outlen]
  jmp .room
.full:
  lea rcx, [s_full]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess

; hash_start: getest -t TRACE -: the result records hashed (SHA-256, bcrypt's) instead of written to
; a file, by a thread of their own as put makes them (hasher), and the pages hashed given back
; (2026-12-02: ideas3's records are 8.4 GB, which took 4 s to write and 5 s for regress.py to read
; back and hash, after a 12 s run).  The hash is what tools/re/regress.py compares with the replay's
; (the golden file's SHA-256, hashlib's: the same bytes, so the same hash).
hash_start:
  sub rsp, 56
  mov ecx, 0x41                                   ; BCRYPT_SHA256_ALG_HANDLE
  lea rdx, [hhash]
  xor r8d, r8d                                    ; (bcrypt keeps the hash's state itself)
  xor r9d, r9d
  mov qword [rsp + 32], 0                         ; (no secret: a plain hash)
  mov qword [rsp + 40], 0
  mov qword [rsp + 48], 0
  call BCryptCreateHash
  test eax, eax
  jnz .fail
  xor ecx, ecx
  xor edx, edx                                    ; (auto-reset)
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  test rax, rax
  jz .fail
  mov [hevent], rax
  lea rcx, [hasher]
  xor edx, edx
  xor r8d, r8d                                    ; (the default stack)
  call os_thread
  test rax, rax
  jz .fail
  mov [hthread], rax
  mov dword [hash_on], 1
  add rsp, 56
  ret
.fail:
  lea rcx, [s_nohash]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess

; hasher (a thread): the records before hmark, as put publishes it at each chunk it commits, into
; the hash, and their whole pages decommitted (nothing reads them again: ideas3's 8.4 GB stay
; about a chunk); hdone, set after the last mark (the final state's), ends it.  The order: put's
; thread writes the records, then hmark (then hdone); this one reads hdone, then hmark, then the
; records, and x86 keeps both orders, so a mark seen has its records, and hdone seen, the last mark.
hasher:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  xor ebx, ebx                                    ; hashed so far (bytes)
  xor edi, edi                                    ; decommitted so far (bytes, whole pages)
.loop:
  mov r12d, [hdone]
  mov rsi, [hmark]
  cmp rbx, rsi
  jb .work
  test r12d, r12d
  jnz .out
  mov rcx, [hevent]
  mov edx, -1                                     ; (INFINITE)
  call WaitForSingleObject
  jmp .loop
.work:
  sub rsi, rbx
  mov eax, 1 << 30                                ; (BCryptHashData's length is 32 bits)
  cmp rsi, rax
  cmova rsi, rax
  mov rcx, [hhash]
  mov rdx, [outbuf]
  add rdx, rbx
  mov r8d, esi
  xor r9d, r9d
  call BCryptHashData
  test eax, eax
  jnz .failed
  add rbx, rsi
  mov rsi, rbx                                    ; the whole pages hashed, back to the system
  and rsi, -4096
  cmp rsi, rdi
  jbe .loop
  mov rcx, [outbuf]
  add rcx, rdi
  mov rdx, rsi
  sub rdx, rdi
  mov r8d, 0x4000                                 ; MEM_DECOMMIT
  call VirtualFree
  mov rdi, rsi
  jmp .loop
.failed:
  mov dword [hfail], 1
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  xor eax, eax
  ret

; step_cb(ge_t *rcx): -s, before each (one-unit) block: the state, from unit steplo on
STEP_REC        equ 16 + 256 + 6 * ge_val_size
step_cb:
  mov rax, [rcx + ge_t.icount]
  cmp rax, [steplo]
  jb .no
  sub rax, [steplo]
  mov rdx, [steplen]
  cmp rdx, 200000 * STEP_REC
  jae .no
  push rsi
  push rdi
  mov rdi, [stepbuf]
  add rdi, rdx
  mov [rdi], rax
  mov eax, [rcx + ge_t.pc]
  mov [rdi + 8], eax
  mov dword [rdi + 12], 0
  add rdi, 16
  mov rsi, rcx
  push rcx
  mov ecx, 64
  rep movsd                                       ; r, f
  pop rsi
  add rsi, ge_t.apipe
  mov ecx, 6 * ge_val_size / 4
  rep movsd                                       ; apipe, mpipe (adjacent)
  add qword [steplen], STEP_REC
  pop rdi
  pop rsi
.no:
  ret

; the GEF access log (g_ge_log): (kind | size << 8 ecx, addr edx, value r8d)
log_cb:                                           ; (the record's last word: the GE)
  mov r9d, [g_ge_cur]
  jmp put

marker:
  sub rsp, 40
  mov rax, [gep]
  mov ecx, 0xFFFFFFFF
  mov edx, [rax + ge_t.icount]
  mov r8d, [rax + ge_t.pc]
  mov r9d, [rax + ge_t.mode]
  call put
  add rsp, 40
  ret

; run the GE until it stops; complain if it halted
run:
  sub rsp, 40
  mov rcx, [gep]
  call ge_run
  mov [rsp + 32], eax
  call gef_flush
  mov eax, [rsp + 32]
  cmp eax, GE_STATUS_HALT
  jne .ok
  lea rcx, [s_halted]
  call log_str
  call log_nl
.ok:
  add rsp, 40
  ret

; vk_draw(): raster.asm flushes its full draw list here; the test draws nothing.  GETEST_RECS=FILE:
; the records first, as they are (DRAW_WORDS u32s each), into FILE: the JIT's raster stage's, or
; venice HLE's with GETEST_HLE (tools/re/hlerecs.py compares two runs')
vk_draw:
  cmp dword [twin], 0
  jne twin_draw
  cmp qword [recs_h], 0
  je .none
  sub rsp, 40
  mov rcx, [recs_h]
  mov rdx, [g_draw_cur]
  mov r8d, [g_draw_n]
  imul r8d, r8d, draw_t_size
  call os_write
  add rsp, 40
.none:
  mov dword [g_draw_n], 0
  inc dword [g_draw_batch]                        ; (a list gone: raster.asm fog_ensure)
  ret

; rec_marker(u32 offset ecx, u32 word edx): GETEST_RECS: the draw records so far, then a marker
; record for the FIFO command about to go in: [0] = 0xFFFF0000 | tag, [1] = its word (hlerecs.py
; shows the records under the command they came after)
rec_marker:
  push rbx
  push rsi
  sub rsp, 56
  mov ebx, ecx
  mov esi, edx
  call vk_draw
  lea rax, [mark_rec]
  shr ebx, 3
  and ebx, 0x3ff
  or ebx, 0xFFFF0000
  mov [rax], ebx
  mov [rax + 4], esi
  mov rcx, [recs_h]
  mov rdx, rax
  mov r8d, draw_t_size
  call os_write
  add rsp, 56
  pop rsi
  pop rbx
  ret

; ── GETEST_TWIN: the trace into more than one pipe ──────────────────────────────────────────────
; twin_mix(eax): a dword into the hash of what the pipe puts out (FNV-1a's step, with dwords).
; Clobbers rax, r10
twin_mix:
  mov eax, eax
  xor rax, [tw_h]
  mov r10, 0x100000001b3
  imul rax, r10
  mov [tw_h], rax
  ret

; twin_word(u32 reg ecx, u64 word rdx): g_gef_word: a raster word, then on its way
twin_word:
  mov eax, ecx
  call twin_mix
  mov eax, edx
  call twin_mix
  mov rax, rdx
  shr rax, 32
  call twin_mix
  inc qword [tw_words]
  jmp [tw_to]

; twin_mpg(u32 reg ecx, u32 value edx, u32 high r8d, u32 code r9d) -> eax = 1: g_pipe_mpg: a GE's
; store to the MPG side
twin_mpg:
  mov eax, ecx
  call twin_mix
  mov eax, edx
  call twin_mix
  mov eax, r9d
  shl eax, 8
  or eax, r8d
  call twin_mix
  inc qword [tw_mpg]
  mov eax, 1
  ret

; twin_draw(): vk_draw: the draw list's records, then the list empty
twin_draw:
  push rbx
  push rsi
  mov rsi, [g_draw_cur]
  mov eax, [g_draw_n]
  add [tw_draws], rax
  imul ebx, eax, DRAW_WORDS
  test ebx, ebx
  jz .done
.word:
  mov eax, [rsi]
  add rsi, 4
  call twin_mix
  dec ebx
  jnz .word
.done:
  mov dword [g_draw_n], 0
  inc dword [g_draw_batch]
  pop rsi
  pop rbx
  ret

; twin_start(): (EACH_PIPE) the pipe made, what it puts out hashed, its threads (GETEST_THREAD,
; GETEST_GW)
twin_start:
  sub rsp, 40
  call pipe_init
  mov rax, [g_gef_word]
  mov [tw_to], rax
  lea rax, [twin_word]
  mov [g_gef_word], rax
  mov dword [g_hle_apart], 1                      ; (a record a primitive: how many join depends on
                                                  ; how far the pipe's thread has got)
  mov rax, 0xcbf29ce484222325                     ; (FNV-1a's start)
  mov [tw_h], rax
  cmp dword [thread], 0
  je .no_thread
  call pipe_start
.no_thread:
  lea rcx, [s_env_gw]
  lea rdx, [env_nolog]
  mov r8d, 8
  call GetEnvironmentVariableA
  test eax, eax
  jz .no_gw
  call pipe_workers
.no_gw:
  add rsp, 40
  ret

; twin_feed(u32 head ecx, u32 word edx): a trace record (its address and kind, its value) into the
; pipe: a FIFO store or a RESET
twin_feed:
  sub rsp, 40
  mov eax, ecx
  shr eax, 28
  and ecx, 0xffffff
  cmp eax, 1
  je .fifo
  cmp eax, 2
  jne .out
  cmp ecx, 0x008                                  ; MPG RESET (bit 0 set)
  jne .out
  test edx, 1
  jz .out
  call pipe_sync
  call pipe_reset
  call pipe_unlock
.out:
  add rsp, 40
  ret
.fifo:
  call pipe_fifo
  add rsp, 40
  ret

; twin_end(): (EACH_PIPE) the pipe's threads ended, its last draws, its line
twin_end:
  sub rsp, 40
  call pipe_stop
  call hle_finish
  call vk_draw
  lea rcx, [s_tw_pipe]
  call log_str
  mov ecx, [g_pipe_no]
  call log_dec
  lea rcx, [s_tw_words]
  call log_str
  mov rcx, [tw_words]
  call log_dec
  lea rcx, [s_tw_mpg]
  call log_str
  mov rcx, [tw_mpg]
  call log_dec
  lea rcx, [s_tw_draws]
  call log_str
  mov rcx, [tw_draws]
  call log_dec
  lea rcx, [s_tw_hash]
  call log_str
  mov rcx, [tw_h]
  call log_hex64
  call log_nl
  add rsp, 40
  ret

; vk_tex(): raster.asm's texture download decode; the test draws nothing
vk_tex:
  ret

; vk_send(): the list to the Vulkan thread early; the test has none
vk_send:
  ret

; vk_tcopy(): raster.asm's texture copy, made on the GPU; the test has no GPU
vk_tcopy:
  ret

; vk_read_tm(): texture memory from the GPU (raster_tex_dump, gfxview's); the test has none: 0
vk_read_tm:
  xor eax, eax
  ret

; vk_read_fb(x0 ecx, y0 edx, x1 r8d, y1 r9d, src [rsp + 40]): a host read's pixels (raster_snap_pixel,
; venice HLE's hx_read); the test has none: 0.  With GETEST_FAKEFB=1, made-up ones that say where
; they are, so that a read's answer names the pixels and the buffer it came from (a check of venice
; HLE's reads: docs/re-hle.md "Readbacks"): R = src << 12 | (x & 0xFF) << 4 | (y & 0xF) (an 8-bit
; index then holds x and y's low 4 bits, a channel's top 8 bits x's low 8), G = (y & 0xFF) << 4,
; B = src << 4, A = (x >> 8) | (y >> 8) << 4 | src << 8, rows y0 up, as vk.asm's, and for
; RD_SRC_RAW (X's ReadDisplay) four rectangles one after another, sources 0, 1, 3 and 4's, as
; vk.asm's; 0 for a rectangle vk.asm refuses
vk_read_fb:
  xor eax, eax
  cmp dword [fakefb], 0
  je .out
  cmp ecx, r8d                                    ; (x0 <= x1 < w, y0 <= y1 < h, unsigned)
  ja .out
  cmp r8d, [g_recfg + recfg.xmax]
  ja .out
  cmp edx, r9d
  ja .out
  cmp r9d, [g_recfg + recfg.ymax]
  ja .out
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov ebx, ecx
  mov esi, edx
  mov r12d, r8d
  mov r13d, r9d
  mov edi, [rsp + 32 + 40 + 40]                   ; src (above the pushes and the return address)
  mov rax, [fakefb_buf]
  test rax, rax
  jnz .fill
  mov ecx, [g_recfg + recfg.w]                    ; (once: four whole bands' room, RD_SRC_RAW's)
  imul ecx, [g_recfg + recfg.h]
  shl ecx, 5
  call os_valloc
  mov [fakefb_buf], rax
  test rax, rax
  jz .done
.fill:
  mov r10, rax
  mov r11d, edi                                   ; (the source asked for)
  test r11d, RD_SRC_RAW
  jz .src
  xor edi, edi                                    ; RD_SRC_RAW: sources 0, 1, 3 and 4
.src:
  mov r9d, esi                                    ; y
.row:
  mov r8d, ebx                                    ; x
.px:
  mov ecx, r8d
  and ecx, 0xff
  shl ecx, 4
  mov edx, r9d
  and edx, 0xf
  or ecx, edx
  mov edx, edi
  shl edx, 12
  or ecx, edx
  mov [r10], cx                                   ; R
  mov ecx, r9d
  and ecx, 0xff
  shl ecx, 4
  mov [r10 + 2], cx                               ; G
  mov ecx, edi
  shl ecx, 4
  mov [r10 + 4], cx                               ; B
  mov ecx, r8d
  shr ecx, 8
  mov edx, r9d
  shr edx, 8
  shl edx, 4
  or ecx, edx
  mov edx, edi
  shl edx, 8
  or ecx, edx
  mov [r10 + 6], cx                               ; A
  add r10, 8
  inc r8d
  cmp r8d, r12d
  jbe .px
  inc r9d
  cmp r9d, r13d
  jbe .row
  test r11d, RD_SRC_RAW
  jz .filled
  inc edi
  cmp edi, 2
  jne .src_n
  mov edi, 3
.src_n:
  cmp edi, 5
  jb .src
.filled:
  mov rax, [fakefb_buf]
.done:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
.out:
  ret

section .data
align 8
recs_h:     dq 0                                  ; GETEST_RECS's handle (vk_draw)
            dd 0
mark_rec:   times DRAW_WORDS dd 0                 ; (rec_marker's record)
section .text

; gw_cb(u32 reg ecx, u64 word rdx): getest -g's word sink
gw_cb:
  mov eax, [gw_n]
  cmp eax, 1 << 16
  jae .full
  mov rcx, [gw_buf]
  mov [rcx + rax*8], rdx
  inc dword [gw_n]
.full:
  ret

; GETEST_WORDS: a raster word (reg ecx, the 48 bits rdx) into out.bin, then on its way
word_cb:
  sub rsp, 56
  mov [rsp + 32], ecx
  mov [rsp + 40], rdx
  mov r9, rdx
  shr r9, 32
  mov r8d, edx
  mov edx, ecx
  mov ecx, 0xFFFFFFFC
  call put
  mov ecx, [rsp + 32]
  mov rdx, [rsp + 40]
  add rsp, 56
  jmp [words_to]

; -r: what has gathered goes to the .rast, rpiece bytes a write at most.  Keeps rcx, rdx, r8, r9
; (its callers are in the middle of a record) and aligns the stack itself, as put's .grow does
; (its callers come from JIT helpers).
rast_flush:
  push rbp
  mov rbp, rsp
  push rcx
  push rdx
  push r8
  push r9
  push rbx
  push rsi
  and rsp, -16
  sub rsp, 32
  mov rbx, [rbuf]
  mov rsi, [rlen]                                 ; (at most RAST_BUF)
.piece:
  test rsi, rsi
  jz .done
  mov r8, [rpiece]
  cmp r8, rsi
  cmova r8, rsi
  sub rsi, r8
  mov rcx, [rfile]
  mov rdx, rbx
  add rbx, r8
  call os_write
  test eax, eax
  jz .bad
  jmp .piece
.done:
  mov qword [rlen], 0
  lea rsp, [rbp - 48]
  pop rsi
  pop rbx
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rbp
  ret
.bad:
  lea rcx, [s_rfull]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess

; rast_vc(ecx = VC address, edx = value): -r, one 0x0F record
rast_vc:
  mov r10, [rlen]
  cmp r10, RAST_BUF - 8
  jbe .room
  call rast_flush
  xor r10d, r10d
.room:
  mov rax, [rbuf]
  or ecx, 0x0f000000
  mov [rax + r10], ecx
  mov [rax + r10 + 4], edx
  add r10, 8
  mov [rlen], r10
  inc qword [rvcs]
  ret

; cut_mark(u32 left ecx, u64 record rdx, u64 due r8): -c, every cut not yet made whose byte / 8 is at
; most r8 made at trace record rdx: an 0x09 record each into the .rast, logged with venice HLE's
; command pipe_cut left in progress (ecx, 0: none); then cut_at is the next cut's record (-1: none)
cut_mark:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov ebx, ecx
  mov rsi, rdx
  mov r12, r8
.one:
  mov rdi, [cut_i]
  cmp rdi, [cut_n]
  jae .none
  lea rax, [cut_b]
  mov rax, [rax + rdi*8]
  shr rax, 3
  cmp rax, r12
  ja .later
  mov r10, [rlen]
  cmp r10, RAST_BUF - 8
  jbe .room
  call rast_flush
  xor r10d, r10d
.room:
  mov rax, [rbuf]
  mov ecx, edi
  or ecx, 0x09000000
  mov [rax + r10], ecx
  mov [rax + r10 + 4], esi                        ; (the record: a trace under 32 GiB)
  add r10, 8
  mov [rlen], r10
  lea rcx, [s_cut]
  call log_str
  mov rcx, rdi
  call log_dec
  lea rcx, [s_cut_at]
  call log_str
  lea rcx, [rsi*8]
  call log_dec
  lea rcx, [s_cut_ask]
  call log_str
  lea rax, [cut_b]
  mov rcx, [rax + rdi*8]
  call log_dec
  lea rcx, [s_cut_end]
  test ebx, ebx
  jz .eol
  lea rcx, [s_cut_left]
  call log_str
  mov ecx, ebx
  call log_hex32
  lea rcx, [s_cut_left2]
.eol:
  call log_str
  call log_nl
  inc qword [cut_i]
  jmp .one
.later:
  mov [cut_at], rax
  jmp .out
.none:
  mov qword [cut_at], -1
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; word_r(reg ecx, the 48 bits rdx): -r, g_gef_word.  The word into the .rast, then the one thing the
; raster stage does that comes back into the pipe: a read for the CP (see the header).  y: the 25-bit
; fields, signed, as raster.asm .read (the GEF register's bits 31:25 aren't the model's, gfx/pipe.asm
; pipe_out; until 2026-12-01 bits 11:0 here too, so a -r replay of newtoy's reads from row -1 went
; out of step as the emulator did: docs/re-raster.md "The readback path").
word_r:
  mov r10, [rlen]
  cmp r10, RAST_BUF - 8
  jbe .room
  call rast_flush
  xor r10d, r10d
.room:
  mov rax, [rbuf]
  mov r8, rdx
  shr r8, 32                                      ; (bits 47:32: a passthrough's register, below)
  mov r9d, ecx
  shl r9d, 16
  or r9d, r8d
  or r9d, 0x0d000000
  mov [rax + r10], r9d
  mov [rax + r10 + 4], edx
  add r10, 8
  mov [rlen], r10
  inc qword [rwords]
  cmp ecx, 0x7f
  jne .ret
  cmp r8d, 0x8005                                 ; (the read program's registers: what a read
  je .p8005                                       ; returns, raster.asm raster_read_kind)
  cmp r8d, 0x8040
  je .p8040
  lea eax, [r8 - 0x4190]
  cmp eax, 6
  ja .ret
  lea r9, [rpt]
  mov [r9 + rax*4], edx
  cmp eax, 4
  jne .ret
  test edx, 8
  jz .ret
  cmp dword [r9 + 6*4], 1
  jne .ret
  sub rsp, 56
  mov ecx, [rpt_8005]
  mov edx, [rpt_8040]
  call raster_read_kind
  mov [rsp + 32], eax                             ; (kind)
  mov eax, [g_draw_seq]
  mov [rsp + 40], eax                             ; (seq: no raster stage here, so it stays)
  lea r9, [rpt]
  mov ecx, [r9]                                   ; x0, x1: 0x4190, 0x4192
  mov edx, [r9 + 2*4]
  mov r8d, [r9 + 4*4]                             ; (which way: 0x4194's value)
  call raster_rdx                                 ; (keeps r9)
  mov ecx, eax
  mov r8d, [r9 + 1*4]                             ; y0, y1: 0x4191, 0x4193, sign-extended
  shl r8d, 7                                      ; from bit 24
  sar r8d, 7
  mov r9d, [r9 + 3*4]
  shl r9d, 7
  sar r9d, 7
  call [g_raster_readback]                        ; (x0, x1, y0, y1, kind, seq)
  add rsp, 56
.ret:
  ret
.p8005:
  mov [rpt_8005], edx
  ret
.p8040:
  mov [rpt_8040], edx
  ret

; cp_where(): a command the CP hasn't finished at the end of a -r replay: where it is, what it has and
; the pixel buffer's registers (a replay cut at a stall names it so)
cp_where:
  push rbx
  push rsi
  sub rsp, 40
  mov rax, [cp_ptr]
  cmp dword [rax + cp_t.running], 0
  je .out
  lea rcx, [s_cpw]
  call log_str
  lea rbx, [cpw]
.one:
  mov esi, [rbx]
  cmp esi, -1
  je .eol
  lea rcx, [s_cpw_sp]
  call log_str
  mov rax, [cp_ptr]
  mov ecx, [rax + rsi]
  call log_hex32
  add rbx, 4
  jmp .one
.eol:
  call log_nl
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; mpg_w(reg ecx, value edx, high r8d, code r9d) -> eax = 1: GETEST_MPGW, g_pipe_mpg: the store into
; out.bin (see the top of the file)
mpg_w:
  shl r9d, 8
  or r9d, r8d
  mov eax, [g_ge_cur]
  shl eax, 16
  or r9d, eax                                     ; (the storing GE)
  mov r8d, edx
  mov edx, ecx
  mov ecx, 0xFFFFFFFD
  sub rsp, 40
  call put
  add rsp, 40
  mov eax, 1
  ret

; rast_order(): -r and -c with GETEST_GW: every GE send dealt so far merged (gw_drain), so its words
; go into the .rast before the record about to be written, as on one thread, where a GE's run is over
; before the trace's next record is looked at: called before each record that isn't a GE's (a CPU VC
; write, venice HLE's records, a cut; the GEs' own, words and MPG-side VC writes, come through the
; merge in order).  The .rast is then the one-thread run's byte for byte (checked on dm1,
; 2026-12-02).  Keeps rcx, rdx, r8, r9; nothing without the workers.
rast_order:
  cmp dword [g_gw_on], 0
  je .ret
  push rcx
  push rdx
  push r8
  push r9
  sub rsp, 40
  call gw_drain
  add rsp, 40
  pop r9
  pop r8
  pop rdx
  pop rcx
.ret:
  ret

; rast_drec(draw_t *rcx, u32 k edx): -r with GETEST_HLE, venice HLE's g_hle_draw (gfx/hle.asm
; hle_put): k draw records into the .rast, as 0x0C000000 | k, then their words, two a record
; (gfxview puts them in its draw list as they are)
rast_drec:
  push rsi
  push rdi
  sub rsp, 40
  call rast_order
  mov rsi, rcx
  mov edi, edx
  imul eax, edx, DRAW_WORDS * 4
  add eax, 8
  mov r10, [rlen]
  add r10, rax
  cmp r10, RAST_BUF
  jbe .room
  call rast_flush
.room:
  mov rax, [rbuf]
  mov r10, [rlen]
  mov ecx, edi
  or ecx, 0x0c000000
  mov [rax + r10], ecx
  mov dword [rax + r10 + 4], 0
  add r10, 8
  imul ecx, edi, DRAW_WORDS
  xor edx, edx
.w:
  mov r8d, [rsi + rdx*4]
  mov [rax + r10], r8d
  add r10, 4
  inc edx
  cmp edx, ecx
  jb .w
  mov [rlen], r10
  add rsp, 40
  pop rdi
  pop rsi
  ret

; rast_tcopy(tcb_t *rcx): -r with GETEST_HLE, venice HLE's g_hle_tcopy (gfx/hlegl.asm hgl_tcgo): a copy into
; texture memory, into the .rast as 0x07000000 | TCB_WORDS, value 0, then the tcb_t's words, two a record
; (gfxview: raster_gl_tcopy)
rast_tcopy:
  push rsi
  sub rsp, 32
  call rast_order
  mov rsi, rcx
  mov r10, [rlen]
  add r10, 8 + TCB_WORDS * 4
  cmp r10, RAST_BUF
  jbe .room
  call rast_flush
.room:
  mov rax, [rbuf]
  mov r10, [rlen]
  mov dword [rax + r10], 0x07000000 | TCB_WORDS
  mov dword [rax + r10 + 4], 0
  add r10, 8
  xor edx, edx
.w:
  mov ecx, [rsi + rdx*4]
  mov [rax + r10], ecx
  add r10, 4
  inc edx
  cmp edx, TCB_WORDS
  jb .w
  mov [rlen], r10
  add rsp, 32
  pop rsi
  ret

; rast_texw(u32 place ecx, u32 *words rdx, u32 n r8d): -r with GETEST_HLE, venice HLE's g_hle_texw
; (gfx/hlegl.asm tex_take): a texture download's n words, for g_texw's index place, into the .rast
; as 0x0B000000 | n with the place, then the words, two a record (gfxview: raster_tex_words).  A
; group's n is at most 2^24 - 1 (a download is far less: texture memory is 2^20 words).
rast_texw:
  push rsi
  push rdi
  push rbx
  sub rsp, 32
  call rast_order
  mov ebx, ecx
  mov rsi, rdx
  mov edi, r8d
  and edi, 0xffffff
  jz .out
  lea eax, [rdi + 1]                              ; the bytes: a record, then the words (even)
  and eax, -2
  lea eax, [rax*4 + 8]
  cmp eax, RAST_BUF
  ja .out                                         ; (never: a download is under RAST_BUF)
  mov r10, [rlen]
  add r10, rax
  cmp r10, RAST_BUF
  jbe .room
  call rast_flush
.room:
  mov rax, [rbuf]
  mov r10, [rlen]
  mov ecx, edi
  or ecx, 0x0b000000
  mov [rax + r10], ecx
  mov [rax + r10 + 4], ebx
  add r10, 8
  xor edx, edx
.w:
  mov r8d, [rsi + rdx*4]
  mov [rax + r10], r8d
  add r10, 4
  inc edx
  cmp edx, edi
  jb .w
  test edi, 1                                     ; (an odd count: the record's other half 0)
  jz .even
  mov dword [rax + r10], 0
  add r10, 4
.even:
  mov [rlen], r10
.out:
  add rsp, 32
  pop rbx
  pop rdi
  pop rsi
  ret

; out_write(HANDLE rcx) -> eax = 1 written: the result records (outbuf, outlen) into the file
; (os_write: in pieces), then closed
out_write:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov rdx, [outbuf]
  mov r8, [outlen]
  call os_write
  mov esi, eax
  mov rcx, rbx
  call CloseHandle
  mov eax, esi
  add rsp, 40
  pop rsi
  pop rbx
  ret

; mpg_r(reg ecx, value edx, high r8d, code r9d) -> eax = 1: -r, g_pipe_mpg.  The GE's VC writes go in
; the .rast as VC writes, as raster.asm gfx_mpg_vc takes them: a low word, then the address in the
; high word.  The rest has no place in a raster stream (GETEST_MPGF keeps every store: mpg_w).
mpg_r:
  cmp qword [mpgf_h], 0
  je .go
  push rcx
  push rdx
  push r8
  push r9
  sub rsp, 40
  call mpg_w
  add rsp, 40
  pop r9
  pop r8
  pop rdx
  pop rcx
.go:
  lea eax, [rcx - 0x41]                           ; the VC bus's two registers, 0x40 and 0x41 on
  add eax, [g_fcg]                                ; the Onyx
  cmp eax, 1
  ja .taken
  test r8d, r8d
  jnz .high
  mov [rvc_lo], edx
  jmp .taken
.high:
  sub rsp, 40
  movzx ecx, dx
  mov edx, [rvc_lo]
  call rast_vc
  add rsp, 40
.taken:
  mov eax, 1
  ret

; The environment variables getest reads, in order, each into its buffer: EV_LEN its length (0:
; not set) to the dword at .to (0: none), else when it is set, EV_SET .val to the dword at .to,
; EV_PTR .val to the qword at .to, EV_FILE a new file of its name to be written in order
; (os_create_seq), its handle to the qword at .to, or EV_CALL the routine at .to (ecx: its
; length; the hooks below)
EV_LEN          equ 0
EV_SET          equ 1
EV_PTR          equ 2
EV_FILE         equ 3
EV_CALL         equ 4
struc ev
  .name:  resq 1
  .buf:   resq 1
  .size:  resd 1
  .kind:  resd 1
  .to:    resq 1
  .val:   resq 1
endstruc
%macro ENV 6                                      ; name, buffer, size, kind, to, value
  dq %1, %2
  dd %3, %4
  dq %5, %6
%endmacro
section .rdata
align 8
env_tab:
  ENV s_env_dump,   env_dump,   260, EV_SET,  g_ge_rec, 1  ; (the GEs' profile: the header)
  ENV s_env_count,  env_count,  260, EV_LEN,  0, 0
  ENV s_env_nolog,  env_nolog,  8,   EV_LEN,  nolog, 0     ; (before GETEST_TWIN's)
  ENV s_env_tcopy,  env_nolog,  8,   EV_SET,  g_tcopy, 1   ; (i860jit.asm tc_hook)
  ENV s_env_hle,    env_nolog,  8,   EV_SET,  g_hle, 1     ; (venice HLE: gfx/hle.asm)
  ENV s_env_fakefb, env_nolog,  8,   EV_LEN,  fakefb, 0    ; (vk_read_fb's made-up pixels)
  ENV s_env_hleseq, env_hleseq, 260, EV_FILE, g_hle_seq, 0 ; (repipe --cmdseq's form)
  ENV s_env_recs,   env_hleseq, 260, EV_FILE, recs_h, 0    ; (the draw records: vk_draw)
  ENV s_env_mpgf,   env_hleseq, 260, EV_FILE, mpgf_h, 0    ; (-r's MPG-side stores: mpg_r)
  ENV s_env_rms,    env_nolog,  8,   EV_CALL, ev_rms, 0
  ENV s_env_rmt,    env_nolog,  8,   EV_CALL, ev_rmt, 0
  ENV s_env_vof,    env_hleseq, 260, EV_CALL, ev_vof, 0
  ENV s_env_splice, env_splice, 296, EV_CALL, ev_splice, 0
  ENV s_env_twin,   env_nolog,  8,   EV_CALL, ev_twin, 0
  ENV s_env_thread, env_nolog,  8,   EV_LEN,  thread, 0
  ENV s_env_one,    env_nolog,  8,   EV_LEN,  one, 0
  ENV s_env_pstat,  env_nolog,  8,   EV_LEN,  pstat_on, 0
  ENV s_env_tl,     env_tl,     260, EV_LEN,  tl_on, 0
  ENV s_env_words,  env_nolog,  8,   EV_CALL, ev_words, 0
  ENV s_env_mpgw,   env_nolog,  8,   EV_PTR,  g_pipe_mpg, mpg_w
  ENV s_env_nobus,  env_nolog,  8,   EV_SET,  g_bus_on, 0  ; (no output bus: gfx/pipe.asm)
  ENV s_env_buslog, env_nolog,  8,   EV_CALL, ev_buslog, 0
  dq 0
section .text

; env_read(): env_tab's variables, in its order
env_read:
  push rbx
  push rsi
  sub rsp, 40
  lea rbx, [env_tab]
.var:
  mov rcx, [rbx + ev.name]
  test rcx, rcx
  jz .done
  mov rdx, [rbx + ev.buf]
  mov r8d, [rbx + ev.size]
  call GetEnvironmentVariableA
  mov ecx, [rbx + ev.kind]
  mov rdx, [rbx + ev.to]
  cmp ecx, EV_LEN
  jne .set
  test rdx, rdx
  jz .next
  mov [rdx], eax
  jmp .next
.set:
  test eax, eax                                   ; (the rest act when it is set)
  jz .next
  mov rsi, [rbx + ev.val]
  cmp ecx, EV_SET
  jne .ptr
  mov [rdx], esi
  jmp .next
.ptr:
  cmp ecx, EV_PTR
  jne .file
  mov [rdx], rsi
  jmp .next
.file:
  cmp ecx, EV_FILE
  jne .call
  mov rcx, [rbx + ev.buf]
  call os_create_seq
  cmp rax, -1
  je .next
  mov rdx, [rbx + ev.to]
  mov [rdx], rax
  jmp .next
.call:
  mov ecx, eax
  call rdx
.next:
  add rbx, ev_size
  jmp .var
.done:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; env_tab's hooks, called when their variable is set (ecx: its length)
ev_rms:                                           ; GETEST_RMS: the RM count, or no run
  sub rsp, 40
  lea rcx, [env_nolog]
  call os_dec
  cmp rax, 4
  ja .bad
  mov ecx, eax
  call recfg_rms
  test eax, eax
  jz .bad
  add rsp, 40
  ret
.bad:
  lea rcx, [s_norms]
  call log_str
  lea rcx, [env_nolog]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess
ev_rmt:                                           ; GETEST_RMTYPE: the RM type, or no run
  sub rsp, 40
  lea rcx, [env_nolog]
  call os_dec
  cmp rax, 5
  ja .bad
  mov ecx, eax
  call recfg_rmt
  test eax, eax
  jz .bad
  add rsp, 40
  ret
.bad:
  lea rcx, [s_normt]
  call log_str
  lea rcx, [env_nolog]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess
ev_vof:                                           ; GETEST_VOF: the format, or no run
  sub rsp, 40
  lea rcx, [env_hleseq]
  call vof_load
  test eax, eax
  jz .bad
  add rsp, 40
  ret
.bad:
  lea rcx, [s_novof]
  call log_str
  lea rcx, [env_hleseq]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess
ev_splice:                                        ; GETEST_SPLICE: the records, or no run
  sub rsp, 40
  lea rcx, [env_splice]
  call os_dec
  cmp byte [rdx], ','
  jne .bad
  shr rax, 3
  mov [splice_at], rax
  lea rcx, [rdx + 1]
  call os_read_file
  lea rcx, [rax + 1]                              ; (0 and -1: it can't be read)
  cmp rcx, 1
  jbe .bad
  mov [splice], rax
  shr rdx, 3
  mov [splice_n], rdx
  add rsp, 40
  ret
.bad:
  lea rcx, [s_nosplice]
  call log_str
  lea rcx, [env_splice]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess
ev_twin:                                          ; GETEST_TWIN: 1 or 2 pipes
  movzx eax, byte [env_nolog]
  sub eax, '0'
  mov [twin], eax
  mov dword [nolog], 1
  lea rax, [twin_mpg]
  mov [g_pipe_mpg], rax
  ret
ev_words:                                         ; GETEST_WORDS: the raster's words through word_cb
  mov rax, [g_gef_word]
  mov [words_to], rax
  lea rax, [word_cb]
  mov [g_gef_word], rax
  ret
ev_buslog:                                        ; GETEST_BUSLOG: every give and drain logged (2:
  mov dword [g_bus_verbose], 1                    ; and each send's CP and bus GEs: bus_check)
  cmp byte [env_nolog], '2'
  jne .one
  mov dword [g_bus_verbose], 2
.one:
  ret

main:
  sub rsp, 72
  call cpu_start                                  ; the host's CPU (sys/hostcpu.asm)
  call crash_init                                ; (a fault says where: crash_report)
  xor ecx, ecx
  call mem_start                                  ; (sys/mem.asm)
  call pipe_new                                   ; (the pipe: rbp, from here on)
  lea rax, [raster_word]
  mov [g_gef_word], rax
  call env_read                                  ; (GETEST_*: env_tab)
  call GetCommandLineA
  mov rbx, rax
  call os_token
  xor esi, esi
.args:
  call os_token
  test rax, rax
  jz .args_done
  cmp esi, 4
  jae .usage
  lea rcx, [argv]
  mov [rcx + rsi*8], rax
  inc esi
  jmp .args
.args_done:
  cmp esi, 2
  jne .three
  mov rax, [argv]
  cmp word [rax], '-g'
  jne .usage
  cmp byte [rax + 2], 0
  je .gef_mode
.three:
  cmp esi, 3                                      ; (every other form has three or more: none or
  jb .usage                                       ; one argument read argv[0] as 0 until 2026-12-04)
  mov rax, [argv]
  cmp word [rax], '-c'
  jne .not_c
  cmp byte [rax + 2], 0
  jne .not_c
  cmp esi, 4
  jb .usage
  mov rsi, [argv + 24]                            ; -c: the cuts' bytes, decimal, comma-separated,
  mov qword [argv + 24], 0                        ; ascending (no states file)
  xor edi, edi                                    ; (cuts so far)
.c_one:
  mov rcx, rsi
  call os_dec
  cmp rdx, rsi
  je .usage                                       ; (an empty field)
  mov rsi, rdx
  cmp edi, CUT_MAX
  jae .usage
  lea rcx, [cut_b]
  test edi, edi
  jz .c_keep
  cmp rax, [rcx + rdi*8 - 8]
  jb .usage                                       ; (not ascending)
.c_keep:
  mov [rcx + rdi*8], rax
  inc edi
  movzx ecx, byte [rsi]
  inc rsi
  cmp ecx, ','
  je .c_one
  test ecx, ecx
  jnz .usage
  mov [cut_n], rdi
  mov rax, [cut_b]
  shr rax, 3
  mov [cut_at], rax                               ; (the replay runs to the end, or the last cut)
  jmp .r_open
.not_c:
  cmp word [rax], '-r'
  jne .not_r
  cmp byte [rax + 2], 0
  jne .not_r
  cmp esi, 3
  jb .usage
  mov rsi, [argv + 24]                            ; -r: the byte of the trace to stop at, decimal
  mov qword [argv + 24], 0                        ; (no states file)
  test rsi, rsi
  jz .r_open
  mov rcx, rsi
  call os_dec
  shr rax, 3
  mov [rstop], rax
.r_open:
  mov rcx, [argv + 16]
  cmp word [rcx], '-'                             ; "-" (and its NUL): standard output, a pipe
  jne .r_file                                     ; (gfxview - draws the stream as it comes)
  mov qword [rpiece], RAST_PIPE
  mov ecx, -11                                    ; STD_OUTPUT_HANDLE
  call GetStdHandle
  test rax, rax
  jz .nowr
  jmp .r_have
.r_file:
  mov qword [rpiece], RAST_BUF
  call os_create_seq                              ; (written in order)
.r_have:
  cmp rax, -1
  je .nowr
  mov [rfile], rax
  mov ecx, RAST_BUF
  call os_valloc
  mov [rbuf], rax
  mov dword [nolog], 1                            ; (as the GEs run live)
  jmp .trace_mode
.not_r:
  cmp esi, 4
  jne .not4
  mov rax, [argv]
  cmp word [rax], '-s'
  jne .trace_mode                                 ; (-t with a states file)
  mov rcx, [argv + 24]                            ; -s: K, the first FIFO command, decimal
  call os_dec
  mov [stepk], rax
  mov qword [steplo], -1                          ; (set when command K arrives)
  mov dword [g_ge_units], 1
  mov dword [g_ge_chain], 0
  lea rax, [step_cb]
  mov [g_ge_step], rax
  mov qword [argv + 24], 0                        ; (no states file)
  mov ecx, OUT_MAX
  call os_valloc
  mov [stepbuf], rax
  jmp .trace_mode
.not4:
  cmp esi, 3
  jne .usage
  ; -t: trace mode
  mov rax, [argv]
  cmp word [rax], '-t'
  jne .script_mode
  cmp byte [rax + 2], 0
  je .trace_mode
.script_mode:
  mov dword [g_ge_chain], 0                       ; (the divides' stop_pc)
  mov rcx, [argv]
  call read_file
  test rax, rax
  jz .die
  mov [image], rax
  mov rcx, [argv + 8]
  call read_file
  test rax, rax
  jz .die
  mov [script], rax
  mov ecx, DRAM_SIZE
  call os_valloc
  mov [dram], rax
  xor ecx, ecx
  mov rdx, OUT_RESERVE
  mov r8d, 0x2000                                 ; MEM_RESERVE (put commits)
  mov r9d, 4
  call VirtualAlloc
  mov [outbuf], rax

  lea rcx, [ge]
  mov rdx, [dram]
  call ge_init
  lea rax, [log_cb]
  mov [g_ge_log], rax
  ; GE text and data from the image: header at 0x1FF80 (big-endian sizes and addresses)
  mov rsi, [image]
  mov r12d, [rsi + 0x1FF80]
  bswap r12d                                      ; text size
  mov r13d, [rsi + 0x1FF84]
  bswap r13d                                      ; text address
  mov r14d, [rsi + 0x1FF88]
  bswap r14d                                      ; data size
  mov r15d, [rsi + 0x1FF8C]
  bswap r15d                                      ; data address
  lea rcx, [ge]
  mov edx, r13d
  lea r8, [rsi + 0x1FF90]
  mov r9d, r12d
  call ge_load
  lea rcx, [ge]
  mov edx, r15d
  mov rax, [image]
  lea r8, [rax + 0x1FF90]
  add r8, r12
  mov r9d, r14d
  call ge_load
  lea rcx, [ge]
  lea edx, [r13 + 0x40]
  call ge_start
  call run
  call marker

  ; the script
  mov rsi, [script]
.op:
  mov eax, [rsi]
  add rsi, 4
  cmp eax, 1
  je .packet
  cmp eax, 2
  je .divide
  jmp .end
.packet:
  mov edx, [rsi]
  lea r8, [rsi + 8]
  mov eax, [rsi + 4]
  lea rsi, [rsi + 8 + rax*4]
  mov r9d, -1                                     ; the mask: slots 0 .. n - 1
  cmp eax, 32
  jae .mask
  mov r9d, 1
  mov ecx, eax
  shl r9d, cl
  dec r9d
.mask:
  lea rcx, [ge]
  xor r10d, r10d                                  ; (no stream entries, no default command)
  xor r11d, r11d
  call ge_send
  call run
  call marker
  jmp .op
.divide:
  mov eax, [rsi]
  mov [ge + ge_t.r + 22 * 4], eax
  mov eax, [rsi + 4]
  mov [ge + ge_t.r + 23 * 4], eax
  add rsi, 8
  mov dword [ge + ge_t.r + 4], SENTINEL
  mov dword [ge + ge_t.pc], DIVIDE
  mov dword [ge + ge_t.mode], 0
  mov dword [ge + ge_t.stop_pc], SENTINEL
  mov dword [ge + ge_t.status], GE_STATUS_RUN
  call run
  mov dword [ge + ge_t.stop_pc], 0
  mov ecx, 0xFFFFFFFD
  mov edx, [ge + ge_t.r + 22 * 4]
  mov r8d, [ge + ge_t.icount]
  mov r9d, [ge + ge_t.pc]
  call put
  jmp .op

.trace_mode:
  mov rcx, [argv + 8]
  call map_file
  test rax, rax
  jz .die
  mov [script], rax
  mov r12, [fsize]
  shr r12, 3                                      ; records
  xor ecx, ecx
  mov rdx, OUT_RESERVE
  mov r8d, 0x2000                                 ; MEM_RESERVE (put commits)
  mov r9d, 4
  call VirtualAlloc
  mov [outbuf], rax
  cmp qword [argv + 24], 0
  je .no_states
  mov ecx, OUT_MAX
  call os_valloc
  mov [stbuf], rax
.no_states:
  cmp qword [rfile], 0                            ; -t TRACE -: the records hashed, no file
  jne .no_hash
  mov rax, [argv + 16]
  cmp word [rax], '-'                             ; ("-" and its NUL)
  jne .no_hash
  call hash_start
.no_hash:
  ; the GEs: as many as the trace's first read of the board's own register reports, else 1 (as
  ; tools/re/repipe/pipe.c): the MPG's UBUS_STATUS, 0x758 (jumpers 7 = 8, 6 = 4, 5 = 2, 1 = 1), or
  ; the FCG's 0xa818 (the Onyx's, sys/fcg.asm: 7 = 12, 5 = 8, ...)
  mov dword [g_pipe_nge], 1
  mov rax, [script]
  xor ecx, ecx
  mov r9d, 3 << 28 | 0x758
  lea r8, [ge_counts]
  xor r10d, r10d
  test r12, r12                                   ; the Onyx's trace begins with its board's ID read
  jz .nge                                         ; at 0
  mov edx, [rax]
  and edx, 0xf0ffffff
  cmp edx, 3 << 28
  jne .nge
  cmp dword [rax + 4], 0xee180000
  jne .nge
  mov dword [g_fcg], 1
  mov r9d, 3 << 28 | 0xa818
  lea r8, [fcg_counts]
  mov r10d, 4
.nge:
  cmp rcx, r12
  jae .nge_done
  mov edx, [rax + rcx*8]
  inc rcx
  and edx, 0xf0ffffff                             ; (kind 31:28, byte enables 27:24, offset)
  cmp edx, r9d
  jne .nge
  mov edx, [rax + rcx*8 - 4]
  shrx edx, edx, r10d
  and edx, 7
  movzx edx, byte [r8 + rdx]
  mov [g_pipe_nge], edx
.nge_done:
  cmp dword [twin], 0
  jne .twin
  call pipe_init
  mov rax, [ges_ptr]
  mov [gep], rax
  cmp dword [nolog], 0
  jne .logged
  lea rax, [log_cb]
  mov [g_ge_log], rax
.logged:
  cmp qword [rfile], 0
  je .no_rast
  lea rax, [word_r]                               ; -r: the words to the .rast, no raster stage
  mov [g_gef_word], rax
  lea rax, [mpg_r]
  mov [g_pipe_mpg], rax
  lea rax, [rast_drec]                            ; (GETEST_HLE: venice HLE's draw records and
  mov [g_hle_draw], rax                           ; texture downloads too)
  lea rax, [rast_texw]
  mov [g_hle_texw], rax
  lea rax, [rast_tcopy]
  mov [g_hle_tcopy], rax
  mov rax, [rstop]
  test rax, rax
  jz .no_rast
  cmp rax, r12
  cmovb r12, rax                                  ; (stop there)
.no_rast:
  cmp dword [thread], 0                           ; GETEST_THREAD: the pipe on its own thread, as
  je .no_thread                                   ; b2r -H runs it (docs/re-threads.md); plain
  cmp qword [rfile], 0                            ; -t only (-r, -s and the states read the GE
  jne .no_thread                                  ; on this thread)
  cmp qword [stbuf], 0
  jne .no_thread
  cmp qword [stepbuf], 0
  jne .no_thread
  call pipe_start
  test eax, eax
  jnz .pub
  mov dword [thread], 0                           ; (no thread: as plain -t)
  jmp .no_thread
.pub:
  lea rcx, [s_env_pub]                            ; GETEST_PUB: published in batches, as B2R's
  lea rdx, [env_nolog]                            ; run loop (no rounds here: the rest at a
  mov r8d, 8                                      ; RESET's pipe_sync, a full ring and the end)
  call GetEnvironmentVariableA
  test eax, eax
  jz .no_thread
  mov dword [g_pipe_pub], 1024
.no_thread:
  lea rcx, [s_env_gw]                             ; GETEST_GW: the GEs on threads of their own
  lea rdx, [env_nolog]                            ; (-r and -c too since 2026-12-02: the merge
  mov r8d, 8                                      ; drained before each record of the .rast that
  call GetEnvironmentVariableA                    ; isn't a GE's, rast_order)
  test eax, eax
  jz .no_gw
  call pipe_workers
.no_gw:
  mov eax, [pstat_on]
  or eax, [tl_on]
  jz .no_pstat
  call pstat_init
  cmp dword [tl_on], 0
  je .no_pstat
  cmp dword [thread], 0
  je .tl_open
  mov dword [tl_on], 0                            ; (not with the thread: its own checkpoints
  jmp .no_pstat                                   ; count the ring)
.tl_open:
  lea rcx, [env_tl]
  call pstat_tl_open
  mov [tl_on], eax
.no_pstat:
  cmp dword [g_hle], 1                            ; (venice HLE's stores in runs: GETEST_ONE)
  jne .no_runs
  mov eax, [thread]
  or eax, [one]
  or eax, [tl_on]
  jnz .no_runs
  mov rax, [words_to]
  or rax, [mpgf_h]
  or rax, [recs_h]
  or rax, [g_hle_seq]
  or rax, [stbuf]
  or rax, [stepbuf]
  jnz .no_runs
  mov dword [runs], 1
.no_runs:
  xor r13d, r13d
  cmp qword [splice], 0                           ; GETEST_SPLICE: the trace's part first
  je .rec
  cmp r12, [splice_at]
  cmova r12, [splice_at]
.rec:
  cmp r13, r12
  jae .part_end
  cmp qword [splice], 0
  je .kept
  mov qword [outlen], 0                           ; (GETEST_SPLICE: not its records yet)
.kept:
  cmp r13, [cut_at]                               ; -c: at or past the next cut's byte (cut_at -1
  jae .cut                                        ; without)
.rec_go:
  mov rax, [script]
  mov ecx, [rax + r13*8]
  mov edx, [rax + r13*8 + 4]
  inc r13
  mov eax, ecx
  shr eax, 28
  and ecx, 0xffffff
  cmp eax, 1
  je .t_fifo
  cmp eax, 4
  je .t_vc
  cmp eax, 2
  jne .rec
  cmp ecx, 0x008                                  ; MPG RESET (bit 0 set)
  jne .rec
  test edx, 1
  jz .rec
  call pipe_sync                                  ; (the thread's: idle first; else nothing)
  call pipe_reset
  call pipe_unlock
  jmp .rec
.t_vc:                                            ; a CPU VC write: only -r has a use for it
  cmp qword [rfile], 0
  je .rec
  call rast_order                                 ; (keeps ecx, edx)
  call rast_vc
  jmp .rec
.cut:                                             ; -c: the cut goes before the first tagged FIFO
  mov rax, [script]                               ; store from here on
  mov ecx, [rax + r13*8]
  mov eax, ecx
  shr eax, 28
  cmp eax, 1
  jne .rec_go
  test ecx, 0x1ff8
  jz .rec_go
  and ecx, 0xffffff
  call rast_order                                 ; (keeps ecx)
  call pipe_cut                                   ; (the HLE's command ended, or left: eax)
  mov ecx, eax
  mov rdx, r13
  mov r8, r13
  call cut_mark
  cmp qword [cut_at], -1
  je .trace_end                                   ; (the last: no more is wanted)
  jmp .rec_go
.t_fifo:
  test ecx, 0x1ff8
  jz .t_count                                     ; (commands are counted for -s)
  mov rax, [stepk]
  cmp rax, [stepn]
  jne .t_next
  mov rax, [gep]
  mov rax, [rax + ge_t.icount]
  mov [steplo], rax                               ; -s: command K, steps from here
.t_next:
  inc qword [stepn]
.t_count:
  cmp qword [stbuf], 0
  je .t_feed
  test ecx, 0x1ff8
  jz .t_feed                                      ; (data words: no state)
  push rcx
  push rdx
  mov rdi, [stbuf]
  add rdi, [stlen]
  mov rsi, [gep]
  mov ecx, 64
  rep movsd                                       ; r, f before this command
  add qword [stlen], 256
  pop rdx
  pop rcx
.t_feed:
  cmp qword [words_to], 0                         ; GETEST_WORDS: a marker before each tagged
  je .t_nw                                        ; command too: 0xFFFFFFFB, tag, its word, 0
  cmp dword [thread], 0                           ; (tools/re/hlewords.py); none with
  je .t_wm                                        ; GETEST_THREAD: put is the pipe thread's then
.t_nw:
  cmp qword [mpgf_h], 0                           ; (GETEST_MPGF's too)
  je .t_nowm
.t_wm:
  test ecx, 0x1ff8
  jz .t_nowm
  push rcx
  push rdx
  sub rsp, 32
  cmp qword [mpgf_h], 0
  je .t_wm_put
  call rast_order                                 ; (GETEST_GW: the GEs' stores before it first)
.t_wm_put:
  mov r8d, edx
  FIELD edx, ecx, 3, 0x3ff
  xor r9d, r9d
  mov ecx, 0xFFFFFFFB
  call put
  add rsp, 32
  pop rdx
  pop rcx
.t_nowm:
  cmp qword [recs_h], 0                           ; GETEST_RECS: a command's records follow its
  je .t_go                                        ; marker (the records before it go out first)
  test ecx, 0x1ff8
  jz .t_go
  push rcx
  push rdx
  sub rsp, 32
  call rec_marker
  add rsp, 32
  pop rdx
  pop rcx
.t_go:
  cmp dword [runs], 0
  je .t_one
  lea rdi, [run_buf]                              ; this store and those after it, as the pipe's ring
  mov esi, 1                                      ; has them: up to 1,024, before the trace's end (or
  mov [rdi], ecx                                  ; the splice), the next cut (from its byte on, one by
  mov [rdi + 4], edx                              ; one: .cut), and a RESET or a VC write; the
  mov r8, [script]                                ; records that mean nothing here are passed over
.t_more:
  cmp esi, RUN_MAX
  jae .t_run
  cmp r13, r12
  jae .t_run
  cmp r13, [cut_at]
  jae .t_run
  mov rax, [r8 + r13*8]
  mov ecx, eax
  shr ecx, 28
  cmp ecx, 1
  je .t_take
  cmp ecx, 2
  je .t_run
  cmp ecx, 4
  je .t_run
  inc r13
  jmp .t_more
.t_take:
  mov [rdi + rsi*8], rax
  inc esi
  inc r13
  jmp .t_more
.t_run:
  mov rcx, rdi
  mov edx, esi
  mov r8d, [g_ps + CS_FIFO]
  call pipe_run
  add [g_ps + CS_FIFO], rax
  lea rdi, [rdi + rax*8]
  sub esi, eax
  jnz .t_run
  jmp .rec
.t_one:
  call pipe_fifo
  cmp dword [tl_on], 0                            ; GETEST_TL: every 4096th store, its number
  je .rec
  test dword [g_ps + CS_FIFO], 4095
  jnz .rec
  mov ecx, [g_ps + CS_FIFO]
  call pstat_queued
  jmp .rec
.part_end:
  mov rax, [splice]                               ; GETEST_SPLICE: its records next, as if they were
  test rax, rax                                   ; the trace's
  jz .trace_end
  mov qword [splice], 0
  lea rcx, [r13*8]
  sub rax, rcx
  mov [script], rax
  add r12, [splice_n]
  mov qword [outlen], 0
  jmp .rec
.trace_end:
  call pipe_stop                                  ; (GETEST_THREAD: every store run first)
  call hle_finish                                 ; (GETEST_HLE: its counts, GETEST_HLESEQ's end)
  call log_flush
  cmp qword [recs_h], 0                           ; (GETEST_RECS: the records still in the list)
  je .t_norecs
  call vk_draw
.t_norecs:
  cmp dword [pstat_on], 0
  je .t_nopstat
  mov ecx, 1                                      ; GETEST_PSTAT: the totals
  call pstat_report
  call log_flush
.t_nopstat:
  call pstat_finish                               ; (GETEST_TL's file; nothing without one)
  cmp qword [rfile], 0
  je .t_marker
  call gef_flush                                  ; -r: the rest of the .rast, and that's all
  xor ecx, ecx                                    ; (-c: cuts past the trace's end get its end,
  mov rdx, r13                                    ; after hle_finish, as -r's replay to the end)
  mov r8, -1
  call cut_mark
  call rast_flush
  mov rcx, [rfile]
  call CloseHandle
  mov rcx, [mpgf_h]                               ; (GETEST_MPGF: the stores kept)
  test rcx, rcx
  jz .r_nompgf
  call out_write
.r_nompgf:
  call cp_where
  lea rcx, [s_rdone]
  call log_str
  mov rcx, [rwords]
  call log_dec
  lea rcx, [s_rvc]
  call log_str
  mov rcx, [rvcs]
  call log_dec
  call log_nl
  call log_flush
  xor ecx, ecx
  call ExitProcess
.twin:                                            ; GETEST_TWIN: pipe 1, then every record into
  cmp dword [twin], 1                             ; pipe 0 and, TWIN_LAG later, into pipe 1
  jbe .tw_made
  call pipe_new
  lea rax, [raster_word]
  mov [g_gef_word], rax
  mov rbp, [g_pipes]
.tw_made:
  lea rcx, [s_env_pub]                            ; (GETEST_PUB, as below)
  lea rdx, [env_nolog]
  mov r8d, 8
  call GetEnvironmentVariableA
  test eax, eax
  jz .tw_go
  mov dword [g_pipe_pub], 1024
.tw_go:
  EACH_PIPE twin_start
  mov r14, r12                                    ; r14: the last step
  cmp dword [g_npipes], 1
  jbe .tw_last
  add r14, TWIN_LAG
.tw_last:
  xor r13d, r13d
.tw_step:
  cmp r13, r14
  jae .tw_done
  cmp r13, r12
  jae .tw_1
  mov rax, [script]
  mov ecx, [rax + r13*8]
  mov edx, [rax + r13*8 + 4]
  call twin_feed
.tw_1:
  cmp dword [g_npipes], 1
  jbe .tw_next
  mov r8, r13
  sub r8, TWIN_LAG
  jb .tw_next
  mov rax, [script]
  mov ecx, [rax + r8*8]
  mov edx, [rax + r8*8 + 4]
  mov rbp, [g_pipes + 8]
  call twin_feed
  mov rbp, [g_pipes]
.tw_next:
  inc r13
  jmp .tw_step
.tw_done:
  EACH_PIPE twin_end
  call log_flush
  xor ecx, ecx
  call ExitProcess
.t_marker:
  call marker
  cmp qword [stepbuf], 0
  je .no_steps
  lea rcx, [s_steps]                              ; -s: steps.bin
  mov rdx, [stepbuf]
  mov r8, [steplen]
  call os_write_file
.no_steps:
  cmp qword [stbuf], 0
  je .final
  mov rcx, [argv + 24]                            ; the states file
  mov rdx, [stbuf]
  mov r8, [stlen]
  call os_write_file
  jmp .final
.end:
.final:
  mov ecx, 0xFFFFFFFE
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call put
  mov rdi, [outbuf]
  add rdi, [outlen]
  mov rsi, [gep]
  mov ecx, 64
  rep movsd                                       ; r, f
  mov rsi, [gep]
  add rsi, ge_t.cc
  mov ecx, 3
  rep movsd                                       ; cc, lcc, sc
  xor eax, eax
  stosd
  add qword [outlen], 4 * 68
  cmp dword [hash_on], 0
  jne .hash_out
  ; the output file
  mov rcx, [argv + 16]
  call os_create
  cmp rax, -1
  je .nowr
  mov rcx, rax
  call out_write
  test eax, eax
  jz .nowr
.out_done:
  cmp byte [env_dump], 0
  je .nogedump
  lea rcx, [env_dump]
  call ge_aot_dump
.nogedump:
  cmp byte [env_count], 0
  je .nogecount
  lea rcx, [env_count]
  call ge_aot_report
.nogecount:
  call log_flush
  xor ecx, ecx
  call ExitProcess
.nowr:
  lea rcx, [s_nowr]
  call log_str
  call log_nl
  jmp .die
.hash_out:                                        ; -t TRACE -: the last mark (the final state's),
  mov rax, [outlen]                               ; then the hasher's end, then the hash
  mov [hmark], rax
  mov dword [hdone], 1                            ; (after the mark: see hasher)
  mov rcx, [hevent]
  call SetEvent
  mov rcx, [hthread]
  mov edx, -1                                     ; (INFINITE)
  call WaitForSingleObject
  cmp dword [hfail], 0
  jne .hash_fail
  mov rcx, [hhash]
  lea rdx, [digest]
  mov r8d, 32
  xor r9d, r9d
  call BCryptFinishHash
  test eax, eax
  jnz .hash_fail
  lea rcx, [s_results]                            ; "results N bytes, SHA-256 HEX"
  call log_str
  mov rcx, [outlen]
  call log_dec
  lea rcx, [s_sha256]
  call log_str
  lea rsi, [digest]
  xor ebx, ebx
.hash_hex:
  mov rcx, [rsi + rbx*8]                          ; (8 bytes in their order: hashlib's hexdigest)
  bswap rcx
  call log_hex64
  inc ebx
  cmp ebx, 4
  jb .hash_hex
  call log_nl
  jmp .out_done
.hash_fail:
  lea rcx, [s_nohash]
  call log_str
  call log_nl
  jmp .die
.gef_mode:                                        ; SGI's conversion vectors through gfx/gef.asm
  mov rcx, [argv + 8]
  call read_file
  test rax, rax
  jz .die
  mov r12, rax
  mov ecx, 8 << 16
  call os_valloc
  mov [gw_buf], rax
  lea rax, [gw_cb]
  mov [g_gef_word], rax
  mov r13d, [r12]                                 ; stores
  xor r14d, r14d
.g_store:
  cmp r14d, r13d
  jae .g_stored
  mov ecx, [r12 + 8 + r14*8]
  mov edx, [r12 + 8 + r14*8 + 4]
  call gef_store
  inc r14d
  jmp .g_store
.g_stored:
  call gef_flush
  ; compare with the expected words
  lea r15, [r12 + 8 + r13*8]                      ; expected
  mov r13d, [r12 + 4]
  xor esi, esi                                    ; mismatches
  xor r14d, r14d
  mov rdi, [gw_buf]
.g_cmp:
  cmp r14d, r13d
  jae .g_done
  cmp r14d, [gw_n]
  jae .g_miss
  mov rax, [rdi + r14*8]
  cmp rax, [r15 + r14*8]
  je .g_next
.g_miss:
  inc esi
.g_next:
  inc r14d
  jmp .g_cmp
.g_done:
  lea rcx, [s_gwords]
  call log_str
  mov ecx, [gw_n]
  call log_dec
  lea rcx, [s_gexp]
  call log_str
  mov ecx, r13d
  call log_dec
  lea rcx, [s_gbad]
  call log_str
  mov ecx, esi
  call log_dec
  call log_nl
  call log_flush
  mov ecx, esi
  mov eax, [gw_n]
  cmp eax, r13d
  je .g_exit
  or ecx, 1
.g_exit:
  call ExitProcess

.usage:
  lea rcx, [s_usage]
  call log_str
  call log_nl
.die:
  call log_flush
  mov ecx, 1
  call ExitProcess

; ── the crash report (2026-12-04) ───────────────────────────────────────────────────────────────
; LONG crash_report(EXCEPTION_POINTERS *rcx) -> eax = 0 (EXCEPTION_CONTINUE_SEARCH): a vectored
; handler (main adds it first), so it sees a fault in JIT code too, which has no unwind data for
; the search to reach a filter through.  An exception from 0xC0000000 up (a fault: debugger and
; print exceptions are below) is reported on stderr, then goes on as before: nothing in getest
; handles one, so Windows ends the process with its code and an Application Error event.  The
; report: the code; the address, as getest+offset when it is the exe's (the .pdb names it), else
; with its region (VirtualQuery: the allocation's base, the region's size, protection and type;
; the i860 JIT's arena is 32 MiB of PAGE_EXECUTE_READWRITE (40), gfx/i860jit.asm, the CP's 4 MiB,
; gfx/cp.asm); an access violation's kind and address; the thread, the main one or another (with
; GETEST_GW, the GE workers, gfx/gework.asm); the registers; and the exe's addresses among the
; stack's first 512 qwords (return addresses, mostly: up to 32).  Written straight to stderr, not
; through the log, as another thread may be in the middle of a line; on the main thread its log
; goes out first.  The first fault only.  For the access violations seen twice under load on
; 2026-12-04 (a jump to 0 after a run's last line, and one in JIT code), which 224 runs under
; cdb didn't bring back.
section .rdata
c_s_head:   db "getest: crashed: exception ", 0
c_s_at:     db " at ", 0
c_s_main:   db ", the main thread", 0
c_s_other:  db ", thread ", 0
c_s_read:   db ", reading ", 0
c_s_write:  db ", writing ", 0
c_s_exec:   db ", executing ", 0
c_s_region: db 13, 10, "getest: its region: allocation ", 0
c_s_size:   db ", size ", 0
c_s_prot:   db ", protection ", 0
c_s_type:   db ", type ", 0
c_s_regs:   db 13, 10, "getest: registers:", 0
c_s_stack:  db 13, 10, "getest: the exe's addresses on the stack:", 0
c_s_exe:    db "getest+", 0
c_s_nl:     db 13, 10, 0
c_names:    db "rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi"     ; (CONTEXT's order, from
            db "r8 ", "r9 ", "r10", "r11", "r12", "r13", "r14", "r15"     ; Rax at 0x78)
section .bss
alignb 8
c_base:     resq 1                                ; the exe's base and size (main sets them)
c_isize:    resq 1
c_tid:      resd 1                                ; the main thread's id
c_once:     resd 1
c_mbi:      resb 48                               ; MEMORY_BASIC_INFORMATION
c_buf:      resb 4096
section .text

; crash_init(): the handler added, the main thread's id and the exe's place kept (main, first)
crash_init:
  sub rsp, 40
  mov eax, [gs:0x48]                              ; (the TEB's ClientId.UniqueThread)
  mov [c_tid], eax
  xor ecx, ecx
  call GetModuleHandleA
  mov [c_base], rax
  mov ecx, [rax + 0x3c]                           ; e_lfanew
  mov ecx, [rax + rcx + 0x50]                     ; SizeOfImage
  mov [c_isize], rcx
  mov ecx, 1                                      ; (first)
  lea rdx, [crash_report]
  call AddVectoredExceptionHandler
  add rsp, 40
  ret

crash_report:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48                                     ; (5 pushes and 48: rsp 16-aligned at each call)
  mov rbx, [rcx]                                  ; EXCEPTION_RECORD
  mov r12, [rcx + 8]                              ; CONTEXT
  cmp dword [rbx], 0xc0000000
  jb .out
  mov eax, 1
  xchg [c_once], eax
  test eax, eax
  jnz .out
  mov eax, [gs:0x48]
  cmp eax, [c_tid]
  jne .start
  call log_flush                                  ; (the main thread: its log first)
.start:
  lea rdi, [c_buf]
  lea rsi, [c_s_head]
  call c_str
  mov ecx, [rbx]                                  ; ExceptionCode
  mov edx, 8
  call c_hex
  lea rsi, [c_s_at]
  call c_str
  mov rcx, [rbx + 16]                             ; ExceptionAddress
  call c_addr
  lea rsi, [c_s_main]
  mov eax, [gs:0x48]
  cmp eax, [c_tid]
  je .thread
  lea rsi, [c_s_other]
  call c_str
  mov ecx, [gs:0x48]
  mov edx, 8
  call c_hex
  jmp .kind
.thread:
  call c_str
.kind:
  cmp dword [rbx], 0xc0000005                     ; an access violation: what and where
  jne .region
  cmp dword [rbx + 24], 2                         ; (NumberParameters)
  jb .region
  mov rax, [rbx + 32]                             ; ExceptionInformation[0]: 0 read, 1 write,
  lea rsi, [c_s_read]                             ; 8 execute (DEP)
  lea rcx, [c_s_write]
  cmp eax, 1
  cmove rsi, rcx
  lea rcx, [c_s_exec]
  cmp eax, 8
  cmove rsi, rcx
  call c_str
  mov rcx, [rbx + 40]                             ; ExceptionInformation[1]
  call c_addr
.region:
  mov rcx, [rbx + 16]
  sub rcx, [c_base]
  cmp rcx, [c_isize]
  jb .regs                                        ; (the exe's: the .pdb says what it is)
  mov rcx, [rbx + 16]
  lea rdx, [c_mbi]
  mov r8d, 48
  call VirtualQuery
  test rax, rax
  jz .regs
  lea rsi, [c_s_region]
  call c_str
  mov rcx, [c_mbi + 8]                            ; AllocationBase
  mov edx, 16
  call c_hex
  lea rsi, [c_s_size]
  call c_str
  mov rcx, [c_mbi + 24]                           ; RegionSize
  mov edx, 8
  call c_hex
  lea rsi, [c_s_prot]
  call c_str
  mov ecx, [c_mbi + 36]                           ; Protect
  mov edx, 3
  call c_hex
  lea rsi, [c_s_type]
  call c_str
  mov ecx, [c_mbi + 40]                           ; Type: 20000 private, 40000 mapped,
  mov edx, 7                                      ; 1000000 image
  call c_hex
.regs:
  lea rsi, [c_s_regs]
  call c_str
  xor r13d, r13d
.reg:
  mov al, ' '
  stosb
  lea rsi, [c_names]
  lea rax, [r13 + r13*2]
  add rsi, rax
  movsw
  movsb
  cmp byte [rdi - 1], ' '                         ; ("r8 " and "r9 ": the name's own space)
  je .val
  mov al, ' '
  stosb
.val:
  mov rcx, [r12 + 0x78 + r13*8]
  mov edx, 16
  call c_hex
  inc r13d
  cmp r13d, 16
  jb .reg
  lea rsi, [c_s_stack]
  call c_str
  mov r13, [r12 + 0x98]                           ; CONTEXT.Rsp, within this thread's stack (the
  and r13, -8                                     ; TEB's StackLimit and StackBase) or not read
  cmp r13, [gs:0x10]
  jb .end
  mov rbx, [gs:0x08]
  cmp r13, rbx
  jae .end
  lea rax, [r13 + 512*8]
  cmp rax, rbx
  cmovb rbx, rax                                  ; (the end: 512 qwords at most)
  xor r12d, r12d                                  ; (addresses written)
.word:
  cmp r13, rbx
  jae .end
  mov rcx, [r13]
  add r13, 8
  mov rax, rcx
  sub rax, [c_base]
  cmp rax, [c_isize]
  jae .word
  mov al, ' '
  stosb
  call c_addr
  inc r12d
  cmp r12d, 32
  jb .word
.end:
  lea rsi, [c_s_nl]
  call c_str
  mov ecx, -12                                    ; STD_ERROR_HANDLE
  call GetStdHandle
  mov rcx, rax
  lea rdx, [c_buf]
  mov r8, rdi
  sub r8, rdx
  lea r9, [rsp + 40]
  mov qword [rsp + 32], 0
  call WriteFile
.out:
  xor eax, eax                                    ; EXCEPTION_CONTINUE_SEARCH
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; c_str(rsi = a zero-terminated string): appended at rdi.  Clobbers al, rsi.
c_str:
  lodsb
  test al, al
  jz .e
  stosb
  jmp c_str
.e:
  ret

; c_hex(rcx = value, edx = digits): its low digits in hex, appended at rdi.  Clobbers rax, rcx,
; rdx.
c_hex:
  add rdi, rdx
  push rdi
.l:
  dec rdi
  mov eax, ecx
  and eax, 15
  cmp eax, 10
  jb .d
  add eax, 'a' - 10 - '0'
.d:
  add eax, '0'
  mov [rdi], al
  shr rcx, 4
  dec edx
  jnz .l
  pop rdi
  ret

; c_addr(rcx = an address): getest+offset when it is the exe's, else all 16 digits, appended at
; rdi.  Clobbers rax, rcx, rdx, rsi.
c_addr:
  mov rax, rcx
  sub rax, [c_base]
  cmp rax, [c_isize]
  jae .raw
  push rax
  lea rsi, [c_s_exe]
  call c_str
  pop rcx
  mov edx, 8
  jmp c_hex
.raw:
  mov edx, 16
  jmp c_hex
