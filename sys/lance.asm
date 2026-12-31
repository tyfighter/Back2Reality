;
; lance.asm - the IO3 board's Ethernet: an AMD Am7990 LANCE, its descriptor ("ring") RAM and the
; Ethernet address ID PROM; its wire leads to B2R's own machine (host/link.asm), and with B2R
; --ether to the host's network (host/net.asm)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Where everything is (IRIX clover2.h; the IRIX 6.2 diagnostics' ide.IP17 io 11-13, read
;  2026-11-14; IRIX 5.3's IO3 Ethernet driver, et3_*, read 2026-12-14, uses the same addresses,
;  mapper entries and init sequence; ioboard.asm routes these addresses here when the board file
;  sets BOARD_LANCE, every board since 2026-12-14):
;
;    RDP   0x17fc0000  data bits 15:0 (the halfword at 0x17fc0002): the CSR that RAP selects
;    RAP   0x17fc0008  data bits 15:0: the register address, 2 bits (clover2.h 174-176)
;    ID PROM 0x17ff0000 + 8 i, i < 32: byte i in data bits 15:8; bits 7:0 of each word are the
;          INTRDBE status (clover2.h 214-217, 573-581): EBE (bit 2) is active low, so it reads 1
;          ("no DMA bus error", ide's check at 0xa0137074); the other status bits read 0 (GUESS)
;    ring RAM 0x17ff4000-0x17ff7fff: 2048 halfwords, the CPU's halfword k at 0x17ff4000 + 8 k
;          (data bits 31:16; plain storage in ioboard.asm's io_store, clover2.h 178).  The LANCE
;          sees halfword k at address 0x800000 + 2 k.  INFERRED from ide's io 13, which puts its
;          init block at CPU 0xb7ff6000 for IADR 0x800800, its receive ring at 0xb7ff4000 for
;          0x800000 and its transmit ring at 0xb7ff5000 for 0x800400.  Mirrored (GUESS).
;    memory: a LANCE address with bit 23 clear goes through the IO board's mapper, entry 0x1e00
;          + A[19:12]: pa = entry << 12 | A[11:0] (clover2.h IO3BASE1_ENETMAPREG 7680, 256
;          entries).  A[22:20] are ignored (GUESS).
;    reset MODE3 (byte 0x17f40003) bit 0, ET_NRESET: 1 holds the LANCE in reset on IO3 (INFERRED:
;          ide's io 11 and io 13 set it, then clear it before programming the chip)
;    interrupt the LANCE's INTR pin reads as vector 0's status bit 2 (1 = asserted) and is IO3
;          interrupt levels 0 (shared with the SCSI controllers) and 10 (ENET).
;
;  The ID PROM holds the station address in reverse order: byte 5 is the first byte on the wire
;  (ide io 11 wants idprom[5..3] = 08 00 69, SGI's prefix, and the 32 bytes to sum to 0 mod 256;
;  io 13 builds PADR[15:0] = idprom[4] << 8 | idprom[5]; IRIX 5.3's driver wants byte 5 to be
;  0x08).  Bytes 6-30 are 0 and byte 31 is the checksum (GUESS: which byte holds it is unknown;
;  nothing read so far checks).  The address is 08:00:69:BB:00:01, BB the board's number (0x17
;  on the IP17, 0x15, 0x13, 0x07 on the Power Series boards, 0x19 on the IP19, whose EPC has it in a
;  PROM of its own, sys/io4.asm: any SGI-prefixed address will do), or
;  b2r --mac's (lance_set_mac): two emulators on one network need different addresses.
;
;  The Am7990 (AMD's data sheet, as remembered, and what ide io 11-13 need; the CSR0 bits, the
;  logical address filter's hash and the runt rule checked against AMD's Am7990 technical manual
;  of 1986, 2026-12-14):
;    CSR0  ERR 15 = BABL|CERR|MISS|MERR, BABL 14, CERR 13, MISS 12, MERR 11, RINT 10, TINT 9,
;          IDON 8 (all write 1 to clear), INTR 7 = BABL|MISS|MERR|RINT|TINT|IDON, INEA 6 (read /
;          write), RXON 5, TXON 4, TDMD 3, STOP 2, STRT 1, INIT 0.  The INTR pin = INTR & INEA.
;          Writing STOP stops everything (CSR0 = STOP alone); INIT reads the initialization block
;          and sets IDON; STRT turns the receiver and transmitter on (unless MODE's DRX / DTX).
;    CSR1, CSR2  the initialization block's address: IADR[15:0], IADR[23:16] in CSR2 bits 7:0.
;          CSR3: BSWP 2 (data bytes in big-endian order), ACON 1, BCON 0.  CSR1-3 are written
;          only while STOP is set (data sheet) and read back as stored.
;    The initialization block, 12 words: MODE, PADR (3 words, PADR[7:0] the first byte on the
;    wire), LADRF (4 words), RDRA[15:0], RLEN 15:13 | RDRA[23:16], TDRA[15:0], TLEN 15:13 |
;    TDRA[23:16].  MODE: DRX 0, DTX 1, LOOP 2, DTCR 3, INTL 6, PROM 15.
;    Descriptors, 4 words at ring base + 8 i: RMD0 / TMD0 the buffer address [15:0]; RMD1 / TMD1
;    OWN 15, ERR 14, STP 9, ENP 8, the address [23:16] in bits 7:0; RMD2 / TMD2 the buffer size as
;    a negative 12-bit count (bits 15:12 all 1); RMD3 the message length; TMD3 the transmit errors.
;    Descriptors and the initialization block are 16-bit words, never swapped; with BSWP the
;    buffers hold the frame's bytes in wire order (the byte at the lowest address first).
;
;  The model.  A frame sent in normal mode goes to B2R's own machine first (host/link.asm,
;  192.0.2.254: link_tx), which keeps what is for that side of the wire.  The rest goes nowhere, or
;  with b2r --ether (host/net.asm: a host adapter, through Npcap) out on the host's network
;  without an FCS (the adapter adds its own; with DTCR the CPU's last 4 bytes are taken for it and
;  left off).  The frames from both come in through lance_tick, B2R's own first; one from the
;  host's network that has an address of the other side's in it is dropped (link_alien).  No
;  collisions, no loss of carrier, no 10 Mbit/s: TMD3 = 0, and the descriptor goes back at once.  In
;  loopback (MODE.LOOP; internal or external alike) a frame comes back to the receiver with its FCS
;  (the Ethernet CRC-32, low byte first on the wire) unless DTCR, and the wire isn't heard.  The
;  receiver takes a frame for PADR, a broadcast, a multicast whose bit of the logical address filter
;  is set, or with PROM anything (lance_want).  The filter's bit is the top 6 bits of the CRC-32's
;  register over the destination address, not complemented (net_crc; the manual's appendix B; IRIX
;  5.3's kernel hashes the same way, its function at 0x800fba40).  A frame from the wire whose first
;  descriptor isn't the LANCE's waits (in host/link.asm's queue, host/net.asm's ring) for the CPU to
;  hand one over: the chip would lose it and set MISS, but this wire delivers faster than 10 Mbit/s,
;  and a guest would lose frames the real machine wouldn't have been sent that fast.  While the
;  receiver is off they are dropped (counted).  The transmitter polls its ring from lance_tick (the
;  chip polls every 1.6 ms; ide's io 13 never writes TDMD) and on TDMD; INIT and the transfers
;  complete at once (ide's io 11 allows 200 CSR0 reads for IDON).  No memory errors or babble are
;  modelled; a buffer outside RAM reads 0 and is dropped (GUESS: MERR isn't raised).  A frame that
;  needs a further receive descriptor the CPU hasn't handed over is lost with MISS (GUESS: the chip
;  sets BUFF in the last descriptor; IRIX's buffers take a whole frame).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

%if BOARD_LANCE                                   ; (a board without it: nothing here)

default rel
bits 64

global lance_read, lance_write, lance_reset_pin, lance_tick, lance_idprom, g_lance_irq
global lance_set_mac, lance_attach, lance_board_mac
extern io_store_ptr, io_map_ptr
extern net_open, net_filter, net_crc, net_tx, net_tx_room, net_tx_kick, net_rx_peek, net_rx_pop
extern g_net_on, g_net_taken, g_net_unwanted, g_net_off
extern link_tx, link_tick, link_alien, link_rx_peek, link_rx_pop, link_rx_drop
extern mt_work                                    ; (sys/mt.asm)
%if BOARD_DMA_SNOOP
extern l2_dma, l2_written
%endif

L_BABL      equ 0x4000
L_CERR      equ 0x2000
L_MISS      equ 0x1000
L_MERR      equ 0x0800
L_RINT      equ 0x0400
L_TINT      equ 0x0200
L_IDON      equ 0x0100
L_INTR      equ 0x0080
L_INEA      equ 0x0040
L_RXON      equ 0x0020
L_TXON      equ 0x0010
L_TDMD      equ 0x0008
L_STOP      equ 0x0004
L_STRT      equ 0x0002
L_INIT      equ 0x0001
L_W1C       equ L_BABL | L_CERR | L_MISS | L_MERR | L_RINT | L_TINT | L_IDON
L_INTRSRC   equ L_BABL | L_MISS | L_MERR | L_RINT | L_TINT | L_IDON
L_ERRSRC    equ L_BABL | L_CERR | L_MISS | L_MERR

M_DRX       equ 0x0001
M_DTX       equ 0x0002
M_LOOP      equ 0x0004
M_DTCR      equ 0x0008
M_PROM      equ 0x8000

D_OWN       equ 0x8000
D_ERR       equ 0x4000
D_STP       equ 0x0200
D_ENP       equ 0x0100

RING_OFF    equ 0x3f4000                          ; the ring RAM in io_store (0x17ff4000)
FRAME_MAX   equ 1536                              ; the longest frame gathered (Ethernet: 1518)

; the ID PROM (above): 08:00:69:BB:00:01, reversed, checksum in byte 31 (b2r --mac: another).
; BB is the board's: 0x07, 0x13, 0x15, 0x17, 0x19 (board_t.mac3, put in by lance_board_mac).
MAC0 equ 0x08
MAC1 equ 0x00
MAC2 equ 0x69
MAC3 equ 0x00
MAC4 equ 0x00
MAC5 equ 0x01

section .data
align 16
lance_idprom:
  db MAC5, MAC4, MAC3, MAC2, MAC1, MAC0
  times 25 db 0
  db (0x100 - ((MAC0 + MAC1 + MAC2 + MAC3 + MAC4 + MAC5) & 0xff)) & 0xff
csr0:       dd L_STOP
g_lance_irq: dd 0

section .bss
alignb 16
csr1:       resd 1
csr2:       resd 1
csr3:       resd 1
rap:        resd 1
in_reset:   resd 1
mode:       resd 1
ladrf:      resq 1
padr:       resb 8                                ; the station address, wire order
rdra:       resd 1                                ; the receive ring (24 bits) and its length
rlen:       resd 1
tdra:       resd 1                                ; the transmit ring and its length
tlen:       resd 1
ridx:       resd 1                                ; the next descriptor of each ring
tidx:       resd 1
frame_len:  resd 1
frame:      resb FRAME_MAX + 4
rx_src:     resq 1                                ; lance_rx's frame
rx_len:     resd 1                                ; ... and its length
tx_queued:  resd 1                                ; lance_tx put frames in the wire's send ring

section .text

; ── the LANCE's view of memory ──────────────────────────────────────────────────────────────────

; rax = the host address of guest byte A (ecx, a 24-bit LANCE address) or 0 (outside RAM).  Ring
; RAM addresses (bit 23) are the halfword's two bytes: the even address is bits 15:8 (GUESS: the
; ring RAM's byte lanes are only reached by buffers there, which nobody uses).  Clobbers rdx, r8.
lance_byte_addr:
  test ecx, 0x800000
  jnz .ring
  mov eax, ecx
  shr eax, 12
  movzx eax, al
  add eax, 0x1e00                                 ; the mapper entry
  mov r8, [io_map_ptr]
  movzx eax, word [r8 + rax*2]
  shl eax, 12
  mov edx, ecx
  and edx, 0xfff
  or eax, edx                                     ; pa
  cmp eax, [g_ram_size]
  jae .none
  xor eax, 3                                      ; guest byte -> host byte (r3k.inc section 2)
  add rax, [g_ram]
  ret
.ring:
  mov eax, ecx
  shr eax, 1
  and eax, 0x7ff                                  ; halfword k
  mov r8, [io_store_ptr]
  lea rax, [r8 + RING_OFF + rax*8 + 2]            ; its host u16 (guest bits 31:16 of the word)
  test ecx, 1
  jnz .lo
  inc rax                                         ; the even byte: bits 15:8
.lo:
  ret
.none:
  xor eax, eax
  ret

; eax = the 16-bit word at LANCE address ecx (even): ring RAM, or the big-endian halfword in
; memory (0 outside RAM).  Clobbers rcx, rdx, r8.
lance_rd16:
  test ecx, 0x800000
  jnz .ring
  push rcx
  call lance_byte_addr
  pop rcx
  test rax, rax
  jz .zero
  movzx edx, byte [rax]                           ; guest byte A: the high byte
  xor rax, 1                                      ; guest byte A + 1 (A even: same host word)
  movzx eax, byte [rax]
  shl edx, 8
  or eax, edx
  ret
.ring:
  mov eax, ecx
  shr eax, 1
  and eax, 0x7ff
  mov r8, [io_store_ptr]
  movzx eax, word [r8 + RING_OFF + rax*8 + 2]
  ret
.zero:
  xor eax, eax
  ret

; lance_wr16(ecx = LANCE address (even), edx = the word).  Clobbers rax, rcx, rdx, r8, r9.
lance_wr16:
  mov r9d, edx
  test ecx, 0x800000
  jnz .ring
  push rcx
  call lance_byte_addr
  pop rcx
  test rax, rax
  jz .out
%if BOARD_DMA_SNOOP
  push rax
  push r9
  sub rsp, 40
  lea r8, [g_ram]
  mov rdx, rax
  sub rdx, [r8]
  xor edx, 3
  mov ecx, edx
  and ecx, ~15
  mov edx, 1
  call l2_dma                                     ; (the CPUs' copies of the line: written)
  add rsp, 40
  pop r9
  pop rax
%endif
  mov edx, r9d
  shr edx, 8
  mov [rax], dl
  xor rax, 1
  mov [rax], r9b
%if BOARD_DMA_SNOOP
  lea r8, [g_ram]
  mov rcx, rax
  sub rcx, [r8]
  and ecx, ~3
  mov edx, 4
  sub rsp, 40
  call l2_written
  add rsp, 40
%endif
.out:
  ret
.ring:
  mov eax, ecx
  shr eax, 1
  and eax, 0x7ff
  mov r8, [io_store_ptr]
  mov [r8 + RING_OFF + rax*8 + 2], r9w
  ret

; ── CSR0 and the interrupt pin ──────────────────────────────────────────────────────────────────

; csr0's ERR and INTR from their sources, and the pin.  Clobbers rax, rcx.
lance_status:
  mov eax, [csr0]
  and eax, ~(0x8000 | L_INTR)
  test eax, L_ERRSRC
  jz .e
  or eax, 0x8000
.e:
  test eax, L_INTRSRC
  jz .i
  or eax, L_INTR
.i:
  mov [csr0], eax
  xor ecx, ecx
  test eax, L_INTR
  jz .p
  test eax, L_INEA
  setnz cl
.p:
  mov [g_lance_irq], ecx
  ret

; the whole chip stopped: CSR0 = STOP, the pin down (also the reset pin, and CSR0's STOP)
lance_stop:
  mov dword [csr0], L_STOP
  mov dword [g_lance_irq], 0
  ret

; INIT: the 12-word initialization block at IADR.  Clobbers rax, rcx, rdx, r8, r9-r11.
lance_init_block:
  push rbx
  push rsi
  mov ebx, [csr2]
  movzx ebx, bl
  shl ebx, 16
  mov eax, [csr1]
  and eax, 0xfffe
  or ebx, eax                                     ; IADR
  mov ecx, ebx
  call lance_rd16
  mov [mode], eax
  xor esi, esi                                    ; PADR: 3 words, low byte first on the wire
.padr:
  lea ecx, [rbx + 2 + rsi*2]
  call lance_rd16
  lea r8, [padr]
  mov [r8 + rsi*2], ax
  inc esi
  cmp esi, 3
  jb .padr
  xor esi, esi                                    ; LADRF: 4 words
.ladrf:
  lea ecx, [rbx + 8 + rsi*2]
  call lance_rd16
  lea r8, [ladrf]
  mov [r8 + rsi*2], ax
  inc esi
  cmp esi, 4
  jb .ladrf
  lea ecx, [rbx + 16]                             ; RDRA, RLEN
  call lance_rd16
  mov esi, eax
  lea ecx, [rbx + 18]
  call lance_rd16
  mov edx, eax
  movzx edx, dl
  shl edx, 16
  and esi, 0xfff8
  or esi, edx
  mov [rdra], esi
  shr eax, 13
  and eax, 7
  mov ecx, eax
  mov eax, 1
  shl eax, cl
  mov [rlen], eax
  lea ecx, [rbx + 20]                             ; TDRA, TLEN
  call lance_rd16
  mov esi, eax
  lea ecx, [rbx + 22]
  call lance_rd16
  mov edx, eax
  movzx edx, dl
  shl edx, 16
  and esi, 0xfff8
  or esi, edx
  mov [tdra], esi
  shr eax, 13
  and eax, 7
  mov ecx, eax
  mov eax, 1
  shl eax, cl
  mov [tlen], eax
  and dword [ridx], 0
  and dword [tidx], 0
  cmp dword [g_net_on], 0                         ; the wire's capture filter: this station's
  je .nonet                                       ; frames (host/net.asm)
  lea rcx, [padr]
  mov edx, [mode]
  and edx, M_PROM
  call net_filter
.nonet:
  pop rsi
  pop rbx
  ret

; ── the CPU's side ─────────────────────────────────────────────────────────────────────────────

;
; u32 lance_read(u32 which ecx): 0 RDP (the CSR RAP selects), 1 RAP.  The value in bits 15:0.
;
lance_read:
  sub rsp, 40
  test ecx, ecx
  jnz .rap
  cmp dword [in_reset], 0
  jne .reset
  mov eax, [rap]
  test eax, eax
  jnz .csrn
  call lance_status
  mov eax, [csr0]
  jmp .out
.csrn:
  lea rcx, [csr1]
  mov eax, [rcx + rax*4 - 4]                      ; csr1, csr2, csr3
  jmp .out
.reset:
  mov eax, L_STOP
  jmp .out
.rap:
  mov eax, [rap]
.out:
  movzx eax, ax
  add rsp, 40
  ret

;
; void lance_write(u32 which ecx, u32 value edx): 0 RDP, 1 RAP (value in bits 15:0)
;
lance_write:
  push rbx
  sub rsp, 32
  movzx edx, dx
  test ecx, ecx
  jnz .rap
  cmp dword [in_reset], 0
  jne .out                                        ; (held in reset: GUESS, ignored)
  mov eax, [rap]
  test eax, eax
  jz .csr0
  test dword [csr0], L_STOP                       ; CSR1-3: only while stopped (data sheet)
  jz .out
  lea rcx, [csr1]
  mov [rcx + rax*4 - 4], edx
  jmp .out
.csr0:
  mov ebx, edx
  test ebx, L_STOP
  jz .run
  call lance_stop                                 ; STOP has precedence over everything
  jmp .out
.run:
  mov eax, ebx                                    ; write 1 to clear, INEA as written
  and eax, L_W1C
  not eax
  and eax, [csr0]
  and eax, ~L_INEA
  mov ecx, ebx
  and ecx, L_INEA
  or eax, ecx
  mov [csr0], eax
  test ebx, L_INIT
  jz .strt
  call lance_init_block
  mov eax, [csr0]
  and eax, ~L_STOP
  or eax, L_INIT | L_IDON
  mov [csr0], eax
.strt:
  test ebx, L_STRT
  jz .tdmd
  mov eax, [csr0]
  and eax, ~(L_STOP | L_RXON | L_TXON)
  or eax, L_STRT
  test dword [mode], M_DRX
  jnz .notrx
  or eax, L_RXON
.notrx:
  test dword [mode], M_DTX
  jnz .nottx
  or eax, L_TXON
.nottx:
  mov [csr0], eax
.tdmd:
  test ebx, L_TDMD
  jz .status
  call lance_tx                                   ; (TDMD itself reads back 0: done at once)
  call mt_work                                    ; (what it asked B2R's own machine: lance_tick)
.status:
  call lance_status
.out:
  BACK 32, rbx
.rap:
  and edx, 3
  mov [rap], edx
  jmp .out

;
; void lance_reset_pin(u32 asserted ecx): MODE3 bit 0.  While asserted the chip is stopped.
;
lance_reset_pin:
  mov [in_reset], ecx
  test ecx, ecx
  jz .out
  call lance_stop
  mov dword [csr3], 0
  mov dword [rap], 0
.out:
  ret

;
; void lance_tick(): the transmitter's poll of its ring, B2R's own machine's turn, and the frames
; the wire brought
;
lance_tick:
  sub rsp, 40
  test dword [csr0], L_TXON
  jz .link
  call lance_tx
.link:
  lea rcx, [padr]
  call link_tick
  call lance_rx_wire
  call lance_status
  add rsp, 40
  ret

;
; u32 lance_attach(rcx = a host adapter's name, or "auto"): the LANCE's wire on that adapter
; (b2r --ether; host/net.asm), with the ID PROM's station address.  0 when attached, else
; the reason is in the log.
;
lance_attach:
  sub rsp, 56
  lea r8, [lance_idprom]
  lea rdx, [rsp + 40]
%assign i 0
%rep 6
  mov al, [r8 + 5 - i]
  mov [rdx + i], al
%assign i i + 1
%endrep
  call net_open
  add rsp, 56
  ret

;
; void lance_set_mac(rcx = 6 bytes, wire order): the ID PROM's station address (b2r --mac),
; before the guest runs
;
; void lance_board_mac(): the default address, 08:00:69:BB:00:01 with the run's board's BB
lance_board_mac:
  sub rsp, 40
  mov dword [rsp + 32], MAC0 | (MAC1 << 8) | (MAC2 << 16)
  mov eax, [g_board + board_t.mac3]
  mov [rsp + 35], al
  mov byte [rsp + 36], MAC4
  mov byte [rsp + 37], MAC5
  lea rcx, [rsp + 32]
  call lance_set_mac
  add rsp, 40
  ret

lance_set_mac:
  lea r8, [lance_idprom]
  xor edx, edx
%assign i 0
%rep 6
  movzx eax, byte [rcx + i]
  mov [r8 + 5 - i], al
  add edx, eax
%assign i i + 1
%endrep
  neg edx
  mov [r8 + 31], dl                               ; (the 32 bytes sum to 0)
  ret

; ── transmit and receive ───────────────────────────────────────────────────────────────────────

; send every frame the CPU has handed over (descriptors with OWN, from tidx).  Clobbers the
; volatile registers.
lance_tx:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  test dword [csr0], L_TXON
  jz .done
.frame:
  mov ebx, [tidx]
  mov ecx, ebx
  shl ecx, 3
  add ecx, [tdra]
  mov r12d, ecx                                   ; the first descriptor of the frame
  add ecx, 2
  call lance_rd16
  test eax, D_OWN
  jz .done                                        ; nothing handed over
  test dword [mode], M_LOOP
  jnz .room
  cmp dword [g_net_on], 0
  je .room
  call net_tx_room
  test eax, eax
  jz .done                                        ; the wire's send ring is full: the next poll
.room:
  and dword [frame_len], 0
.desc:                                            ; gather this descriptor's buffer
  mov ecx, r12d
  add ecx, 2
  call lance_rd16
  mov r13d, eax                                   ; TMD1
  mov ecx, r12d
  call lance_rd16
  mov esi, r13d
  movzx esi, sil
  shl esi, 16
  or esi, eax                                     ; the buffer
  mov ecx, r12d
  add ecx, 4
  call lance_rd16
  neg eax
  and eax, 0xfff                                  ; the byte count (0: 4096)
  jnz .count
  mov eax, 0x1000
.count:
  mov edi, eax
.byte:
  test edi, edi
  jz .given
  mov ecx, esi
  test dword [csr3], 4                            ; BSWP: wire order; else the bytes of each
  jnz .bs                                         ; 16-bit word swapped (GUESS)
  xor ecx, 1
.bs:
  call lance_byte_addr
  xor edx, edx
  test rax, rax
  jz .zb
  movzx edx, byte [rax]
.zb:
  mov eax, [frame_len]
  cmp eax, FRAME_MAX
  jae .full
  lea rcx, [frame]
  mov [rcx + rax], dl
  inc dword [frame_len]
.full:
  inc esi
  dec edi
  jmp .byte
.given:                                           ; the descriptor goes back to the CPU
  mov edx, r13d
  and edx, ~(D_OWN | D_ERR)
  mov ecx, r12d
  add ecx, 2
  call lance_wr16
  mov ecx, r12d
  add ecx, 6
  xor edx, edx
  call lance_wr16                                 ; TMD3: no errors
  inc ebx
  mov eax, [tlen]
  dec eax
  and ebx, eax
  mov [tidx], ebx
  test r13d, D_ENP
  jnz .sent
  mov ecx, ebx                                    ; the frame goes on in the next descriptor
  shl ecx, 3
  add ecx, [tdra]
  mov r12d, ecx
  add ecx, 2
  call lance_rd16
  test eax, D_OWN
  jnz .desc                                       ; (not handed over yet: GUESS, the frame ends)
.sent:
  or dword [csr0], L_TINT
  test dword [mode], M_LOOP
  jnz .loop
  mov r13d, [frame_len]
  test dword [mode], M_DTCR
  jz .wire
  sub r13d, 4                                     ; DTCR: the CPU's FCS ends the frame; nobody here
  jle .frame                                      ; looks at it, and the adapter makes its own
.wire:
  lea rcx, [frame]
  mov edx, r13d
  call link_tx                                    ; B2R's own machine
  test eax, eax
  jnz .frame                                      ; (for that side of the wire only)
  cmp dword [g_net_on], 0
  je .frame                                       ; there is no other: gone
  lea rcx, [frame]
  mov edx, r13d
  call net_tx
  mov dword [tx_queued], 1
  jmp .frame
.loop:
  test dword [mode], M_DTCR
  jnz .nofcs
  call lance_fcs                                  ; the transmitter's FCS
.nofcs:
  test dword [csr0], L_RXON
  jz .frame
  cmp dword [frame_len], 6
  jb .frame
  lea rcx, [frame]
  call lance_want
  test eax, eax
  jz .frame
  lea rcx, [frame]
  mov edx, [frame_len]
  call lance_rx
  test eax, eax
  jnz .frame
  or dword [csr0], L_MISS                         ; no buffer: the frame is lost
  jmp .frame
.done:
  cmp dword [tx_queued], 0
  je .nokick
  and dword [tx_queued], 0
  call net_tx_kick                                ; (the send thread: the frames queued)
.nokick:
  BACK 32, rbx, rsi, rdi, r12, r13

; append the Ethernet CRC-32 of frame[0, frame_len) to the frame, low byte first.  Clobbers
; rax, rcx, rdx, r8, r9.
lance_fcs:
  lea rcx, [frame]
  mov edx, [frame_len]
  call net_crc
  not eax
  mov ecx, [frame_len]
  cmp ecx, FRAME_MAX
  ja .out
  lea r8, [frame]
  mov [r8 + rcx], eax                             ; little-endian: the low byte first
  add dword [frame_len], 4
.out:
  ret

; eax = 1 when the receiver takes a frame for the destination address at rcx (6 bytes): PROM,
; PADR, a broadcast, or a multicast whose logical address filter bit is set (the header comment).
; Clobbers rcx, rdx, r8, r9.
lance_want:
  test dword [mode], M_PROM
  jnz .yes
  mov eax, [rcx]
  cmp eax, [padr]
  jne .notme
  mov ax, [rcx + 4]
  cmp ax, [padr + 4]
  je .yes                                         ; for this station
.notme:
  test byte [rcx], 1
  jz .no                                          ; someone else's
  cmp dword [rcx], -1
  jne .hash
  cmp word [rcx + 4], -1
  je .yes                                         ; broadcast
.hash:
  mov edx, 6
  call net_crc
  shr eax, 26
  mov rdx, [ladrf]
  bt rdx, rax
  setc al
  movzx eax, al
  ret
.yes:
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; the frames the wire brought (host/link.asm's queue, then host/net.asm's receive ring), into the
; receive ring while the CPU has handed over buffers for them.  Clobbers the volatile registers.
lance_rx_wire:
  push rbx
  sub rsp, 32
  test dword [csr0], L_RXON
  jz .deaf
  test dword [mode], M_LOOP                       ; (in loopback only the transmitter is heard)
  jz .link
.deaf:
  call link_rx_drop
  jmp .lan
.link:
  call link_rx_peek
  test rax, rax
  jz .lan
  mov rbx, rax                                    ; its length (with the FCS), the frame at +8
  lea rcx, [rbx + 8]
  call lance_want
  test eax, eax
  jz .link_pop
  lea rcx, [rbx + 8]
  mov edx, [rbx]
  call lance_rx
  test eax, eax
  jz .out                                         ; no buffer yet: it waits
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
  test dword [csr0], L_RXON
  jz .off
  test dword [mode], M_LOOP
  jnz .off
  lea rcx, [rbx + 8]
  call lance_want
  test eax, eax
  jz .unwanted
  lea rcx, [rbx + 8]
  mov edx, [rbx]
  call link_alien                                 ; an address of B2R's own side: not the LAN's
  test eax, eax
  jnz .unwanted
  lea rcx, [rbx + 8]
  mov edx, [rbx]
  call lance_rx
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

; u32 lance_rx(rcx = a frame the receiver takes, edx = its length with the FCS): into the receive
; ring at ridx.  0 when the CPU hasn't handed over the first descriptor (nothing stored: the
; caller loses the frame or keeps it), else 1.  Clobbers the volatile registers.
lance_rx:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov [rx_src], rcx
  mov [rx_len], edx
  xor r13d, r13d                                  ; bytes stored
  xor r14d, r14d                                  ; 1 after the first descriptor
.desc:
  mov ebx, [ridx]
  mov ecx, ebx
  shl ecx, 3
  add ecx, [rdra]
  mov r12d, ecx                                   ; this descriptor
  add ecx, 2
  call lance_rd16
  test eax, D_OWN
  jnz .owned
  test r14d, r14d
  jz .nobuf
  or dword [csr0], L_MISS                         ; the frame's next buffer: lost
  jmp .done
.owned:
  mov edi, eax                                    ; RMD1
  mov ecx, r12d
  call lance_rd16
  mov esi, edi
  movzx esi, sil
  shl esi, 16
  or esi, eax                                     ; the buffer
  mov ecx, r12d
  add ecx, 4
  call lance_rd16
  neg eax
  and eax, 0xfff
  jnz .size
  mov eax, 0x1000
.size:
  mov ebx, eax                                    ; its size
.byte:
  test ebx, ebx
  jz .filled
  cmp r13d, [rx_len]
  jae .filled
  mov ecx, esi
  test dword [csr3], 4
  jnz .bs
  xor ecx, 1
.bs:
  call lance_byte_addr
  test rax, rax
  jz .skip
%if BOARD_DMA_SNOOP
  test esi, 15
  jz .snoop
  test r13d, r13d
  jnz .snooped
.snoop:
  push rax
  sub rsp, 8
  lea r8, [g_ram]
  mov rcx, rax
  sub rcx, [r8]
  xor ecx, 3
  and ecx, ~15
  mov edx, 1
  call l2_dma
  add rsp, 8
  pop rax
.snooped:
%endif
  mov r8, [rx_src]
  mov cl, [r8 + r13]
  mov [rax], cl
%if BOARD_DMA_SNOOP
  lea ecx, [rsi + 1]                              ; a line's last byte, or the buffer's, or the frame's:
  test ecx, 15                                    ; what there is of the line is there
  jz .there
  cmp ebx, 1
  je .there
  lea ecx, [r13 + 1]
  cmp ecx, [rx_len]
  jb .skip
.there:
  lea r8, [g_ram]
  mov rcx, rax
  sub rcx, [r8]
  and ecx, ~15
  mov edx, 16
  call l2_written
%endif
.skip:
  inc esi
  inc r13d
  dec ebx
  jmp .byte
.filled:
  mov edx, edi                                    ; RMD1: STP on the first, ENP on the last
  movzx edx, dl
  test r14d, r14d
  jnz .notfirst
  or edx, D_STP
.notfirst:
  mov r14d, 1
  cmp r13d, [rx_len]
  jb .more
  or edx, D_ENP
  mov ecx, r12d
  add ecx, 6
  push rdx
  sub rsp, 8
  mov edx, [rx_len]
  call lance_wr16                                 ; RMD3: the message length (with the FCS)
  add rsp, 8
  pop rdx
  mov ecx, r12d
  add ecx, 2
  call lance_wr16
  call .next
  or dword [csr0], L_RINT
  jmp .done
.more:
  mov ecx, r12d
  add ecx, 2
  call lance_wr16
  call .next
  jmp .desc
.next:
  mov eax, [ridx]
  inc eax
  mov ecx, [rlen]
  dec ecx
  and eax, ecx
  mov [ridx], eax
  ret
.nobuf:
  xor eax, eax
  jmp .out
.done:
  mov eax, 1
.out:
  BACK 40, rbx, rsi, rdi, r12, r13, r14

%endif ; BOARD_LANCE
