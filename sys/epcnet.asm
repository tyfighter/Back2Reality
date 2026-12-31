;
; epcnet.asm - the EPC's Ethernet: the IO4 board's network port
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The EPC (sys/io4.asm) has two DMA engines and an SGI-made Ethernet controller, the "EDLC", with a
;  Seeq 8003's registers.  docs/ip19.md "The Ethernet" has the registers and the evidence: epc.h
;  and IRIX 6.5.5's driver (interface et0), the IO4 PROM's own driver, ide's test of it.
;
;  Registers (offsets in the EPC's small window; the value in a doubleword's low half):
;      0x8000-0x8018   the collision counters (0 here); written: 0x8010 bit 0 the transceiver's
;                      loopback, 0x8018 bit 0 the EDLC hears itself
;      0xa200-0xa228   the station address, a byte each (TCMD's bits 6:5 clear; else the EDLC's other
;                      registers: not looked at)
;      0xa230, 0xa238  TCMD, RCMD: interrupt enables; RCMD bits 7:6 what the receiver takes
;      0xa250-0xa280   TBASELO, TBASEHI, TLIMIT, TINDEX, TTOP, TBPTR, TSTAT (the last frame's end in
;                      its buffer, and its status word)
;      0xa2a0-0xa2d0   RBASELO, RBASEHI, RLIMIT, RINDEX, RTOP, RBPTR, RSTAT
;      0xa400 (PRST)   bit 4 arms the interrupt's hold-off, bits 8:7 how long, bit 9 resets the EDLC
;
;  Memory: buffer n is at BASE + n * 2048.  A frame to send has its length, little-endian, in bytes 0
;  and 1 and the frame from 2 on; the EPC writes a word at 2044: status << 16 | length.  A frame
;  received is at 2 on, its word at 2044 likewise, written before RINDEX moves.  The EPC sends from
;  TINDEX up to TTOP, and fills from RINDEX up to RTOP.
;
;  Frames go out as soon as TTOP is written.  The wire is --ether's adapter (host/net.asm) and
;  B2R's own machine (host/link.asm), as the LANCE's (sys/lance.asm).  A frame waits on the wire's
;  side when there is no buffer for it (the real EPC loses it, and can hang: 6.5.5).
;
;  Its interrupt: a frame sent or received with its enable in TCMD or RCMD is an event; the event
;  raises the EPC's line when the hold-off is over.  Arming it (PRST bit 4 going on) clears the event
;  (INFERRED from the driver's handler, which arms, then looks at the rings).
;  IRIX's driver has 0.8 ms of it, to have less to do on a wire that takes 7 ms for 8 KB.  B2R's own
;  machine answers in 20 us, and IRIX often waits for one answer before it asks again: each question
;  cost 1 ms, and a shared folder gave 7 MB/s.  So a frame of that machine's ends the hold-off.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global epcnet_read, epcnet_write, epcnet_reset, epcnet_tick, epcnet_due
extern epc_line, ip19_rtc, ip19_dev_at, ip19_dma_in, ip19_dma_out
extern net_filter, net_tx, net_tx_room, net_tx_kick, net_rx_peek, net_rx_pop
extern g_net_on, g_net_taken, g_net_unwanted, g_net_off
extern link_tx, link_tick, link_alien, link_rx_peek, link_rx_pop, link_rx_drop
extern mt_work                                    ; (sys/mt.asm)

EPCI_NET        equ 2                             ; its interrupt source in the EPC (sys/io4.asm)
EPC_ADAP        equ 1                             ; the EPC's adapter number on the IO4
BUF             equ 2048
BUF_WORD        equ 2044                          ; the status word
FRAME_MAX       equ 1514
FRAME_MIN       equ 60
RX_GOOD         equ 0x00300000                    ; a frame received: good, its end seen
RX_SHORT        equ 0x00180000                    ;   its end seen, shorter than Ethernet's shortest
; the registers' numbers from 0xa200, 8 bytes each
R_TCMD          equ 0x30 / 8
R_RCMD          equ 0x38 / 8
R_TBASELO       equ 0x50 / 8
R_TBASEHI       equ 0x58 / 8
R_TLIMIT        equ 0x60 / 8
R_TINDEX        equ 0x68 / 8
R_TTOP          equ 0x70 / 8
R_TBPTR         equ 0x78 / 8
R_TSTAT         equ 0x80 / 8
R_RBASELO       equ 0xa0 / 8
R_RBASEHI       equ 0xa8 / 8
R_RLIMIT        equ 0xb0 / 8
R_RINDEX        equ 0xb8 / 8
R_RTOP          equ 0xc0 / 8
R_RBPTR         equ 0xc8 / 8
R_RSTAT         equ 0xd0 / 8
PRST_ARM        equ 0x010
PRST_RESET      equ 0x200
T_OK            equ 0x08                          ; TCMD's enable, and the status: sent
R_SHORT         equ 0x08                          ; RCMD's enable: frames too short

section .bss
alignb 16
er:          resd 32                              ; the registers, by number
eaddr:       resb 8                               ; the station address, wire order
xcvr_loop:   resd 1                               ; 0x8010 bit 0, 0x8018 bit 0
self_hear:   resd 1
event:       resd 1                               ; 1: something to interrupt for
rx_word:     resd 1                               ; the frame being received: its status word's upper half
tx_queued:   resd 1                               ; 1: frames went into the wire's send ring
alignb 8
hold_to:     resq 1                               ; the bus clock the hold-off is over at (0: it is)
alignb 16
frame:       resb BUF + 16                        ; a buffer as it is in memory: the frame at 2
word_be:     resd 4

section .rdata
align 8
hold_ticks:  dq 119047, 71428, 38095, 0           ; PRST bits 8:7: 2.5, 1.5, 0.8, 0 ms

section .text

; void epcnet_reset(): as the EPC's reset leaves it
epcnet_reset:
  push rdi
  xor eax, eax
  lea rdi, [er]
  mov ecx, 32
  rep stosd
  mov [eaddr], rax
  mov [xcvr_loop], eax
  mov [self_hear], eax
  mov [event], eax
  mov [hold_to], rax
  pop rdi
  ret

; eax = a ring's index mask (ecx = its LIMIT register: 2 << n buffers).  Clobbers ecx.
%macro RING_MASK 1
  mov ecx, [er + %1*4]
  and ecx, 7
  mov eax, 2
  shl eax, cl
  dec eax
%endmacro

; u32 epcnet_read(u32 offset ecx)
epcnet_read:
  cmp ecx, 0xa200
  jb .zero                                        ; (the collision counters)
  sub ecx, 0xa200
  shr ecx, 3
  cmp ecx, 6
  jb .addr
  cmp ecx, 32
  jae .zero
  lea rax, [er]
  mov eax, [rax + rcx*4]
  ret
.addr:
  lea rax, [eaddr]
  movzx eax, byte [rax + rcx]
  ret
.zero:
  xor eax, eax
  ret

; void epcnet_write(u32 offset ecx, u32 value edx): 0xa400: PRST's new value, r8d = the one before
epcnet_write:
  cmp ecx, 0xa400
  je .prst
  cmp ecx, 0xa200
  jae .own
  shr ecx, 3                                      ; the transceiver's
  and ecx, 3
  and edx, 1
  cmp ecx, 2
  jne .self
  mov [xcvr_loop], edx
  ret
.self:
  cmp ecx, 3
  jne .ret
  mov [self_hear], edx
.ret:
  ret
.own:
  sub ecx, 0xa200
  shr ecx, 3
  cmp ecx, 32
  jae .ret
  cmp ecx, 6
  jb .addr
  cmp ecx, R_TINDEX                               ; (read only)
  je .ret
  cmp ecx, R_RINDEX
  je .ret
  cmp ecx, R_TBASELO
  je .store
  cmp ecx, R_RBASELO
  je .store
  movzx edx, dl
.store:
  lea rax, [er]
  mov [rax + rcx*4], edx
  cmp ecx, R_TTOP
  je .send
  cmp ecx, R_RCMD
  je .filter
  ret
.send:
  sub rsp, 40
  call epcnet_tx
  call mt_work                                    ; (what it asked B2R's own machine: epcnet_tick)
  add rsp, 40
  ret
.addr:
  test dword [er + R_TCMD*4], 0x60                ; (the other banks: the EDLC's multicast and
  jnz .ret                                        ; control registers)
  lea rax, [eaddr]
  mov [rax + rcx], dl
  ret
.filter:                                          ; the receiver turned on: the wire's capture filter
  shr edx, 6
  jz .ret
  cmp dword [g_net_on], 0
  je .ret
  lea rcx, [eaddr]
  cmp edx, 1                                      ; (0x40: everything)
  sete dl
  movzx edx, dl
  jmp net_filter
.prst:
  test edx, PRST_RESET
  jz .noreset
  and dword [er + R_TCMD*4], 0
  and dword [er + R_RCMD*4], 0
  and qword [eaddr], 0
  and dword [event], 0
.noreset:
  test edx, PRST_ARM
  jz .ret
  test r8d, PRST_ARM
  jnz .ret
  and dword [event], 0                            ; armed
  sub rsp, 40
  mov [rsp + 32], edx
  mov rcx, [g_node]
  call ip19_rtc
  mov edx, [rsp + 32]
  shr edx, 7
  and edx, 3
  lea rcx, [hold_ticks]
  add rax, [rcx + rdx*8]
  mov [hold_to], rax
  mov ecx, EPCI_NET
  xor edx, edx
  call epc_line
  add rsp, 40
  ret

; void epcnet_tick(u64 bus clock rcx): what waits to be sent, B2R's own machine's turn, the frames
; the wire brought, the interrupt
epcnet_tick:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov eax, [er + R_TINDEX*4]
  cmp eax, [er + R_TTOP*4]
  je .notx
  call epcnet_tx
.notx:
  lea rcx, [eaddr]
  call link_tick
  call rx_wire
  cmp dword [event], 0
  je .out
  cmp rbx, [hold_to]
  jb .out
  mov ecx, EPCI_NET
  mov edx, 1
  call epc_line
.out:
  BACK 32, rbx

; u64 epcnet_due(): the device clock of its interrupt, when one waits for the hold-off; all ones
epcnet_due:
  cmp dword [event], 0
  je .none
  sub rsp, 40
  mov rcx, [g_node]
  call ip19_rtc
  cmp rax, [hold_to]
  jae .past
  mov rcx, [hold_to]
  call ip19_dev_at
  add rsp, 40
  ret
.past:
  add rsp, 40
.none:
  or rax, -1
  ret

; epcnet_tx(): the buffers from TINDEX up to TTOP go out
epcnet_tx:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  RING_MASK R_TLIMIT
  mov r12d, 1                                     ; TTOP outside the ring: TINDEX never gets there, and
  cmp [er + R_TTOP*4], eax                        ; the EPC sends on and on, here a frame a tick (ide's
  ja .next                                        ; enet_xmit has it so: RINDEX must be seen to move)
  mov r12d, 256
.next:
  mov ebx, [er + R_TINDEX*4]
  cmp ebx, [er + R_TTOP*4]
  je .done
  cmp dword [xcvr_loop], 0
  jne .room
  cmp dword [g_net_on], 0
  je .room
  call net_tx_room                                ; the wire's send ring is full: the next tick
  test eax, eax
  jz .done
.room:
  mov edi, ebx                                    ; the buffer
  shl rdi, 11
  mov eax, [er + R_TBASELO*4]
  mov edx, [er + R_TBASEHI*4]
  shl rdx, 32
  or rax, rdx
  add rdi, rax
  mov rcx, rdi
  lea rdx, [frame]
  mov r8d, BUF
  mov r9d, EPC_ADAP
  call ip19_dma_out
  test eax, eax
  jz .sent                                        ; (outside memory)
  movzx esi, word [frame]                         ; its length
  and esi, 0x7ff
  cmp esi, FRAME_MAX
  jbe .len
  mov esi, FRAME_MAX
.len:
  cmp dword [xcvr_loop], 0
  jne .self
  lea rcx, [frame + 2]
  mov edx, esi
  call link_tx                                    ; B2R's own machine
  test eax, eax
  jnz .self                                       ; (for that side of the wire only)
  cmp dword [g_net_on], 0
  je .self                                        ; there is no other: gone
  lea rcx, [frame + 2]
  mov edx, esi
  call net_tx
  mov dword [tx_queued], 1
.self:
  cmp dword [self_hear], 0
  je .status
  lea rcx, [frame + 2]
  call want
  test eax, eax
  jz .status
  mov r8d, RX_GOOD
  cmp esi, FRAME_MIN
  jae .take
  test dword [er + R_RCMD*4], R_SHORT             ; (a short one, if the receiver takes them)
  jz .status
  mov r8d, RX_SHORT
.take:
  lea rcx, [frame + 2]
  mov edx, esi
  call rx
.status:                                          ; sent: 0x08, bit 12 (ide wants it), the length
  lea ecx, [rsi + 0x00081000]
  mov [er + R_TSTAT*4], ecx                       ; (the registers of the same, and the buffer's
  lea eax, [rsi + 2]                              ; byte pointer behind the frame: ide's enet_xmit)
  mov [er + R_TBPTR*4], eax
  bswap ecx
  mov [word_be], ecx
  lea rcx, [rdi + BUF_WORD]
  lea rdx, [word_be]
  mov r8d, 4
  mov r9d, EPC_ADAP
  call ip19_dma_in
.sent:
  RING_MASK R_TLIMIT
  inc ebx
  and ebx, eax
  mov [er + R_TINDEX*4], ebx
  test dword [er + R_TCMD*4], T_OK
  jz .quiet
  mov dword [event], 1
.quiet:
  dec r12d
  jnz .next
.done:
  cmp dword [tx_queued], 0
  je .nokick
  and dword [tx_queued], 0
  call net_tx_kick                                ; (the send thread: the frames queued)
.nokick:
  BACK 40, rbx, rsi, rdi, r12

; eax = want(rcx = a frame): 1 when the receiver takes one for its destination address: RCMD bits
; 7:6: 0 nothing, 1 everything, 2 this station and broadcasts, 3 those and every multicast.
; Clobbers edx.
want:
  mov edx, [er + R_RCMD*4]
  shr edx, 6
  and edx, 3
  jz .no
  cmp edx, 1
  je .yes
  mov eax, [rcx]
  cmp eax, [eaddr]
  jne .notme
  mov ax, [rcx + 4]
  cmp ax, [eaddr + 4]
  je .yes
.notme:
  test byte [rcx], 1
  jz .no                                          ; someone else's
  cmp edx, 3
  je .yes
  cmp dword [rcx], -1
  jne .no
  cmp word [rcx + 4], -1
  jne .no
.yes:
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; eax = rx(rcx = a frame, edx = its length without the FCS, r8d = its status word's upper half, RX_*):
; into the buffer at RINDEX; 0: none free
rx:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, [er + R_RINDEX*4]
  cmp ebx, [er + R_RTOP*4]
  je .none
  mov [rx_word], r8d
  mov esi, edx
  cmp esi, BUF_WORD - 2
  jbe .len
  mov esi, BUF_WORD - 2
.len:
  mov edi, ebx
  shl rdi, 11
  mov eax, [er + R_RBASELO*4]
  mov edx, [er + R_RBASEHI*4]
  shl rdx, 32
  or rax, rdx
  add rdi, rax
  mov rdx, rcx
  lea rcx, [rdi + 2]
  mov r8d, esi
  mov r9d, EPC_ADAP
  call ip19_dma_in
  mov ecx, [rx_word]                              ; the status, the length
  or ecx, esi
  mov [er + R_RSTAT*4], ecx
  lea eax, [rsi + 2]
  mov [er + R_RBPTR*4], eax
  bswap ecx
  mov [word_be], ecx
  lea rcx, [rdi + BUF_WORD]
  lea rdx, [word_be]
  mov r8d, 4
  mov r9d, EPC_ADAP
  call ip19_dma_in
  RING_MASK R_RLIMIT
  inc ebx
  and ebx, eax
  mov [er + R_RINDEX*4], ebx
  mov eax, [rx_word]
  shr eax, 16
  test [er + R_RCMD*4], eax
  jz .quiet
  mov dword [event], 1
.quiet:
  mov eax, 1
  jmp .out
.none:
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi

; rx_wire(): the frames B2R's own machine and the wire have for this station (as lance_rx_wire)
rx_wire:
  push rbx
  sub rsp, 32
  test dword [er + R_RCMD*4], 0xc0
  jz .deaf
  cmp dword [xcvr_loop], 0                        ; (in loopback only the transmitter is heard)
  je .link
.deaf:
  call link_rx_drop
  jmp .lan
.link:
  call link_rx_peek
  test rax, rax
  jz .lan
  mov rbx, rax                                    ; its length (with the FCS), the frame at +8
  lea rcx, [rbx + 8]
  call want
  test eax, eax
  jz .link_pop
  lea rcx, [rbx + 8]
  mov edx, [rbx]
  sub edx, 4
  mov r8d, RX_GOOD
  call rx
  test eax, eax
  jz .out                                         ; no buffer yet: it waits
  mov qword [hold_to], 0                          ; (its interrupt doesn't)
.link_pop:
  call link_rx_pop
  jmp .link
.lan:
  cmp dword [g_net_on], 0
  je .out
.next:
  call net_rx_peek
  test rax, rax
  jz .out
  mov rbx, rax
  test dword [er + R_RCMD*4], 0xc0
  jz .off
  cmp dword [xcvr_loop], 0
  jne .off
  lea rcx, [rbx + 8]
  call want
  test eax, eax
  jz .unwanted
  lea rcx, [rbx + 8]
  mov edx, [rbx]
  call link_alien                                 ; an address of B2R's own side: not the LAN's
  test eax, eax
  jnz .unwanted
  lea rcx, [rbx + 8]
  mov edx, [rbx]
  sub edx, 4
  mov r8d, RX_GOOD
  call rx
  test eax, eax
  jz .out                                         ; no buffer yet: it waits
  inc qword [g_net_taken]
  jmp .pop
.unwanted:
  inc qword [g_net_unwanted]
  jmp .pop
.off:
  inc qword [g_net_off]
.pop:
  call net_rx_pop
  jmp .next
.out:
  BACK 32, rbx
