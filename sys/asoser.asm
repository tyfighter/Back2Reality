;
; asoser.asm - the serial half of the Audio/Serial Option (sys/aso.asm): six ports, and the program that
; runs them
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The board's ports are run by two Motorola 68302s of its own, with 128 KiB of memory.  IRIX loads
;  their program (/usr/bin/aso/prom.img: /etc/init.d/asoser) and lets them go; from then on the board
;  and the driver only pass each other blocks of 16 bytes, eight of them each way every millisecond,
;  through the HPC3's two SCSI channels.  B2R has no 68302: this module does what that program does,
;  as far as the driver can see it (docs/aso.md "The serial half" has the program's side of it, from
;  its code).  Its memory is there to be written and read back, as the loader does.
;
;  Channel 0 (0x10000) takes the board's blocks into memory, channel 1 (0x12000) the driver's out of
;  it.  The driver gives channel 0 as many blocks as it wants before an interrupt (asoser_int_lim: 500
;  a second), and looks for channel 1 to have run out when that comes.
;
;  A block: byte 1 the port (bits 3:0) and the length of its data (7:4), byte 2 flags, byte 3 what it
;  is, bytes 4-15 the data.
;      from the driver    1 characters to send       2 termio's iflag, cflag and control characters
;                         4 a break, or: when the ones before are gone      5 stop and go
;                         6 throw away what waits    7 open    8 close    9 the rate and the rest
;                         0x21 the driver has no more room for characters (1), or has again (0)
;                         0 nothing (what a flush makes of characters that wait)
;                         byte 2 bit 7: answer when it is done
;      to the driver      1 characters received, with the lines in byte 2
;                         0x80 a text for the console
;                         0x81 the port's state: the lines in byte 2; byte 4: send me no more for now;
;                         byte 5: the answer to a block that asked for one
;
;  The control register at 0x59800 holds the 68302s in reset (7: IRIX may load the memory) and lets
;  them go (8).
;
;  Where a port leads is the host's side: host/serial.asm (a COM port of the computer's, a named pipe),
;  a plug that sends everything back, or nothing.  --aso-port.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "aso.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%define ARRAYS onyx                               ; (its arrays': mem.inc)

default rel
bits 64

global asoser_reset, asoser_read, asoser_write, asoser_ctl_read, asoser_ctl_write, asoser_tick
global asoser_due, asoser_pend, asoser_plug, aso_sram_ptr
extern ip19_dma_in, ip19_dma_out
extern ser_read, ser_room, ser_put, ser_kick, ser_set, ser_lines, ser_state ; (host/serial.asm)

NPORT           equ 6
MS              equ 47619                         ; a millisecond of the bus clock (21 ns)
LATE            equ 100 * MS                      ; further behind than this: go on from now
BLK             equ 16                            ; a block's bytes, how many a millisecond
BLKS            equ 8
QMAX            equ 256                           ; blocks a port holds to send (the board has 255 in
STOP_PORT       equ 42                            ; all): above these it asks for no more, until it is
STOP_ALL        equ 191                           ; at the others or below
GO_PORT         equ 34
GO_ALL          equ 181
CHIP            equ 8                             ; the first blocks a port holds are its chip's already
                                                  ; (its transmit descriptors): no flush gets them back
RMAX            equ 4096                          ; characters received that wait
RCHUNK          equ 20                            ;   taken from the host at most, a millisecond
STATE_MS        equ 20                            ; the ports' states go out as often as this
BREAK_MS        equ 250
CPLD_REVS       equ 0x0101                        ; the two logic chips' revisions (a GUESS)
PROGRAM         equ 0x100                         ; the loaded program's mark, and where it says how far
STATUS          equ 0x140                         ;   it is

; the SCSI channels' control register (hpc3.h)
SC_INT          equ 0x01                          ; read: an interrupt waits (reading takes it)
SC_ACT          equ 0x10                          ; it runs
SC_MASK         equ 0x20                          ; written: leave that bit alone
SC_RESET        equ 0x40

; a port's lines
L_RTS           equ 0x80
L_CTS           equ 0x40
L_BRK           equ 0x20                          ; in a block's flags: a break; to the host: send one
L_ERR           equ 0x10                          ; in a block's flags: a character came wrong
L_EOF           equ 0x08                          ;   the end of a message (eoff)
L_DTR           equ 0x04
L_CD            equ 0x01

; termio's bits (sys/termio.h)
I_ISTRIP        equ 0x0020
I_IXON          equ 0x0400
I_IXANY         equ 0x0800
I_IXOFF         equ 0x1000
C_CSIZE         equ 0x0030
C_CSTOPB        equ 0x0040
C_PARENB        equ 0x0100
C_HUPCL         equ 0x0400
C_CLOCAL        equ 0x0800
C_RTSCTS        equ 0x200000                      ; CNEW_RTSCTS

struc prt_t
  .no:      resd 1                                ; its number
  .open:    resd 1
  .plug:    resd 1                                ; where it leads: 0 nowhere, 1 back, 2 the host's
  .iflag:   resd 1
  .cflag:   resd 1
  .baud:    resd 1
  .rate:    resd 1                                ; characters a millisecond, 16.16
  .txcr:    resd 1                                ; how much has been sent of the next one, or of more;
                                                  ;   the same of what comes in, 16.16
  .rxcr:    resd 1
  .eofto:   resd 1                                ; quiet milliseconds that end a message
  .vstop:   resb 1
  .vstart:  resb 1
  .vlnext:  resb 1
  .cline:   resb 1
  .eoff:    resb 1                                ; what ends a message: 2 the characters eofd, 4 a pause
  .eofn:    resb 1
  .eofd:    resb 3
  .last:    resb 3                                ; the last three characters, the newest first
  .out:     resd 1                                ; its lines: L_RTS, L_DTR, L_BRK, and as the host has
  .told:    resd 1                                ;   them
  .in:      resd 1                                ; the other side's: L_CTS, L_CD
  .xoff:    resd 1                                ; it may not send: a VSTOP came, or TCXONC
  .lnext:   resd 1                                ; a VLNEXT came: the next one is no VSTOP
  .full:    resd 1                                ; the driver has no room, or wants the other side quiet
  .held:    resd 1                                ; the other side was told to be quiet
  .stop:    resd 1                                ; the driver was told to send no more
  .state:   resd 1                                ; 1: its state is to go out
  .acks:    resd 1                                ; answers to go out
  .brk:     resd 1                                ; milliseconds left of a break
  .qh:      resd 1                                ; the blocks to send: the first, how many, how much of
  .qn:      resd 1                                ;   the first has gone
  .qoff:    resd 1
  .rh:      resd 1                                ; the characters received: the first, how many, the
  .rn:      resd 1                                ;   milliseconds since the last
  .quiet:   resd 1
  alignb 16
  .q:       resb BLK * QMAX
  .r:       resw RMAX                             ; each with its flags in the upper half
endstruc

section .bss
alignb 64
aso_sram_ptr: array 0x20000                       ; the 68302s' memory, host-native words
prt_ptr:     array prt_t_size * NPORT
sch:         resb ach_t_size * 2                  ; the two channels
schreg:      resd 6 * 2                           ; their other registers, only kept: 0x1000 the count,
                                                  ; 0x1008 on
out8:        resb BLK * BLKS                      ; a millisecond's blocks, bytes as in memory
in8:         resb BLK * BLKS
outn:        resd 1
ctl:         resd 1                               ; 0x59800
running:     resd 1                               ; the program runs
ticks:       resd 1                               ; its milliseconds
say:         resq 1                               ; what it has to say, how much of it
sayn:        resd 1
asoser_pend: resd 1                               ; the channels' interrupts, a bit each
next:        resq 1                               ; the bus clock of its next millisecond
asoser_plug: resd NPORT                           ; --aso-port: prt_t.plug's values

section .rdata
s_running:   db "running"
S_RUNNING    equ $ - s_running

section .text

; void asoser_reset(): the 68302s stopped, the channels off, the ports closed
asoser_reset:
  push rdi
  sub rsp, 32
  xor eax, eax
  lea rdi, [sch]
  mov ecx, (out8 - sch) / 4
  rep stosd
  mov dword [ctl], 7
  mov [running], eax
  mov [asoser_pend], eax
  call ports_reset
  add rsp, 32
  pop rdi
  ret

; ports_reset(): the ports as the program finds them: 9600 baud, 8 bits
ports_reset:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, [prt_ptr]
  xor esi, esi
.port:
  mov rdi, rbx
  xor eax, eax
  mov ecx, prt_t.q / 4
  rep stosd
  mov [rbx + prt_t.no], esi
  lea rax, [asoser_plug]
  mov eax, [rax + rsi*4]
  mov [rbx + prt_t.plug], eax
  mov dword [rbx + prt_t.baud], 9600
  mov dword [rbx + prt_t.cflag], C_CSIZE
  or dword [rbx + prt_t.told], -1
  mov dword [rbx + prt_t.eofto], 1
  call port_rate
  call port_lines
  add rbx, prt_t_size
  inc esi
  cmp esi, NPORT
  jb .port
  and dword [sayn], 0
  BACK 32, rbx, rsi, rdi

; ── the control register ────────────────────────────────────────────────────────────────────────

; u32 asoser_ctl_read(u32 offset ecx): 0x59800 on
asoser_ctl_read:
  and ecx, 0x3fc
  cmp ecx, 4
  je .revs
  mov eax, [ctl]
  ret
.revs:
  mov eax, CPLD_REVS
  ret

; void asoser_ctl_write(u32 offset ecx, u32 data edx)
asoser_ctl_write:
  and ecx, 0x3fc
  jnz .ret
  mov [ctl], edx
  test edx, 7                                     ; held in reset?
  jnz .stop
  test edx, 8
  jz .ret
  cmp dword [running], 0
  jne .ret
  ; the program's start: it looks for its mark, says how far it is, and "running"
  mov rax, [aso_sram_ptr]
  mov dword [rax + STATUS], 0x800000c8            ; (what it says without the mark, and stops)
  cmp dword [rax + PROGRAM], 0xdeadf00d
  jne .ret
  sub rsp, 40
  mov dword [rax + STATUS], 0x1030
  call ports_reset
  lea rax, [s_running]
  mov [say], rax
  mov dword [sayn], S_RUNNING
  and dword [ticks], 0
  mov dword [running], 1
  call aso_now
  add rax, MS
  mov [next], rax
  add rsp, 40
.ret:
  ret
.stop:
  cmp dword [running], 0
  je .ret
  and dword [running], 0
  jmp ports_reset

; ── the two channels ────────────────────────────────────────────────────────────────────────────

; SCH: rbx = the channel of offset ecx (0x10000-0x13fff), r11 = its other registers
%macro SCH 0
  lea rbx, [sch]
  lea r11, [schreg]
  test ecx, 0x2000
  jz %%first
  add rbx, ach_t_size
  add r11, 6 * 4
%%first:
  and ecx, 0x1ffc
%endmacro

; u32 asoser_read(u32 offset ecx)
asoser_read:
  push rbx
  sub rsp, 32
  SCH
  cmp ecx, 0x1000
  jae .regs
  mov eax, [rbx + ach_t.bp]
  test ecx, ecx
  jz .out
  mov eax, [rbx + ach_t.dp]
  jmp .out
.regs:
  cmp ecx, 0x1004
  je .ctl
  sub ecx, 0x1000
  cmp ecx, 6 * 4
  jae .zero
  mov eax, [r11 + rcx]
  jmp .out
.zero:
  xor eax, eax
  jmp .out
.ctl:                                             ; whether it runs, and an interrupt, which it takes
  mov eax, [rbx + ach_t.ctl]
  and eax, ~(SC_INT | SC_ACT | SC_MASK)
  cmp dword [rbx + ach_t.on], 0
  je .off
  or eax, SC_ACT
.off:
  cmp dword [rbx + ach_t.int], 0
  je .out
  or eax, SC_INT
  and dword [rbx + ach_t.int], 0
  mov ebx, eax
  call sch_lines
  mov eax, ebx
.out:
  BACK 32, rbx

; void asoser_write(u32 offset ecx, u32 data edx)
asoser_write:
  push rbx
  sub rsp, 32
  SCH
  cmp ecx, 0x1000
  jae .regs
  test ecx, ecx
  jz .out
  mov [rbx + ach_t.dp], edx
  jmp .out
.regs:
  cmp ecx, 0x1004
  je .ctl
  sub ecx, 0x1000
  cmp ecx, 6 * 4
  jae .out
  mov [r11 + rcx], edx
  jmp .out
.ctl:
  mov [rbx + ach_t.ctl], edx
  test edx, SC_RESET
  jnz .reset
  test edx, SC_MASK
  jnz .out
  test edx, SC_ACT
  jz .stop
  cmp dword [rbx + ach_t.on], 0
  jne .out
  mov rcx, rbx                                    ; (its first descriptor)
  call aso_fetch
  mov [rbx + ach_t.on], eax
  jmp .out
.reset:
  and dword [rbx + ach_t.int], 0
  and dword [rbx + ach_t.on], 0
  call sch_lines
  jmp .out
.stop:
  and dword [rbx + ach_t.on], 0
.out:
  BACK 32, rbx

; sch_lines(): the channels' interrupts, to the board's line
sch_lines:
  xor eax, eax
  cmp dword [sch + ach_t.int], 0
  je .no0
  mov eax, 1
.no0:
  cmp dword [sch + ach_t_size + ach_t.int], 0
  je .no1
  or eax, 2
.no1:
  mov [asoser_pend], eax
  jmp aso_lines

; u32 sch_move(ach_t *rcx, u8 *rdx, u32 bytes r8d, u32 r9d = 1 into memory): the next bytes of a
; channel's descriptors, to them or from them: how many
sch_move:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12d, r9d
  xor r13d, r13d
  mov r14d, 64                                    ; (descriptors at most: a ring of empty ones)
.more:
  cmp dword [rbx + ach_t.on], 0
  je .out
  mov r8d, [rbx + ach_t.left]
  test r8d, r8d
  jz .end
  test edi, edi
  jz .out
  cmp r8d, edi
  cmova r8d, edi
  mov edx, [rbx + ach_t.bp]
  add [rbx + ach_t.bp], r8d
  sub [rbx + ach_t.left], r8d
  sub edi, r8d
  add r13d, r8d
  call aso_dma_pa
  mov rcx, rdx
  mov rdx, rsi
  mov eax, r8d
  add rsi, rax
  mov r9d, [g_aso]
  test r12d, r12d
  jz .from
  call ip19_dma_in
  jmp .more
.from:
  call ip19_dma_out
  jmp .more
.end:                                             ; (a descriptor for nothing ends at once)
  test dword [rbx + ach_t.flags], DS_XIE
  jz .quiet
  mov dword [rbx + ach_t.int], 1
.quiet:
  test dword [rbx + ach_t.flags], DS_EOX
  jnz .off
  dec r14d
  jz .off
  mov rcx, rbx
  call aso_fetch
  test eax, eax
  jnz .more
.off:
  and dword [rbx + ach_t.on], 0
.out:
  mov eax, r13d
  BACK 40, rbx, rsi, rdi, r12, r13, r14

; ── a port ──────────────────────────────────────────────────────────────────────────────────────

; port_rate(rbx = port): its characters a millisecond, from its rate and what a character has: a start
; bit, 5 to 8 bits, a parity bit, 1 or 2 stop bits.  Clobbers eax, ecx, edx.
port_rate:
  mov ecx, [rbx + prt_t.cflag]
  shr ecx, 4
  and ecx, 3
  add ecx, 5 + 2
  test dword [rbx + prt_t.cflag], C_PARENB
  jz .nopar
  inc ecx
.nopar:
  test dword [rbx + prt_t.cflag], C_CSTOPB
  jz .onestop
  inc ecx
.onestop:
  imul ecx, ecx, 1000
  mov eax, [rbx + prt_t.baud]
  shl rax, 16
  xor edx, edx
  div rcx
  mov [rbx + prt_t.rate], eax
  ret

; port_lines(rbx = port): its lines, to the other side when they have changed.  Clobbers the volatile
; registers.
port_lines:
  mov edx, [rbx + prt_t.out]
  cmp edx, [rbx + prt_t.told]
  je .ret
  mov [rbx + prt_t.told], edx
  cmp dword [rbx + prt_t.plug], 2
  jne .ret                                        ; (a plug's are looked at in port_state)
  mov ecx, [rbx + prt_t.no]
  jmp ser_lines                                   ; (port, lines)
.ret:
  ret

; port_setup(rbx = port): its rate and its characters' form, to the host's
port_setup:
  call port_rate
  cmp dword [rbx + prt_t.plug], 2
  jne .ret
  mov ecx, [rbx + prt_t.no]
  mov edx, [rbx + prt_t.baud]
  mov r8d, [rbx + prt_t.cflag]
  jmp ser_set
.ret:
  ret

; port_state(rbx = port): the other side's lines; the driver hears when they change
port_state:
  sub rsp, 40
  xor eax, eax
  cmp dword [rbx + prt_t.plug], 1
  jb .have
  ja .host
  mov ecx, [rbx + prt_t.out]                      ; the plug: RTS comes back as CTS, DTR as CD
  test ecx, L_RTS
  jz .norts
  or eax, L_CTS
.norts:
  test ecx, L_DTR
  jz .have
  or eax, L_CD
  jmp .have
.host:
  mov ecx, [rbx + prt_t.no]
  call ser_state
.have:
  cmp eax, [rbx + prt_t.in]
  je .out
  mov [rbx + prt_t.in], eax
  mov dword [rbx + prt_t.state], 1
.out:
  add rsp, 40
  ret

; port_rx(rbx = port, eax = a character, its flags in bits 15:8: L_BRK, L_ERR): it has come in.
; What the program does with it: the control characters that stop and start the port's own sending,
; seven bits, the end of a message.  Clobbers eax, ecx, edx.
port_rx:
  test eax, (L_BRK | L_ERR) << 8
  jnz .put
  test dword [rbx + prt_t.iflag], I_IXON
  jz .data
  cmp al, [rbx + prt_t.vstop]
  je .xoff
  cmp al, [rbx + prt_t.vstart]
  je .xon
  cmp byte [rbx + prt_t.cline], 1                 ; (a line discipline that has a VLNEXT)
  jne .other
  cmp al, [rbx + prt_t.vlnext]
  je .lnext
.other:
  and dword [rbx + prt_t.lnext], 0
  test dword [rbx + prt_t.iflag], I_IXANY
  jz .data
  and dword [rbx + prt_t.xoff], 0
.data:
  test dword [rbx + prt_t.iflag], I_ISTRIP
  jz .eight
  and eax, 0x7f
.eight:
  test byte [rbx + prt_t.eoff], 2                 ; the characters that end a message?
  jz .put
  movzx ecx, byte [rbx + prt_t.eofn]
  cmp ecx, 1
  jb .put
  cmp ecx, 3
  ja .put
  mov dx, [rbx + prt_t.last]
  mov [rbx + prt_t.last + 1], dx
  mov [rbx + prt_t.last], al
  mov ah, 0
  xor edx, edx                                    ; (the last of eofd is the newest)
.eofc:
  mov al, [rbx + prt_t.eofd + rcx - 1]
  cmp al, [rbx + prt_t.last + rdx]
  jne .noteof
  inc edx
  dec ecx
  jnz .eofc
  mov ah, L_EOF
.noteof:
  mov al, [rbx + prt_t.last]
.put:
  mov ecx, [rbx + prt_t.rn]
  cmp ecx, RMAX
  jae .ret                                        ; (lost, as on a board whose buffers are full)
  add ecx, [rbx + prt_t.rh]
  and ecx, RMAX - 1
  mov [rbx + prt_t.r + rcx*2], ax
  inc dword [rbx + prt_t.rn]
  mov dword [rbx + prt_t.quiet], 0
.ret:
  ret
.xoff:
  cmp dword [rbx + prt_t.lnext], 0
  jne .literal
  mov dword [rbx + prt_t.xoff], 1
  ret
.lnext:
  cmp dword [rbx + prt_t.lnext], 0
  jne .literal
  mov dword [rbx + prt_t.lnext], 1
  ret
.literal:
  and dword [rbx + prt_t.lnext], 0
  jmp .data
.xon:
  mov dword [rbx + prt_t.xoff], 0
  mov dword [rbx + prt_t.lnext], 0
  ret

; port_in(rbx = port): what has come in since the last millisecond, no faster than its rate
port_in:
  push rsi
  push rdi
  sub rsp, 72
  inc dword [rbx + prt_t.quiet]
  cmp dword [rbx + prt_t.plug], 2
  jne .hold                                       ; (a plug's come in as they go out)
  mov eax, [rbx + prt_t.rate]
  add eax, [rbx + prt_t.rxcr]
  mov ecx, RCHUNK << 16
  cmp eax, ecx
  cmova eax, ecx
  mov [rbx + prt_t.rxcr], eax
  mov r8d, eax
  shr r8d, 16
  mov eax, RMAX
  sub eax, [rbx + prt_t.rn]
  cmp r8d, eax
  cmova r8d, eax
  test r8d, r8d
  jz .hold
  mov ecx, [rbx + prt_t.no]
  lea rdx, [rsp + 32]
  mov [rsp + 32 + RCHUNK * 2], r8d
  call ser_read                                   ; (port, where to, how many: characters with flags)
  mov edi, eax
  mov ecx, [rbx + prt_t.rxcr]
  shl eax, 16
  sub ecx, eax
  cmp edi, [rsp + 32 + RCHUNK * 2]
  jae .busy
  xor ecx, ecx                                    ; (the line was idle: the next one begins now)
.busy:
  mov [rbx + prt_t.rxcr], ecx
  lea rsi, [rsp + 32]
.char:
  test edi, edi
  jz .hold
  movzx eax, word [rsi]
  add rsi, 2
  call port_rx
  dec edi
  jmp .char
  ; the other side is to be quiet when too much waits here or at the driver, and may go on after that
.hold:
  mov ecx, [rbx + prt_t.rn]
  cmp ecx, STOP_PORT * 12
  ja .stop
  cmp dword [rbx + prt_t.full], 0
  jne .stop
  cmp dword [rbx + prt_t.held], 0
  je .out
  cmp ecx, GO_PORT * 12
  ja .out
  and dword [rbx + prt_t.held], 0
  test dword [rbx + prt_t.cflag], C_RTSCTS
  jz .vstart
  or dword [rbx + prt_t.out], L_RTS
  call port_lines
  jmp .out
.vstart:
  movzx eax, byte [rbx + prt_t.vstart]
  jmp .send
.stop:
  cmp dword [rbx + prt_t.held], 0
  jne .out
  mov dword [rbx + prt_t.held], 1
  test dword [rbx + prt_t.cflag], C_RTSCTS
  jz .vstop
  and dword [rbx + prt_t.out], ~L_RTS
  call port_lines
  jmp .out
.vstop:
  movzx eax, byte [rbx + prt_t.vstop]
.send:
  test dword [rbx + prt_t.iflag], I_IXOFF
  jz .out
  call port_put
.out:
  add rsp, 72
  pop rdi
  pop rsi
  ret

; port_put(rbx = port, eax = character): out on its line.  Clobbers the volatile registers.
port_put:
  mov ecx, [rbx + prt_t.cflag]                    ; (5 to 8 bits of it)
  shr ecx, 4
  and ecx, 3
  add ecx, 5
  mov edx, 1
  shl edx, cl
  dec edx
  and edx, eax
  cmp dword [rbx + prt_t.plug], 1
  jb .ret
  mov eax, edx
  je port_rx
  mov ecx, [rbx + prt_t.no]
  jmp ser_put                                     ; (port, character)
.ret:
  ret

; port_out(rbx = port): a millisecond of its sending
port_out:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  mov eax, [rbx + prt_t.rate]
  add [rbx + prt_t.txcr], eax
  cmp dword [rbx + prt_t.brk], 0
  je .nobrk
  dec dword [rbx + prt_t.brk]
  jnz .idle
  and dword [rbx + prt_t.out], ~L_BRK             ; the break is over
  call port_lines
  call port_pop
.nobrk:
  mov r12d, 256                                   ; how many the other end takes
  cmp dword [rbx + prt_t.plug], 1
  jb .room
  ja .host
  mov r12d, RMAX
  sub r12d, [rbx + prt_t.rn]
  jmp .room
.host:
  mov ecx, [rbx + prt_t.no]
  call ser_room
  mov r12d, eax
.room:
  cmp dword [rbx + prt_t.open], 0                 ; (closed: the chip sends what it has, CTS or not)
  je .next
  test dword [rbx + prt_t.cflag], C_RTSCTS
  jz .next
  test dword [rbx + prt_t.in], L_CTS
  jz .idle
.next:
  cmp dword [rbx + prt_t.xoff], 0
  jne .idle
  cmp dword [rbx + prt_t.qn], 0
  je .idle
  mov eax, [rbx + prt_t.qh]
  shl eax, 4
  lea rsi, [rbx + prt_t.q]
  add rsi, rax
  cmp byte [rsi + 3], 1
  jb .gone                                        ; (thrown away: port_flush)
  ja .break
  movzx edi, byte [rsi + 1]                       ; characters
  shr edi, 4
.char:
  mov eax, [rbx + prt_t.qoff]
  cmp eax, edi
  jae .gone
  cmp dword [rbx + prt_t.txcr], 0x10000
  jb .busy                                        ; (a part of it: it goes on with the next look)
  test r12d, r12d
  jz .idle
  cmp dword [rbx + prt_t.xoff], 0                 ; (a plug sends a VSTOP back at once)
  jne .idle
  dec r12d
  sub dword [rbx + prt_t.txcr], 0x10000
  inc dword [rbx + prt_t.qoff]
  movzx eax, byte [rsi + 4 + rax]
  call port_put
  jmp .char
.gone:
  call port_pop
  jmp .next
.break:
  cmp word [rsi + 4], 0                           ; 0: a break; else only the answer, now that all
  jne .gone                                       ; before it has gone
  mov dword [rbx + prt_t.brk], BREAK_MS
  or dword [rbx + prt_t.out], L_BRK
  call port_lines
  cmp dword [rbx + prt_t.plug], 1
  jne .idle
  mov eax, L_BRK << 8                             ; (a plug's comes back)
  call port_rx
.idle:                                            ; nothing is on its way: the next one begins now
  and dword [rbx + prt_t.txcr], 0
.busy:
  cmp dword [rbx + prt_t.plug], 2
  jne .out
  mov ecx, [rbx + prt_t.no]
  call ser_kick
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret

; port_pop(rbx = port): the first of its blocks is done: the answer, if it asked for one.  Clobbers eax.
port_pop:
  mov eax, [rbx + prt_t.qh]
  shl eax, 4
  test byte [rbx + prt_t.q + rax + 2], 0x80
  jz .noack
  inc dword [rbx + prt_t.acks]
.noack:
  mov eax, [rbx + prt_t.qh]
  inc eax
  and eax, QMAX - 1
  mov [rbx + prt_t.qh], eax
  dec dword [rbx + prt_t.qn]
  mov dword [rbx + prt_t.qoff], 0
  ret

; port_flush(rbx = port): the characters that wait to be sent, away, but for those its chip has.  A
; break, and an answer for when all has gone, stay where they are, as in the program's own.  Clobbers
; eax, ecx, edx.
port_flush:
  mov edx, CHIP
.more:
  cmp edx, [rbx + prt_t.qn]
  jae .ret
  mov eax, [rbx + prt_t.qh]
  add eax, edx
  and eax, QMAX - 1
  shl eax, 4
  mov ecx, eax
  cmp byte [rbx + prt_t.q + rcx + 3], 1
  jne .next
  mov byte [rbx + prt_t.q + rcx + 3], 0
.next:
  inc edx
  jmp .more
.ret:
  ret

; ── the blocks ──────────────────────────────────────────────────────────────────────────────────

; blk_do(rsi = a block of the driver's)
blk_do:
  movzx eax, byte [rsi + 1]
  and eax, 15
  cmp eax, NPORT
  jae .ret
  imul eax, eax, prt_t_size
  push rbx
  push rdi
  sub rsp, 40
  mov rbx, [prt_ptr]
  add rbx, rax
  movzx eax, byte [rsi + 3]
  mov edi, [rsi + 4]
  bswap edi                                       ; (its first word)
  cmp eax, 1
  jb .done
  je .queue
  cmp eax, 4
  je .queue
  cmp eax, 2
  je .termio
  cmp eax, 5
  je .flow
  cmp eax, 6
  je .flush
  cmp eax, 7
  je .open
  cmp eax, 8
  je .close
  cmp eax, 9
  je .rate
  cmp eax, 0x21
  je .full
  jmp .done
.queue:
  mov ecx, [rbx + prt_t.qn]
  cmp ecx, QMAX
  jae .done
  add ecx, [rbx + prt_t.qh]
  and ecx, QMAX - 1
  shl ecx, 4
  movups xmm0, [rsi]
  movaps [rbx + prt_t.q + rcx], xmm0
  inc dword [rbx + prt_t.qn]
  jmp .out                                        ; (its answer: in its turn, port_pop)
.termio:
  mov [rbx + prt_t.iflag], edi
  mov eax, [rsi + 8]
  bswap eax
  mov [rbx + prt_t.cflag], eax
  mov al, [rsi + 12]
  mov [rbx + prt_t.cline], al
  mov al, [rsi + 13]
  mov [rbx + prt_t.vstop], al
  mov al, [rsi + 14]
  mov [rbx + prt_t.vstart], al
  mov al, [rsi + 15]
  mov [rbx + prt_t.vlnext], al
  call port_setup
  jmp .done
.rate:
  mov eax, edi
  xchg eax, [rbx + prt_t.baud]
  test edi, edi
  jnz .hasrate
  cmp dword [rbx + prt_t.open], 0                 ; B0 hangs up
  je .formed
  test dword [rbx + prt_t.cflag], C_CLOCAL
  jnz .formed
  and dword [rbx + prt_t.out], ~L_DTR
  jmp .formed
.hasrate:
  test eax, eax
  jnz .formed
  cmp dword [rbx + prt_t.open], 0
  je .formed
  or dword [rbx + prt_t.out], L_DTR
.formed:
  call port_lines
  movzx eax, word [rsi + 8]                       ; the pause that ends a message, 0.1 ms each
  xchg al, ah
  add eax, 9
  xor edx, edx
  mov ecx, 10
  div ecx
  mov cl, [rsi + 11]
  mov [rbx + prt_t.eoff], cl
  test cl, 4
  jz .oneto
  test eax, eax
  jnz .to
.oneto:
  mov eax, 1
.to:
  mov [rbx + prt_t.eofto], eax
  mov al, [rsi + 12]
  mov [rbx + prt_t.eofn], al
  mov ax, [rsi + 13]
  mov [rbx + prt_t.eofd], ax
  mov al, [rsi + 15]
  mov [rbx + prt_t.eofd + 2], al
  call port_setup
  jmp .done
.flow:
  shr edi, 16
  cmp edi, 1
  jb .xoff
  je .xon
  cmp edi, 3
  ja .done
  xor eax, eax
  cmp edi, 2
  sete al
  mov [rbx + prt_t.full], eax
  jmp .done
.xoff:
  mov dword [rbx + prt_t.xoff], 1
  jmp .done
.xon:
  and dword [rbx + prt_t.xoff], 0
  jmp .done
.flush:
  shr edi, 16
  test edi, 1
  jz .norx
  and dword [rbx + prt_t.rn], 0
.norx:
  test edi, 2
  jz .done
  call port_flush
  jmp .done
.open:
  cmp dword [rbx + prt_t.open], 0
  jne .done
  mov dword [rbx + prt_t.open], 1
  xor eax, eax
  mov [rbx + prt_t.xoff], eax
  mov [rbx + prt_t.lnext], eax
  mov [rbx + prt_t.full], eax
  mov [rbx + prt_t.held], eax
  mov [rbx + prt_t.stop], eax
  mov [rbx + prt_t.rn], eax
  mov [rbx + prt_t.txcr], eax
  mov [rbx + prt_t.rxcr], eax
  or dword [rbx + prt_t.out], L_RTS | L_DTR
  call port_lines
  call port_state
  mov dword [rbx + prt_t.state], 1
  jmp .done
.close:                                           ; (what its chip has still goes out)
  cmp dword [rbx + prt_t.open], 0
  je .done
  and dword [rbx + prt_t.xoff], 0
  call port_flush
  test dword [rbx + prt_t.cflag], C_HUPCL
  jz .keep
  and dword [rbx + prt_t.out], ~(L_RTS | L_DTR)
  call port_lines
.keep:
  and dword [rbx + prt_t.rn], 0
  and dword [rbx + prt_t.open], 0
  jmp .done
.full:
  xor eax, eax
  shr edi, 16
  setnz al
  mov [rbx + prt_t.full], eax
.done:
  test byte [rsi + 2], 0x80
  jz .out
  inc dword [rbx + prt_t.acks]
.out:
  add rsp, 40
  pop rdi
  pop rbx
.ret:
  ret

; blk_new(): rdi = the next free one of out8; ZF set: none.  Clobbers eax.
blk_new:
  mov eax, [outn]
  cmp eax, BLKS
  je .ret
  inc dword [outn]
  shl eax, 4
  lea rdi, [out8]
  add rdi, rax                                    ; (ZF clear)
.ret:
  ret

; blk_state(rbx = port): its state, and an answer with it, if there is room.  Clobbers eax, rdi.
blk_state:
  call blk_new
  jz .ret
  mov eax, [rbx + prt_t.no]
  or eax, 2 << 4
  mov [rdi + 1], al
  mov eax, [rbx + prt_t.out]
  and eax, L_RTS | L_DTR
  or eax, [rbx + prt_t.in]
  mov [rdi + 2], al
  mov byte [rdi + 3], 0x81
  mov eax, [rbx + prt_t.stop]
  mov [rdi + 4], al
  and dword [rbx + prt_t.state], 0
  cmp dword [rbx + prt_t.acks], 0
  je .ret
  dec dword [rbx + prt_t.acks]
  mov byte [rdi + 5], 1
.ret:
  ret

; blk_data(rbx = port): some of its characters: up to 12, once there are that many, or the line has
; been quiet for eofto, or their message ends.  ZF set: nothing to send, or no room.
blk_data:
  mov ecx, [rbx + prt_t.rn]
  test ecx, ecx
  jz .ret
  mov r8d, [rbx + prt_t.rh]
  xor r9d, r9d                                    ; how many go, and the flags they have
  xor r10d, r10d
.look:
  movzx eax, word [rbx + prt_t.r + r8*2]
  test eax, 0xff00
  jz .plain
  test eax, L_BRK << 8                            ; (a break goes alone, as one without characters)
  jz .marked
  test r9d, r9d
  jnz .go
  mov r10d, L_BRK
  jmp .go
.marked:
  inc r9d
  shr eax, 8
  or r10d, eax
  jmp .go
.plain:
  inc r9d
  cmp r9d, 12
  je .go
  inc r8d
  and r8d, RMAX - 1
  cmp r9d, ecx
  jb .look
  mov eax, [rbx + prt_t.quiet]                    ; not a whole block's: later, unless no more came
  cmp eax, [rbx + prt_t.eofto]
  jb .no
  test byte [rbx + prt_t.eoff], 4
  jz .go
  mov r10d, L_EOF
.go:
  call blk_new
  jz .ret
  mov eax, r9d
  shl eax, 4
  or eax, [rbx + prt_t.no]
  mov [rdi + 1], al
  mov eax, [rbx + prt_t.out]
  and eax, L_RTS | L_DTR
  or eax, [rbx + prt_t.in]
  or eax, r10d
  mov [rdi + 2], al
  mov byte [rdi + 3], 1
  mov r8d, [rbx + prt_t.rh]
  test r10d, L_BRK
  jz .chars
  inc r8d                                         ; (the break's own place)
  dec ecx
.chars:
  sub ecx, r9d
  mov [rbx + prt_t.rn], ecx
  xor edx, edx
.char:
  cmp edx, r9d
  je .copied
  mov ecx, r8d
  and ecx, RMAX - 1
  mov al, [rbx + prt_t.r + rcx*2]
  mov [rdi + 4 + rdx], al
  inc r8d
  inc edx
  jmp .char
.copied:
  and r8d, RMAX - 1
  mov [rbx + prt_t.rh], r8d
  test rdi, rdi
.ret:
  ret
.no:
  xor eax, eax                                    ; (ZF)
  ret

; ── a millisecond ───────────────────────────────────────────────────────────────────────────────

; void asoser_tick(u64 bus clock rcx)
asoser_tick:
  cmp dword [running], 0
  je .ret
  push rbx
  sub rsp, 32
  mov rbx, rcx
.more:
  mov rax, rbx
  sub rax, [next]
  js .out
  cmp rax, LATE
  jb .step
  mov [next], rbx
.step:
  add qword [next], MS
  call ser_step
  jmp .more
.out:
  add rsp, 32
  pop rbx
.ret:
  ret

; u64 asoser_due(): the bus clock of the program's next millisecond, or all ones
asoser_due:
  or rax, -1
  cmp dword [running], 0
  je .ret
  mov rax, [next]
.ret:
  ret

ser_step:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  inc dword [ticks]
  ; what has come in, and the other sides' lines
  mov rbx, [prt_ptr]
  mov esi, NPORT
.in:
  cmp dword [rbx + prt_t.open], 0
  je .closed
  call port_state
  call port_in
.closed:
  add rbx, prt_t_size
  dec esi
  jnz .in
  ; to the driver: a text, the states, the characters, once the last eight have been taken
  cmp dword [sch + ach_t.on], 0
  je .untaken
  lea rdi, [out8]
  mov ecx, BLK * BLKS / 4
  xor eax, eax
  rep stosd
  mov [outn], eax
  mov ecx, [sayn]
  test ecx, ecx
  jz .nothing_said
  call blk_new
  mov eax, 12
  cmp ecx, eax
  cmova ecx, eax
  sub [sayn], ecx
  mov eax, ecx
  shl eax, 4
  mov [rdi + 1], al
  mov byte [rdi + 3], 0x80
  add rdi, 4
  mov rsi, [say]
  rep movsb
  mov [say], rsi
.nothing_said:
  mov rbx, [prt_ptr]
.state:
  cmp dword [rbx + prt_t.acks], 0
  jne .send_state
  cmp dword [rbx + prt_t.open], 0
  je .nostate
  cmp dword [rbx + prt_t.state], 0
  jne .send_state
  mov eax, [rbx + prt_t.no]                       ; every port's now and then
  lea eax, [rax*2 + rax]
  add eax, [ticks]
  xor edx, edx
  mov ecx, STATE_MS
  div ecx
  test edx, edx
  jnz .nostate
.send_state:
  call blk_state
.nostate:
  add rbx, prt_t_size
  mov rax, [prt_ptr]
  lea rax, [rax + prt_t_size * NPORT]
  cmp rbx, rax
  jb .state
  mov r12d, NPORT                                 ; the characters: a block a port, the ports in turn,
  mov eax, [ticks]                                ; until none has any
  xor edx, edx
  mov ecx, NPORT
  div ecx
  mov esi, edx
.data:
  imul eax, esi, prt_t_size
  mov rbx, [prt_ptr]
  add rbx, rax
  call blk_data
  jz .nodata
  mov r12d, NPORT + 1
.nodata:
  inc esi
  cmp esi, NPORT
  jb .same
  xor esi, esi
.same:
  dec r12d
  jnz .data
  lea rcx, [sch]
  lea rdx, [out8]
  mov r8d, BLK * BLKS
  mov r9d, 1
  call sch_move
  call sch_lines
.untaken:
  ; the ports' own sending
  mov rbx, [prt_ptr]
  mov esi, NPORT
.out:
  mov eax, [rbx + prt_t.open]
  or eax, [rbx + prt_t.qn]
  jz .nothing_to_send
  call port_out
.nothing_to_send:
  add rbx, prt_t_size
  dec esi
  jnz .out
  ; from the driver
  cmp dword [sch + ach_t_size + ach_t.on], 0
  je .nothing
  lea rcx, [sch + ach_t_size]
  lea rdx, [in8]
  mov r8d, BLK * BLKS
  xor r9d, r9d
  call sch_move
  mov r12d, eax
  call sch_lines
  shr r12d, 4
  lea rsi, [in8]
.block:
  test r12d, r12d
  jz .nothing
  call blk_do
  add rsi, BLK
  dec r12d
  jmp .block
.nothing:
  ; too much to send: the driver hears, and again when there is room
  mov rbx, [prt_ptr]
  xor eax, eax
  mov ecx, NPORT
.count:
  add eax, [rbx + prt_t.qn]
  add rbx, prt_t_size
  dec ecx
  jnz .count
  mov rbx, [prt_ptr]
  mov ecx, NPORT
.limit:
  mov edx, [rbx + prt_t.qn]
  cmp dword [rbx + prt_t.stop], 0
  jne .stopped
  cmp edx, STOP_PORT
  ja .change
  cmp eax, STOP_ALL
  jbe .right
.change:
  xor dword [rbx + prt_t.stop], 1
  mov dword [rbx + prt_t.state], 1
  jmp .right
.stopped:
  cmp edx, GO_PORT
  ja .right
  cmp eax, GO_ALL
  jbe .change
.right:
  add rbx, prt_t_size
  dec ecx
  jnz .limit
  BACK 40, rbx, rsi, rdi, r12
