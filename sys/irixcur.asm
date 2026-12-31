;
; irixcur.asm - IRIX's cursor at the host's refresh rate: the RealityEngine's cursor drawn where the
; kernel has it now, not where the last vertical retrace put it
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  IRIX 5.3 moves the cursor in the kernel.  Each mouse block reaches the board's PositionCursor
;  (INFERRED: from the input layer, idevGenPtrEvent; the RealityEngine's is VenPositionCursor,
;  through VenFncs), which only stores the new x and y in the pipe's venice_data (+0x57C, +0x580)
;  and counts the move (+0x584), under the board's lock (+0x514).  The DG2's cursor chips get the
;  position at the next vertical retrace: venice_video_intr, under the same lock, computes the
;  chips' position from x and y, patches STAGE_CURSOR_POS's words 0x227-0x22A (x low, x high, y
;  low, y high, each byte in both byte lanes), calls the routine through VLIST (VCWRITE_ADDR 0xB0A0,
;  data 0x80000224) and zeroes +0x584.  So the cursor moves 60 times a second however often the
;  mouse does (here its blocks come as fast as the emulated DUART takes them, the mouse polled
;  every millisecond: sys/mouse.asm, docs/input.md).
;  (unix.IP5.5.3: VenPositionCursor 0x80166150, venice_video_intr 0x8016ED10, its cursor
;  0x8016F4C8-0x8016F744.)
;
;  The chips' position, from 0x8016F670, in the names of SGI's sys/venice.h (its struct venice_data,
;  declared the same way in 5.3 and 6.2: docs/re-venice-files.md), 12 bits each in the chips:
;      x = cposx + cfudgex - cursor_attrib.hotx - info.vof_head_info[chan].pan_x
;      y = cposy + cfudgey - cursor_attrib.hoty + info.vof_head_info[chan].pan_y
;          + info.vof_head_info[chan].vof_file_info.vof_height - info.gfx_info.ypmax
;  where chan = currentCursorHead.headNumber, the cursor's video channel (0-5).  In 5.3: cposx
;  +0x57C, cposy +0x580, newcpos +0x584, cfudgex ("cursor fudge factor") +0x610, cfudgey +0x614,
;  hotx +0x624, hoty +0x628; vof_head_info[] 0x88 bytes each from +0xB8, with pan_x, pan_y and
;  vof_height at +8, +0xC and +0x14 in each; ypmax the halfword at +0x82; headNumber the byte at
;  +0xA50.  The code gives every offset; the declaration names them:
;    - CONFIRMED by the declaration's arithmetic: every field from cposx to cursor_attrib is an
;      int (VENICE_MAX_CURSOR_ID is 31), so cfudgex is cposx + 0x94, cfudgey + 0x98 and hotx, hoty
;      + 0xA8, + 0xAC (cursor_attrib's mode, valid, id come first); a venice_vof_head_info_t is
;      0x88 bytes (VENICE_DG2_MAX_FIELDS is 8) with pan_x, pan_y and vof_height at 8, 0xC, 0x14.
;    - INFERRED: the array's base and ypmax.  One size of the gfx_data before info (0x60 in 5.3,
;      0x68 in 6.2) puts both where the code reads them (struct gfx_info: name[16], label[16],
;      xpmax, ypmax: ypmax at info + 0x22, vof_head_info at info + 0x58).  And headNumber: the
;      declaration's last field is { headNumber, isValid, updatePending }, three bytes, and the
;      code reads the byte the formula uses and, in 6.2's retrace, the one 2 after it.
;
;  IRIX 6.2 (the Crimson's: the 6.2 CD's unix, build/ip17/ida62/unix62.dis; read 2026-11-29) does
;  the same with the same declaration at other offsets.  sub_80178AE4, its VenPositionCursor (no
;  symbol), stores cposx and cposy at +0x580 / +0x584 and counts newcpos at +0x588, under splhi.
;  The retrace's cursor update, sub_80184014 from 0x80184B0C, runs when newcpos isn't 0 and computes
;  the formula from cfudgex +0x614, cfudgey +0x618, cursor_attrib +0x61C (hotx +0x628, hoty
;  +0x62C), vof_head_info[] from +0xC0 (pan_x +0xC8, pan_y +0xCC, vof_height +0xD4), ypmax +0x8A
;  and headNumber +0xA90; it patches the same words, calls VLIST the same way and zeroes newcpos.
;  The board's setup (0x80185F2C) stores its registers' addresses as 5.3's does, 0x40 further on:
;  base + 0x700 (VCWRITE_ADDR) at +0xA20, + 0x704 at +0xA24, + 0x800 (VER_RET_SEQ_BUF) at +0xA40.
;  So each release is a layout here (ly_53, ly_62), and the search tries each in turn.
;
;  Which kernels.  venice_data is the RE driver's (usr/cpu/sysgen/IPnnboot/venice.a, linked into
;  /unix), so only what ships the driver can move it; a kernel rollup like 6.2's 3704 doesn't.
;  Every build of the driver in the collection was checked (tools/re/venicefiles.py kernel,
;  docs/re-venice-files.md, 2026-11-29): the routines above (the position's store, the retrace's
;  formula and load, 6.2's pointers' setup) are there word for word, but for the fields the link
;  fills in, in all five 5.3 IP5 builds (patches 154 and 918 among them) and all five ELF32 IP17
;  builds (6.2; RE rollups #1, #2, #4 = 1442, 1702, 2739, the Crimson master's; 6.3).  So the two
;  layouts cover what the emulator runs, the Power Series on 5.3 and the Crimson on 6.2, at every
;  patch level in the collection; not 5.1.1 or 5.2, 5.x or 6.1 on the Crimson, nor Onyx (IP19,
;  IP21, IP25: other code, 64-bit from 6.x).  A kernel that isn't covered costs only the benefit:
;  no layout's formula agrees with its loads, so the cursor moves at the retrace (s_none).
;
;  Here: at every present (host/b2r.asm gfx_frame, irixcur_tick) the position comes from the
;  kernel's x and y as they are then, by that formula, into the display tables present.comp reads
;  (gfx/raster.asm gfx_cur_show), so the cursor moves as often as the host presents.  The guest
;  isn't changed: clicks go where the kernel has the cursor, as before, and the chips are loaded at
;  the retrace as before (g_dg_cur_x / y keep what the hardware shows).
;
;  Finding venice_data.  It is the kernel's.  sys/mpg.asm calls irixcur_load after the retrace's
;  call of STAGE_CURSOR_POS has run (the kernel is in venice_video_intr then, holding the lock, so x
;  and y are what it loaded).  The first time, guest RAM is searched, a layout at a time, for
;  venice_data's pointers to the MPG's registers (5.3's offsets here): +0x9E0 VCWRITE_ADDR (0x700: a
;  page offset of 0x700), +0x9E4 4 or 8 after it (VCWRITE_DATA or VCWRITE_FIFO), +0xA00 0x100 after
;  it (VER_RET_SEQ_BUF); a candidate is taken when the layout's formula gives the position the call
;  has just loaded.  Then every load checks it again: the
;  cursor is drawn from the kernel's x and y only while the last load agreed.  When a load doesn't
;  (another kernel, a path not seen), the cursor is the hardware's again, and the search is made
;  again only after the pipe has been reset (sys/mpg.asm RESET: a kernel starting, irixcur_reset).
;  A search reads all of guest RAM once per layout tried (a 6.2 kernel's is found on the second
;  pass), a few tens of milliseconds each, once per kernel.  (5.3's layout matches 6.2's pointers
;  0x40 on, +0xA20 / +0xA24 / +0xA40 as its +0x9E0 / +0x9E4 / +0xA00: the formula turns that down.)
;
;  Two pipes.  The kernel has a venice_data for each board, and the X server's pointer is on one
;  pipe's screen at a time, so each pipe looks for its own (the state here is the pipe's, through
;  rbp) with the positions its own chips are loaded with.  Both venice_datas pass the search's
;  tests, and while both pipes' cursors stand where the kernel started them the formula gives both
;  the same position: so one that is another pipe's already isn't looked at, and a pipe whose loads
;  stop agreeing may search as many times as there are pipes before it gives up.
;
;  -m (g_cur_off): never; the cursor moves at the retrace, as on the hardware.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
%include "sys.inc"
%include "pipe.inc"                               ; (gfx/: a RealityEngine pipe's state)
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)
default rel
bits 64

global irixcur_load, irixcur_tick, irixcur_reset, irixcur_report, irixcur_ptr, g_cur_off
extern g_ram, g_ram_size                          ; guest RAM: host-native words (byte a at a ^ 3,
                                                  ; the halfword at a at a ^ 2)
extern gfx_cur_show                               ; gfx/raster.asm
PIPE_EXTERN g_dg_cur_x, g_dg_cur_y                ; gfx/raster.asm's
extern log_str, log_hex32, log_dec, log_nl

; A release's venice_data (the header; SGI's names): byte offsets
struc ly_t
  .cposx:    resd 1                               ; the kernel's x and y (VenPositionCursor's)
  .cposy:    resd 1
  .cfudgex:  resd 1                               ; "cursor fudge factor"
  .cfudgey:  resd 1
  .hotx:     resd 1                               ; cursor_attrib.hotx, .hoty: the hot spot
  .hoty:     resd 1
  .pan_x:    resd 1                               ; info.vof_head_info[0]'s pan_x, pan_y and
  .pan_y:    resd 1                               ;   vof_file_info.vof_height (+ chan * 0x88)
  .vof_h:    resd 1
  .ypmax:    resd 1                               ; info.gfx_info.ypmax, a halfword
  .head:     resd 1                               ; currentCursorHead.headNumber, a byte: chan
  .vcwa:     resd 1                               ; the pointer to VCWRITE_ADDR (the search)
  .rseq:     resd 1                               ; the pointer to VER_RET_SEQ_BUF
  .size:     resd 1                               ; venice_data's bytes read here, at least
  .name:     resb 12                              ; for the log
endstruc

section .rdata
align 4
layouts:                                          ; (the header; tried in this order)
ly_53:      dd 0x57c, 0x580, 0x610, 0x614, 0x624, 0x628, 0xc0, 0xc4, 0xcc, 0x82, 0xa50, 0x9e0, 0xa00
            dd 0xa54
            db "IRIX 5.3", 0, 0, 0, 0
ly_62:      dd 0x580, 0x584, 0x614, 0x618, 0x628, 0x62c, 0xc8, 0xcc, 0xd4, 0x8a, 0xa90, 0xa20, 0xa40
            dd 0xa94
            db "IRIX 6.2", 0, 0, 0, 0
layouts_end:

section .data
align 4
g_cur_off:  dd 0                                  ; -m: the cursor as the hardware shows it

PIPE_STATE irixcur
ic_base:    resq 1                                ; venice_data's pa, 0 = none known,
ic_ly:      resq 1                                ; and its layout (ly_t)
ic_scan:    dd 1                                  ; the searches that may be made (irixcur_reset)
ic_good:    resd 1                                ; 1: the last load agreed with the formula
ic_loads:   resd 1                                ; (irixcur_report) the kernel's loads seen,
ic_agreed:  resd 1                                ;   those the formula gave,
ic_shown:   resd 1                                ;   and moves shown between loads
PIPE_STATE_END

; cur_at(rsi = venice_data in host memory, r9 = its layout) -> eax = 1, ecx = x, edx = y: the
; chips' position for the kernel's x and y as they are now (the header's formula); eax = 0 for a
; channel past 5.  Clobbers rax, rcx, rdx, r8.
cur_at:
  mov eax, [r9 + ly_t.head]
  xor eax, 3                                      ; (a byte: a ^ 3 in host-native words)
  movzx eax, byte [rsi + rax]                     ; chan
  cmp eax, 5
  ja .bad
  imul eax, eax, 0x88
  lea r8, [rsi + rax]                             ; (vof_head_info[chan], less the array's base)
  mov eax, [r9 + ly_t.cposx]
  mov ecx, [rsi + rax]
  mov eax, [r9 + ly_t.cfudgex]
  add ecx, [rsi + rax]
  mov eax, [r9 + ly_t.hotx]
  sub ecx, [rsi + rax]
  mov eax, [r9 + ly_t.pan_x]
  sub ecx, [r8 + rax]
  mov eax, [r9 + ly_t.cposy]
  mov edx, [rsi + rax]
  mov eax, [r9 + ly_t.cfudgey]
  add edx, [rsi + rax]
  mov eax, [r9 + ly_t.hoty]
  sub edx, [rsi + rax]
  mov eax, [r9 + ly_t.pan_y]
  add edx, [r8 + rax]
  mov eax, [r9 + ly_t.vof_h]
  add edx, [r8 + rax]
  mov eax, [r9 + ly_t.ypmax]
  xor eax, 2                                      ; (a halfword: a ^ 2)
  movzx eax, word [rsi + rax]
  sub edx, eax
  and ecx, 0xfff
  and edx, 0xfff
  mov eax, 1
  ret
.bad:
  xor eax, eax
  ret

; agrees(rsi = venice_data in host memory, r9 = its layout) -> eax = 1 when the formula gives the
; chips' position just loaded (g_dg_cur_x / y).  Clobbers rax, rcx, rdx, r8.
agrees:
  call cur_at
  test eax, eax
  jz .no
  cmp ecx, [g_dg_cur_x]
  jne .no
  cmp edx, [g_dg_cur_y]
  jne .no
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; search() -> rax = venice_data's pa (0 = none), r9 = its layout: guest RAM read, a layout at a
; time, for the pointers at its .vcwa, the next word and its .rseq (the header), each candidate
; that isn't another pipe's tried with agrees.  Keeps rbx, rsi, rdi, r12-r15.  (A search reads
; guest RAM once per layout.)
search:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  mov r12, [g_ram]
  lea r13, [layouts]
.layout:
  lea rax, [layouts_end]
  cmp r13, rax
  jae .none
  mov rdi, [g_ram_size]                           ; (64 bits: the Onyx's RAM goes past 4 GiB)
  mov eax, [r13 + ly_t.size]
  sub rdi, rax
  mov eax, [r13 + ly_t.vcwa]
  add rdi, rax                                    ; the last .vcwa word that leaves room for
  shr rdi, 2                                      ; venice_data's end (word index, exclusive)
  mov ebx, [r13 + ly_t.vcwa]                      ; the first (venice_data at pa 0)
  shr ebx, 2
.next:
  cmp rbx, rdi
  jae .next_layout
  mov eax, [r12 + rbx*4]
  inc rbx
  mov ecx, eax
  and ecx, 0xfff
  cmp ecx, 0x700
  jne .next
  mov ecx, [r12 + rbx*4]                          ; the next word: VCWRITE_DATA or VCWRITE_FIFO
  sub ecx, eax
  cmp ecx, 4
  je .data_ok
  cmp ecx, 8
  jne .next
.data_ok:
  mov ecx, [r13 + ly_t.rseq]                      ; VER_RET_SEQ_BUF, 0x100 after VCWRITE_ADDR
  sub ecx, [r13 + ly_t.vcwa]
  lea rdx, [r12 + rbx*4 - 4]
  mov ecx, [rdx + rcx]
  sub ecx, eax
  cmp ecx, 0x100
  jne .next
  mov eax, [r13 + ly_t.vcwa]                      ; the candidate
  lea rsi, [r12 + rbx*4 - 4]
  sub rsi, rax
  mov rax, rsi                                    ; another pipe's?
  sub rax, r12
  xor ecx, ecx
.pipe:
  lea rdx, [g_pipes]
  mov rdx, [rdx + rcx*8]
  cmp rdx, rbp
  je .own
  cmp rax, [rdx + PIPE_OFS(ic_base)]
  je .next
.own:
  inc ecx
  cmp ecx, [g_npipes]
  jb .pipe
  mov r9, r13
  call agrees
  test eax, eax
  jz .next
  mov rax, rsi
  sub rax, r12
  mov r9, r13
  jmp .out
.next_layout:
  add r13, ly_t_size
  jmp .layout
.none:
  xor eax, eax
  xor r9d, r9d
.out:
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; void irixcur_load(): sys/mpg.asm, the pipe lock held, after the kernel's call of STAGE_CURSOR_POS
; has run (the chips loaded: g_dg_cur_x / y): the formula checked against it, venice_data searched
; for when it isn't known (or no longer agrees) and a search may be made.  Keeps the non-volatile
; registers.
irixcur_load:
  cmp dword [g_cur_off], 0
  jne .ret
  push rsi
  sub rsp, 32
  inc dword [ic_loads]
  and dword [ic_good], 0
  mov rax, [ic_base]
  test rax, rax
  jz .find
  mov rsi, [g_ram]
  add rsi, rax
  mov r9, [ic_ly]
  call agrees
  test eax, eax
  jz .find
  mov dword [ic_good], 1
  inc dword [ic_agreed]
  jmp .out
.find:
  cmp dword [ic_scan], 0
  je .out
  dec dword [ic_scan]
  call search
  mov [ic_base], rax
  mov [ic_ly], r9
  test rax, rax
  jz .none
  mov dword [ic_good], 1
  inc dword [ic_agreed]
  LOG "irixcur: the kernel's cursor (venice_data, "
  mov rcx, [ic_ly]
  add rcx, ly_t.name
  LOG STR rcx, ") at pa ", HEX32 dword [ic_base], \
      ": drawn where the kernel has it at each present", NL
  jmp .out
.none:
  LOG "irixcur: no venice_data found: the cursor moves at the retrace", NL
.out:
  add rsp, 32
  pop rsi
.ret:
  ret

; void irixcur_tick(): host/b2r.asm gfx_frame, before it decides on a present (the pipe lock held
; with -H): the pipe's cursor shown where the kernel has it now, while the last load agreed.  A move
; marks the screen for a present (gfx_cur_show).  Keeps the non-volatile registers.
irixcur_tick:
  cmp dword [ic_good], 0
  je .ret
  cmp dword [g_cur_off], 0
  jne .ret
  push rsi
  sub rsp, 32
  mov rsi, [g_ram]
  add rsi, [ic_base]
  mov r9, [ic_ly]
  call cur_at
  test eax, eax
  jz .out
  call gfx_cur_show
  add [ic_shown], eax
.out:
  add rsp, 32
  pop rsi
.ret:
  ret

; irixcur_ptr() -> eax = 1 while the last load agreed (else 0, -m too), with ecx = cposx, edx =
; cposy (the kernel's pointer: the X server's screen position, top-left origin), r8d =
; cursor_attrib.hotx, r9d = .hoty, as the kernel has them now: for sys/mouse.asm's host mode, the
; host's cursor's hot spot (the position it takes from IRIX's pointer, sys/irixptr.asm).  Any
; thread.  Clobbers rax, rcx, rdx, r8-r10.
irixcur_ptr:
  xor eax, eax
  cmp dword [ic_good], 0
  je .out
  cmp dword [g_cur_off], 0
  jne .out
  mov r10, [g_ram]
  add r10, [ic_base]
  mov rax, [ic_ly]
  mov ecx, [rax + ly_t.cposx]
  mov ecx, [r10 + rcx]
  mov edx, [rax + ly_t.cposy]
  mov edx, [r10 + rdx]
  mov r8d, [rax + ly_t.hotx]
  mov r8d, [r10 + r8]
  mov r9d, [rax + ly_t.hoty]
  mov r9d, [r10 + r9]
  mov eax, 1
.out:
  ret

; void irixcur_report(): (the end of the run) the kernel's cursor loads seen, how many the formula
; gave, and the moves shown between loads; nothing if the kernel never moved the cursor.
irixcur_report:
  cmp dword [ic_loads], 0
  je .ret
  sub rsp, 40
  LOG "irixcur: the kernel moved the cursor at ", DEC dword [ic_loads], " retraces, ", \
      DEC dword [ic_agreed], " of them as the formula says; ", DEC dword [ic_shown], \
      " moves shown between them", NL
  add rsp, 40
.ret:
  ret

; void irixcur_reset(): sys/mpg.asm, the pipe reset (a PROM or a kernel starting, the pipe lock
; held): the chips' own place shown until a load agrees again (the kernel that moved the cursor may be
; gone, its x and y still in RAM), and the next load that doesn't agree may search again (as many
; times as there are pipes: the header).  Clobbers nothing.
irixcur_reset:
  mov dword [ic_good], 0
  push rax
  mov eax, [g_npipes]
  mov [ic_scan], eax
  pop rax
  ret

PIPE_STATE_FITS PS_IRIXCUR
