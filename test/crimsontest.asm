;
; crimsontest.asm - the Crimson's CPU board and graphics board (sys/ip17.asm, sys/mpg.asm) without the
; emulator, as a DLL: what those modules need of the others, and a player of the CPU's stores, for
; test/crimsontest.py (build.ps1 -Test)
;
;  void play(node_t *rcx, act_t *rdx, u64 n r8): n things that the CPU does, as the R4000 core does them to
;  a board: a store that goes to the board at once, or one of a block's, which goes into the CPU's queue if
;  it has one whose window the store is in (r4k/r4k.inc 12 "Posted stores"); a word read; an exception; the
;  end of a run.  What comes to the graphics pipe (pipe_fifo, pipe_fifo_n, pipe_take and pipe_give) is
;  noted in g_log, {u32 offset, u32 word} each, and so is a word read: {LOG_READ, the word}.
;
;  void engines(ges_t *rcx, u64 n rdx): the other way: n things that pipe 0's GEs and the kernel do.  The
;  GEs' stores go into sys/mpg.asm's queue and from there into g_ram, and an interrupt says that a message is
;  at KCOMM in it.  The kernel reads the message, spoils it as IRIX does, and clears; what it read is noted in
;  g_log, KCOMM_WORDS words each.  It takes the interrupt when the stream says so (GES_TAKE), or after each
;  store (g_kernel.quick); and with the pipe's thread (g_pipe_threaded), whenever that lets the pipe's lock
;  go, as often as g_kernel.takes and .looks say.
;
;  void ip17_irixfix_board(node_t *rcx, u32 pipe edx): sys/irixfix.asm's own, for the fixes of IRIX 6.2's kernel.
;  What it says that it has written (r4k_written) is noted in g_written.
;
%include "sys.inc"
%include "r4k.inc"
%include "pipe.inc"
default rel
bits 64

; NEEDS kind, name, ...: names that the modules take from others
%macro NEEDS 2-*
  %rep %0 - 1
    %rotate 1
    global %1
%1:
  %endrep
%endmacro

struc act_t
  .kind:  resd 1                                  ; below
  .be:    resd 1                                  ; a store's byte enables
  .pa:    resq 1
  .data:  resq 1
endstruc
ACT_STORE    equ 0                                ; a word's store, by the interpreter
ACT_WORD     equ 1                                ; a block's, of a word
ACT_DOUBLE   equ 2                                ; ... of a doubleword
ACT_READ     equ 3                                ; a word read
ACT_EXC      equ 4                                ; an exception
ACT_END      equ 5                                ; the end of a run

struc ges_t
  .kind:  resd 1                                  ; below
  .reg:   resd 1                                  ; a store's register
  .val:   resd 1                                  ; and value, one more each time,
  .n:     resd 1                                  ; so many times
endstruc
GES_STORE    equ 0                                ; the GEs' stores
GES_TAKE     equ 1                                ; the kernel takes the interrupt, if there is one
GES_LOOK     equ 2                                ; the run loop's look (mpg_service)
KCOMM        equ 0x2000                           ; where the messages go
KCOMM_WORDS  equ 8

LOG_READ     equ 0xffffffff
LOG_MAX      equ 1 << 20

global play, g_log, g_log_n, g_bad, crimson_at, g_pipes, g_npipes, g_ps, g_ram, g_ram_size, g_family
global g_kfix_off, g_written, r4k_written
global engines, g_kernel
extern ip17_node_bus_read, ip17_node_bus_write, ip17_after
extern mpg_gef_store, mpg_gef_clear, mpg_service

; the state of a pipe that sys/mpg.asm takes from other modules (gfx/pipe.inc)
global g_gef_word, g_pipe_threaded, g_rd_kind, g_cap_on, od_line, od_page, pf_cyc, g_pipe_no, g_vof_hz, g_recfg, g_retraces, g_pps
global g_vof_w, g_vof_h, g_vof_fx, g_vof_fy
PIPE_STATE pipes
g_gef_word:  resq 1
g_pipe_threaded: resd 1
g_rd_kind:   resd 1
g_cap_on:    resd 1
od_line:     resd 1
od_page:     resd 1
pf_cyc:      resd 1
g_pipe_no:   resd 1
g_vof_hz:    resd 1
g_vof_w:     resd 1
g_vof_h:     resd 1
g_vof_fx:    resd 1
g_vof_fy:    resd 1
g_retraces:  resd 1
PIPE_STATE_END
PIPE_STATE host
g_recfg:     resb 0x100
PIPE_STATE_END
PIPE_STATE pstat
g_pps:       resb 0x800
PIPE_STATE_END

section .rdata
align 4
crimson_at: dd r4k_t_size, r4k_t.bus_ctx, r4k_t.post_n, r4k_t.post_max, r4k_t.post_fn, r4k_t.post_pa, node_t_size
            dd node_t.cpu, pipe_t_size, act_t_size, r4k_t.post_data + 8 * (R4K_POST_MAX + 8)
            dd PIPE_OFS(g_pipe_threaded), r4k_t.pc

section .data
align 16
NEEDS data, g_node, g_prom, g_prom_mask, g_trace, g_quit, g_board, g_dev_host, g_dev_now, g_fx_ctx, g_mt
NEEDS data, g_io_lat, g_fcg, g_pipe_msgs, g_pipe_mpg, g_cpu_hz
  dq 0, 0
global g_watch, r3k_be_mask, g_idle_active, g_ps_rd_ptr, g_ps_wr_ptr
g_idle_active: dd 0, 0                           ; (written: not one of those)
g_watch:    dd -1
g_family:   dd 0                                  ; (not the IP17's: the board itself has no fix looked for)
g_ram:      dq 0
g_ram_size: dq 0
g_kfix_off: dd 0                                  ; -x
g_written:  dd 0, 0, 0                            ; r4k_written's calls: how many, the last one's pa and bytes
g_npipes:   dd 2
g_pipes:    dq 0, 0, 0, 0
g_ps_rd_ptr: dq ps_room
g_ps_wr_ptr: dq ps_room
align 64
r3k_be_mask:
  dd 0x00000000, 0x000000ff, 0x0000ff00, 0x0000ffff, 0x00ff0000, 0x00ff00ff, 0x00ffff00, 0x00ffffff
  dd 0xff000000, 0xff0000ff, 0xff00ff00, 0xff00ffff, 0xffff0000, 0xffff00ff, 0xffffff00, 0xffffffff
g_log_n:    dd 0                                  ; how many are in g_log
g_bad:      dd 0                                  ; 1: the log full; 2: pipe_take's and pipe_give's rules broken;
                                                  ; 4: the pipe's lock taken twice or let go twice; 8: an
                                                  ; interrupt while the last one's message was unread; 16: a
                                                  ; store of the GEs' not taken
taken:      dd -1                                 ; pipe_take's n, until pipe_give
held:       dd 0                                  ; 1: the pipe's lock is held
intr:       dd 0                                  ; the interrupts that the kernel has not taken
turn:       dd 0                                  ; 1: the CPU side is at work
gef:        dd 0                                  ; 1: in engines, where the interrupts are messages'
g_kernel:                                         ; the kernel:
.quick:     dd 0                                  ; 1: it takes an interrupt at once
.rand:      dd 1                                  ; the random numbers' state
.takes:     dd 0                                  ; the chances in 256 that it takes the interrupt when the
.looks:     dd 0                                  ; pipe's thread lets the lock go, and that the run loop looks

section .bss
alignb 64
g_log:      resq LOG_MAX + PIPE_TAKE
NEEDS data, g_ps, g_ps_msg, ps_room
            resb 0x20000

section .text
NEEDS code, r4k_set_pins, r4k_count_src, raster_word
NEEDS code, pit_init, pit_read, pit_write, pit_tick, pit_t0_ack, pit_ack0, pit_ack1
NEEDS code, duart_init, duart_read, duart_write, duart_tick, sbcc_init, sbcc_read, sbcc_write
NEEDS code, io_read, io_write, io_vme_read, io_vme_write, io_berr
NEEDS code, log_str, log_hex32, log_hex8, log_dec, log_char, log_nl, log_hex64, log_flush, node_log_access
NEEDS code, node_bus_error
NEEDS code, pipe_init, pipe_reset, gfx_vc, gfx_mpg_vc, gfx_vc_read
NEEDS code, raster_snap_pixel, pipe_sync, irixcur_load
NEEDS code, irixcur_reset, cap_vc, cap_mpg_vc, l2_dma, l2_written, fcg_retrace, fcg_gef_int
NEEDS code, fcg_overrun, fcg_odma, fcg_pk_config, fcg_pk_pixel, pipe_path, pstat_retrace
NEEDS code, vof_fits, vof_set, vof_make, vof_room, disp_format, hx_sized
  ret

r4k_written:                                      ; (ctx rcx, pa edx, bytes r8d)
  inc dword [g_written]
  mov [g_written + 4], edx
  mov [g_written + 8], r8d
  ret

; the pipe's side
global pipe_fifo, pipe_fifo_n, pipe_take, pipe_give
pipe_fifo:
  mov eax, [g_log_n]
  cmp eax, LOG_MAX
  jae bad_full
  lea r8, [g_log]
  mov [r8 + rax*8], ecx
  mov [r8 + rax*8 + 4], edx
  inc dword [g_log_n]
  ret
bad_full:
  or dword [g_bad], 1
  ret
pipe_fifo_n:
  mov r9, rcx
  mov r10d, edx
.one:
  mov ecx, [r9]
  mov edx, [r9 + 4]
  call pipe_fifo
  add r9, 8
  dec r10d
  jnz .one
  ret
pipe_take:
  cmp dword [taken], -1
  jne .bad
  lea eax, [rcx - 1]
  cmp eax, PIPE_TAKE
  jae .bad
  mov [taken], ecx
  mov eax, [g_log_n]
  cmp eax, LOG_MAX
  ja .bad
  lea rdx, [g_log]
  lea rax, [rdx + rax*8]
  ; (what the caller may change besides rax: spoilt)
  mov ecx, 0x5a5a5a5a
  mov edx, ecx
  mov r8d, ecx
  mov r9d, ecx
  mov r10d, ecx
  mov r11d, ecx
  ret
.bad:
  or dword [g_bad], 2
  lea rax, [g_log]
  ret
pipe_give:
  cmp [taken], ecx
  jl .bad
  mov dword [taken], -1
  add [g_log_n], ecx
  ret
.bad:
  or dword [g_bad], 2
  ret

; the pipe's lock, and the CPU side's turn when the pipe's thread lets it go
global pipe_lock, pipe_trylock, pipe_unlock, SwitchToThread, sbcc_send
pipe_lock:
  cmp dword [g_pipe_threaded], 0
  je .ret
  cmp dword [held], 0
  je .take
  or dword [g_bad], 4
.take:
  mov dword [held], 1
.ret:
  ret
pipe_trylock:
  mov eax, 1
  cmp dword [g_pipe_threaded], 0
  je .ret
  sub eax, [held]
  mov dword [held], 1
.ret:
  ret
pipe_unlock:
  cmp dword [g_pipe_threaded], 0
  je .ret
  cmp dword [held], 1
  je .free
  or dword [g_bad], 4
.free:
  mov dword [held], 0
  jmp SwitchToThread
.ret:
  ret
SwitchToThread:
  cmp dword [turn], 0
  jne .ret                                        ; (the CPU side itself let it go)
  push rbx
  sub rsp, 32
  mov dword [turn], 1
  mov eax, [g_kernel.rand]
  mov ecx, eax
  shl ecx, 13
  xor eax, ecx
  mov ecx, eax
  shr ecx, 17
  xor eax, ecx
  mov ecx, eax
  shl ecx, 5
  xor eax, ecx
  mov [g_kernel.rand], eax
  mov ebx, eax
  movzx eax, bl
  cmp eax, [g_kernel.takes]
  jae .no_take
  call kernel_takes
.no_take:
  movzx eax, bh
  cmp eax, [g_kernel.looks]
  jae .no_look
  call mpg_service
.no_look:
  mov dword [turn], 0
  add rsp, 32
  pop rbx
.ret:
  ret

; the message's interrupt, and the kernel's taking it
sbcc_send:
  cmp dword [gef], 0
  je .ret
  cmp dword [intr], 0
  je .one
  or dword [g_bad], 8
.one:
  mov dword [intr], 1
.ret:
  ret
kernel_takes:
  cmp dword [intr], 0
  je .ret
  mov dword [intr], 0
  mov r8, [g_ram]
  add r8, KCOMM
  lea r9, [g_log]
  xor r10d, r10d
.word:
  mov eax, [g_log_n]
  cmp eax, LOG_MAX
  jae bad_full
  mov rdx, [r8 + r10*4]
  mov [r9 + rax*8], rdx
  inc dword [g_log_n]
  add r10d, 2
  cmp r10d, KCOMM_WORDS
  jb .word
  mov dword [r8], 0xbabefeed
  jmp mpg_gef_clear
.ret:
  ret

engines:
  push rbx
  push rsi
  push rdi
  push rbp
  sub rsp, 40
  mov rsi, rcx
  mov rdi, rdx
  mov rbp, [g_pipes]
  mov dword [held], 0
  mov dword [intr], 0
  mov dword [turn], 0
  mov dword [gef], 1
  call pipe_lock                                  ; (the pipe's thread, in a batch)
.act:
  mov eax, [rsi + ges_t.kind]
  cmp eax, GES_STORE
  jne .cpu
  xor ebx, ebx
.store:
  mov ecx, [rsi + ges_t.reg]
  mov edx, [rsi + ges_t.val]
  add edx, ebx
  xor r8d, r8d
  xor r9d, r9d
  call mpg_gef_store
  test eax, eax
  jnz .taken
  or dword [g_bad], 16
.taken:
  cmp dword [g_kernel.quick], 0
  je .stored
  call kernel_takes
  call mpg_service
.stored:
  inc ebx
  cmp ebx, [rsi + ges_t.n]
  jb .store
  jmp .next
.cpu:
  mov dword [turn], 1
  call pipe_unlock
  cmp dword [rsi + ges_t.kind], GES_TAKE
  jne .look
  call kernel_takes
  jmp .back
.look:
  call mpg_service
.back:
  call pipe_lock
  mov dword [turn], 0
.next:
  add rsi, ges_t_size
  dec rdi
  jnz .act
  mov dword [gef], 0
  add rsp, 40
  pop rbp
  pop rdi
  pop rsi
  pop rbx
  ret

play:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov rbx, rcx
  mov rsi, rdx
  mov rdi, r8
  mov r12, [rcx + node_t.cpu]
  test rdi, rdi
  jz .out
.act:
  mov eax, [rsi + act_t.kind]
  cmp eax, ACT_WORD
  jb .store
  je .word
  cmp eax, ACT_READ
  jb .double
  je .read
  cmp eax, ACT_END
  jb .exc
  mov rcx, r12
  call ip17_after
  jmp .next
.exc:
  cmp dword [r12 + r4k_t.post_n], 0
  je .next
  jmp .post
.word:
  cmp qword [r12 + r4k_t.post_fn], 0
  je .store
  mov rax, [rsi + act_t.pa]
  sub rax, [r12 + r4k_t.post_pa]
  cmp rax, R4K_POST_SPAN
  jae .store
  mov edx, [r12 + r4k_t.post_n]
  mov [r12 + rdx*8 + r4k_t.post_data], eax
  mov eax, [rsi + act_t.data]
  mov [r12 + rdx*8 + r4k_t.post_data + 4], eax
  inc edx
  jmp .posted
.double:
  cmp qword [r12 + r4k_t.post_fn], 0
  je .two
  mov rax, [rsi + act_t.pa]
  sub rax, [r12 + r4k_t.post_pa]
  cmp rax, R4K_POST_SPAN
  jae .two
  mov edx, [r12 + r4k_t.post_n]
  mov [r12 + rdx*8 + r4k_t.post_data], eax
  add eax, 4
  mov [r12 + rdx*8 + r4k_t.post_data + 8], eax
  mov eax, [rsi + act_t.data + 4]
  mov [r12 + rdx*8 + r4k_t.post_data + 4], eax
  mov eax, [rsi + act_t.data]
  mov [r12 + rdx*8 + r4k_t.post_data + 12], eax
  add edx, 2
.posted:
  mov [r12 + r4k_t.post_n], edx
  cmp edx, [r12 + r4k_t.post_max]
  jb .next
.post:
  mov rcx, [r12 + r4k_t.bus_ctx]
  call [r12 + r4k_t.post_fn]
  jmp .next
.two:                                             ; (kj_bus_write2)
  mov rcx, rbx
  mov rdx, [rsi + act_t.pa]
  mov r8d, [rsi + act_t.data + 4]
  mov r9d, 15
  mov [rsp + 32], rdi
  call ip17_node_bus_write
  mov rcx, rbx
  mov rdx, [rsi + act_t.pa]
  add rdx, 4
  mov r8d, [rsi + act_t.data]
  mov r9d, 15
  mov [rsp + 32], rdi
  call ip17_node_bus_write
  jmp .next
.store:
  mov rcx, rbx
  mov rdx, [rsi + act_t.pa]
  mov r8d, [rsi + act_t.data]
  mov r9d, [rsi + act_t.be]
  mov [rsp + 32], rdi                             ; (its cycle)
  call ip17_node_bus_write
  jmp .next
.read:
  mov rcx, rbx
  mov rdx, [rsi + act_t.pa]
  mov r8d, 1
  lea r9, [rsp + 40]
  call ip17_node_bus_read
  mov ecx, LOG_READ
  mov edx, [rsp + 40]
  call pipe_fifo
.next:
  add rsi, act_t_size
  dec rdi
  jnz .act
.out:
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
