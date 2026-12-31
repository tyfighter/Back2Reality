;
; s1scsi.asm - the IO4 board's SCSI: the S1 chip with two WD33C95A controllers
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The S1 is an IO4's adapter 4 (sys/io4.asm): it gives the CPUs the controllers' registers and
;  moves their data to and from memory.  Each WD33C95A runs a program of 128 words, its "writable
;  control store", that carries a whole SCSI command from the selection to the bus free; the IO4
;  PROM and IRIX load one each, and find out how a command ended from the address it stopped at.
;  So the controller here is an interpreter of that program, against a model of a target on the
;  bus; the targets' commands are sys/scsidev.asm's.
;
;  Sources (docs/ip19.md "SCSI"): IRIX's s1chip.h and wd95a.h, IRIX 6.5.5; the data sheet
;  of the WD61C96A, whose SCSI half is the WD33C96A ("DS" below, with its page); the IO4 PROM.
;
;  The window (64 KiB):
;      0x0000 + ch * 0x800     controller ch: register r (even, 0x00-0x7e) at r * 8 + 4, a byte
;      0x2000 + ch * 0x800     its DMA: +0 start into memory, +8 start out of memory (the value: the
;                              offset in the first page), +0x10, +0x18 the page list's address,
;                              +0x20 flush, +0x28 reset
;      0x4000 - 0x431f         the bus timing programs of its SCSI side, 7 bits a step and 4 a branch:
;                              kept, not looked at; 0x4400 - 0x4fff its CPU side's: not kept
;      0x6000                  STATUS_CMD: 22:20 the controllers' interrupts, 19:17 DMA active,
;                              5:1 command bits (bits 3:1 the controllers out of reset)
;      0x7000, 8, 0x10, 0x18   the interrupt vectors: channel 0, 1, 2, errors
;  Channel 2 has no controller: its registers read 0.
;
;  The DMA's list: big-endian words, each the physical address of a 4 KiB page >> 8.  The S1 has no
;  length: the controller's transfer counter ends it.  Data moves at once, when the program gets to
;  the transfer; what takes time is the command: CMD_DELAY cycles from the start of the program, and
;  BYTE_CYCLES a byte, of CPU 0's clock (as the WD33C93's here: sys/wd33c93.asm); with the CPUs on
;  threads (docs/ip19.md "Threads"), of that or the devices' clock, whichever goes faster (s1_now).
;
;  A controller's program counter runs while .run is RUN_GO, from .at on; it ends in
;      a STOP instruction                      ISR bit 0
;      the target leaving the bus              UEI bit 2 (UDISC): a command's normal end
;      a phase the instruction doesn't want    UEI bit 6 (UPHAS): a data phase shorter than asked for
;      nobody answering a selection            STOPU bit 1 (SCSIT)
;  and waits (RUN_COUNT) in a transfer whose counter has run out but was not loaded as the last
;  part.  Reselection, and being a target itself, don't happen here: the targets don't disconnect.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global s1_read, s1_write, s1_reset, s1_tick, s1_pending, s1_paused
extern ip19_int, ip19_dma_in, ip19_dma_out
extern sdev_type, sdev_exec, sdev_out_done, sdev_reset, g_sx
extern g_mt, g_dev_now, mt_work

S1_ADAP         equ 4                             ; its adapter number on the IO4
CHANNELS        equ 2
CMD_DELAY       equ 4000                          ; a program's start to its first instruction: 40 us
                                                  ; at 100 MHz (a Decision: nothing measures it)
SEL_DELAY       equ 25000                         ; nobody answers: 250 us (the real time-outs are 49
                                                  ; and 252 ms)
BYTE_CYCLES     equ 4
S1_PROG         equ 0x320                         ; bytes of the bus timing programs' registers

RUN_HALT        equ 0
RUN_GO          equ 1
RUN_COUNT       equ 2
RUN_NOBODY      equ 3                             ; selecting a target that isn't there

; the registers, by their number / 2: the normal page, then the set-up page
N_CTL           equ 0
N_ISR           equ 2
N_STOPU         equ 3
N_UEI           equ 4
N_ISRM          equ 5
N_STOPUM        equ 6
N_UEIM          equ 7
N_SQINT         equ 9
N_SQADR         equ 10
N_DESTID        equ 13
N_SRCID         equ 14
N_FLAG          equ 15
N_TCL           equ 16
N_TCM           equ 17
N_TCH           equ 18
N_SR            equ 20
N_FIFOS         equ 21
N_DPR           equ 32
S_CDBSIZ1       equ 6
S_CDBSIZ2       equ 7
S_IDFLAG0       equ 8
S_CSADR         equ 17
S_CSPRT0        equ 18
S_CSPRT3        equ 21
S_CMPIX         equ 31
S_CMPVAL        equ 32
S_CMPMASK       equ 33
S_CVER          equ 36
CVER            equ 0x20                          ; a single-ended bus; revision 0 (revision 1 turns
                                                  ; the kernel's workarounds on)
; ISR's bits of its own; UEI's and STOPU's
ISR_SREJ        equ 0x40
ISR_VBUSYI      equ 0x20
ISR_BUSYI       equ 0x10
ISR_INTWCS      equ 0x02
ISR_STOPWCS     equ 0x01
UEI_RSTINT      equ 0x80
UEI_UPHAS       equ 0x40
UEI_UDISC       equ 0x04
STPU_SCSIT      equ 0x02
STPU_ABORTI     equ 0x01

; the bus's phases, as the program's words have them
PH_DATAO        equ 0
PH_DATAI        equ 1
PH_CMD          equ 2
PH_STAT         equ 3
PH_MSGO         equ 6
PH_MSGI         equ 7
PH_FREE         equ 8

struc ch_t
  .n:       resb 64                               ; the normal page's registers
  .s:       resb 64                               ; the set-up page's
  .wcs:     resd 128                              ; the program
  .cmpval:  resb 8                                ; the compare pairs
  .cmpmask: resb 8
  .ctl:     resd 1                                ; CTL's bits that stay: 0 (the page), 5 (bus reset)
  .isr:     resd 1                                ; ISR's own bits (6, 5, 4, 1, 0)
  .pc:      resd 1
  .run:     resd 1
  .int:     resd 1                                ; 1: interrupting
  .tc:      resd 1                                ; the transfer counter, and the count behind it
  .tcl:     resd 1                                ; 1: loaded as the last part
  .busy:    resd 1
  .tc2:     resd 1
  .tcl2:    resd 1
  .vbusy:   resd 1
  .tclast:  resd 1                                ; the condition "tc_last"
  .at:      resq 1                                ; the time (s1_now) at which .run goes on
  ; the bus, and the target on it
  .conn:    resd 1                                ; 1: connected to .target
  .target:  resd 1
  .phase:   resd 1                                ; PH_*
  .next:    resd 1                                ; the phase after the message in or out
  .atn:     resd 1
  .ack:     resd 1                                ; 1: ACK is held after a message byte in
  .mon:     resd 1                                ; the message out so far
  .min:     resd 1                                ; the message in, and how much of it has gone
  .mip:     resd 1
  .cdbn:    resd 1
  .lun:     resd 1
  .status:  resd 1
  .dir:     resd 1                                ; the data phase (sx_t's): 1 in, 2 out
  .left:    resd 1
  .total:   resd 1
            resd 1
  .ptr:     resq 1
  .mo:      resb 16
  .mi:      resb 8
  .cdb:     resb 16
  ; the S1's DMA channel
  .list:    resq 1                                ; the page list's physical address
  .off:     resd 1                                ; the offset in its first page, and the bytes moved
  .pos:     resd 1
  .dma:     resd 1                                ; 1: active
            resd 1
endstruc

section .bss
alignb 64
chs:         resb ch_t_size * CHANNELS
s1_cmd:      resd 1                               ; STATUS_CMD's command bits (5:1)
s1_vec:      resd 4
s1_prog:     resb S1_PROG / 8
alignb 8
s1_clk:      resq 1                               ; the controllers' time (s1_now), and where the
s1_cpu:      resq 1                               ; clocks it follows were: CPU 0's, the devices'
s1_dev:      resq 1

section .rdata

section .text

; rax = s1_now(): the controllers' time, in cycles: CPU 0's.  With the CPUs on threads CPU 0's stand
; while Windows runs something else in its thread's place, some milliseconds each time when the
; guest keeps more CPUs busy than the host has processors, and a command takes several steps: so then
; the time goes on as fast as the faster of CPU 0's cycles and the devices' clock (2026-12-18; a
; disk read with 24 CPUs busy on 16 of the host's: EVIDENCE).  Keeps every register but rax.
s1_now:
  push rcx
  push rdx
  mov rax, [g_node]
  mov rax, [rax + node_t.cpu]
  mov rcx, [rax + r3k_t.now]
  mov rax, rcx
  sub rax, [s1_cpu]
  mov [s1_cpu], rcx
  mov rcx, [g_dev_now]
  mov rdx, rcx
  sub rdx, [s1_dev]
  mov [s1_dev], rcx
  cmp dword [g_mt], 0
  je .add
  cmp rax, rdx
  cmovl rax, rdx
.add:
  add rax, [s1_clk]
  mov [s1_clk], rax
  pop rdx
  pop rcx
  ret

; void s1_reset()
s1_reset:
  push rdi
  lea rdi, [chs]
  xor eax, eax
  mov ecx, ch_t_size * CHANNELS
  rep stosb
  mov [s1_cmd], eax
  lea rdi, [s1_vec]
  mov ecx, 4
  rep stosd
  lea rdi, [s1_prog]
  mov ecx, S1_PROG / 8
  rep stosb
  pop rdi
  ret

; u32 s1_pending(): non-zero while a controller's program is running (dev_wait doesn't nap then)
s1_pending:
  xor eax, eax
  lea rcx, [chs]
  mov edx, CHANNELS
.ch:
  mov r8d, [rcx + ch_t.run]
  cmp r8d, RUN_COUNT                              ; (waiting for the CPU: the interrupt is there)
  je .next
  or eax, r8d
.next:
  add rcx, ch_t_size
  dec edx
  jnz .ch
  ret

; u32 s1_paused(u32 ctl ecx, u32 id edx): 1: a data phase with that target is under way (its medium
; must stay mapped: host/media.asm)
s1_paused:
  xor eax, eax
  cmp ecx, CHANNELS
  jae .ret
  imul ecx, ecx, ch_t_size
  lea r8, [chs]
  add r8, rcx
  cmp dword [r8 + ch_t.conn], 0
  je .ret
  cmp edx, [r8 + ch_t.target]
  jne .ret
  cmp dword [r8 + ch_t.left], 0
  setne al
.ret:
  ret

; void s1_tick()
s1_tick:
  push rbx
  push rsi
  sub rsp, 40
  xor esi, esi
  lea rbx, [chs]
.ch:
  cmp dword [rbx + ch_t.run], RUN_HALT
  je .next
  call wd_poll
.next:
  add rbx, ch_t_size
  inc esi
  cmp esi, CHANNELS
  jb .ch
  BACK 40, rbx, rsi

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The S1
; ════════════════════════════════════════════════════════════════════════════════════════════════

; u32 s1_read(u32 offset ecx)
s1_read:
  push rbx
  push rsi
  sub rsp, 40
  mov eax, ecx
  shr eax, 12
  cmp eax, 2
  jb .wd
  cmp eax, 6
  je .status
  cmp eax, 7
  je .vec
  cmp eax, 4
  je .prog
.zero:
  xor eax, eax
  jmp .out
.wd:                                              ; a controller's register
  mov esi, ecx
  shr esi, 11
  cmp esi, CHANNELS
  jae .zero
  imul ebx, esi, ch_t_size
  lea rax, [chs]
  add rbx, rax
  shr ecx, 4
  and ecx, 63
  call wd_read
  jmp .out
.prog:
  and ecx, 0xfff
  cmp ecx, S1_PROG
  jae .zero
  shr ecx, 3
  lea rax, [s1_prog]
  movzx eax, byte [rax + rcx]
  jmp .out
.vec:
  shr ecx, 3
  and ecx, 511
  cmp ecx, 3
  ja .zero                                        ; (the errors: none)
  lea rax, [s1_vec]
  mov eax, [rax + rcx*4]
  jmp .out
.status:
  mov eax, [s1_cmd]
  lea rbx, [chs]
  xor ecx, ecx
.ch:
  cmp dword [rbx + ch_t.int], 0
  je .noint
  lea edx, [rcx + 20]
  bts eax, edx
.noint:
  cmp dword [rbx + ch_t.dma], 0
  je .nodma
  lea edx, [rcx + 17]
  bts eax, edx
.nodma:
  add rbx, ch_t_size
  inc ecx
  cmp ecx, CHANNELS
  jb .ch
.out:
  BACK 40, rbx, rsi

; void s1_write(u32 offset ecx, u64 value rdx)
s1_write:
  push rbx
  push rsi
  sub rsp, 40
  mov eax, ecx
  shr eax, 12
  cmp eax, 2
  jb .wd
  cmp eax, 4
  jb .dma
  je .prog
  cmp eax, 6
  je .status
  cmp eax, 7
  jne .out
  shr ecx, 3                                      ; the vectors
  and ecx, 511
  cmp ecx, 3
  ja .out
  movzx edx, dx
  lea rax, [s1_vec]
  mov [rax + rcx*4], edx
  jmp .out
.prog:                                            ; 16 steps from 0x4000 and 0x4200, two branches
  and ecx, 0xfff                                  ; from 0x4100 and 0x4300
  cmp ecx, S1_PROG
  jae .out
  mov eax, 0x7f
  mov esi, 0x0f
  test ecx, 0x100
  cmovnz eax, esi
  and edx, eax
  shr ecx, 3
  lea rax, [s1_prog]
  mov [rax + rcx], dl
  jmp .out
.wd:
  mov esi, ecx
  shr esi, 11
  cmp esi, CHANNELS
  jae .out
  imul ebx, esi, ch_t_size
  lea rax, [chs]
  add rbx, rax
  shr ecx, 4
  and ecx, 63
  movzx edx, dl
  call wd_write
  jmp .out
.dma:
  mov esi, ecx
  sub esi, 0x2000
  shr esi, 11
  cmp esi, CHANNELS
  jae .out
  imul ebx, esi, ch_t_size
  lea rax, [chs]
  add rbx, rax
  shr ecx, 3
  movzx ecx, cl
  cmp ecx, 1
  jbe .start
  cmp ecx, 2
  je .listlo
  cmp ecx, 3
  je .listhi
  cmp ecx, 5
  ja .out
  and dword [rbx + ch_t.dma], 0                   ; flush, reset
  jmp .out
.start:
  and edx, 0xfff
  mov [rbx + ch_t.off], edx
  and dword [rbx + ch_t.pos], 0
  mov dword [rbx + ch_t.dma], 1
  jmp .out
.listlo:
  mov [rbx + ch_t.list], edx
  jmp .out
.listhi:
  movzx edx, dl
  mov [rbx + ch_t.list + 4], edx
  jmp .out
.status:                                          ; bits 5:1 to what bit 0 says (the errors in
  mov eax, edx                                    ; 15:6: none to clear)
  and eax, 0x3e
  test edx, 1
  jz .clear
  or [s1_cmd], eax
  jmp .out
.clear:
  not eax
  mov ecx, [s1_cmd]
  and ecx, eax
  mov [s1_cmd], ecx
  ; the controllers in reset: the registers as after a power-up, not their program
  xor esi, esi
  lea rbx, [chs]
.rst:
  lea ecx, [rsi + 1]
  bt edx, ecx
  jnc .nrst
  mov [rsp + 32], edx
  call wd_reset
  mov edx, [rsp + 32]
.nrst:
  add rbx, ch_t_size
  inc esi
  cmp esi, CHANNELS
  jb .rst
.out:
  BACK 40, rbx, rsi

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A controller.  Throughout: rbx = its ch_t, esi = its number
; ════════════════════════════════════════════════════════════════════════════════════════════════

wd_reset:
  push rdi
  xor eax, eax
  lea rdi, [rbx + ch_t.n]
  mov ecx, 128
  rep stosb
  mov [rbx + ch_t.ctl], eax
  mov [rbx + ch_t.isr], eax
  mov [rbx + ch_t.pc], eax
  mov [rbx + ch_t.run], eax
  mov [rbx + ch_t.int], eax
  mov [rbx + ch_t.busy], eax
  mov [rbx + ch_t.vbusy], eax
  mov [rbx + ch_t.tc], eax
  mov [rbx + ch_t.tclast], eax
  mov [rbx + ch_t.conn], eax
  mov [rbx + ch_t.left], eax
  mov [rbx + ch_t.dma], eax
  pop rdi
  ret

; eax = ISR as it reads: its own bits, UEI's and STOPU's, INT0.  Clobbers edx.
wd_isr:
  mov eax, [rbx + ch_t.isr]
  mov dl, [rbx + ch_t.n + N_UEI]
  test dl, [rbx + ch_t.n + N_UEIM]
  jz .nouei
  or eax, 8
.nouei:
  mov dl, [rbx + ch_t.n + N_STOPU]
  test dl, [rbx + ch_t.n + N_STOPUM]
  jz .nostop
  or eax, 4
.nostop:
  movzx edx, byte [rbx + ch_t.n + N_ISRM]
  and edx, 0x7f
  test eax, edx
  jz .noint
  or eax, 0x80
.noint:
  ret

; wd_int(): the interrupt line, and the S1's message for it when it comes on
wd_int:
  call wd_isr
  shr eax, 7
  cmp eax, [rbx + ch_t.int]
  je .ret
  mov [rbx + ch_t.int], eax
  test eax, eax
  jz .ret
  lea rax, [s1_vec]
  mov ecx, [rax + rsi*4]
  test ecx, ecx                                   ; (no vector yet: the PROM polls)
  jz .ret
  jmp ip19_int
.ret:
  ret

; u32 wd_read(ecx = register / 2)
wd_read:
  push rcx
  sub rsp, 32
  cmp dword [rbx + ch_t.run], RUN_HALT
  je .idle
  call wd_poll
.idle:
  add rsp, 32
  pop rcx
  test ecx, ecx
  jz .ctl
  test dword [rbx + ch_t.ctl], 1
  jnz .setup
  cmp ecx, N_ISR
  je wd_isr
  cmp ecx, N_SQADR
  je .sqadr
  cmp ecx, N_TCL
  je .tcl
  cmp ecx, N_TCM
  je .tcm
  cmp ecx, N_TCH
  je .tch
  cmp ecx, N_SR
  je .sr
  cmp ecx, N_FIFOS
  je .zero
  movzx eax, byte [rbx + ch_t.n + rcx]
  ret
.ctl:
  mov eax, [rbx + ch_t.ctl]
  ret
.sqadr:
  mov eax, [rbx + ch_t.pc]
  ret
.tcl:
  movzx eax, byte [rbx + ch_t.tc]
  ret
.tcm:
  movzx eax, byte [rbx + ch_t.tc + 1]
  ret
.tch:
  movzx eax, byte [rbx + ch_t.tc + 2]
  ret
.sr:                                              ; connected, very busy, busy
  mov eax, [rbx + ch_t.conn]
  add eax, eax
  or eax, [rbx + ch_t.vbusy]
  add eax, eax
  or eax, [rbx + ch_t.busy]
  ret
.setup:
  cmp ecx, S_CVER
  je .cver
  cmp ecx, S_CSPRT0
  jb .s
  cmp ecx, S_CSPRT3
  jbe .csprt
.s:
  movzx eax, byte [rbx + ch_t.s + rcx]
  ret
.cver:
  mov eax, CVER
  ret
.csprt:                                           ; a byte of the program's word at CSADR
  movzx edx, byte [rbx + ch_t.s + S_CSADR]
  and edx, 127
  lea rax, [rbx + rdx*4 + ch_t.wcs - S_CSPRT0]
  movzx eax, byte [rax + rcx]
  cmp ecx, S_CSPRT3
  jne .ret
  inc edx
  mov [rbx + ch_t.s + S_CSADR], dl
.ret:
  ret
.zero:
  xor eax, eax
  ret

; void wd_write(ecx = register / 2, edx = value)
wd_write:
  test ecx, ecx
  jz .ctl
  test dword [rbx + ch_t.ctl], 1
  jnz .setup
  cmp ecx, N_ISR
  je .isr
  cmp ecx, N_STOPU
  je .clr
  cmp ecx, N_UEI
  je .clr
  cmp ecx, N_SQADR
  je .sqadr
  cmp ecx, N_TCL
  je .tcl
  cmp ecx, N_TCM
  je .tcm
  cmp ecx, N_SR
  je .ret
  cmp ecx, N_SRCID
  je .ret
  mov [rbx + ch_t.n + rcx], dl
  cmp ecx, N_ISRM
  jb .ret
  cmp ecx, N_UEIM
  jbe wd_int
.ret:
  ret
.clr:                                             ; ones clear
  not edx
  and [rbx + ch_t.n + rcx], dl
  jmp wd_int
.isr:
  not edx
  and [rbx + ch_t.isr], edx
  jmp wd_int
.tcl:                                             ; the counter's pipeline: the low byte clears the
  mov byte [rbx + ch_t.n + N_TCM], 0              ; two above it, the middle one the high
.tcm:
  mov byte [rbx + ch_t.n + N_TCH], 0
  mov [rbx + ch_t.n + rcx], dl
  ret
.sqadr:                                           ; start the program there (DS p. 85)
  cmp dword [rbx + ch_t.run], RUN_HALT
  jne .srej
  mov r8d, edx
  call wd_isr
  test eax, 0x7f
  jnz .srej
  and r8d, 127
  mov [rbx + ch_t.pc], r8d
  mov dword [rbx + ch_t.run], RUN_GO
  call s1_now
  add rax, CMD_DELAY
  mov [rbx + ch_t.at], rax
  jmp mt_work                                     ; (with the CPUs on threads its steps are the
.srej:                                            ; system thread's passes)
  or dword [rbx + ch_t.isr], ISR_SREJ
  jmp wd_int
.setup:
  cmp ecx, S_CSPRT0
  jb .s
  cmp ecx, S_CSPRT3
  jbe .csprt
  cmp ecx, S_CMPVAL
  je .cmpval
  cmp ecx, S_CMPMASK
  je .cmpmask
  cmp ecx, S_CVER
  je .ret
.s:
  mov [rbx + ch_t.s + rcx], dl
  ret
.csprt:
  mov [rbx + ch_t.s + rcx], dl
  cmp ecx, S_CSPRT3
  jne .ret
  mov eax, [rbx + ch_t.s + S_CSPRT0]              ; the fourth byte: the word is whole
  movzx ecx, byte [rbx + ch_t.s + S_CSADR]
  and ecx, 127
  mov [rbx + rcx*4 + ch_t.wcs], eax
  inc ecx
  mov [rbx + ch_t.s + S_CSADR], cl
  ret
.cmpval:
  movzx eax, byte [rbx + ch_t.s + S_CMPIX]
  and eax, 7
  mov [rbx + ch_t.cmpval + rax], dl
  ret
.cmpmask:
  movzx eax, byte [rbx + ch_t.s + S_CMPIX]
  and eax, 7
  mov [rbx + ch_t.cmpmask + rax], dl
  ret
.ctl:
  mov eax, edx
  and eax, 0x21
  mov r8d, [rbx + ch_t.ctl]
  mov [rbx + ch_t.ctl], eax
  test edx, 0x20                                  ; RSTO: the bus's reset line
  jz .norst
  test r8d, 0x20
  jnz .norst
  push rdx
  sub rsp, 32
  mov dword [rbx + ch_t.run], RUN_HALT
  and dword [rbx + ch_t.conn], 0
  and dword [rbx + ch_t.left], 0
  mov ecx, esi
  call sdev_reset
  or byte [rbx + ch_t.n + N_UEI], UEI_RSTINT
  call wd_int
  add rsp, 32
  pop rdx
.norst:
  test edx, 6                                     ; ABORT, KILL
  jz .noabort
  mov dword [rbx + ch_t.run], RUN_HALT
  or byte [rbx + ch_t.n + N_STOPU], STPU_ABORTI
  test edx, 4
  jz .aborted
  and dword [rbx + ch_t.busy], 0
  and dword [rbx + ch_t.vbusy], 0
.aborted:
  push rdx
  sub rsp, 32
  call wd_int
  add rsp, 32
  pop rdx
.noabort:
  mov eax, edx
  and eax, 0x18
  jz .ret
  cmp eax, 0x18                                   ; LDTC and LDTCL: the counter emptied
  jne .load
  xor eax, eax
  mov [rbx + ch_t.tc], eax
  mov [rbx + ch_t.busy], eax
  mov [rbx + ch_t.vbusy], eax
  ret
.load:
  xor r8d, r8d                                    ; the pipeline into the counter, or behind it
  cmp eax, 0x10
  sete r8b                                        ; (the last part)
  movzx eax, byte [rbx + ch_t.n + N_TCH]
  shl eax, 8
  mov al, [rbx + ch_t.n + N_TCM]
  shl eax, 8
  mov al, [rbx + ch_t.n + N_TCL]
  cmp dword [rbx + ch_t.busy], 0
  jne .second
  mov [rbx + ch_t.tc], eax
  mov [rbx + ch_t.tcl], r8d
  mov dword [rbx + ch_t.busy], 1
  cmp dword [rbx + ch_t.run], RUN_COUNT           ; what the program waits for
  jne .ret
  mov dword [rbx + ch_t.run], RUN_GO
  call s1_now
  mov [rbx + ch_t.at], rax
  jmp mt_work
.second:
  mov [rbx + ch_t.tc2], eax
  mov [rbx + ch_t.tcl2], r8d
  mov dword [rbx + ch_t.vbusy], 1
  ret

; ── the program ─────────────────────────────────────────────────────────────────────────────────

; wd_poll(): go on with it if its time has come.  Keeps rbx, rsi
wd_poll:
  call s1_now
  cmp rax, [rbx + ch_t.at]
  jb .ret
  cmp dword [rbx + ch_t.run], RUN_GO
  je wd_run
  cmp dword [rbx + ch_t.run], RUN_NOBODY
  jne .ret
  mov dword [rbx + ch_t.run], RUN_HALT            ; the selection's time-out
  or byte [rbx + ch_t.n + N_STOPU], STPU_SCSIT
  jmp wd_int
.ret:
  ret

; wd_run(): instructions until one stops, waits, or takes time
;   r12d = the word, r13d = its phase field, edi = the DPR register, r14d = bytes
wd_run:
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
.step:
  mov eax, [rbx + ch_t.pc]
  mov r12d, [rbx + rax*4 + ch_t.wcs]
  mov r13d, r12d
  shr r13d, 10
  and r13d, 15
  mov edi, r12d
  shr edi, 1
  and edi, 31
  mov ecx, r12d
  shr ecx, 14
  and ecx, 31                                     ; the condition
  cmp ecx, 0x13
  je .cond                                        ; a comparison with the word's own byte: no transfer
  cmp ecx, 0x10
  je .phtest
  cmp r13d, 8
  jb .transfer
  cmp r13d, 12
  je .transfer                                    ; (MAINTAIN: the phase there is)
  cmp r13d, 9
  je .select
  cmp r13d, 10
  je .select
  cmp r13d, 13
  je .aatn
  cmp r13d, 14
  je .datn
  cmp r13d, 15
  je .nack
  jmp .cond                                       ; (FREE, RESEL: a target's)
.aatn:
  mov dword [rbx + ch_t.atn], 1
  jmp .nack
.datn:
  and dword [rbx + ch_t.atn], 0
.nack:
  call bus_ack
  jmp .cond

.select:                                          ; SEL, SELA: the target in DESTID
  mov ecx, esi
  movzx edx, byte [rbx + ch_t.n + N_DESTID]
  and edx, 15
  cmp edx, 8
  jae .nobody
  mov [rbx + ch_t.target], edx
  call sdev_type
  test eax, eax
  jz .nobody
  xor eax, eax
  mov [rbx + ch_t.ack], eax
  mov [rbx + ch_t.mon], eax
  mov [rbx + ch_t.cdbn], eax
  mov [rbx + ch_t.left], eax
  mov [rbx + ch_t.lun], eax
  mov dword [rbx + ch_t.conn], 1
  mov dword [rbx + ch_t.next], PH_CMD
  cmp r13d, 10
  sete al
  mov [rbx + ch_t.atn], eax
  mov ecx, PH_CMD
  mov edx, PH_MSGO
  test eax, eax
  cmovnz ecx, edx
  mov [rbx + ch_t.phase], ecx
  jmp .cond
.nobody:
  mov dword [rbx + ch_t.run], RUN_NOBODY
  call s1_now
  add rax, SEL_DELAY
  mov [rbx + ch_t.at], rax
  jmp .out

.phtest:                                          ; the target's next phase, or the bus free
  call bus_ack
  cmp dword [rbx + ch_t.conn], 0
  je .udisc
  xor eax, eax
  cmp r13d, [rbx + ch_t.phase]
  sete al
  jmp .decide

.transfer:
  test r12d, 1
  jz .fifo
  mov r14d, r12d                                  ; CNT bytes from or to the DPRs
  shr r14d, 6
  and r14d, 15
  jz .cond
  cmp r14d, 15
  jne .bytes
  movzx ecx, byte [rbx + ch_t.n + N_DPR + rdi]    ; 15: as many as the CDB has
  call cdb_len
  mov r14d, eax
.bytes:
  call .want                                      ; (jumps out when the phase isn't the one)
  and edi, 31
  mov eax, [rbx + ch_t.phase]
  cmp eax, PH_STAT
  je .in
  cmp eax, PH_MSGI
  je .in
  cmp eax, PH_DATAI
  je .in
  movzx ecx, byte [rbx + ch_t.n + N_DPR + rdi]
  call target_gets
  jmp .byte1
.in:
  call target_gives
  mov [rbx + ch_t.n + N_DPR + rdi], al
.byte1:
  inc edi
  dec r14d
  jnz .bytes
  mov edi, r12d
  shr edi, 1
  and edi, 31
  jmp .cond

.fifo:                                            ; through the DMA, as many as the counter says
  and dword [rbx + ch_t.tclast], 0
  call .want
  cmp dword [rbx + ch_t.busy], 0
  jne .count
  mov dword [rbx + ch_t.run], RUN_COUNT
  jmp .out
.count:
  mov r14d, [rbx + ch_t.tc]
  cmp r14d, [rbx + ch_t.left]
  jbe .n
  mov r14d, [rbx + ch_t.left]
.n:
  test r14d, r14d
  jz .moved
  mov ecx, r14d
  call dma_move
  mov eax, r14d
  add [rbx + ch_t.ptr], rax
  sub [rbx + ch_t.left], r14d
  sub [rbx + ch_t.tc], r14d
  cmp dword [rbx + ch_t.left], 0
  jne .moved
  call data_done                                  ; the target's data phase is over
.moved:
  cmp dword [rbx + ch_t.tc], 0
  jne .time                                       ; (the target has another phase: seen next time)
  mov eax, [rbx + ch_t.tcl]
  cmp dword [rbx + ch_t.vbusy], 0
  je .idle
  mov ecx, [rbx + ch_t.tc2]                       ; the count behind it
  mov [rbx + ch_t.tc], ecx
  mov ecx, [rbx + ch_t.tcl2]
  mov [rbx + ch_t.tcl], ecx
  and dword [rbx + ch_t.vbusy], 0
  or dword [rbx + ch_t.isr], ISR_VBUSYI
  jmp .emptied
.idle:
  and dword [rbx + ch_t.busy], 0
  or dword [rbx + ch_t.isr], ISR_BUSYI
.emptied:
  test eax, eax
  jz .time
  mov dword [rbx + ch_t.tclast], 1                ; the last part: the instruction is done
  mov ecx, r12d
  shr ecx, 14
  and ecx, 31
  call condition
  call .act
  cmp dword [rbx + ch_t.run], RUN_HALT
  je .int
.time:                                            ; on with it when the bytes have had their time
  call s1_now
  imul ecx, r14d, BYTE_CYCLES
  add rax, rcx
  mov [rbx + ch_t.at], rax
  jmp .int

; .want(): the ACK of a message byte let go, and the phase the instruction wants on the bus; else
; on to the condition (ENATN) or stopped
.want:
  call bus_ack
  cmp dword [rbx + ch_t.conn], 0
  je .want_free
  cmp r13d, 12                                    ; MAINTAIN
  je .want_ok
  cmp r13d, [rbx + ch_t.phase]
  jne .want_not
.want_fifo:                                       ; the FIFO moves data only
  ret
.want_ok:
  test r12d, 1
  jnz .want_fifo
  cmp dword [rbx + ch_t.phase], PH_DATAI
  jbe .want_fifo
.want_not:
  add rsp, 8
  test r12d, 1 << 26
  jnz .cond
  or byte [rbx + ch_t.n + N_UEI], UEI_UPHAS
  jmp .halt
.want_free:
  add rsp, 8
.udisc:
  or byte [rbx + ch_t.n + N_UEI], UEI_UDISC
  jmp .halt

.cond:
  mov ecx, r12d
  shr ecx, 14
  and ecx, 31
  call condition
.decide:                                          ; eax = the condition
  call .act
  cmp dword [rbx + ch_t.run], RUN_HALT
  jne .step
  jmp .int

; .act(eax = the condition): NOT, INT, then stop, jump or go on
.act:
  test r12d, 1 << 27
  jz .true
  xor eax, 1
.true:
  test r12d, 1 << 29
  jz .noint
  or dword [rbx + ch_t.isr], ISR_INTWCS
  mov ecx, [rbx + ch_t.pc]
  mov [rbx + ch_t.n + N_SQINT], cl
.noint:
  test eax, eax
  jz .on
  test r12d, 1 << 28
  jnz .stop
  mov eax, r12d
  shr eax, 19
  and eax, 127
  mov [rbx + ch_t.pc], eax
  ret
.on:
  mov eax, [rbx + ch_t.pc]
  inc eax
  and eax, 127
  mov [rbx + ch_t.pc], eax
  ret
.stop:
  or dword [rbx + ch_t.isr], ISR_STOPWCS
  mov dword [rbx + ch_t.run], RUN_HALT
  ret

.halt:
  mov dword [rbx + ch_t.run], RUN_HALT
.int:
  call wd_int
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  ret

; eax = condition(ecx = CTL): 1 or 0.  (edi = the DPR register, r12d = the word)
condition:
  cmp ecx, 8
  jb .flag
  cmp ecx, 16
  jb .mask
  cmp ecx, 0x16
  je .always
  cmp ecx, 0x13
  je .imm
  cmp ecx, 0x14
  je .tclast
  cmp ecx, 0x11
  je .atn
  cmp ecx, 0x12
  je .idflag
  cmp ecx, 0x15
  je .tczero
  xor eax, eax
  ret
.always:
  mov eax, 1
  ret
.flag:
  movzx eax, byte [rbx + ch_t.n + N_FLAG]
  shr eax, cl
  and eax, 1
  ret
.mask:
  and ecx, 7
  movzx eax, byte [rbx + ch_t.n + N_DPR + rdi]
  xor al, [rbx + ch_t.cmpval + rcx]
  test al, [rbx + ch_t.cmpmask + rcx]
  setz al
  movzx eax, al
  ret
.imm:
  mov ecx, r12d
  shr ecx, 6
  movzx eax, byte [rbx + ch_t.n + N_DPR + rdi]
  cmp al, cl
  sete al
  movzx eax, al
  ret
.tclast:
  mov eax, [rbx + ch_t.tclast]
  ret
.atn:
  mov eax, [rbx + ch_t.atn]
  ret
.idflag:
  mov ecx, [rbx + ch_t.target]
  movzx eax, word [rbx + ch_t.s + S_IDFLAG0]
  shr eax, cl
  and eax, 1
  ret
.tczero:
  xor eax, eax
  cmp dword [rbx + ch_t.busy], 0
  sete al
  ret

; eax = cdb_len(ecx = opcode): the CDB's length, by its group: 6, 10, 10, (CDBSIZ1), (CDBSIZ1), 12,
; (CDBSIZ2), (CDBSIZ2).  Clobbers ecx, edx.
cdb_len:
  shr ecx, 5
  and ecx, 7
  lea rax, [cdb_lens]
  movzx eax, byte [rax + rcx]
  test eax, eax
  jnz .ret
  movzx eax, byte [rbx + ch_t.s + S_CDBSIZ1]      ; the lengths less one: the lower group's in bits
  movzx edx, byte [rbx + ch_t.s + S_CDBSIZ2]      ; 3:0, the higher one's in 7:4
  cmp ecx, 6
  cmovae eax, edx
  cmp ecx, 4
  je .high
  cmp ecx, 7
  jne .low
.high:
  shr eax, 4
.low:
  and eax, 15
  inc eax
.ret:
  ret
section .rdata
cdb_lens:    db 6, 10, 10, 0, 0, 12, 0, 0
section .text

; ── the target ──────────────────────────────────────────────────────────────────────────────────

; bus_ack(): the ACK held after a message byte is let go.  After the message's last byte the target
; goes on: to a message out when ATN is on, else to its next phase, or off the bus
bus_ack:
  cmp dword [rbx + ch_t.ack], 0
  je .ret
  and dword [rbx + ch_t.ack], 0
  mov eax, [rbx + ch_t.mip]
  cmp eax, [rbx + ch_t.min]
  jb .ret
  mov eax, [rbx + ch_t.next]
  cmp eax, PH_FREE
  je .free
  cmp dword [rbx + ch_t.atn], 0
  je .phase
  mov dword [rbx + ch_t.mon], 0
  mov eax, PH_MSGO
.phase:
  mov [rbx + ch_t.phase], eax
.ret:
  ret
.free:
  mov dword [rbx + ch_t.conn], 0
  mov dword [rbx + ch_t.atn], 0
  ret

; target_gives() → al = the byte it sends in its phase (status, message in, data in)
target_gives:
  mov eax, [rbx + ch_t.phase]
  cmp eax, PH_MSGI
  je .msg
  cmp eax, PH_STAT
  je .status
  mov rcx, [rbx + ch_t.ptr]                       ; (data)
  movzx eax, byte [rcx]
  inc qword [rbx + ch_t.ptr]
  dec dword [rbx + ch_t.left]
  jnz .ret
  push rax
  call data_done
  pop rax
.ret:
  ret
.status:                                          ; then COMMAND COMPLETE, then off the bus
  mov dword [rbx + ch_t.phase], PH_MSGI
  mov dword [rbx + ch_t.next], PH_FREE
  mov byte [rbx + ch_t.mi], 0
  mov dword [rbx + ch_t.min], 1
  mov dword [rbx + ch_t.mip], 0
  mov eax, [rbx + ch_t.status]
  ret
.msg:
  mov ecx, [rbx + ch_t.mip]
  inc dword [rbx + ch_t.mip]
  mov dword [rbx + ch_t.ack], 1
  and ecx, 7
  movzx eax, byte [rbx + ch_t.mi + rcx]
  ret

; target_gets(ecx = byte): a byte sent to it (message out, command, data out)
target_gets:
  mov eax, [rbx + ch_t.phase]
  cmp eax, PH_MSGO
  je .msg
  cmp eax, PH_CMD
  je .cmd
  cmp dword [rbx + ch_t.left], 0                  ; (data)
  je .ret
  mov rax, [rbx + ch_t.ptr]
  mov [rax], cl
  inc qword [rbx + ch_t.ptr]
  dec dword [rbx + ch_t.left]
  jz data_done
.ret:
  ret
.msg:
  mov eax, [rbx + ch_t.mon]
  cmp eax, 16
  jae .full
  mov [rbx + ch_t.mo + rax], cl
  inc dword [rbx + ch_t.mon]
.full:
  cmp dword [rbx + ch_t.atn], 0                   ; ATN still on: more to come
  jne .ret
  jmp message_out
.cmd:
  mov eax, [rbx + ch_t.cdbn]
  and eax, 15
  mov [rbx + ch_t.cdb + rax], cl
  inc dword [rbx + ch_t.cdbn]
  movzx ecx, byte [rbx + ch_t.cdb]
  call cdb_len
  cmp [rbx + ch_t.cdbn], eax
  jb .ret
  ; (falls into command)

; command(): the CDB is whole: scsidev.asm's work, then the data phase or the status
command:
  sub rsp, 40
  mov ecx, esi
  mov edx, [rbx + ch_t.target]
  mov r8d, [rbx + ch_t.lun]
  lea r9, [rbx + ch_t.cdb]
  call sdev_exec
  mov eax, [g_sx + 0]
  mov [rbx + ch_t.status], eax
  mov eax, [g_sx + 4]
  mov [rbx + ch_t.dir], eax
  xor ecx, ecx
  test eax, eax
  cmovnz ecx, [g_sx + 8]
  mov [rbx + ch_t.left], ecx
  mov [rbx + ch_t.total], ecx
  mov rdx, [g_sx + 16]
  mov [rbx + ch_t.ptr], rdx
  test dword [g_trace], TRACE_SCSI
  jz .notrace
  call trace
.notrace:
  mov eax, PH_STAT
  cmp dword [rbx + ch_t.left], 0
  je .phase
  mov eax, PH_DATAI
  cmp dword [rbx + ch_t.dir], 1
  je .phase
  mov eax, PH_DATAO
.phase:
  mov [rbx + ch_t.phase], eax
  add rsp, 40
  ret

; data_done(): the last byte of the data phase has gone: the status is next
data_done:
  sub rsp, 40
  cmp dword [rbx + ch_t.phase], PH_DATAO
  jne .phase
  mov ecx, esi
  mov edx, [rbx + ch_t.target]
  mov r8d, [rbx + ch_t.total]
  call sdev_out_done
.phase:
  mov dword [rbx + ch_t.phase], PH_STAT
  add rsp, 40
  ret

; message_out(): the message out is whole: what the target makes of it, then its next phase, or an
; answer first.  IDENTIFY has the LUN; a synchronous transfer request is agreed to as it is, a wide
; one answered with 8 bits; ABORT and BUS DEVICE RESET free the bus
message_out:
  xor ecx, ecx                                    ; the byte
  xor r9d, r9d                                    ; the answer's length
.next:
  cmp ecx, [rbx + ch_t.mon]
  jae .end
  movzx eax, byte [rbx + ch_t.mo + rcx]
  inc ecx
  test eax, 0x80
  jz .noid
  and eax, 7
  mov [rbx + ch_t.lun], eax
  jmp .next
.noid:
  cmp eax, 1
  je .ext
  mov edx, eax
  and edx, 0xf0
  cmp edx, 0x20                                   ; a queue tag: its number follows
  jne .one
  inc ecx
  jmp .next
.one:
  cmp eax, 0x06
  je .free
  cmp eax, 0x0c
  je .free
  cmp eax, 0x0d
  je .free
  jmp .next                                       ; (NO OPERATION, MESSAGE REJECT, ...)
.ext:
  cmp ecx, 13                                     ; (cut off)
  jae .end
  movzx edx, byte [rbx + ch_t.mo + rcx]           ; its length, its code
  movzx eax, byte [rbx + ch_t.mo + rcx + 1]
  cmp eax, 1
  je .sdtr
  cmp eax, 3
  je .wdtr
  mov byte [rbx + ch_t.mi], 7                     ; MESSAGE REJECT
  mov r9d, 1
  jmp .skip
.sdtr:
  mov dword [rbx + ch_t.mi], 0x00010301
  mov ax, [rbx + ch_t.mo + rcx + 2]               ; the period, the offset
  mov [rbx + ch_t.mi + 3], ax
  mov r9d, 5
  jmp .skip
.wdtr:
  mov dword [rbx + ch_t.mi], 0x00030201
  mov r9d, 4
.skip:
  lea ecx, [rcx + rdx + 1]
  jmp .next
.free:
  mov dword [rbx + ch_t.conn], 0
  mov dword [rbx + ch_t.left], 0
  ret
.end:
  and dword [rbx + ch_t.mon], 0
  mov eax, [rbx + ch_t.next]
  test r9d, r9d
  jz .phase
  mov [rbx + ch_t.min], r9d
  mov dword [rbx + ch_t.mip], 0
  mov eax, PH_MSGI
.phase:
  mov [rbx + ch_t.phase], eax
  ret

; ── the data ────────────────────────────────────────────────────────────────────────────────────

; dma_move(ecx = bytes): between the target's data (.ptr) and memory, by the channel's page list
dma_move:
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 32
  mov r12d, ecx                                   ; bytes left
  mov r13, [rbx + ch_t.ptr]
  cmp dword [rbx + ch_t.dma], 0                   ; (no DMA set up: the bytes go nowhere)
  je .out
.page:
  mov eax, [rbx + ch_t.off]
  add eax, [rbx + ch_t.pos]
  mov edi, eax
  and edi, 0xfff                                  ; the offset in the page
  shr eax, 12
  mov rcx, [rbx + ch_t.list]
  lea rcx, [rcx + rax*4]                          ; its entry
  mov r14d, 0x1000
  sub r14d, edi                                   ; bytes to the page's end
  cmp r14d, r12d
  jbe .n
  mov r14d, r12d
.n:
  cmp rcx, [g_ram_size]
  jae .skip
  mov rdx, [g_ram]
  mov ecx, [rdx + rcx]
  shl rcx, 8
  add rcx, rdi                                    ; the physical address
  mov rdx, r13
  mov r8d, r14d
  mov r9d, S1_ADAP
  cmp dword [rbx + ch_t.dir], 1
  jne .outof
  call ip19_dma_in
  jmp .skip
.outof:
  call ip19_dma_out
.skip:
  mov eax, r14d
  add r13, rax
  add [rbx + ch_t.pos], r14d
  sub r12d, r14d
  jnz .page
.out:
  add rsp, 32
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; trace(): -S: "scsiN: target T lun L cdb XX ... phase LEN status SS"
trace:
  push rdi
  sub rsp, 32
  LOG "scsi", DEC esi, ": target ", DEC dword [rbx + ch_t.target], " lun ", \
      DEC dword [rbx + ch_t.lun], " cdb"
  xor edi, edi
.byte:
  movzx ecx, byte [rbx + ch_t.cdb + rdi]
  LOG " ", HEX8 ecx
  inc edi
  cmp edi, [rbx + ch_t.cdbn]
  jb .byte
  LOG " phase ", HEX32 dword [rbx + ch_t.total], " status ", HEX8 byte [rbx + ch_t.status], NL
  add rsp, 32
  pop rdi
  ret
