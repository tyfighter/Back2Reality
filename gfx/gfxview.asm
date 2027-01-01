;
; gfxview.asm - gfxview.exe: draw a GE output stream file in the RealityEngine window
;
;   gfxview FILE.rast [FILE1.rast [FILE2.rast]] [-W out.bmp]... [-L lut.bin] [-F fb.bin]...
;           [-X tex.bin] [-q] [-v] [-S] [-T] [-M] [-R bands.bin] [-O window.bmp]
;   and [--vof FORMAT.u]: the display shows SGI's video format FORMAT.u (as b2r --vof:
;   its active area in the window and -W's BMP, its cursor offsets; gfx/vof.asm vof_fits), not
;   1280x1024_60, and [--rms N]: the stream's RM count, 1 (the default), 2 or 4 (as b2r --rms:
;   a fill's blocks, the pixel size a format takes, the multisample store; gfx/vof.asm recfg_rms),
;   and [--rmtype T]: the RM boards' type, 4 (the default) or 5 (as b2r --rmtype: an RM5's
;   texture memory, 4 times an RM4's; gfx/vof.asm recfg_rmt)
;
; A second file is a second pipe's stream, a third a third's: FILE is drawn by pipe 0, FILE1 by
; pipe 1 and FILE2 by pipe 2, in turns (TURN records of one, then of the next: with GFXVIEW_VT=1,
; which puts each pipe's Vulkan on a thread of its own, all draw at once).  --layout (as B2R's:
; gfx/screen.asm) says where the displays are in the window, or in a window each.  --vof, --rms and
; --rmtype may have a value a pipe then (as B2R's: the last one's for the pipes after it),
; FORMAT.u,FORMAT1.u, N,N1 and T,T1; and what the other options write for pipe n goes to a file of
; that name with _pn before its extension (gfx/pipes.asm pipe_path).  (-C is for one stream.)
; -O writes a window's picture, as it is presented, with the displays in their places
; (gfx/vk.asm vk_dump_win): with or without a window.
;
; FILE.rast is the GEF output store stream (8-byte records {u32 GE address, u32 value}, written
; by repipe --rast; address bits 31:28 = the GE).  Every record goes through the GEF conversion
; (gef_store) to the raster stage, except the GE's MPG-side stores (address bit 16), of which only
; the DG2 writes the display needs go on, registers 0x41 / 0x42 (gfx_mpg_vc), and the CPU's VC bus
; writes, recorded with address 0x0F000000 | VC register (gfx_vc).  A record with address
; 0x0E000000 | register is a Triangle Bus word given directly (bits 31:0; the next record's value
; holds bits 47:32: tools/re/gef2rast.py, from SGI's .gef test streams), straight to raster_word
; (through g_gef_word, as the GEF's words go, so a capture sees them),
; as is 0x0D000000 | register << 16 | bits 47:32, value bits 31:0 (the same word in one record:
; getest -r).  0x0C000000 | k: k draw records (gfx.inc draw_t, DRAW_WORDS u32s each) in the next
; 14 k records' words, straight into the draw list: what venice HLE draws (getest -r with
; GETEST_HLE; gfx/hle.asm hle_put; a capture doesn't see them), a GL record's texture found or
; decoded first (raster.asm raster_gl_tex, in a copy: the stream is mapped read-only).
; 0x07000000 | k, value 0, then k words in the next (k + 1) / 2 records' words: venice HLE's copy into
; texture memory, a gfx.inc tcb_t (raster_gl_tcopy; gfx/hlegl.asm hgl_tcgo).  0x0A000000 | n, value
; place, then a record x0, y0: its depth copy as getest wrote it before 2026-12-06, an n x n I_16 texture
; from the depth at (x0, y0).
; 0x0B000000 | n, value p: venice HLE's texture download, n words in the next (n + 1) / 2 records'
; words, into texture memory from g_texw's index p (raster_tex_words; gfx/hlegl.asm tex_take).
; 0x09000000 | N, value the trace's record: getest -c's cut N (a frame wanted here: the N-th -F and
; -W are written now, below).
; Then the frame is drawn and shown.  -W writes the displayed image as a
; BMP, -L the gamma table (u32[4096], each 12-bit value's DAC entry, 0x00BBGGRR: rerast --lut
; writes the model's), -F the frame buffer itself, every plane (vk_dump_fb:
; tools/re/fbcmp.py compares it with the model's), -X texture memory, both banks (2^19 u32s each,
; 2^21 with --rmtype 5), the words texture copies made read back from the GPU (raster.asm
; raster_tex_dump; rerast --tex writes the model's), -q opens no window (gfx/vk.asm g_vk_nowin) and exits after that instead of keeping
; one open until it is closed.  -F and
; -W may each come up to CUT_MAX times: the N-th of each is written at cut N's record, and those no
; cut wrote at the end (so one of each, with no cuts, as before; tools/re/hlesweep.py and ntgold.py
; draw a whole sweep's frames in one run, 2026-12-02).
; FILE.rast may be "-": the stream from standard input, a pipe (getest -c TRACE - BYTES | gfxview -,
; as hlesweep.py and ntgold.py run them: the replay and the draw at once, and no file).  It is read
; into a window (PIPE_WIN bytes, longer when a group needs more) that pipe_more refills where a
; file's records would end, so the records go through exactly as a file's do; no capture comes
; through one.
; This is the check that the Vulkan back end draws exactly what tools/re/repipe/raster.c does,
; with no CPU, CP or GE running.  -v logs the raster stores nothing draws (g_raster_verbose).
; -T logs the GPU's time in each kind of pass at the end (gfx/vk.asm g_vk_times).  -M draws venice
; HLE's multisampled records a fragment a pixel, as a device that can't place the samples where the
; RE has them would (gfx/vk.asm gl_pass): what tools/re/regress.py compares the other way with.
; -S checks the host-read path: after every read for the CP (0x4194 = 0xC, 0x4196 = 1) it fetches
; the read's pixels as a host read's packer does (raster_snap_pixel: vk_read_fb, the GPU waited
; for, or the read-back it still holds) and prints "snap x0 y0 x1 y1 sum", the rectangle ordered
; and the sum of the four fields over its pixels on the screen; rerast --snaps prints the same
; from the model's snapshot (raster.c snap_fields).  -R FILE checks vk_read_fb's sources: after
; drawing, the whole screen of colour buffer 0, colour buffer 1 and the depth (sources 0, 1 and
; 3: venice HLE's host reads, gfx/hlex.asm hx_read) through it, written to FILE one after another,
; each the frame buffer's rows bottom first, its pixels four u16, to be compared with -F's dump.
;
; Captures (gfx/capture.asm, docs/re-renderer.md "Captures"): FILE may be a capture (.rcap, known by its first
; bytes), whose state is restored (cap_load) before its words are drawn.  -C CAP writes one from this
; stream: the state at record -K K (0 when not given; the first record at or past K, so never half of
; an 0x0E pair), then every word and VC write to the end, so "gfxview CAP" must draw what this run
; draws (the check, in tools/re/regress.py).  -n N draws only the first N records (of a capture: of
; its words), the way to end a capture early and have the straight run to compare it with.
;

%include "gfx.inc"
%include "screen.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern GetCommandLineA, CloseHandle, ExitProcess, Sleep
extern cpu_start, mem_start
PIPE_EXTERN g_recfg                               ; (gfx/vof.asm: the configuration, gfx.inc recfg)
extern GetStdHandle, ReadFile                     ; ("-": the stream from a pipe)
extern os_valloc, os_vfree, os_map_file, os_create, os_write, os_write_file, os_token, os_dec
extern log_str, log_nl, log_flush, log_dec
extern g_raster_verbose, gfx_vc, gfx_mpg_vc, raster_snap_pixel
extern g_raster_readback, log_char, g_vk_nowin, g_vk_times, g_vk_ms1
PIPE_EXTERN g_gef_word                            ; (gfx/gef.asm: where a raster word goes)
extern raster_word                                ; (gfx/raster.asm)
PIPE_EXTERN vk_lut                                ; (gfx/vk.asm: the display tables)
PIPE_EXTERN g_swaps                               ; (gfx/raster.asm: the guest's swaps)
extern cap_start, cap_stop, cap_load, cap_vc, cap_mpg_vc
PIPE_EXTERN g_cap_on                              ; (gfx/capture.asm: a capture is open)
extern vt_start, vt_stop, GetEnvironmentVariableA ; (gfx/vkthread.asm: GFXVIEW_VT=1)
extern g_vk_none                                  ; (the same: the device was lost: vk.asm vk_gone)
extern raster_tex_dump                            ; (-X)
extern raster_gl_tcopy                           ; (venice HLE's copies into texture memory: 0x07, 0x0A)
extern vof_load, recfg_rms, recfg_rmt            ; (gfx/vof.asm: --vof, --rms, --rmtype)
extern pipe_path                                 ; (gfx/pipes.asm: pipe 1's files' names)
PIPE_EXTERN g_pipe_no
extern raster_put, raster_gl_tex, raster_tex_words         ; (venice HLE's draw records: 0x0C;
                                                  ; its texture downloads: 0x0B)

global main

section .rdata
s_env_vt:   db "GFXVIEW_VT", 0
s_usage:  db "usage: gfxview FILE.rast|FILE.rcap|- [-W out.bmp]... [-L lut.bin] [-F fb.bin]... [-q] [-v] [-S] [-T] [-M]", 10
          db "               [-C capture.rcap [-K record]] [-n records] [-R bands.bin]", 10
          db "               [--vof FORMAT.u] (SGI's dg2/vof/*.u: the display's video format) [--rms 1|2|4]", 10
          db "               [--rmtype 4|5]", 10
          db "       two pipes: gfxview FILE.rast FILE1.rast [--layout side|stack|+X+Y[,swap][,one|docked|apart]]", 10
          db "               [-O window.bmp] [--vof FORMAT.u,FORMAT1.u] [--rms N,N1] [--rmtype T,T1]", 10
          db "       three: gfxview FILE.rast FILE1.rast FILE2.rast [the same, a value a pipe]", 0
s_nofb:   db "gfxview: cannot write the frame buffer", 0
s_noreadfb: db "gfxview: -R: a band's read failed or its file couldn't be written", 0
s_nocap:  db "gfxview: cannot write the capture", 0
s_noread: db "gfxview: cannot read the stream file", 0
s_novk:   db "gfxview: Vulkan initialisation failed", 0
s_gone:   db "gfxview: the graphics driver stopped", 0
s_nobmp:  db "gfxview: cannot write the BMP", 0

DREC_MAX        equ 4096                          ; the longest 0x0C group copied (a GL record: 1024)
CUT_MAX         equ 64                            ; -F / -W each (getest -c's cuts)
PIPE_WIN        equ 64 << 20                      ; "-": the window the pipe is read into (getest
                                                  ; writes 16 MiB at a time)
TURN            equ 16384                         ; records of one stream before the other's turn

section .bss
env_vt:     resb 8
last_ge:    resd PIPES_MAX                        ; the GE of a stream's last record
gv_tcb:     resd TCB_WORDS                        ; a copy into texture memory (0x07, 0x0A: raster_gl_tcopy)
alignb 8
drec_buf:   resd DREC_MAX * DRAW_WORDS            ; an 0x0C group's copy (raster_gl_tex writes into it)
opt_file: resq PIPES_MAX                          ; the streams, a pipe each, opt_nfile of them
opt_bmp:  resq CUT_MAX                            ; -W's paths, opt_nbmp of them,
opt_fb:   resq CUT_MAX                            ; -F's, opt_nfb of them;
due:      resq PIPES_MAX * 2 * CUT_MAX            ; and a pipe's, 0 once it has written that one
opt_lut:  resq 1
opt_win:  resq 1                                  ; -O: the window's picture
opt_nfile: resd 1
opt_nbmp: resd 1
opt_nfb:  resd 1
opt_quit: resd 1
opt_rms:  resd PIPES_MAX                          ; --rms: the pipes' (0: not given)
opt_rmt:  resd PIPES_MAX                          ; --rmtype: the pipes' (0: not given, RM4)
opt_tex:  resq 1
iobuf:    resq 2
fsize:    resq PIPES_MAX                          ; the streams: a file's bytes, or standard
in_std:   resq PIPES_MAX                          ; input's handle (0: a file); where its records
in_base:  resq PIPES_MAX                          ; are, how many there are, the next one to draw,
in_n:     resq PIPES_MAX                          ; and whether they all have been
in_at:    resq PIPES_MAX
in_done:  resd PIPES_MAX
turn_end: resq 1                                  ; the record the stream's turn ends at
opt_cap:  resq 1                                  ; -C: the capture to write (0 once it is open)
opt_k:    resq 1                                  ; -K: the record it starts at
opt_n:    resq 1                                  ; -n: records to draw (0: all)
opt_rd:   resq 1                                  ; -R: the bands' file
opt_vof:  resq PIPES_MAX                          ; --vof: the pipes' format files (read after --rms)
in_pipe:  resq 1                                  ; the stream's in_std: "-" (0: a file, mapped)
pipe_buf: resq 1                                  ; its window: records pipe_lo on, in pipe_bytes
pipe_cap: resq 1                                  ; of its pipe_cap bytes (a record's first bytes
pipe_lo:  resq 1                                  ; at the end too, until the rest come)
pipe_bytes: resq 1
pipe_eof: resd 1                                  ; its end reached (or -n's records)
          resd 1

section .text

; read_bands(char *path rcx) -> eax = 0, or 1 if a read or the file failed: -R, the whole screen
; of sources 0, 1 and 3 through vk_read_fb (the depth's copy is venice HLE's: hx_read), each
; the frame buffer's pixels, four u16 each, written as vk_read_fb gives them
read_bands:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  call os_create
  cmp rax, -1
  je .fail
  mov rbx, rax
  xor esi, esi                                    ; the source: 0, 1, then 3
  mov edi, 1                                      ; (0: all went)
.band:
  mov [rsp + 32], rsi
  xor ecx, ecx
  xor edx, edx
  mov r8d, [g_recfg + recfg.xmax]
  mov r9d, [g_recfg + recfg.ymax]
  call vk_read_fb
  test rax, rax
  jz .close
  mov rcx, rbx
  mov rdx, rax
  mov r8d, [g_recfg + recfg.w]
  imul r8d, [g_recfg + recfg.h]
  shl r8d, 3
  call os_write
  test eax, eax
  jz .close
  inc esi
  cmp esi, 2
  jne .next
  inc esi                                         ; (2 is the copy buffer: not a band)
.next:
  cmp esi, 3
  jbe .band
  xor edi, edi
.close:
  mov rcx, rbx
  call CloseHandle
  mov eax, edi
  jmp .out
.fail:
  mov eax, 1
.out:
  BACK 48, rbx, rsi, rdi

; conf(): (EACH_PIPE) the pipe's RM count (--rms), their type (--rmtype) and its display's video
; format (--vof), before screen_init.  It doesn't return if any is wrong
conf:
  push rbx
  sub rsp, 32
  lea rax, [raster_word]
  mov [g_gef_word], rax
  mov ebx, [g_pipe_no]
  lea rax, [opt_rms]
  mov ecx, [rax + rbx*4]
  test ecx, ecx
  jz .rmt
  call recfg_rms
  test eax, eax
  jz main.usage
.rmt:
  lea rax, [opt_rmt]
  mov ecx, [rax + rbx*4]
  test ecx, ecx
  jz .vof
  call recfg_rmt
  test eax, eax
  jz main.usage
.vof:
  lea rax, [opt_vof]
  mov rbx, [rax + rbx*8]
  test rbx, rbx
  jz .out
  cmp byte [rbx], 0
  je .out                                         ; ("--vof ,FILE": pipe 0 has none)
  mov rcx, rbx
  call vof_load
  test eax, eax
  jnz .out
  LOG "gfxview: --vof: unreadable, or not a video format file the display takes (the RM ", \
      "count's, progressive): "
  mov rcx, rbx
  jmp main.die
.out:
  BACK 32, rbx

; due_of() -> rax = the pipe's list of dumps it has yet to write: its -W's, then its -F's
due_of:
  mov eax, [g_pipe_no]
  imul eax, eax, 2 * CUT_MAX * 8
  push rcx
  lea rcx, [due]
  add rax, rcx
  pop rcx
  ret

; u32 dump_cut(u32 n ecx) -> eax: getest -c's cut n (an 0x09 record): the pipe's n-th -F and -W, if
; given and not yet written, written now (vk_dump_fb, vk_dump_bmp: each draws what is pending first)
; and forgotten, so the end doesn't write them again.  0 = ok, else 1 and rcx the message
dump_cut:
  push rbx
  sub rsp, 32
  mov ebx, ecx
  cmp ebx, [opt_nfb]
  jae .bmp
  call due_of
  mov rcx, [rax + CUT_MAX * 8 + rbx*8]
  test rcx, rcx
  jz .bmp
  mov qword [rax + CUT_MAX * 8 + rbx*8], 0
  call pipe_path
  mov rcx, rax
  call vk_dump_fb
  test eax, eax
  jnz .nofb
.bmp:
  cmp ebx, [opt_nbmp]
  jae .ok
  call due_of
  mov rcx, [rax + rbx*8]
  test rcx, rcx
  jz .ok
  mov qword [rax + rbx*8], 0
  call pipe_path
  mov rcx, rax
  call vk_dump_bmp
  test eax, eax
  jnz .nobmp
.ok:
  xor eax, eax
  jmp .out
.nofb:
  lea rcx, [s_nofb]
  mov eax, 1
  jmp .out
.nobmp:
  lea rcx, [s_nobmp]
  mov eax, 1
.out:
  BACK 32, rbx

; snap_check(ecx x0, edx x1, r8d y0, r9d y1): -S, after a read (g_raster_readback): the
; rectangle's pixels through raster_snap_pixel, "snap x0 y0 x1 y1 sum" (see the header)
snap_check:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 32
  cmp ecx, edx                                    ; ordered (both signed, as raster.asm orders
  jle .xo                                         ; them)
  xchg ecx, edx
.xo:
  cmp r8d, r9d
  jle .yo
  xchg r8d, r9d
.yo:
  mov r12d, ecx                                   ; x0, x1, y0, y1
  mov r13d, edx
  mov r14d, r8d
  mov r15d, r9d
  xor edi, edi                                    ; the sum
  mov esi, r14d                                   ; y: from the screen's first row (rows below it,
  test esi, esi                                   ; y < 0, have no pixels)
  jns .row
  xor esi, esi
.row:
  cmp esi, r15d
  jg .done
  cmp esi, [g_recfg + recfg.ymax]
  jg .done
  mov ebx, r12d                                   ; x: from the screen's first column likewise
  test ebx, ebx
  jns .px
  xor ebx, ebx
.px:
  cmp ebx, r13d
  jg .nextrow
  cmp ebx, [g_recfg + recfg.xmax]
  jg .nextrow
  mov ecx, ebx
  mov edx, esi
  call raster_snap_pixel
  mov rcx, rax
  and ecx, 0xfff
  add rdi, rcx
  mov rcx, rax
  shr rcx, 12
  and ecx, 0xfff
  add rdi, rcx
  mov rcx, rax
  shr rcx, 24
  and ecx, 0xfff
  add rdi, rcx
  mov rcx, rax
  shr rcx, 36
  and ecx, 0xfff
  add rdi, rcx
  inc ebx
  jmp .px
.nextrow:
  inc esi
  jmp .row
.done:
  LOG "snap", " "
  mov ecx, r12d
  call .sdec
  mov ecx, ' '
  call log_char
  mov ecx, r14d
  call .sdec
  mov ecx, ' '
  call log_char
  mov ecx, r13d
  call .sdec
  mov ecx, ' '
  call log_char
  mov ecx, r15d
  call .sdec
  LOG " ", DEC rdi, NL
  BACK 32, rbx, rsi, rdi, r12, r13, r14, r15
.sdec:                                            ; ecx as a signed decimal (an x left of the
  sub rsp, 40                                     ; screen and a y below it are negative, as rerast
                                                  ; --snaps prints them)
  mov [rsp + 32], ecx
  test ecx, ecx
  jns .sdec_pos
  mov ecx, '-'
  call log_char
  neg dword [rsp + 32]
.sdec_pos:
  mov ecx, [rsp + 32]
  call log_dec
  add rsp, 40
  ret

; pipe_more(rcx: the records wanted, rdx: the first still needed) -> rax: the stream's base, record
; r at [rax + r*8], rdx: its records so far.  "-": the records from rdx on (an 0x0C group must be in
; one piece) are moved to the window's start, the window replaced by one twice as long if rcx's
; would not fit, then standard input read into the rest until there are rcx records, or it ends
; (pipe_eof: ReadFile fails once the writer has closed its end, or reads nothing).  Each read asks
; for all the room there is (all that getest's 1 MiB writes have put in the pipe).  -n caps the
; records (an end too).
pipe_more:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx                                    ; rbx: the records wanted
  mov r12, rdx
  mov rsi, rdx                                    ; the records kept, and a record's first bytes
  sub rsi, [pipe_lo]                              ; after them, to the window's start (forward:
  shl rsi, 3                                      ; they're further on, or there already)
  mov rcx, [pipe_bytes]
  sub rcx, rsi
  mov [pipe_bytes], rcx
  mov [pipe_lo], r12
  mov rdi, [pipe_buf]
  add rsi, rdi
  rep movsb
  mov rax, rbx
  sub rax, r12
  shl rax, 3                                      ; the bytes wanted
  cmp rax, [pipe_cap]
  jbe .read
  add rax, rax                                    ; a longer window
  mov [pipe_cap], rax
  mov rcx, rax
  call os_valloc
  test rax, rax
  jz .nomem
  mov rsi, [pipe_buf]
  mov r12, rsi                                    ; (the old one, freed after)
  mov rdi, rax
  mov [pipe_buf], rax
  mov rcx, [pipe_bytes]
  rep movsb
  mov rcx, r12
  call os_vfree
.read:
  mov rax, rbx
  sub rax, [pipe_lo]
  shl rax, 3
  cmp [pipe_bytes], rax
  jae .there
  mov rcx, [in_pipe]
  mov rdx, [pipe_buf]
  add rdx, [pipe_bytes]
  mov r8, [pipe_cap]
  sub r8, [pipe_bytes]
  mov eax, 1 << 30                                ; (ReadFile's length is 32 bits)
  cmp r8, rax
  cmova r8, rax
  lea r9, [iobuf]
  mov qword [rsp + 32], 0
  call ReadFile
  test eax, eax
  jz .end
  mov eax, [iobuf]
  test eax, eax
  jz .end
  add [pipe_bytes], rax
  jmp .read
.end:
  mov dword [pipe_eof], 1
.there:
  mov rdx, [pipe_bytes]
  shr rdx, 3
  add rdx, [pipe_lo]                              ; the records so far
  mov rax, [opt_n]
  test rax, rax
  jz .ret
  cmp rdx, rax
  jb .ret
  mov rdx, rax                                    ; (-n's, and no more)
  mov dword [pipe_eof], 1
.ret:
  mov rax, [pipe_lo]
  shl rax, 3
  neg rax
  add rax, [pipe_buf]
  BACK 40, rbx, rsi, rdi, r12
.nomem:
  LOG "gfxview: no memory for the stream's window", NL, FLUSH
  mov ecx, 1
  call ExitProcess

; main never returns (ExitProcess), so it saves nothing: rbx the command line's cursor; then r12
; which stream, and so which pipe, r13 its records, r14 how many, r15 the record's index.
main:
  sub rsp, 72
  call cpu_start                                  ; the host's CPU (sys/hostcpu.asm)
  xor ecx, ecx
  call mem_start                                  ; (sys/mem.asm)
  call pipe_new                                   ; (pipe 0: rbp, from here on)
  call GetCommandLineA
  mov rbx, rax
  call os_token                                   ; the program name
.args:
  call os_token
  test rax, rax
  jz .args_done
  cmp byte [rax], '-'
  jne .file
  movzx ecx, byte [rax + 1]
  test ecx, ecx
  jz .file                                        ; ("-" alone: the stream from standard input)
  cmp ecx, 'q'
  je .q
  cmp ecx, 'v'
  je .v
  cmp ecx, 'S'
  je .s
  cmp ecx, 'T'
  je .t
  cmp ecx, 'M'
  je .m
  cmp ecx, '-'
  je .long
  mov rsi, rcx
  call os_token
  test rax, rax
  jz .usage
  cmp esi, 'W'
  je .w
  cmp esi, 'L'
  je .l
  cmp esi, 'F'
  je .f
  cmp esi, 'X'
  je .x
  cmp esi, 'C'
  je .c
  cmp esi, 'K'
  je .k
  cmp esi, 'n'
  je .n
  cmp esi, 'R'
  je .r
  cmp esi, 'O'
  je .o
  jmp .usage
.o:
  mov [opt_win], rax
  jmp .args
.r:
  mov [opt_rd], rax
  jmp .args
.long:                                            ; (--vof, --rms and --rmtype: looked at once every
  cmp dword [rax + 2], 'rms'                      ; option is read, conf)
  je .rms
  cmp dword [rax + 2], 'rmty'
  jne .notrmt
  cmp dword [rax + 5], 'ype'
  je .rmt
.notrmt:
  cmp dword [rax + 2], 'vof'
  je .vof
  cmp dword [rax + 2], 'layo'
  jne .usage
  cmp dword [rax + 5], 'out'
  jne .usage
  call os_token                                   ; --layout WORD,... (gfx/screen.asm)
  test rax, rax
  jz .usage
  mov rcx, rax
  call scr_layout
  test eax, eax
  jz .usage
  jmp .args
.vof:                                             ; --vof FILE[,FILE1]...: the pipes' (the last
  call os_token                                   ; one the rest's too; one: every pipe's)
  test rax, rax
  jz .usage
  xor r12d, r12d                                  ; (the pipe)
.vof_n:
  cmp r12d, PIPES_MAX
  jae .usage
  lea rdx, [opt_vof]
  mov ecx, r12d
.vof_fill:                                        ; (this pipe's, and the rest's until they have
  mov [rdx + rcx*8], rax                          ; their own)
  inc ecx
  cmp ecx, PIPES_MAX
  jb .vof_fill
  inc r12d
.vof_c:
  mov cl, [rax]
  inc rax
  test cl, cl
  jz .args
  cmp cl, ','
  jne .vof_c
  mov byte [rax - 1], 0
  jmp .vof_n
.rms:                                             ; --rms N[,N1]...: the same
  lea r13, [opt_rms]
  jmp .numbers
.rmt:                                             ; --rmtype T[,T1]...: the same
  lea r13, [opt_rmt]
.numbers:                                         ; (a u32 a pipe at r13)
  call os_token
  test rax, rax
  jz .usage
  mov rcx, rax
  xor r12d, r12d                                  ; (the pipe)
.number:
  cmp r12d, PIPES_MAX
  jae .usage
  call os_dec
  test eax, eax
  jz .usage
  mov ecx, r12d
.n_fill:
  mov [r13 + rcx*4], eax
  inc ecx
  cmp ecx, PIPES_MAX
  jb .n_fill
  inc r12d
  cmp byte [rdx], ','
  jne .n_end
  lea rcx, [rdx + 1]
  jmp .number
.n_end:
  cmp byte [rdx], 0
  jne .usage
  jmp .args
.c:
  mov [opt_cap], rax
  jmp .args
.k:
  mov rcx, rax
  call os_dec
  mov [opt_k], rax
  jmp .args
.n:
  mov rcx, rax
  call os_dec
  mov [opt_n], rax
  jmp .args
.q:
  mov dword [opt_quit], 1
  mov dword [g_vk_nowin], 1                       ; (a batch run: no window)
  jmp .args
.t:                                               ; the GPU's time in each kind of pass
  mov dword [g_vk_times], 1
  jmp .args
.m:                                               ; multisampled records a fragment a pixel
  mov dword [g_vk_ms1], 1
  jmp .args
.s:                                               ; the host-read check (snap_check)
  lea rax, [snap_check]
  mov [g_raster_readback], rax
  jmp .args
.v:                                               ; log the raster stores nothing draws
  mov dword [g_raster_verbose], 1
  jmp .args
.w:
  mov ecx, [opt_nbmp]
  cmp ecx, CUT_MAX
  jae .usage
  lea rdx, [opt_bmp]
  mov [rdx + rcx*8], rax
  inc dword [opt_nbmp]
  jmp .args
.l:
  mov [opt_lut], rax
  jmp .args
.f:
  mov ecx, [opt_nfb]
  cmp ecx, CUT_MAX
  jae .usage
  lea rdx, [opt_fb]
  mov [rdx + rcx*8], rax
  inc dword [opt_nfb]
  jmp .args
.x:
  mov [opt_tex], rax
  jmp .args
.file:
  mov ecx, [opt_nfile]
  cmp ecx, PIPES_MAX
  jae .usage
  lea rdx, [opt_file]
  mov [rdx + rcx*8], rax
  inc dword [opt_nfile]
  jmp .args
.args_done:
  cmp dword [opt_nfile], 0
  je .usage
  cmp qword [opt_cap], 0                          ; (a capture's of one)
  je .pipes
  cmp dword [opt_nfile], 1
  jne .usage
.pipes:                                           ; a pipe a stream
  mov eax, [opt_nfile]
  cmp [g_npipes], eax
  jae .made
  call pipe_new
  jmp .pipes
.made:
  mov rbp, [g_pipes]
  EACH_PIPE conf

  ; the streams
  xor r12d, r12d
.open:
  lea rax, [opt_file]
  mov rcx, [rax + r12*8]
  cmp word [rcx], '-'                             ; ("-" and its NUL)
  jne .file_in
  cmp qword [pipe_buf], 0                         ; (one of them, at most)
  jne .usage
  mov ecx, -10                                    ; STD_INPUT_HANDLE: a pipe, read into a window
  call GetStdHandle                               ; as it comes (pipe_more), none of it yet
  cmp rax, -1
  je .noread
  test rax, rax
  jz .noread
  lea rcx, [in_std]
  mov [rcx + r12*8], rax
  mov ecx, PIPE_WIN
  call os_valloc
  test rax, rax
  jz .noread
  mov [pipe_buf], rax
  mov qword [pipe_cap], PIPE_WIN
  jmp .opened                                     ; (fsize 0: no records)
.file_in:
  call os_map_file                                ; (rcx: the path; an empty file has no view)
  test rax, rax
  jz .noread
  lea rcx, [fsize]
  mov [rcx + r12*8], rdx
.opened:
  lea rcx, [in_base]
  mov [rcx + r12*8], rax
  inc r12d
  cmp r12d, [opt_nfile]
  jb .open

  call screen_init
  test eax, eax
  jnz .novk
  lea rcx, [s_env_vt]                             ; GFXVIEW_VT=1: Vulkan on a thread of its own
  lea rdx, [env_vt]                               ; (gfx/vkthread.asm, as b2r -2)
  mov r8d, 8
  call GetEnvironmentVariableA
  test eax, eax
  jz .novt
  EACH_PIPE vt_start
.novt:
  xor r12d, r12d
.start:                                           ; a capture's state, before its words; the pipe's
  lea rax, [g_pipes]                              ; dumps, every -W and -F
  mov rbp, [rax + r12*8]
  call due_of
  mov rdi, rax
  lea rsi, [opt_bmp]
  mov ecx, 2 * CUT_MAX
  rep movsq
  lea rax, [in_base]
  mov r13, [rax + r12*8]
  lea rax, [fsize]
  mov r14, [rax + r12*8]
  shr r14, 3
  lea rax, [in_std]
  cmp qword [rax + r12*8], 0                      ; (standard input's no capture)
  jne .stream
  mov rax, 'B2R-RCAP'
  cmp [r13], rax
  jne .stream
  mov rcx, r13
  lea rdx, [fsize]
  mov rdx, [rdx + r12*8]
  call cap_load
  test rax, rax
  jz .die_quiet                                   ; (cap_load said why)
  mov r13, rax
  mov r14, rdx
.stream:
  mov rax, [opt_n]                                ; -n: the first N only
  test rax, rax
  jz .all
  cmp rax, r14
  jae .all
  mov r14, rax
.all:
  xor r15d, r15d
  call .keep
  inc r12d
  cmp r12d, [opt_nfile]
  jb .start

  ; every record through its pipe's raster stage, the streams in turns
  xor r12d, r12d
.turn:
  lea rax, [g_pipes]
  mov rbp, [rax + r12*8]
  lea rax, [in_base]
  mov r13, [rax + r12*8]
  lea rax, [in_n]
  mov r14, [rax + r12*8]
  lea rax, [in_at]
  mov r15, [rax + r12*8]
  lea rax, [in_std]
  mov rax, [rax + r12*8]
  mov [in_pipe], rax
  lea rax, [r15 + TURN]
  mov [turn_end], rax
.rec:
  cmp r15, [turn_end]
  jae .turn_over
  cmp qword [opt_cap], 0
  jne .cap_due
.rec_go:
  cmp r15, r14
  jae .rec_end                                    ; (a pipe's next records, else the end)
  mov ecx, [r13 + r15*8]
  mov edx, [r13 + r15*8 + 4]
  mov eax, ecx
  shr eax, 24
  cmp eax, 0x0f
  je .vc                                          ; a CPU write to a DG2 register
  cmp eax, 0x0e
  je .tbus                                        ; a Triangle Bus word
  cmp eax, 0x0d
  je .word8                                       ; ... in one record
  cmp eax, 0x0c
  je .drec                                        ; venice HLE's draw records
  cmp eax, 0x0b
  je .texw                                        ; its texture downloads
  cmp eax, 0x0a
  je .tcopy                                       ; its depth copies into texture memory (before
  cmp eax, 0x07                                   ; 2026-12-06)
  je .tcblk                                       ; its copies into texture memory
  cmp eax, 0x09
  je .cut                                         ; getest -c's cuts
  mov eax, ecx                                    ; bits 31:28: the GE (each has its own
  shr eax, 28                                     ; output register; a switch ends a run)
  and ecx, 0x0fffffff
  lea r8, [last_ge]
  cmp eax, [r8 + r12*4]
  je .same_ge
  mov [r8 + r12*4], eax
  mov [rsp + 32], ecx
  mov [rsp + 36], edx
  mov [rsp + 40], eax
  call gef_flush
  mov ecx, [rsp + 40]
  call gef_select
  mov ecx, [rsp + 32]
  mov edx, [rsp + 36]
.same_ge:
  test ecx, 0x10000
  jnz .mpg                                        ; a GE MPG-side store
  call gef_store
.recnext:
  inc r15
  jmp .rec
.turn_over:
  call .keep
.next:                                            ; the next stream not done
  mov ecx, r12d
.next_is:
  inc ecx
  cmp ecx, [opt_nfile]
  jb .is_it
  xor ecx, ecx
.is_it:
  lea rax, [in_done]
  cmp dword [rax + rcx*4], 0
  je .its_turn
  cmp ecx, r12d
  jne .next_is
  jmp .dumps                                      ; (none)
.its_turn:
  mov r12d, ecx
  jmp .turn
.keep:                                            ; the stream's, until its next turn
  lea rax, [in_base]
  mov [rax + r12*8], r13
  lea rax, [in_n]
  mov [rax + r12*8], r14
  lea rax, [in_at]
  mov [rax + r12*8], r15
  ret
.rec_end:                                         ; past the records there are
  lea rcx, [r15 + 1]
.need:                                            ; rcx: the records the one at r15 needs (to
  cmp qword [in_pipe], 0                          ; record rcx - 1).  A file's are all there, and
  je .drawn                                       ; a pipe's are at its end: what's left is cut
  cmp dword [pipe_eof], 0                         ; off, as at a file's end
  jne .drawn
  mov rdx, r15
  call pipe_more                                  ; (pipe_eof if they never come)
  mov r13, rax
  mov r14, rdx
  jmp .rec_go                                     ; (the record again)
.drec_more:
  mov rcx, rdx
  jmp .need
.drec:                                            ; 0x0C000000 | k: k draw records (DRAW_WORDS
  and ecx, 0xffffff                               ; u32s each) in the next 14 k records, straight
  jz .recnext                                     ; into the draw list (raster_put), as venice
  imul eax, ecx, DRAW_WORDS / 2                   ; HLE puts them there (gfx/hle.asm hle_put)
  lea rdx, [r15 + rax + 1]
  cmp rdx, r14
  ja .drec_more                                   ; (past what there is: cut off at the end)
  mov [rsp + 32], ecx
  lea rdx, [r13 + r15*8 + 8]                      ; rdx: the records, in a copy when they fit
  cmp ecx, DREC_MAX                               ; (a GL record's texture is resolved into it,
  ja .dr_list                                     ; raster_gl_tex: the stream is read-only; no GL
  imul ecx, ecx, DRAW_WORDS                       ; record is longer)
  lea r8, [drec_buf]
  xor r9d, r9d
.dr_copy:
  mov eax, [rdx + r9*4]
  mov [r8 + r9*4], eax
  inc r9d
  cmp r9d, ecx
  jb .dr_copy
  lea rcx, [drec_buf]
  mov edx, [rsp + 32]
  call raster_gl_tex
  lea rdx, [drec_buf]
.dr_list:
  mov rcx, rdx
  mov edx, [rsp + 32]
  call raster_put
  mov ecx, [rsp + 32]
  imul ecx, ecx, DRAW_WORDS / 2                   ; (the records the words took)
  lea r15, [r15 + rcx + 1]
  jmp .rec
.tcopy:                                           ; 0x0A000000 | n, value place, then x0, y0: a depth
  lea r8, [r15 + 1]                               ; copy into texture memory (raster_gl_tcopy)
  cmp r8, r14
  jb .tc_go
  lea rcx, [r15 + 2]                              ; (past what there is: cut off at the end)
  jmp .need
.tc_go:
  and ecx, 0xffffff                               ; (as a tcb_t: n x n texels of I_16 from the depth)
  lea rax, [gv_tcb]
  mov r8d, [r13 + r15*8 + 8]
  mov [rax + tcb_t.x0], r8d
  mov r8d, [r13 + r15*8 + 12]
  mov [rax + tcb_t.y0], r8d
  mov [rax + tcb_t.w], ecx
  mov [rax + tcb_t.h], ecx
  xor r8d, r8d
  mov [rax + tcb_t.s0], r8d
  mov [rax + tcb_t.t0], r8d
  lea r8d, [rcx - 1]
  mov [rax + tcb_t.s1], r8d
  mov [rax + tcb_t.t1], r8d
  mov dword [rax + tcb_t.kind], 1
  mov dword [rax + tcb_t.n], 1
  mov dword [rax + tcb_t.src], 2
  mov [rax + tcb_t.place], edx
  mov rcx, rax
  call raster_gl_tcopy
  add r15, 2
  jmp .rec
.tcblk:                                           ; 0x07000000 | k, value 0, then k words, two a
  and ecx, 0xffffff                               ; record: a tcb_t (raster_gl_tcopy; its first
  lea eax, [rcx + 1]                              ; TCB_WORDS words, the rest 0)
  shr eax, 1
  lea r8, [r15 + rax + 1]
  cmp r8, r14
  jbe .tk_go
  mov rcx, r8                                     ; (past what there is: cut off at the end)
  jmp .need
.tk_go:
  mov [rsp + 32], eax
  lea rdx, [gv_tcb]
  lea r10, [r13 + r15*8 + 8]
  xor r8d, r8d
.tk_w:
  xor r9d, r9d
  cmp r8d, ecx
  jae .tk_put
  mov r9d, [r10 + r8*4]
.tk_put:
  mov [rdx + r8*4], r9d
  inc r8d
  cmp r8d, TCB_WORDS
  jb .tk_w
  mov rcx, rdx
  call raster_gl_tcopy
  mov eax, [rsp + 32]
  lea r15, [r15 + rax + 1]
  jmp .rec
.texw:                                            ; 0x0B000000 | n, value p: n words into texture
  and ecx, 0xffffff                               ; memory from g_texw's index p
  jz .recnext
  lea eax, [rcx + 1]
  shr eax, 1
  lea r8, [r15 + rax + 1]
  cmp r8, r14
  jbe .tw_go
  mov rcx, r8                                     ; (past what there is: cut off at the end)
  jmp .need
.tw_go:
  mov [rsp + 32], eax
  mov r8d, ecx
  mov ecx, edx
  lea rdx, [r13 + r15*8 + 8]
  call raster_tex_words
  mov eax, [rsp + 32]
  lea r15, [r15 + rax + 1]
  jmp .rec
.cut:                                             ; 0x09000000 | N: cut N's frame is the one now:
  and ecx, 0xffffff                               ; the N-th -F and -W (dump_cut).  Nothing else: the
  call dump_cut                                   ; dumps draw what is pending themselves
  test eax, eax
  jnz .die                                        ; (rcx: why)
  jmp .recnext
.cap_due:                                         ; -C: open the capture at record K
  cmp r15, [opt_k]
  jb .rec_go
  mov rcx, [opt_cap]
  mov rdx, r15
  mov qword [opt_cap], 0
  call cap_start
  test eax, eax
  jnz .nocap
  jmp .rec_go
.vc:
  and ecx, 0xffff
  cmp dword [g_cap_on], 0
  je .vc_go
  call cap_vc                                     ; (keeps ecx, edx)
.vc_go:
  mov eax, [g_swaps]
  mov [rsp + 32], eax
  call gfx_vc
  jmp .swapped
.word8:                                           ; reg in 23:16, bits 47:32 in 15:0, then 31:0
  movzx eax, cx
  shl rax, 32
  mov edx, edx
  or rdx, rax
  shr ecx, 16
  and ecx, 0xff
  call [g_gef_word]                               ; (raster_word, or a capture's cap_word first)
  jmp .recnext
.tbus:                                            ; bits 31:0 here, 47:32 in the next record
  lea rax, [r15 + 1]
  cmp rax, r14
  jb .tb_go
  cmp qword [in_pipe], 0                          ; (past what there is: a pipe's next records
  je .tb_go                                       ; first, unless it has ended)
  cmp dword [pipe_eof], 0
  jne .tb_go
  lea rcx, [r15 + 2]
  jmp .need
.tb_go:
  inc r15
  xor eax, eax
  cmp r15, r14
  jae .tb_word
  mov eax, [r13 + r15*8 + 4]
  and eax, 0xffff
.tb_word:
  shl rax, 32
  mov edx, edx
  or rdx, rax
  and ecx, 0xff
  call [g_gef_word]
  jmp .recnext
.mpg:
  FIELD eax, ecx, 3, 0x7f
  cmp eax, 0x41
  jb .recnext                                     ; (only the DG2 writes matter here)
  cmp eax, 0x42
  ja .recnext
  shr ecx, 2
  and ecx, 1
  xchg ecx, edx                                   ; gfx_mpg_vc(value, high)
  cmp dword [g_cap_on], 0
  je .mpg_go
  call cap_mpg_vc                                 ; (keeps ecx, edx)
.mpg_go:
  mov eax, [g_swaps]
  mov [rsp + 32], eax
  call gfx_mpg_vc
.swapped:                                         ; the guest has swapped: the frame goes to the card, as
  mov eax, [g_swaps]                              ; B2R sends it (host/b2r.asm gfx_frame).  Kept until the
  cmp eax, [rsp + 32]                             ; pipe's draw buffer was full, 2.5 seconds of skyfly
  je .recnext                                     ; were one job, too long for a small card: Windows
  mov ecx, SHOW_NEW                               ; resets the driver after two (2026-12-31)
  call vk_present
  jmp .recnext
.drawn:
  call gef_flush
  mov rcx, [opt_cap]                              ; -K past the end: the state at the end, no words
  test rcx, rcx
  jz .cap_end
  mov rdx, r14
  mov qword [opt_cap], 0
  call cap_start
  test eax, eax
  jnz .nocap
.cap_end:
  call cap_stop
  LOG "gfxview: records drawn: ", DEC r14, NL, FLUSH
  mov ecx, SHOW_NEW
  call vk_present
  lea rax, [in_done]
  mov dword [rax + r12*4], 1
  jmp .next

  ; what they drew, written, each pipe's
.dumps:
  xor r12d, r12d
.dump:
  lea rax, [g_pipes]
  mov rbp, [rax + r12*8]
  mov rcx, [opt_lut]
  test rcx, rcx
  jz .nolut
  call pipe_path
  mov rcx, rax
  mov rdx, [vk_lut]
  mov r8d, 4096 * 4
  call os_write_file
.nolut:
  xor esi, esi                                    ; -F: each no cut wrote (still due)
.fb_end:
  cmp esi, [opt_nfb]
  jae .nofb
  call due_of
  mov rcx, [rax + CUT_MAX * 8 + rsi*8]
  inc esi
  test rcx, rcx
  jz .fb_end
  call pipe_path
  mov rcx, rax
  call vk_dump_fb
  test eax, eax
  jnz .nofbw
  jmp .fb_end
.nofb:
  mov rcx, [opt_rd]                               ; -R: the bands through vk_read_fb
  test rcx, rcx
  jz .nord
  call pipe_path
  mov rcx, rax
  call read_bands
  test eax, eax
  jnz .noreadfb
.nord:
  mov rcx, [opt_tex]                              ; -X: texture memory, the copies' words from the
  test rcx, rcx                                   ; GPU (raster_tex_dump)
  jz .notex
  call pipe_path
  mov rcx, rax
  call raster_tex_dump
.notex:
  xor esi, esi                                    ; -W: the same
.bmp_end:
  cmp esi, [opt_nbmp]
  jae .nobmp_opt
  call due_of
  mov rcx, [rax + rsi*8]
  inc esi
  test rcx, rcx
  jz .bmp_end
  call pipe_path
  mov rcx, rax
  call vk_dump_bmp
  test eax, eax
  jnz .nobmp
  jmp .bmp_end
.nobmp_opt:
  inc r12d
  cmp r12d, [opt_nfile]
  jb .dump
  mov rbp, [g_pipes]
  cmp qword [opt_win], 0                          ; -O: the window's picture (this thread's to
  je .nowin                                       ; draw)
  EACH_PIPE vt_stop
  mov rcx, [opt_win]
  call vk_dump_win
  test eax, eax
  jnz .nobmp
.nowin:
  cmp dword [opt_quit], 0
  jne .exit
.wait:                                            ; keep showing it until the window is closed
  call scr_pump
  test eax, eax
  jnz .exit
  EACH_PIPE .show
  mov ecx, 16
  call Sleep
  jmp .wait
.show:
  mov ecx, SHOW_NEW
  jmp vk_present
.exit:
  EACH_PIPE vt_stop
  EACH_PIPE vk_finish
  cmp dword [g_vk_none], 0                        ; (the device lost on the way: nothing that was
  lea rcx, [s_gone]                               ; written is a picture)
  jne .die
  call log_flush
  xor ecx, ecx
  call ExitProcess
.usage:
  lea rcx, [s_usage]
  jmp .die
.noread:
  lea rcx, [s_noread]
  jmp .die
.novk:
  lea rcx, [s_novk]
  jmp .die
.nobmp:
  lea rcx, [s_nobmp]
  jmp .die
.nocap:
  lea rcx, [s_nocap]
  jmp .die
.nofbw:
  lea rcx, [s_nofb]
  jmp .die
.noreadfb:
  lea rcx, [s_noreadfb]
.die:
  call log_str
  call log_nl
.die_quiet:
  call log_flush
  mov ecx, 1
  call ExitProcess
