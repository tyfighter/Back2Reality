;
; vkthread.asm - Vulkan on a thread of its own (b2r -2, gfxview GFXVIEW_VT=1)
; (docs/re-threads.md "Vulkan on a thread of its own")
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Once vt_start has run, every Vulkan call is this thread's.  vk.asm's entry points (vk_draw,
;  vk_tex, vk_present, vk_show, vk_read_fb, vk_dump_bmp, vk_dump_fb, vk_fb_out, vk_fb_in) look
;  first at who calls: on any other thread they jump here (vt_post_*), which puts an item in the
;  ring for this thread and returns; on this thread they run as before.  The items run in the order
;  posted, so the GPU sees what it saw from one thread.
;
;  Posted and not waited for: a draw, a texture download's decode, a texture copy, a present, a
;  window's (vk_show).
;  Waited for: a host read (vk_read_fb: the raster needs the pixels now), a dump, a capture's frame
;  buffer out or in, texture memory read back (vk_read_tm, gfxview -X), another video format's size
;  (disp_format).
;  Each of those, and a present, first posts the draws pending (vk.asm did vk_draw first too).
;
;  The draw list.  raster.asm fills the list g_draw_cur points at.  A draw posts that list as it
;  is, without a copy, and the raster goes on in the next of VT_LISTS lists, waiting if this thread
;  is still recording it (vk_draw copies its entries into the GPU's slot region, then the list is
;  free).
;
;  The display tables.  raster.asm keeps writing disp_master; a present here would copy whatever
;  is there when it runs, a frame late or half changed.  So a present posts a copy of the tables
;  as they were when it was asked for, and disp_update takes that (vx_disp).  (vk.asm's header has
;  the flicker a present showed with tables newer than its frame.)
;
;  pstat: the timeline's present asked for is the poster's (the pipe thread's list, with the
;  swaps, which go with the item for vk_present: vx_swaps); a present made (win_show's timeline
;  event and count) and the vk_draw / vk_present times and counts are this thread's.
;
;  Measured before building it (2026-11-10, the 3D load with the GEs on workers, gwC): Vulkan was
;  3.5% of the pipe thread's time, which slept 58% of it.  Ty asked for the split; it is off by
;  default, and its first live run waits for Ty (the GPU safety rules: memory feedback-gpu-safety).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "pstat.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

; With --no-display (g_vk_none) there is no thread and no Vulkan: every entry point of vk.asm's comes
; here all the same (vt_none), and what it brings is dropped, so the raster stage runs as it does
; live with nothing behind it.  The window is made and never shown (gfx/screen.asm), so a test's
; mouse and keys still go to it.  For runs of a machine with its RealityEngine that leave the GPU
; alone: the picture comes from a -g trace, drawn by rerast (docs/ip19.md, docs/tools.md).

extern CreateEventA, SetEvent, WaitForSingleObject, CloseHandle
extern os_thread                                  ; (sys/osutil.asm)
extern SwitchToThread, GetCurrentThreadId
extern log_str, log_nl
extern pstat_present
PIPE_EXTERN g_vk_dirty, vk_lut                    ; (gfx/vk.asm)
PIPE_EXTERN g_draw_cur, g_draw_n, g_draw_batch, g_swaps   ; (gfx/raster.asm)
extern vk_draw, vk_tex, vk_present, vk_read_fb, vk_dump_bmp, vk_dump_fb, vk_fb_out, vk_fb_in
extern vk_tcopy, vk_read_tm, vk_show, disp_format

global g_vt_on, vt_tid, vx_src, vx_n, vx_disp, vx_swaps, vt_start, vt_stop
global vt_post_draw, vt_post_tex, vt_post_present, vt_post_read, vt_post_dump_bmp, vt_post_dump_fb
global vt_post_fb_out, vt_post_fb_in, vt_post_tcopy, vt_post_read_tm, vt_post_show, vk_send
global vt_post_format
global g_vk_none, vt_none

VT_RING      equ 64 << 20                         ; the items, bytes
VT_LISTS     equ 3                                ; draw lists (list 0 is raster.asm's)
VT_SPIN      equ 4096                             ; pauses before this thread sleeps
VT_STACK     equ 1 << 20
VT_HDR       equ 32                               ; an item: {u32 type, u32 bytes, u64 a0, a1, a2}

IT_WRAP      equ 1                                ; the rest of the ring is empty: go on at 0
IT_DRAW      equ 2                                ; a0 the list, a1 the entries, a2 the list's index
IT_TEX       equ 3                                ; a0 n, a1 words; texdec.comp's words follow (vk_tex)
IT_PRESENT   equ 4                                ; a0 the flags (vk_present), a1 the guest swaps
                                                  ; the display tables show; the tables follow
IT_READ      equ 5                                ; a0 x0 | y0 << 32, a1 x1 | y1 << 32, a2 the source
IT_DUMP_BMP  equ 6                                ; a0 the path
IT_DUMP_FB   equ 7                                ; a0 the path
IT_FB_OUT    equ 8                                ; a0 which
IT_FB_IN     equ 9                                ; a0 which, a1 the source
IT_STOP      equ 10
IT_TCOPY     equ 11                               ; a0 the runs; tcopy.comp's header and runs follow
IT_READ_TM   equ 12
IT_SHOW      equ 13
IT_FORMAT    equ 14                               ; a0 the file info

PIPE_STATE vkthread                               ; read by every caller of vk.asm
g_vt_on:     resd 1                               ; 1: Vulkan is this thread's
vt_tid:      resd 1                               ; its thread id
ring_ptr:    array VT_RING                        ; the items
more_lists_ptr: array (VT_LISTS - 1) * DRAW_MAX * draw_t_size, 4096   ; the draw lists after list 0
lists:       resq VT_LISTS                        ; the draw lists' addresses
             alignb 64                            ; the poster's
r_tail:      resq 1                               ; bytes posted
cur_list:    resd 1                               ; the list g_draw_cur is
             alignb 64                            ; this thread's
r_head:      resq 1                               ; bytes taken
vx_src:      resq 1                               ; where vk_draw's entries are (vk.asm), and how
vx_disp:     resq 1                               ; many (vx_n); disp_update's tables (vk.asm),
vx_n:        resd 1                               ; the guest swaps they show (vk_present)
vx_swaps:    resd 1
             alignb 64
list_busy:   resd VT_LISTS                        ; 1 while posted and not recorded
             alignb 64
vt_sleep:    resd 1
vt_quit:     resd 1
vt_event:    resq 1
vt_thread:   resq 1
             alignb 64
sync_done:   resd 1                               ; a waited-for item's result is there
             resd 1
sync_res:    resq 1
PIPE_STATE_END

section .data
g_vk_none:   dd 0                                 ; 1: --no-display (all pipes)

section .rdata

section .text

; vt_none(): --no-display: what comes to vk.asm is dropped from here on (instead of vk_init)
vt_none:
  mov dword [vt_tid], 0                           ; (nobody's)
  mov dword [g_vt_on], 1
  ret

; DROP: the first lines of every entry point: with --no-display, 0 and nothing else
%macro DROP 0
  cmp dword [g_vk_none], 0
  je %%go
  xor eax, eax
  ret
%%go:
%endmacro

; ── posting (any thread but this one; one at a time: the pipe thread, or the CPU side without
;    one, or the main thread at the end) ─────────────────────────────────────────────────────────

; put(ecx = type, edx = payload bytes, r8 = a0, r9 = a1, a2 as the fifth argument) -> rax = the
; payload's place (the caller fills it, then calls advance).  Waits for room.  Clobbers the
; volatile registers.
put:
  push rbx
  push rsi
  push rdi
  sub rsp, 64                                     ; [32] a2 [40] a0 [48] a1 (across calls)
  mov rax, [rsp + 88 + 40]                        ; a2: the caller's fifth argument
  mov [rsp + 32], rax
  lea esi, [rdx + VT_HDR + 15]
  and esi, -16                                    ; the item's bytes
  mov edi, ecx
.room:
  mov rbx, [r_tail]
  mov rax, rbx
  and eax, VT_RING - 1                            ; (its place in the ring)
  lea rcx, [rax + rsi]
  cmp rcx, VT_RING
  jbe .fits
  mov rcx, VT_RING                                ; it doesn't fit before the end: a WRAP, and
  sub rcx, rax                                    ; from 0
  lea rdx, [rbx + rcx]
  sub rdx, [r_head]
  cmp rdx, VT_RING
  ja .wait
  mov rdx, [ring_ptr]
  mov dword [rdx + rax], IT_WRAP
  mov [rdx + rax + 4], ecx
  add rbx, rcx
  mov [r_tail], rbx                               ; (published: this thread sees it in order)
  mov [rsp + 40], r8                              ; (a0, a1 across the wake, as .wait keeps them:
  mov [rsp + 48], r9                              ; SetEvent's volatile registers.  Until
  call wake                                       ; 2026-12-12 they weren't kept, and the item
  mov r8, [rsp + 40]                              ; after a WRAP took SetEvent's: docs/re-threads.md
  mov r9, [rsp + 48]                              ; "What it does")
  jmp .room
.fits:
  lea rdx, [rbx + rsi]
  sub rdx, [r_head]
  cmp rdx, VT_RING
  ja .wait
  mov rcx, [ring_ptr]                             ; the item
  add rcx, rax
  mov [rcx], edi
  mov [rcx + 4], esi
  mov [rcx + 8], r8
  mov [rcx + 16], r9
  mov rax, [rsp + 32]
  mov [rcx + 24], rax
  lea rax, [rcx + VT_HDR]
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret
.wait:                                            ; full: this thread is behind
  mov [rsp + 40], r8                              ; (a0, a1 across the yield)
  mov [rsp + 48], r9
  call wake
  call SwitchToThread
  mov r8, [rsp + 40]
  mov r9, [rsp + 48]
  jmp .room

; The ring's tail moves only here, after the item is written: x86 keeps the stores in order, so
; this thread, reading r_tail, finds the whole item.
; advance(rax = the payload put returned): r_tail moves past the item
advance:
  mov edx, [rax - VT_HDR + 4]                     ; the item's bytes
  add [r_tail], rdx
  jmp wake

; wake(): this thread, if it sleeps (it set vt_sleep, then looked at r_tail; r_tail is stored
; before vt_sleep is read here: the fence)
wake:
  mfence
  cmp dword [vt_sleep], 0
  je .ret
  sub rsp, 40
  mov rcx, [vt_event]
  call SetEvent
  add rsp, 40
.ret:
  ret

; wait_sync() -> rax = the result of the waited-for item just posted
wait_sync:
  sub rsp, 40
.spin:
  cmp dword [sync_done], 0
  jne .done
  pause
  call SwitchToThread
  jmp .spin
.done:
  mov dword [sync_done], 0
  mov rax, [sync_res]
  add rsp, 40
  ret

; vk_send(): (raster.asm raster_put: the list has DRAW_SEND entries or more) the pending list to this
; thread if it has done all it was given, so that a frame is recorded while it is made and not all
; at its end; else the list grows on (each one costs the GPU a render pass)
vk_send:
  cmp dword [g_vt_on], 0
  je .no
  mov rax, [r_head]
  cmp rax, [r_tail]
  je vt_post_draw
.no:
  ret

; vt_post_draw(): (vk_draw on another thread) the pending list to this thread, the raster on in
; the next list
vt_post_draw:
  cmp dword [g_vk_none], 0
  je .go
  mov dword [g_draw_n], 0
  inc dword [g_draw_batch]
  ret
.go:
  push rbx
  sub rsp, 48
  mov ebx, [g_draw_n]
  test ebx, ebx
  jz .out
  mov dword [g_vk_dirty], 1
  mov eax, [cur_list]
  lea rcx, [list_busy]
  mov dword [rcx + rax*4], 1
  mov [rsp + 32], rax                             ; a2: the list
  mov ecx, IT_DRAW
  xor edx, edx
  mov r8, [g_draw_cur]
  mov r9d, ebx
  call put
  call advance
  mov dword [g_draw_n], 0
  inc dword [g_draw_batch]                        ; (a list sent: raster.asm fog_ensure)
  mov eax, [cur_list]                             ; the next list, once it is free
  inc eax
  cmp eax, VT_LISTS
  jb .next
  xor eax, eax
.next:
  mov [cur_list], eax
.busy:
  lea rcx, [list_busy]
  cmp dword [rcx + rax*4], 0
  je .free
  pause
  call SwitchToThread
  mov eax, [cur_list]
  jmp .busy
.free:
  mov eax, [cur_list]
  lea rcx, [lists]
  mov rcx, [rcx + rax*8]
  mov [g_draw_cur], rcx
.out:
  add rsp, 48
  pop rbx
  ret

; vt_post_tex(u32 n ecx, u32 *words rdx, u32 count r8d): the decode, texdec.comp's words copied (vk_tex: its
; flags, the level's place, its count words, a bit a word)
vt_post_tex:
  DROP
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov ebx, ecx
  mov rsi, rdx
  mov edi, r8d
  mov qword [rsp + 32], 0
  mov ecx, IT_TEX
  lea edx, [rdi + 31]
  shr edx, 5
  lea edx, [rdx + rdi + 2]                        ; 2 + count + count / 32 (up)
  shl edx, 2
  mov r8d, ebx
  mov r9d, edi
  call put
  mov rdx, rax
  lea ecx, [rdi + 31]
  shr ecx, 5
  lea ecx, [rcx + rdi + 2]
  push rdi
  mov rdi, rdx
  rep movsd                                       ; (rsi = the words, rcx = how many)
  pop rdi
  mov rax, rdx
  call advance
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

; vt_post_present(u32 flags ecx): the draws pending, then the present with the display tables as
; they are now
vt_post_present:
  cmp dword [g_vk_none], 0
  je .go
  mov dword [g_vk_dirty], 0
  jmp vt_post_draw
.go:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, ecx
  call vt_post_draw
  mov dword [g_vk_dirty], 0
  mov qword [rsp + 32], 0
  mov ecx, IT_PRESENT
  mov edx, DISPLAY_WORDS * 4
  mov r8d, esi
  mov r9d, [g_swaps]                              ; (the poster runs raster.asm, which counts
  call put                                        ; them: the tables below go with this count)
  mov rdi, rax
  mov rsi, [vk_lut]                               ; (disp_master)
  mov ecx, DISPLAY_WORDS
  rep movsd
  mov rax, rdi
  sub rax, DISPLAY_WORDS * 4
  call advance
  mov ecx, [g_swaps]                              ; (the timeline's present asked for: the
  call pstat_present                              ; poster's list)
  add rsp, 40
  pop rdi
  pop rsi
  ret

; vt_post_show(): vk_show
vt_post_show:
  DROP
  sub rsp, 40
  mov qword [rsp + 32], 0
  mov ecx, IT_SHOW
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call put
  call advance
  add rsp, 40
  ret

; SYNC_POST type (a0 at [rsp + 48], a1 at [rsp + 56], a2 at [rsp + 32]): the draws pending, the
; item, its result in rax
%macro SYNC_POST 1
  call vt_post_draw
  mov ecx, %1
  xor edx, edx
  mov r8, [rsp + 48]
  mov r9, [rsp + 56]
  call put
  call advance
  call wait_sync
%endmacro

; u8 *vt_post_read(x0 ecx, y0 edx, x1 r8d, y1 r9d, source [rsp + 40])
vt_post_read:
  DROP
  mov eax, [rsp + 40]
  sub rsp, 72
  mov [rsp + 32], rax                             ; a2: the source
  mov eax, ecx
  shl rdx, 32
  or rax, rdx
  mov [rsp + 48], rax                             ; a0: x0 | y0 << 32
  mov eax, r8d
  shl r9, 32
  or rax, r9
  mov [rsp + 56], rax                             ; a1: x1 | y1 << 32
  SYNC_POST IT_READ
  add rsp, 72
  ret

; u32 vt_post_dump_bmp(char *path rcx), vt_post_dump_fb(char *path rcx)
vt_post_dump_bmp:
  DROP
  sub rsp, 72
  mov qword [rsp + 32], 0
  mov [rsp + 48], rcx
  mov qword [rsp + 56], 0
  SYNC_POST IT_DUMP_BMP
  add rsp, 72
  ret

; u32 *vt_post_read_tm(): texture memory as the GPU has it (vk_read_tm), waited for
vt_post_read_tm:
  DROP
  sub rsp, 72
  mov qword [rsp + 32], 0
  mov qword [rsp + 48], 0
  mov qword [rsp + 56], 0
  SYNC_POST IT_READ_TM
  add rsp, 72
  ret

; vt_post_tcopy(u32 *buf rcx, u32 runs edx): the texture copy, its header and runs copied (vk_tcopy)
vt_post_tcopy:
  DROP
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rsi, rcx
  mov ebx, edx
  mov qword [rsp + 32], 0
  mov ecx, IT_TCOPY
  lea edx, [rbx*2 + TC_HDR]
  shl edx, 2
  mov r8d, ebx
  xor r9d, r9d
  call put
  mov rdx, rax
  lea ecx, [rbx*2 + TC_HDR]
  mov rdi, rax
  rep movsd                                       ; (rsi = the header and runs)
  mov rax, rdx
  call advance
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret
vt_post_dump_fb:
  DROP
  sub rsp, 72
  mov qword [rsp + 32], 0
  mov [rsp + 48], rcx
  mov qword [rsp + 56], 0
  SYNC_POST IT_DUMP_FB
  add rsp, 72
  ret

; u8 *vt_post_fb_out(u32 which ecx); void vt_post_fb_in(u32 which ecx, u8 *src rdx)
vt_post_fb_out:
  DROP
  sub rsp, 72
  mov qword [rsp + 32], 0
  mov [rsp + 48], rcx
  mov qword [rsp + 56], 0
  SYNC_POST IT_FB_OUT
  add rsp, 72
  ret
vt_post_fb_in:
  DROP
  sub rsp, 72
  mov qword [rsp + 32], 0
  mov [rsp + 48], rcx
  mov [rsp + 56], rdx
  SYNC_POST IT_FB_IN
  add rsp, 72
  ret

; vt_post_format(u8 *info rcx): disp_format (which with --no-display runs where it is called)
vt_post_format:
  sub rsp, 72
  mov qword [rsp + 32], 0
  mov [rsp + 48], rcx
  mov qword [rsp + 56], 0
  SYNC_POST IT_FORMAT
  add rsp, 72
  ret

; ── the thread ──────────────────────────────────────────────────────────────────────────────────

; DWORD vt_main(void *): the items, in order
vt_main:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rbp, rcx                                    ; the pipe
  call GetCurrentThreadId
  mov [vt_tid], eax
.loop:
  mov rax, [r_head]
  cmp rax, [r_tail]
  jne .take
  mov esi, VT_SPIN                                ; nothing: spin, then sleep
.spin:
  pause
  mov rax, [r_head]
  cmp rax, [r_tail]
  jne .take
  dec esi
  jnz .spin
  mov dword [vt_sleep], 1
  mfence
  mov rax, [r_head]
  cmp rax, [r_tail]
  jne .awake
  mov rcx, [vt_event]
  mov edx, 100
  call WaitForSingleObject
.awake:
  mov dword [vt_sleep], 0
  jmp .loop
.take:
  and eax, VT_RING - 1
  mov rbx, [ring_ptr]                             ; the item
  add rbx, rax
  mov eax, [rbx]
  cmp eax, IT_WRAP
  je .done
  cmp eax, IT_DRAW
  je .draw
  cmp eax, IT_TEX
  je .tex
  cmp eax, IT_PRESENT
  je .present
  cmp eax, IT_READ
  je .read
  cmp eax, IT_DUMP_BMP
  je .bmp
  cmp eax, IT_DUMP_FB
  je .fb
  cmp eax, IT_FB_OUT
  je .fbout
  cmp eax, IT_FB_IN
  je .fbin
  cmp eax, IT_TCOPY
  je .tcopy
  cmp eax, IT_READ_TM
  je .readtm
  cmp eax, IT_SHOW
  je .show
  cmp eax, IT_FORMAT
  je .format
  jmp .quit                                       ; IT_STOP
.draw:
  mov rax, [rbx + 8]
  mov [vx_src], rax
  mov eax, [rbx + 16]
  mov [vx_n], eax
  call vk_draw                                    ; (vx_n = 0 after it)
  mov rax, [rbx + 24]
  lea rcx, [list_busy]
  mov dword [rcx + rax*4], 0                      ; (recorded: the list is free)
  jmp .done
.tex:
  mov ecx, [rbx + 8]
  lea rdx, [rbx + VT_HDR]
  mov r8d, [rbx + 16]
  call vk_tex
  jmp .done
.tcopy:
  lea rcx, [rbx + VT_HDR]
  mov edx, [rbx + 8]
  call vk_tcopy
  jmp .done
.readtm:
  call vk_read_tm
  jmp .result
.show:
  call vk_show
  jmp .done
.present:
  lea rax, [rbx + VT_HDR]
  mov [vx_disp], rax
  mov eax, [rbx + 16]
  mov [vx_swaps], eax
  mov ecx, [rbx + 8]
  call vk_present
  mov rax, [vk_lut]
  mov [vx_disp], rax
  jmp .done
.read:
  mov ecx, [rbx + 8]
  mov edx, [rbx + 12]
  mov r8d, [rbx + 16]
  mov r9d, [rbx + 20]
  mov eax, [rbx + 24]
  mov [rsp + 32], rax
  call vk_read_fb
  jmp .result
.bmp:
  mov rcx, [rbx + 8]
  call vk_dump_bmp
  jmp .result
.fb:
  mov rcx, [rbx + 8]
  call vk_dump_fb
  jmp .result
.fbout:
  mov ecx, [rbx + 8]
  call vk_fb_out
  jmp .result
.fbin:
  mov ecx, [rbx + 8]
  mov rdx, [rbx + 16]
  call vk_fb_in
  jmp .result
.format:
  mov rcx, [rbx + 8]
  call disp_format
.result:
  mov [sync_res], rax
  mov dword [sync_done], 1
.done:
  mov eax, [rbx + 4]                              ; past the item
  add [r_head], rax
  jmp .loop
.quit:
  mov eax, [rbx + 4]
  add [r_head], rax
  xor eax, eax
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 vt_start() -> eax = 1: Vulkan is this thread's from here (after screen_init, before anything
; else calls vk.asm)
vt_start:
  push rbx
  sub rsp, 48
  mov rax, [g_draw_cur]
  mov [lists], rax
  mov rax, [more_lists_ptr]
  mov ebx, 1
.list:
  lea rcx, [lists]
  mov [rcx + rbx*8], rax
  add rax, DRAW_MAX * draw_t_size
  inc ebx
  cmp ebx, VT_LISTS
  jb .list
  mov dword [cur_list], 0
  mov rax, [vk_lut]
  mov [vx_disp], rax
  xor ecx, ecx
  xor edx, edx                                    ; auto-reset
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [vt_event], rax
  mov dword [vt_tid], -1
  lea rcx, [vt_main]
  mov rdx, rbp                                    ; (its argument: the pipe)
  mov r8d, VT_STACK                               ; (its stack's reservation)
  call os_thread
  test rax, rax
  jz .fail
  mov [vt_thread], rax
.tid:                                             ; its id first, then the switch
  cmp dword [vt_tid], -1
  jne .on
  pause
  jmp .tid
.on:
  mov dword [g_vt_on], 1
  LOG "vkthread: Vulkan on a thread of its own", NL
  mov eax, 1
  jmp .out
.fail:
  LOG "vkthread: the thread couldn't be made; Vulkan stays on the callers' thread", NL
  xor eax, eax
.out:
  add rsp, 48
  pop rbx
  ret

; vt_stop(): the items posted run, the thread ends; Vulkan is the caller's again (before the end
; of the run's own dumps and vk_finish)
vt_stop:
  cmp dword [g_vt_on], 0
  je .ret
  cmp dword [g_vk_none], 0                        ; (--no-display: there is none)
  jne .ret
  sub rsp, 56
  call vt_post_draw
  mov qword [rsp + 32], 0
  mov ecx, IT_STOP
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call put
  call advance
  mov rcx, [vt_thread]
  mov edx, -1
  call WaitForSingleObject
  mov rcx, [vt_thread]
  call CloseHandle
  mov dword [g_vt_on], 0
  mov rax, [lists]                                ; (back to raster.asm's own list)
  mov [g_draw_cur], rax
  mov rax, [vk_lut]
  mov [vx_disp], rax
  add rsp, 56
.ret:
  ret

PIPE_STATE_FITS PS_VKTHREAD
