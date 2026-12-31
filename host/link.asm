;
; link.asm - B2R itself as a machine on the guest's Ethernet: ARP, IP, ping, TCP connections to
; the guest's own servers, for what the emulator does inside IRIX (host/copy.asm: files in and out),
; and UDP for what IRIX asks of B2R (host/nfs.asm: the shared folders).  docs/files.md "The link"
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The LANCE's wire has a second machine on it, 192.0.2.254, and that machine is this module: the
;  guest's frames for it are taken here (link_tx, from sys/lance.asm's transmitter) and what it
;  says goes into a queue that the LANCE receives from (link_rx_peek, link_rx_pop).  No adapter,
;  driver, socket or setting of Windows has a part in it, so no other program on the host and no
;  machine anywhere can see or reach that address.  192.0.2.0/24 is set aside for documentation
;  (RFC 5737), so no real machine has an address of it; IRIX's own default, 192.0.2.1, is one.
;
;  With --ether the same wire leads to the host's LAN, and nothing of this may get out or in:
;  what the guest sends to an address of 192.0.2.0/24, or from one, stays here, whether it is for
;  this machine or for nobody (link_tx says so), and a frame of the LAN's that has such an address
;  in it is dropped (link_alien).  The exception: a guest at 192.0.2.1 that asks the LAN's DHCP
;  server for an address may say where it is.  (SGI's client says 0.0.0.0, in 6.5.5.)
;
;  The guest's address is whatever it writes from: 192.0.2.1 for an IRIX without a network, its
;  own for one on a LAN.  That one needs a route to 192.0.2.254 over its Ethernet, and either
;  needs the interface up: one small script in IRIX, docs/files.md "Setting a guest up".
;
;  Who runs what.  All of the protocol runs where the LANCE does: in lance_tick and the CPU's
;  stores to the chip, so under the device lock, one thread at a time, on the devices' clock
;  (docs/timing.md).  A connection's user is a host thread (link_open, link_put, link_get,
;  link_shut, link_close, link_wait), which shares with it a tc_t (host/link.inc): two rings of
;  bytes with a count for each end, and every field written by one side only.  x86 keeps stores in
;  order, so what a count covers is there when the count is seen.  Nothing the user does waits for
;  the link, and the link never waits for the user.
;
;  TCP as this side of a connection needs it: the side that asks (SYN), one stream each way.
;    - No frame is ever lost between here and the guest's receive ring (a frame waits in the queue
;      until the LANCE has a buffer), only inside IRIX, when it has no memory for one.  So there is
;      no congestion window: what the guest's window allows is sent.  What isn't acknowledged in
;      time is sent again from there on, after three repeated acknowledgements the first segment.
;    - A segment that comes out of order is dropped and the last acknowledgement repeated: the
;      guest sends it again (its frames come here in order, so that is rare).
;    - A segment is as long as the guest's MSS allows, or the last there is, or half the window;
;      the last waits while others are on the way, unless the stream ends with it (Nagle), or its user
;      doesn't want that (tc_t.prompt): IRIX may take 200 ms to say that it has got something.
;    - An acknowledgement goes with a segment of ours when there is one; by itself for every second
;      full segment, for a pushed one, and after ACK_LATE at the latest.
;    - A window that has closed is asked about again every .rto (a byte of what waits).
;    - Nobody is kept waiting for a connection that has ended properly: a late segment for it gets
;      a reset, as any stray one does.  The ports on our side go round, so a new connection doesn't
;      meet the old one's remains in the guest (TIME_WAIT).
;
;  UDP is for two ports, 111 and 2049, whose datagrams go to one server thread (link_udp).  IRIX
;  sends 8 KB of a file in one datagram, so in six pieces: they are put together here, in any order,
;  each in its place (ud_t.map says which eights of bytes have come), and an answer goes out in pieces
;  too, all of them at once or later.
;    - Who gets no answer in time asks again, with the same number (RPC's xid).  A question that is
;      still being worked on is then dropped, and one that was answered gets the same answer again,
;      without the server: so nothing is removed or renamed twice.
;    - The answers say that they have no checksum (RFC 768 allows it): this wire changes nothing, and
;      the guest saves the time to check 8 KB.
;    - While a question is young, the guest's idle CPUs neither nap nor have their clock moved on
;      (link_pending; host/b2r.asm's dev_wait, skip_hold and system thread): the answer is there in
;      some 20 us, and a nap takes 500.
;    - Another port gets "port unreachable".
;
;  Every length and offset in a frame is the guest's word, and is checked before it is used; a frame
;  that doesn't add up is dropped.  test/linktest.py sends such frames, and plays a guest that
;  loses, repeats, reorders and delays.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "link.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global link_tx, link_alien, link_tick, link_rx_peek, link_rx_pop, link_rx_drop
global link_open, link_put, link_get, link_shut, link_close, link_wait
global link_udp, link_answer, link_wake, link_pending

extern g_node, g_cpu_hz                           ; (sys/machine.asm; g_dev_host, g_dev_now: sys.inc)
extern net_crc                                    ; (host/net.asm)
extern os_valloc                                  ; (sys/osutil.asm)
extern CreateEventA, SetEvent, WaitForSingleObject

; addresses as they lie in a packet, read as a dword
LINK_IP     equ 0xfe0200c0                        ; 192.0.2.254: this machine
LINK_NET    equ 0x000200c0                        ; 192.0.2.0/24
LINK_MASK   equ 0x00ffffff
GUEST_IP    equ 0x010200c0                        ; 192.0.2.1: the guest's, if it hasn't said
; this machine's station address, 02:00:00:42:32:52: of no maker's (bit 1 of the first byte), and "B2R"
MAC_LO      equ 0x42000002
MAC_HI      equ 0x5232

; a frame: Ethernet's header, then ARP's fields, or IP's, then what IP carries
F_DST       equ 0
F_SRC       equ 6
F_TYPE      equ 12
ET_ARP      equ 0x0608                            ; (0x0806 and 0x0800, as words here)
ET_IP       equ 0x0008
A_KIND      equ 14                                ; hardware type, protocol type,
A_LENS      equ 18                                ;   the lengths of their addresses
A_OP        equ 20
A_SHA       equ 22                                ; the sender's station and address
A_SPA       equ 28
A_THA       equ 32                                ; the target's
A_TPA       equ 38
A_END       equ 42
I_VER       equ 14
I_LEN       equ 16
I_ID        equ 18
I_FRAG      equ 20
I_TTL       equ 22
I_PROTO     equ 23
I_SUM       equ 24
I_SRC       equ 26
I_DST       equ 30
I_DATA      equ 34                                ; (ours have no options)
ETH_HEAD    equ 14
ETH_MIN     equ 60
IP_HEAD     equ 20
IP_MAX      equ 1500
; TCP's header, from its start
T_SPORT     equ 0
T_DPORT     equ 2
T_SEQ       equ 4
T_ACK       equ 8
T_OFF       equ 12
T_FLAGS     equ 13
T_WND       equ 14
T_SUM       equ 16
T_HEAD      equ 20
TF_FIN      equ 0x01
TF_SYN      equ 0x02
TF_RST      equ 0x04
TF_PSH      equ 0x08
TF_ACK      equ 0x10
PR_ICMP     equ 1
PR_TCP      equ 6
PR_UDP      equ 17
PORT_DHCP   equ 0x4300                            ; (67: a DHCP server's, as a word here)

QN          equ 128                               ; frames the queue for the LANCE holds (a power of 2)
SLOT        equ 1536                              ; one: its length with the FCS (dd), the frame at +8
CONNS       equ 8
MSS         equ 1460                              ; our segments, and the guest's
WND_MAX     equ 65535
WND_STEP    equ 16384                             ; the guest is told of a window this much further on
WAKE_PUT    equ TC_SEND / 4                       ; the user is woken for this much room,
WAKE_GOT    equ 16384                             ;   or this much to read
PORT_TOP    equ 1023                              ; our ports: 512 to 1023, which rshd asks of a caller
PORT_N      equ 512                               ;   (a power of 2)

; milliseconds
SYN_EVERY   equ 1000
SYN_TRIES   equ 7
RTO_FIRST   equ 1000
RTO_MAX     equ 8000
RTO_TRIES   equ 10                                ; (a minute and more)
ACK_LATE    equ 5
UD_PATIENCE equ 1000                              ; a datagram's pieces can be given up after this,
UD_REPEAT   equ 60000                             ;   and an answer isn't sent again after that
UD_YOUNG    equ 2                                 ; a question is young up to here

UD_LINGER   equ 300000                            ; TSC cycles (some 0.1 ms): the server looks out for
                                                  ;   the next question before it sleeps
IP_MF       equ 0x2000                            ; I_FRAG, turned round: more pieces come after it
IP_PIECE    equ (IP_MAX - IP_HEAD) & ~7           ; the bytes of a piece

section .bss
alignb 64
conns:      resb CONNS * tc_t_size
busy:       resd 1                                ; connections in use (link_open, link_close)
q_head:     resd 1                                ; frames put in the queue, and taken out of it
q_tail:     resd 1
known_ip:   resd 1                                ; the guest's address: it has written here from it,
seen_ip:    resd 1                                ;   or it writes to others from it
ip_id:      resd 1
ports:      resd 1                                ; connections made so far
            resd 1
now:        resq 1                                ; ms of the devices' clock
station:    resq 1                                ; the guest's station address (6 bytes)
ud_event:   resq 1                                ; set for the server when .waits is 1
ud_again:   resd 1                                ; answers to send once more
uq_sent:    resd 1                                ; of uq: answered, and that has gone out
alignb 64
uq_head:    resd 1                                ; uq: datagrams given to the server (the link's),
alignb 64
uq_done:    resd 1                                ;   and answered (the server's)
ud_waits:   resd 1                                ; 1: the server waits for ud_event
alignb 64
uq:         resd UDN                              ; places in uds, in the order they came
uds_ptr:    array UDN * ud_t_size
alignb 64
q_ptr:      array QN * SLOT

section .text

; ── frames to the guest ─────────────────────────────────────────────────────────────────────────

; rax = q_new(): room for a frame, or 0: the queue is full.  Clobbers rcx
q_new:
  mov ecx, [q_head]
  mov eax, ecx
  sub eax, [q_tail]
  cmp eax, QN
  jae .full
  and ecx, QN - 1
  imul ecx, ecx, SLOT
  mov rax, [q_ptr]
  lea rax, [rax + rcx + 8]
  ret
.full:
  xor eax, eax
  ret

; q_put(rcx = q_new's, edx = the frame's bytes, r8d = ET_*): it gets Ethernet's header, zeros up to
; Ethernet's shortest, and its FCS, and is for the LANCE to receive
q_put:
  push rbx
  push rdi
  sub rsp, 40
  mov rbx, rcx
  mov rax, [station]
  mov [rbx + F_DST], eax
  shr rax, 32
  mov [rbx + F_DST + 4], ax
  mov dword [rbx + F_SRC], MAC_LO
  mov word [rbx + F_SRC + 4], MAC_HI
  mov [rbx + F_TYPE], r8w
  cmp edx, ETH_MIN
  jae .long
  lea rdi, [rbx + rdx]
  mov ecx, ETH_MIN
  sub ecx, edx
  xor eax, eax
  rep stosb
  mov edx, ETH_MIN
.long:
  mov edi, edx
  mov rcx, rbx
  call net_crc
  not eax
  mov [rbx + rdi], eax
  add edi, 4
  mov [rbx - 8], edi
  inc dword [q_head]
  add rsp, 40
  pop rdi
  pop rbx
  ret

; rax = link_rx_peek(): the next frame for the guest (its length with the FCS, the frame at +8), or
; 0.  link_rx_pop(): the LANCE is done with it
link_rx_peek:
  mov ecx, [q_tail]
  cmp ecx, [q_head]
  je .none
  and ecx, QN - 1
  imul ecx, ecx, SLOT
  mov rax, [q_ptr]
  add rax, rcx
  ret
.none:
  xor eax, eax
  ret
link_rx_pop:
  inc dword [q_tail]
  ret

; link_rx_drop(): the receiver is off: what was for it is lost
link_rx_drop:
  mov eax, [q_head]
  mov [q_tail], eax
  ret

; eax = csum(rcx = bytes, edx = how many, r8 = what to add it to): the 16-bit one's complement sum
; of them, taken as the words lie here (it comes out right whichever way round they are, RFC 1071).
; Clobbers rcx, rdx, r8, r9
csum:
  mov r9d, edx
  shr r9d, 3
  jz .rest
.eight:
  add r8, [rcx]
  adc r8, 0
  add rcx, 8
  dec r9d
  jnz .eight
.rest:
  and edx, 7
  jz .fold
  xor eax, eax                                    ; the last 1 to 7, as if zeros came after them
.byte:
  shl rax, 8
  dec edx
  mov al, [rcx + rdx]
  jnz .byte
  add r8, rax
  adc r8, 0
.fold:
  mov eax, r8d
  shr r8, 32
  add eax, r8d
  adc eax, 0
  mov ecx, eax
  shr ecx, 16
  add ax, cx
  adc ax, 0
  movzx eax, ax
  ret

; ip_put(rcx = q_new's, edx = the bytes after IP's header, r8d = PR_*, r9d = where to): IP's header
; before them, and off it goes
ip_put:
  inc dword [ip_id]
  mov r11d, [ip_id]
  mov r10d, 0x0040                                ; don't fragment
; ip_piece: the same for a piece of a datagram: r10d = I_FRAG and r11d = I_ID, as they lie
ip_piece:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  lea esi, [rdx + IP_HEAD]
  mov word [rbx + I_VER], 0x0045                  ; version 4, 5 words, no service
  mov eax, esi
  rol ax, 8
  mov [rbx + I_LEN], ax
  mov [rbx + I_ID], r11w
  mov [rbx + I_FRAG], r10w
  mov byte [rbx + I_TTL], 64
  mov [rbx + I_PROTO], r8b
  mov word [rbx + I_SUM], 0
  mov dword [rbx + I_SRC], LINK_IP
  mov [rbx + I_DST], r9d
  lea rcx, [rbx + I_VER]
  mov edx, IP_HEAD
  xor r8d, r8d
  call csum
  not eax
  mov [rbx + I_SUM], ax
  mov rcx, rbx
  lea edx, [rsi + ETH_HEAD]
  mov r8d, ET_IP
  call q_put
  BACK 40, rbx, rsi

; eax = tcp_sum(rcx = a TCP segment, edx = its bytes, r8d and r9d = the addresses): the sum of it and
; of the header TCP imagines before it.  udp_sum: of a UDP datagram
udp_sum:
  mov eax, PR_UDP << 8
  jmp tcp_sum.add
tcp_sum:
  mov eax, PR_TCP << 8
.add:
  add r8, rax
  add r8, r9
  mov eax, edx
  rol ax, 8
  movzx eax, ax
  add r8, rax
  jmp csum

; ── frames from the guest ───────────────────────────────────────────────────────────────────────

; eax = link_tx(rcx = a frame the guest sends, edx = its bytes, without an FCS): 1: it is for this
; side only; 0: the LAN may have it
link_tx:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 56
  mov rsi, rcx
  mov edi, edx
  cmp edi, A_END                                  ; (an IP header ends before that)
  jb .lan
  mov eax, [rsi + F_SRC]                          ; (answers go back to where it came from)
  mov ecx, [rsi + F_SRC + 2]
  mov [station], eax
  mov [station + 2], ecx
  movzx eax, word [rsi + F_TYPE]
  cmp eax, ET_ARP
  je .arp
  cmp eax, ET_IP
  jne .else
  mov ecx, [rsi + I_SRC]
  call seen
  mov eax, [rsi + I_DST]
  mov ecx, eax
  and ecx, LINK_MASK
  cmp ecx, LINK_NET
  jne .from
  cmp eax, LINK_IP
  jne .mine                                       ; (nobody's: it ends here)
  call ip_in
  jmp .mine
.from:                                            ; to others: not from an address of this net's, or
  mov eax, [rsi + I_SRC]                          ;   only to ask for another one
  and eax, LINK_MASK
  cmp eax, LINK_NET
  jne .else
  cmp byte [rsi + I_PROTO], PR_UDP
  jne .mine
  test word [rsi + I_FRAG], 0xff3f                ; (in one piece)
  jnz .mine
  movzx eax, byte [rsi + I_VER]
  and eax, 15
  lea eax, [rax*4 + I_VER + T_DPORT + 2]          ; where the port it is for ends
  cmp eax, edi
  ja .mine
  cmp word [rsi + rax - 2], PORT_DHCP
  jne .mine
.else:                                            ; to this machine's station: no LAN's, whatever it is
  cmp dword [rsi + F_DST], MAC_LO
  jne .lan
  cmp word [rsi + F_DST + 4], MAC_HI
  je .mine
.lan:
  xor eax, eax
  jmp .out
.arp:
  cmp dword [rsi + A_KIND], 0x00080100            ; Ethernet and IP,
  jne .lan
  cmp word [rsi + A_LENS], 0x0406                 ;   of 6 and 4 bytes
  jne .lan
  mov ecx, [rsi + A_SPA]
  call seen
  mov eax, [rsi + A_TPA]
  mov ecx, eax
  and ecx, LINK_MASK
  cmp ecx, LINK_NET
  je .near
  mov ecx, [rsi + A_SPA]
  and ecx, LINK_MASK
  cmp ecx, LINK_NET
  je .mine
  jmp .lan
.near:
  cmp eax, LINK_IP
  jne .mine
  mov ecx, [rsi + A_SPA]
  call known
  cmp word [rsi + A_OP], 0x0100                   ; a question: the answer
  jne .mine
  call q_new
  test rax, rax
  jz .mine
  mov rbx, rax
  mov dword [rbx + A_KIND], 0x00080100
  mov dword [rbx + A_LENS], 0x02000406            ; (and the kind of message: 2)
  mov dword [rbx + A_SHA], MAC_LO
  mov word [rbx + A_SHA + 4], MAC_HI
  mov dword [rbx + A_SPA], LINK_IP
  mov eax, [rsi + A_SHA]
  mov [rbx + A_THA], eax
  mov ax, [rsi + A_SHA + 4]
  mov [rbx + A_THA + 4], ax
  mov eax, [rsi + A_SPA]
  mov [rbx + A_TPA], eax
  mov rcx, rbx
  mov edx, A_END
  mov r8d, ET_ARP
  call q_put
.mine:
  mov eax, 1
.out:
  add rsp, 56
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  ret

; seen(ecx = an address the guest writes from), known(ecx = ... and to this machine): one it can be
; reached at, if it is a machine's at all.  Clobber rax
seen:
  lea rax, [seen_ip]
  jmp known.check
known:
  lea rax, [known_ip]
.check:
  test ecx, ecx
  jz .no
  cmp cl, 127                                     ; (its own loopback, multicasts and the rest)
  je .no
  cmp cl, 224
  jae .no
  cmp ecx, LINK_IP
  je .no
  mov [rax], ecx
.no:
  ret

; eax = link_alien(rcx = a frame from the LAN, edx = its bytes): 1: it has an address of this net's
; in it, which nobody there can have
link_alien:
  cmp edx, A_END
  jb .no
  movzx eax, word [rcx + F_TYPE]
  cmp eax, ET_IP
  jne .arp
  mov eax, [rcx + I_SRC]
  mov edx, [rcx + I_DST]
  jmp .look
.arp:
  cmp eax, ET_ARP
  jne .no
  mov eax, [rcx + A_SPA]
  mov edx, [rcx + A_TPA]
.look:
  and eax, LINK_MASK
  and edx, LINK_MASK
  cmp eax, LINK_NET
  je .yes
  cmp edx, LINK_NET
  je .yes
.no:
  xor eax, eax
  ret
.yes:
  mov eax, 1
  ret

; ip_in: an IP packet for this machine (rsi = the frame, edi = its bytes; link_tx's registers)
ip_in:
  sub rsp, 40
  movzx r12d, byte [rsi + I_VER]
  mov eax, r12d
  and eax, 0xf0
  cmp eax, 0x40
  jne .out
  and r12d, 15
  shl r12d, 2                                     ; its header's bytes
  cmp r12d, IP_HEAD
  jb .out
  movzx r14d, word [rsi + I_LEN]
  rol r14w, 8                                     ; its own
  lea eax, [rdi - ETH_HEAD]
  cmp r14d, eax
  ja .out
  cmp r14d, IP_MAX                                ; (a guest can make longer frames: an answer to one
  ja .out                                         ; wouldn't fit the queue)
  cmp r14d, r12d
  jb .out
  lea rcx, [rsi + I_VER]
  mov edx, r12d
  xor r8d, r8d
  call csum
  cmp eax, 0xffff
  jne .out
  mov ecx, [rsi + I_SRC]
  call known
  lea r13, [rsi + I_VER]
  add r13, r12                                    ; what it carries,
  sub r14d, r12d                                  ;   and how many bytes
  movzx eax, byte [rsi + I_PROTO]
  cmp eax, PR_UDP
  je .udp
  test word [rsi + I_FRAG], 0xff3f                ; a piece of one: only UDP's are for something here
  jnz .out
  cmp eax, PR_TCP
  je .tcp
  cmp eax, PR_ICMP
  jne .out

  ; a ping: what came, back
  cmp r14d, 8
  jb .out
  cmp word [r13], 8                               ; an echo's question
  jne .out
  mov rcx, r13
  mov edx, r14d
  xor r8d, r8d
  call csum
  cmp eax, 0xffff
  jne .out
  call q_new
  test rax, rax
  jz .out
  mov rbx, rax
  mov r12, rsi
  mov r15, rdi
  lea rdi, [rbx + I_DATA]
  mov rsi, r13
  mov ecx, r14d
  rep movsb
  mov rsi, r12
  mov rdi, r15
  and dword [rbx + I_DATA], 0                     ; an echo's answer; its sum
  lea rcx, [rbx + I_DATA]
  mov edx, r14d
  xor r8d, r8d
  call csum
  not eax
  mov [rbx + I_DATA + 2], ax
  mov rcx, rbx
  mov edx, r14d
  mov r8d, PR_ICMP
  mov r9d, [rsi + I_SRC]
  call ip_put
.out:
  add rsp, 40
  ret

.udp:
  call udp_in
  jmp .out
.tcp:
  cmp r14d, T_HEAD
  jb .out
  movzx r12d, byte [r13 + T_OFF]
  shr r12d, 4
  shl r12d, 2                                     ; its header's bytes
  cmp r12d, T_HEAD
  jb .out
  cmp r12d, r14d
  ja .out
  mov rcx, r13
  mov edx, r14d
  mov r8d, [rsi + I_SRC]
  mov r9d, [rsi + I_DST]
  call tcp_sum
  cmp eax, 0xffff
  jne .out
  movzx ebp, byte [r13 + T_FLAGS]
  movzx eax, word [r13 + T_SPORT]
  rol ax, 8
  movzx ecx, word [r13 + T_DPORT]
  rol cx, 8
  mov edx, [rsi + I_SRC]
  lea rbx, [conns]
  mov r8d, CONNS
.conn:
  cmp dword [rbx + tc_t.state], TC_ASKED
  je .ask
  cmp dword [rbx + tc_t.state], TC_OPEN
  jne .next
.ask:
  cmp ecx, [rbx + tc_t.lport]
  jne .next
  cmp eax, [rbx + tc_t.rport]
  jne .next
  cmp edx, [rbx + tc_t.rip]
  je .found
.next:
  add rbx, tc_t_size
  dec r8d
  jnz .conn
  call stray
  jmp .out
.found:
  sub r14d, r12d                                  ; the stream's bytes in it,
  lea r15, [r13 + r12]                            ;   and where they are
  call tc_in
  jmp .out

; stray: a segment of no connection (rsi = the frame, r13 = the segment, r14d = its bytes, r12d = its
; header's, ebp = its flags): a reset, unless it is one
stray:
  sub rsp, 40
  test ebp, TF_RST
  jnz .out
  call q_new
  test rax, rax
  jz .out
  mov rbx, rax
  mov ax, [r13 + T_SPORT]
  mov [rbx + I_DATA + T_DPORT], ax
  mov ax, [r13 + T_DPORT]
  mov [rbx + I_DATA + T_SPORT], ax
  mov eax, [r13 + T_ACK]                          ; from where it thinks we are,
  mov word [rbx + I_DATA + T_OFF], (TF_RST << 8) | 0x50
  xor ecx, ecx
  test ebp, TF_ACK
  jnz .seq
  mov ecx, [r13 + T_SEQ]                          ;   or having had all of it
  bswap ecx
  add ecx, r14d
  sub ecx, r12d
  mov eax, ebp
  and eax, TF_SYN | TF_FIN                        ; (each counts as a byte)
  popcnt eax, eax
  add ecx, eax
  bswap ecx
  xor eax, eax
  mov byte [rbx + I_DATA + T_FLAGS], TF_RST | TF_ACK
.seq:
  mov [rbx + I_DATA + T_SEQ], eax
  mov [rbx + I_DATA + T_ACK], ecx
  mov word [rbx + I_DATA + T_WND], 0
  and dword [rbx + I_DATA + T_SUM], 0
  lea rcx, [rbx + I_DATA]
  mov edx, T_HEAD
  mov r8d, LINK_IP
  mov r9d, [rsi + I_SRC]
  call tcp_sum
  not eax
  mov [rbx + I_DATA + T_SUM], ax
  mov rcx, rbx
  mov edx, T_HEAD
  mov r8d, PR_TCP
  mov r9d, [rsi + I_SRC]
  call ip_put
.out:
  add rsp, 40
  ret

; ── UDP: the servers' datagrams ─────────────────────────────────────────────────────────────────

; clock(): now = ms of the devices' clock.  Clobbers rax, rcx, rdx
clock:
  mov rax, [g_node]
  DEVCLOCK rax
  xor edx, edx
  imul rax, rax, 1000                             ; (2^64 / 1000 cycles are 4 years at 150 MHz)
  mov ecx, [g_cpu_hz]
  div rcx
  mov [now], rax
  ret

; udp_in: a datagram for this machine, or a piece of one (rsi = the frame, r13 = what IP's header has
; after it, r14d = its bytes; link_tx's registers)
udp_in:
  sub rsp, 40
  test r14d, r14d
  jz .out
  call clock
  movzx ebp, word [rsi + I_FRAG]
  rol bp, 8
  mov r12d, ebp
  and r12d, 0x1fff
  shl r12d, 3                                     ; where its bytes go
  lea r15d, [r12 + r14]                           ;   and where they end
  cmp r15d, UD_ROOM                               ; (longer than anything that is for us)
  ja .out
  test ebp, IP_MF
  jz .fits
  test r14d, 7                                    ; (only the last piece may end anywhere)
  jnz .out
.fits:
  movzx eax, word [rsi + I_ID]
  mov edx, [rsi + I_SRC]
  test ebp, IP_MF | 0x1fff
  jz .new
  mov rbx, [uds_ptr]
  mov ecx, UDN
.find:
  cmp dword [rbx + ud_t.state], UD_PART
  jne .next
  cmp [rbx + ud_t.id], eax
  jne .next
  cmp [rbx + ud_t.ip], edx
  jne .next
  mov r8, [now]
  sub r8, [rbx + ud_t.at]
  cmp r8, UD_PATIENCE
  jbe .piece
  mov dword [rbx + ud_t.state], UD_FREE           ; (another one's, from before the numbers went round)
.next:
  add rbx, ud_t_size
  dec ecx
  jnz .find
.new:
  call ud_new
  test rbx, rbx
  jz .out                                         ; (none to be had: it will be asked again)
  mov [rbx + ud_t.id], eax
  mov [rbx + ud_t.ip], edx
  xor eax, eax
  mov [rbx + ud_t.last], eax
  mov [rbx + ud_t.top], eax
  mov [rbx + ud_t.eights], eax
  mov [rbx + ud_t.again], eax
  mov [rbx + ud_t.alen], eax
  lea rdi, [rbx + ud_t.map]
  mov ecx, UD_ROOM / 64 / 8
  rep stosq
  mov dword [rbx + ud_t.state], UD_PART

.piece:
  mov rax, [now]
  mov [rbx + ud_t.at], rax
  mov r8, rsi
  lea rdi, [rbx + ud_t.req + r12]
  mov rsi, r13
  mov ecx, r14d
  rep movsb
  mov rsi, r8
  mov eax, r12d
  shr eax, 3
  lea ecx, [r15 + 7]
  shr ecx, 3                                      ; eights eax to ecx - 1 are here
.eight:
  bts [rbx + ud_t.map], eax
  jc .had
  inc dword [rbx + ud_t.eights]
.had:
  inc eax
  cmp eax, ecx
  jb .eight
  cmp r15d, [rbx + ud_t.top]
  jbe .below
  mov [rbx + ud_t.top], r15d
.below:
  test ebp, IP_MF
  jnz .all
  cmp dword [rbx + ud_t.last], 0
  je .end
  cmp [rbx + ud_t.last], r15d
  jne .bad                                        ; (two ends)
.end:
  mov [rbx + ud_t.last], r15d
.all:
  mov r14d, [rbx + ud_t.last]
  test r14d, r14d
  jz .out
  cmp [rbx + ud_t.top], r14d
  ja .bad                                         ; (something after the end)
  lea eax, [r14 + 7]
  shr eax, 3
  cmp [rbx + ud_t.eights], eax
  jne .out

  ; all of it is here
  cmp r14d, UDP_HEAD
  jb .bad
  movzx r15d, word [rbx + ud_t.req + 4]
  rol r15w, 8                                     ; UDP's own length of it
  cmp r15d, UDP_HEAD
  jb .bad
  cmp r15d, r14d
  ja .bad
  cmp word [rbx + ud_t.req + 6], 0                ; (no checksum)
  je .right
  lea rcx, [rbx + ud_t.req]
  mov edx, r15d
  mov r8d, [rbx + ud_t.ip]
  mov r9d, LINK_IP
  call udp_sum
  cmp eax, 0xffff
  jne .bad
.right:
  movzx eax, word [rbx + ud_t.req]
  movzx ecx, word [rbx + ud_t.req + 2]
  mov [rbx + ud_t.port], eax
  mov [rbx + ud_t.to], ecx
  sub r15d, UDP_HEAD
  mov [rbx + ud_t.len], r15d
  cmp ecx, PORT_RPC
  je .ours
  cmp ecx, PORT_NFS
  je .ours
  mov dword [rbx + ud_t.state], UD_FREE
  test ebp, IP_MF | 0x1fff
  jnz .out                                        ; (its first piece's header is gone)
  call unreached
  jmp .out
.bad:
  mov dword [rbx + ud_t.state], UD_FREE
.out:
  add rsp, 40
  ret

.ours:                                            ; asked before?  (the first 24 bytes are RPC's number,
  cmp r15d, 24                                    ; and what is called)
  jb .give
  mov rcx, [rbx + ud_t.data]
  mov r10, [rbx + ud_t.data + 8]
  mov r11, [rbx + ud_t.data + 16]
  mov r8d, [rbx + ud_t.ip]
  mov r9d, [rbx + ud_t.port]
  mov rdi, [uds_ptr]
  mov edx, UDN
.same:
  cmp dword [rdi + ud_t.state], UD_CAME
  jb .other
  cmp rdi, rbx
  je .other
  cmp [rdi + ud_t.ip], r8d
  jne .other
  cmp [rdi + ud_t.port], r9d
  jne .other
  cmp [rdi + ud_t.data], rcx
  jne .other
  cmp [rdi + ud_t.data + 8], r10
  jne .other
  cmp [rdi + ud_t.data + 16], r11
  je .twice
.other:
  add rdi, ud_t_size
  dec edx
  jnz .same
.give:
  mov rax, rbx
  mov rcx, [uds_ptr]
  sub rax, rcx
  xor edx, edx
  mov ecx, ud_t_size
  div rcx
  mov ecx, [uq_head]
  and ecx, UDN - 1
  lea rdx, [uq]
  mov [rdx + rcx*4], eax
  mov dword [rbx + ud_t.state], UD_CAME
  lock inc dword [uq_head]                        ; (and only then: does it sleep?)
  cmp dword [ud_waits], 0
  je .out
  mov dword [ud_waits], 0
  mov rcx, [ud_event]
  call SetEvent
  jmp .out
.twice:
  cmp dword [rdi + ud_t.state], UD_KEPT
  jne .bad                                        ; (it is being worked on)
  mov rax, [now]
  sub rax, [rdi + ud_t.at]
  cmp rax, UD_REPEAT                              ; (another boot of IRIX's, maybe)
  ja .stale
  cmp dword [rdi + ud_t.again], 0
  jne .bad
  mov dword [rdi + ud_t.again], 1
  inc dword [ud_again]
  jmp .bad
.stale:
  mov dword [rdi + ud_t.state], UD_FREE
  jmp .give

; rbx = ud_new(): a place for a datagram: a free one, or the one that was answered the longest ago,
; or one whose pieces don't come any more; 0: none.  Keeps the rest, but rcx, r8, r9, r10
ud_new:
  mov r8, [uds_ptr]
  mov ecx, UDN
  xor ebx, ebx
  mov r9, -1                                      ; the oldest's .at
.place:
  mov r10d, [r8 + ud_t.state]
  cmp r10d, UD_FREE
  je .free
  cmp r10d, UD_CAME
  je .next
  cmp r10d, UD_KEPT
  je .kept
  mov r10, [now]
  sub r10, [r8 + ud_t.at]
  cmp r10, UD_PATIENCE
  jb .next
  jmp .old
.kept:
  cmp dword [r8 + ud_t.again], 0
  jne .next
.old:
  mov r10, [r8 + ud_t.at]
  cmp r10, r9
  jae .next
  mov r9, r10
  mov rbx, r8
.next:
  add r8, ud_t_size
  dec ecx
  jnz .place
  ret
.free:
  mov rbx, r8
  ret

; unreached: nobody is at the port of a datagram (rsi = the frame): ICMP says so
unreached:
  sub rsp, 40
  call q_new
  test rax, rax
  jz .out
  mov rbx, rax
  mov dword [rbx + I_DATA], 0x0303                ; a destination unreached: the port
  and dword [rbx + I_DATA + 4], 0
  movzx r12d, byte [rsi + I_VER]
  and r12d, 15
  shl r12d, 2
  add r12d, 8                                     ; IP's header, and the 8 bytes after it
  mov r8, rsi
  add rsi, I_VER
  lea rdi, [rbx + I_DATA + 8]
  mov ecx, r12d
  rep movsb
  mov rsi, r8
  add r12d, 8
  lea rcx, [rbx + I_DATA]
  mov edx, r12d
  xor r8d, r8d
  call csum
  not eax
  mov [rbx + I_DATA + 2], ax
  mov rcx, rbx
  mov edx, r12d
  mov r8d, PR_ICMP
  mov r9d, [rsi + I_SRC]
  call ip_put
.out:
  add rsp, 40
  ret

; ud_turn: the servers' answers that are ready go out (link_tick)
ud_turn:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  cmp dword [ud_again], 0
  je .new
  mov rbx, [uds_ptr]
  mov r13d, UDN
.again:
  cmp dword [rbx + ud_t.again], 0
  je .next
  call ud_send
  test eax, eax
  jz .out
  and dword [rbx + ud_t.again], 0
  dec dword [ud_again]
.next:
  add rbx, ud_t_size
  dec r13d
  jnz .again
.new:
  mov ecx, [uq_sent]
  cmp ecx, [uq_done]
  je .out
  call .place
  call ud_send
  test eax, eax
  jz .out                                         ; (no room now)
  mov rax, [now]
  mov [rbx + ud_t.at], rax
  mov dword [rbx + ud_t.state], UD_KEPT
  inc dword [uq_sent]
  jmp .new
.out:
  BACK 32, rbx, rsi, rdi, r12, r13
.place:                                           ; rbx = uq's entry ecx
  and ecx, UDN - 1
  lea rbx, [uq]
  mov eax, [rbx + rcx*4]
  imul rax, rax, ud_t_size
  mov rbx, [uds_ptr]
  add rbx, rax
  ret

; eax = link_pending(): 1: the server is at a question that the guest asked no more than UD_YOUNG ms
; ago.  Clobbers rcx, rdx
link_pending:
  xor eax, eax
  mov ecx, [uq_sent]
  cmp ecx, [uq_head]
  je .out
  and ecx, UDN - 1
  lea rdx, [uq]
  mov ecx, [rdx + rcx*4]
  imul rcx, rcx, ud_t_size
  mov rdx, [uds_ptr]
  mov rdx, [rdx + rcx + ud_t.at]
  add rdx, UD_YOUNG
  cmp rdx, [now]
  setae al
.out:
  ret

; eax = ud_send(rbx = a datagram that is answered): 1: its answer is in the LANCE's queue, or there is
; none; 0: there isn't room for all of it
ud_send:
  push r14
  push r15
  sub rsp, 40
  mov r12d, [rbx + ud_t.alen]
  test r12d, r12d
  jz .sent
  add r12d, UDP_HEAD
  lea eax, [r12 + IP_PIECE - 1]
  xor edx, edx
  mov ecx, IP_PIECE
  div ecx                                         ; the pieces
  mov ecx, [q_head]
  sub ecx, [q_tail]
  add eax, ecx
  cmp eax, QN
  ja .full
  mov eax, [rbx + ud_t.to]
  mov [rbx + ud_t.ans], ax
  mov eax, [rbx + ud_t.port]
  mov [rbx + ud_t.ans + 2], ax
  mov eax, r12d
  rol ax, 8
  mov [rbx + ud_t.ans + 4], ax
  mov word [rbx + ud_t.ans + 6], 0                ; (no checksum)
  inc dword [ip_id]
  xor r14d, r14d                                  ; the bytes that are in the queue
.piece:
  call q_new
  mov r15, rax
  mov eax, r12d
  sub eax, r14d
  mov edx, eax
  mov r10d, r14d
  shr r10d, 3
  cmp edx, IP_PIECE
  jbe .last
  mov edx, IP_PIECE
  or r10d, IP_MF
.last:
  rol r10w, 8
  lea rdi, [r15 + I_DATA]
  lea rsi, [rbx + ud_t.ans + r14]
  mov ecx, edx
  rep movsb
  add r14d, edx
  mov rcx, r15
  mov r8d, PR_UDP
  mov r9d, [rbx + ud_t.ip]
  mov r11d, [ip_id]
  call ip_piece
  cmp r14d, r12d
  jb .piece
.sent:
  mov eax, 1
.out:
  add rsp, 40
  pop r15
  pop r14
  ret
.full:
  xor eax, eax
  jmp .out

; ── a connection: what comes ────────────────────────────────────────────────────────────────────

; tc_in: a segment of the connection rbx (r13 = the segment, ebp = its flags, r12d = its header's
; bytes, r15 = its data, r14d = their bytes).  May clobber all of those but rbx, rsi, rdi
tc_in:
  sub rsp, 40
  mov r8d, [r13 + T_SEQ]
  bswap r8d
  mov r9d, [r13 + T_ACK]
  bswap r9d
  movzx r10d, word [r13 + T_WND]
  rol r10w, 8
  cmp dword [rbx + tc_t.state], TC_OPEN
  je .open

  ; the answer to our SYN?
  test ebp, TF_ACK
  jz .out
  mov eax, [rbx + tc_t.iss]
  inc eax
  cmp r9d, eax
  jne .out                                        ; (to an older one)
  mov eax, LE_REFUSED
  test ebp, TF_RST
  jnz .dead
  test ebp, TF_SYN
  jz .out
  mov [rbx + tc_t.irs], r8d
  mov [rbx + tc_t.wnd], r10d
  mov [rbx + tc_t.wmax], r10d
  xor eax, eax
  mov [rbx + tc_t.due], rax
  mov [rbx + tc_t.tries], eax
  mov dword [rbx + tc_t.rto], RTO_FIRST
  mov dword [rbx + tc_t.ackdue], 2
  mov dword [rbx + tc_t.mss], 536                 ; (what a machine takes that doesn't say, RFC 1122)
  lea rcx, [r13 + T_HEAD]                         ; its options: the MSS
  lea rdx, [r13 + r12]
.opt:
  cmp rcx, rdx
  jae .opened
  movzx eax, byte [rcx]
  test eax, eax
  jz .opened
  inc rcx
  cmp eax, 1
  je .opt
  cmp rcx, rdx
  jae .opened
  movzx r11d, byte [rcx]
  cmp r11d, 2
  jb .opened
  lea r12, [rcx + r11 - 1]                        ; (the next one's place)
  cmp r12, rdx
  ja .opened
  cmp eax, 2
  jne .opt_next
  cmp r11d, 4
  jne .opt_next
  movzx eax, word [rcx + 1]
  rol ax, 8
  cmp eax, 64                                     ; (nonsense would be slow or never end)
  jb .opt_next
  cmp eax, MSS
  jbe .mss
  mov eax, MSS
.mss:
  mov [rbx + tc_t.mss], eax
.opt_next:
  mov rcx, r12
  jmp .opt
.opened:
  mov dword [rbx + tc_t.state], TC_OPEN
  call wake
  jmp .out

.open:
  mov r11d, [rbx + tc_t.irs]                      ; the sequence number that comes next,
  add r11d, dword [rbx + tc_t.got]
  add r11d, [rbx + tc_t.eof]
  inc r11d
  mov ecx, r8d
  sub ecx, r11d                                   ; and how far past it this segment is
  test ebp, TF_RST
  jz .alive
  cmp ecx, WND_MAX                                ; (one that is nowhere near is somebody's trick or
  ja .out                                         ; a relic)
  mov eax, LE_RESET
.dead:
  call die
  jmp .out
.alive:
  test ebp, TF_SYN                                ; our acknowledgement of its SYN went missing
  jnz .again
  test ebp, TF_ACK
  jz .out
  mov [rsp + 32], ecx
  call tc_acked
  mov ecx, [rsp + 32]

  ; what is in it
  mov eax, ebp
  and eax, TF_FIN
  add eax, r14d                                   ; its length in sequence numbers
  jz .bare
  cmp dword [rbx + tc_t.eof], 0
  jne .again                                      ; (after the end: only a repeat)
  test ecx, ecx
  jg .again                                       ; a gap before it
  neg ecx                                         ; what of it has been here before
  jz .new
  cmp ecx, eax
  jae .again
  cmp ecx, r14d
  jbe .cut
  mov ecx, r14d
.cut:
  add r15, rcx
  sub r14d, ecx
.new:
  mov rax, [rbx + tc_t.got]
  sub rax, [rbx + tc_t.taken]
  mov ecx, TC_RECV
  sub ecx, eax                                    ; the room there is
  cmp r14d, ecx
  jbe .fits
  mov r14d, ecx                                   ; (more than it was told: the rest comes again)
  and ebp, ~TF_FIN
  mov dword [rbx + tc_t.ackdue], 2
.fits:
  test r14d, r14d
  jz .copied
  mov rdx, r15
  mov r8d, r14d
  mov rcx, [rbx + tc_t.rbuf]
  mov r9, [rbx + tc_t.got]
  mov r10d, TC_RECV - 1
  call ring_in
  add [rbx + tc_t.got], r14
.copied:
  test ebp, TF_FIN
  jz .ack
  mov dword [rbx + tc_t.eof], 1
.ack:
  mov eax, 2
  test ebp, TF_FIN | TF_PSH
  jnz .due
  mov rcx, [rbx + tc_t.got]
  sub rcx, [rbx + tc_t.told]
  cmp rcx, 2 * MSS
  jae .due
  mov eax, 1
.due:
  cmp [rbx + tc_t.ackdue], eax
  jae .wake
  cmp dword [rbx + tc_t.ackdue], 0
  jne .sooner
  mov rcx, [now]
  add rcx, ACK_LATE
  mov [rbx + tc_t.ackat], rcx
.sooner:
  mov [rbx + tc_t.ackdue], eax
.wake:
  test ebp, TF_FIN | TF_PSH
  jnz .wake_it
  mov rcx, [rbx + tc_t.got]
  sub rcx, [rbx + tc_t.taken]
  cmp rcx, WAKE_GOT
  jb .out
.wake_it:
  call wake
  jmp .out
.bare:                                            ; nothing in it: an acknowledgement, or a question
  test ecx, ecx                                   ; whether we are still there (from before)
  jz .out
.again:                                           ; where we are, once more
  mov dword [rbx + tc_t.ackdue], 2
.out:
  add rsp, 40
  ret

; tc_acked: the connection rbx has an acknowledgement (r9d = its number, r10d = the window, r14d =
; the segment's bytes, ebp = its flags).  Clobbers the volatile registers
tc_acked:
  sub rsp, 40
  mov eax, [rbx + tc_t.iss]
  inc eax
  add eax, dword [rbx + tc_t.una]
  sub r9d, eax                                    ; how much it adds (modulo 2^32)
  mov rcx, [rbx + tc_t.top]
  sub rcx, [rbx + tc_t.una]                       ; what is on the way: bytes,
  mov edx, ecx
  cmp dword [rbx + tc_t.finsent], 0
  je .nofin
  mov rax, [rbx + tc_t.nxt]                       ;   and the end, if it was sent after them
  cmp rax, [rbx + tc_t.top]
  jne .nofin
  inc edx
  sub edx, [rbx + tc_t.finack]
.nofin:
  cmp r9d, edx
  ja .ret                                         ; (older than the last, or of what never was)
  xor r11d, r11d                                  ; 1: the user has something to do
  cmp r9d, ecx
  jbe .bytes
  mov dword [rbx + tc_t.finack], 1                ; the end too
  mov r9d, ecx
  jmp .progress
.bytes:
  test r9d, r9d
  jnz .progress
  ; nothing new: a window, or a repeat, which says that something after it has come without what is
  ; before that
  and dword [rbx + tc_t.tries], 0                 ; (it is there)
  cmp r10d, [rbx + tc_t.wnd]
  jne .window
  test ecx, ecx
  jz .window
  mov eax, ebp
  and eax, TF_FIN
  or eax, r14d
  jnz .window
  inc dword [rbx + tc_t.dups]
  cmp dword [rbx + tc_t.dups], 3
  jne .window
  mov dword [rbx + tc_t.force], 2                 ; the first that is missing, once (tc_out)
  jmp .window
.progress:
  mov eax, r9d
  add rax, [rbx + tc_t.una]
  cmp rax, [rbx + tc_t.nxt]
  jbe .nxt
  mov [rbx + tc_t.nxt], rax                       ; (it had what we are about to send again)
.nxt:
  mov [rbx + tc_t.una], rax
  xor ecx, ecx
  mov [rbx + tc_t.tries], ecx
  mov [rbx + tc_t.dups], ecx
  mov [rbx + tc_t.due], rcx                       ; (tc_out sets it again if more is on the way)
  mov dword [rbx + tc_t.rto], RTO_FIRST
  mov rcx, [rbx + tc_t.put]
  sub rcx, rax
  cmp rcx, TC_SEND - WAKE_PUT
  setbe r11b
.window:
  cmp dword [rbx + tc_t.wnd], 0                   ; it was closed: what was sent to ask about it
  jne .opened                                     ; may not have been taken
  test r10d, r10d
  jz .opened
  mov rax, [rbx + tc_t.una]
  mov [rbx + tc_t.nxt], rax
.opened:
  mov [rbx + tc_t.wnd], r10d
  cmp r10d, [rbx + tc_t.wmax]
  jbe .wake
  mov [rbx + tc_t.wmax], r10d
.wake:
  test r11d, r11d
  jz .ret
  call wake
.ret:
  add rsp, 40
  ret

; die(rbx = a connection, eax = LE_*): it is over
die:
  mov [rbx + tc_t.err], eax
  mov dword [rbx + tc_t.state], TC_DEAD
  ; (and its user is told)
; wake(rbx = a connection): something has happened to it.  Clobbers the volatile registers but
; none that tc_in needs after it
wake:
  lock inc dword [rbx + tc_t.news]                ; (locked: seen before .waits is looked at)
  cmp dword [rbx + tc_t.waits], 0
  je .ret
  sub rsp, 40
  mov rcx, [rbx + tc_t.event]
  call SetEvent
  add rsp, 40
.ret:
  ret

; ring_in(rcx = a ring, r9 = the place in the stream, r10d = the ring's size less 1, rdx = bytes, r8d
; = how many): into it.  ring_out: out of it, to rdx.  Clobber rax, rcx, rdx, r8, r9, r11
ring_in:
  push rsi
  push rdi
  mov rsi, rdx
  and r9d, r10d
  lea eax, [r10 + 1]
  sub eax, r9d                                    ; up to the ring's end
  lea rdi, [rcx + r9]
  mov r11, rcx
  mov ecx, r8d
  cmp ecx, eax
  cmova ecx, eax
  sub r8d, ecx
  rep movsb
  mov rdi, r11
  mov ecx, r8d
  rep movsb
  pop rdi
  pop rsi
  ret
ring_out:
  push rsi
  push rdi
  mov rdi, rdx
  and r9d, r10d
  lea eax, [r10 + 1]
  sub eax, r9d
  lea rsi, [rcx + r9]
  mov r11, rcx
  mov ecx, r8d
  cmp ecx, eax
  cmova ecx, eax
  sub r8d, ecx
  rep movsb
  mov rsi, r11
  mov ecx, r8d
  rep movsb
  pop rdi
  pop rsi
  ret

; ── a connection: what goes ─────────────────────────────────────────────────────────────────────

; link_tick(rcx = the guest's station address, 6 bytes): the connections' turn: what is to be sent,
; again or for the first time.  Every round of the devices; nothing to do without a connection
link_tick:
  mov eax, [uq_head]
  sub eax, [uq_sent]
  or eax, [busy]
  or eax, [ud_again]
  jnz .go
  ret
.go:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov eax, [rcx]
  mov ecx, [rcx + 2]
  mov [station], eax
  mov [station + 2], ecx
  call clock
  call ud_turn
  cmp dword [busy], 0
  je .done
  lea rbx, [conns]
  mov r13d, CONNS
.conn:
  mov eax, [rbx + tc_t.want]
  or eax, [rbx + tc_t.state]
  jz .next
  call tc_turn
.next:
  add rbx, tc_t_size
  dec r13d
  jnz .conn
.done:
  BACK 32, rbx, rsi, rdi, r12, r13

; tc_turn(rbx = a connection)
tc_turn:
  sub rsp, 40
  mov eax, [rbx + tc_t.want]
  cmp eax, TW_CLOSE
  je .close
  cmp eax, TW_OPEN
  jne .out
  mov eax, [rbx + tc_t.state]
  cmp eax, TC_OPEN
  je .open
  cmp eax, TC_ASKED
  je .asked
  cmp eax, TC_FREE
  jne .out

  xor eax, eax                                    ; a new one
  mov [rbx + tc_t.tries], eax
  mov [rbx + tc_t.nxt], rax
  mov [rbx + tc_t.top], rax
  mov [rbx + tc_t.told], rax
  mov [rbx + tc_t.dups], eax
  mov [rbx + tc_t.ackdue], eax
  mov [rbx + tc_t.finsent], eax
  mov [rbx + tc_t.force], eax
  mov dword [rbx + tc_t.state], TC_ASKED
  jmp .ask
.asked:
  mov rax, [now]
  cmp rax, [rbx + tc_t.due]
  jb .out
  inc dword [rbx + tc_t.tries]
  mov eax, LE_SILENT
  cmp dword [rbx + tc_t.tries], SYN_TRIES
  jb .ask
  call die
  jmp .out
.ask:                                             ; where the guest is: the addresses it may have, in
  mov eax, [rbx + tc_t.tries]                     ; turn
  xor edx, edx
  mov ecx, 3
  div ecx
  mov eax, [known_ip]
  cmp edx, 1
  jb .where
  mov eax, [seen_ip]
  je .where
  mov eax, GUEST_IP
.where:
  test eax, eax
  jnz .there
  mov eax, [seen_ip]
  test eax, eax
  jnz .there
  mov eax, GUEST_IP
.there:
  mov [rbx + tc_t.rip], eax
  mov rax, [now]
  add rax, SYN_EVERY
  mov [rbx + tc_t.due], rax
  mov r12d, TF_SYN
  xor esi, esi
  xor edi, edi
  call tc_put
  jmp .out

.close:                                           ; done with: a reset, if it hadn't ended
  cmp dword [rbx + tc_t.state], TC_OPEN
  jne .free
  cmp dword [rbx + tc_t.eof], 0
  je .reset
  cmp dword [rbx + tc_t.finack], 0
  jne .last
.reset:
  mov r12d, TF_RST | TF_ACK
  jmp .bye
.last:                                            ; (its end may not have been acknowledged yet)
  cmp dword [rbx + tc_t.ackdue], 0
  je .free
  mov r12d, TF_ACK
.bye:
  mov rsi, [rbx + tc_t.nxt]
  xor edi, edi
  call tc_put
.free:
  mov dword [rbx + tc_t.state], TC_FREE
  lock dec dword [busy]
  mov dword [rbx + tc_t.want], TW_NONE            ; (last: it can be somebody else's now)
  jmp .out

.open:
  mov rax, [rbx + tc_t.due]
  test rax, rax
  jz .send
  cmp [now], rax
  jb .send
  inc dword [rbx + tc_t.tries]                    ; no acknowledgement in time: again from there
  mov eax, LE_SILENT
  cmp dword [rbx + tc_t.tries], RTO_TRIES
  jb .late
  call die
  jmp .out
.late:
  mov eax, [rbx + tc_t.rto]
  add eax, eax
  mov ecx, RTO_MAX
  cmp eax, ecx
  cmova eax, ecx
  mov [rbx + tc_t.rto], eax
  mov rax, [rbx + tc_t.una]
  mov [rbx + tc_t.nxt], rax
  xor eax, eax
  mov [rbx + tc_t.due], rax
  mov [rbx + tc_t.finsent], eax
  mov [rbx + tc_t.dups], eax
  mov dword [rbx + tc_t.force], 1
  inc dword [rbx + tc_t.resent]
.send:
  call tc_out
  ; an acknowledgement of its own: what came, or a window that has opened
  mov rax, [rbx + tc_t.got]
  sub rax, [rbx + tc_t.taken]
  mov ecx, TC_RECV
  sub ecx, eax
  mov eax, WND_MAX
  cmp ecx, eax
  cmova ecx, eax
  add rcx, [rbx + tc_t.got]                       ; where it would end
  sub rcx, [rbx + tc_t.edge]
  cmp rcx, WND_STEP
  jge .ack
  mov eax, [rbx + tc_t.ackdue]
  test eax, eax
  jz .out
  cmp eax, 2
  je .ack
  mov rax, [now]
  cmp rax, [rbx + tc_t.ackat]
  jb .out
.ack:
  mov r12d, TF_ACK
  mov rsi, [rbx + tc_t.nxt]
  xor edi, edi
  call tc_put
.out:
  add rsp, 40
  ret

; tc_out(rbx = an open connection): what the guest's window has room for.  Clobbers rsi, rdi, r12
tc_out:
  push rbp
  push r14
  sub rsp, 40
  cmp dword [rbx + tc_t.force], 2
  jne .next
  and dword [rbx + tc_t.force], 0                 ; the one that is missing
  mov rsi, [rbx + tc_t.una]
  mov rdi, [rbx + tc_t.nxt]
  sub rdi, rsi
  jz .next
  mov eax, [rbx + tc_t.mss]
  cmp rdi, rax
  cmova rdi, rax
  mov r12d, TF_ACK
  call tc_put
  inc dword [rbx + tc_t.resent]
.next:
  mov ebp, [rbx + tc_t.fin]                       ; (before .put, which then is the last)
  mov rsi, [rbx + tc_t.nxt]
  mov rax, [rbx + tc_t.put]
  sub rax, rsi                                    ; what waits,
  mov r14, rax
  mov rcx, rsi
  sub rcx, [rbx + tc_t.una]                       ; what is on the way,
  mov edx, [rbx + tc_t.wnd]
  sub rdx, rcx                                    ; and what the window has room for (signed)
  cmp dword [rbx + tc_t.force], 0
  je .room
  and dword [rbx + tc_t.force], 0
  cmp rdx, 1
  jge .room
  mov edx, 1
.room:
  mov edi, [rbx + tc_t.mss]
  cmp rax, rdi
  jae .full
  mov edi, eax
.full:
  cmp rdx, rdi
  jge .n
  mov edi, edx
  test rdx, rdx
  jg .n
  xor edi, edi
.n:
  test edi, edi
  jz .end
  cmp edi, [rbx + tc_t.mss]
  je .go
  test rcx, rcx                                   ; a short one: if nothing is on the way,
  jz .go
  cmp rdi, r14
  jne .part
  mov eax, [rbx + tc_t.prompt]                    ; or the stream ends with it, or it may not wait,
  or eax, ebp
  jnz .go
  jmp .timer
.part:
  mov eax, [rbx + tc_t.wmax]                      ; or it is as much as half the window
  shr eax, 1
  cmp edi, eax
  jb .timer
.go:
  mov r12d, TF_ACK
  cmp rdi, r14
  jne .put
  or r12d, TF_PSH
  test ebp, ebp
  jz .put
  or r12d, TF_FIN
.put:
  call tc_put
  test eax, eax
  jz .timer                                       ; (the queue is full: the next round)
  add rsi, rdi
  mov [rbx + tc_t.nxt], rsi
  cmp rsi, [rbx + tc_t.top]
  jbe .top
  mov [rbx + tc_t.top], rsi
.top:
  test r12d, TF_FIN
  jz .next
  mov dword [rbx + tc_t.finsent], 1
  jmp .timer
.end:                                             ; nothing left: the end itself
  test r14, r14
  jnz .timer
  test ebp, ebp
  jz .timer
  cmp dword [rbx + tc_t.finsent], 0
  jne .timer
  mov r12d, TF_ACK | TF_FIN
  call tc_put
  test eax, eax
  jz .timer
  mov dword [rbx + tc_t.finsent], 1
.timer:                                           ; until when all that is out must be acknowledged,
  cmp qword [rbx + tc_t.due], 0                   ; or the guest be asked about its window
  jne .ret
  mov rax, [rbx + tc_t.put]
  cmp rax, [rbx + tc_t.una]
  jne .set
  cmp dword [rbx + tc_t.finsent], 0
  je .ret
  cmp dword [rbx + tc_t.finack], 0
  jne .ret
.set:
  mov eax, [rbx + tc_t.rto]
  add rax, [now]
  mov [rbx + tc_t.due], rax
.ret:
  add rsp, 40
  pop r14
  pop rbp
  ret

; eax = tc_put(rbx = a connection, r12d = TF_*, rsi = the place in the stream, edi = how many of its
; bytes): a segment, with the acknowledgement and the window there are now.  0: the queue is full.
; Keeps rsi, rdi, r12
tc_put:
  push rbp
  push r14
  sub rsp, 40
  call q_new
  test rax, rax
  jz .out
  mov rbp, rax
  mov eax, [rbx + tc_t.lport]
  rol ax, 8
  mov [rbp + I_DATA + T_SPORT], ax
  mov eax, [rbx + tc_t.rport]
  rol ax, 8
  mov [rbp + I_DATA + T_DPORT], ax
  mov eax, [rbx + tc_t.iss]
  test r12d, TF_SYN
  jnz .seq
  lea eax, [rax + rsi + 1]
  test r12d, TF_FIN
  jnz .seq
  test edi, edi
  jnz .seq
  add eax, [rbx + tc_t.finsent]                   ; (a bare one after our end: past it)
.seq:
  bswap eax
  mov [rbp + I_DATA + T_SEQ], eax
  mov r14d, T_HEAD
  test r12d, TF_SYN
  jz .ack
  mov dword [rbp + I_DATA + T_HEAD], ((MSS & 0xff) << 24) | ((MSS >> 8) << 16) | 0x0402
  add r14d, 4
  and dword [rbp + I_DATA + T_ACK], 0
  mov eax, WND_MAX
  mov [rbx + tc_t.edge], rax
  jmp .window
.ack:
  mov rcx, [rbx + tc_t.got]
  mov [rbx + tc_t.told], rcx
  mov eax, [rbx + tc_t.irs]
  lea eax, [rax + rcx + 1]
  add eax, [rbx + tc_t.eof]
  bswap eax
  mov [rbp + I_DATA + T_ACK], eax
  mov rax, rcx
  sub rax, [rbx + tc_t.taken]
  neg eax
  add eax, TC_RECV
  mov edx, WND_MAX
  cmp eax, edx
  cmova eax, edx
  add rcx, rax
  mov [rbx + tc_t.edge], rcx
  and dword [rbx + tc_t.ackdue], 0
.window:
  rol ax, 8
  mov [rbp + I_DATA + T_WND], ax
  mov eax, r14d
  shl eax, 2
  mov [rbp + I_DATA + T_OFF], al
  mov [rbp + I_DATA + T_FLAGS], r12b
  and dword [rbp + I_DATA + T_SUM], 0
  test edi, edi
  jz .sum
  lea rdx, [rbp + I_DATA]
  add rdx, r14
  mov r8d, edi
  mov rcx, [rbx + tc_t.sbuf]
  mov r9, rsi
  mov r10d, TC_SEND - 1
  call ring_out
.sum:
  add r14d, edi                                   ; the segment's bytes
  lea rcx, [rbp + I_DATA]
  mov edx, r14d
  mov r8d, LINK_IP
  mov r9d, [rbx + tc_t.rip]
  call tcp_sum
  not eax
  mov [rbp + I_DATA + T_SUM], ax
  mov rcx, rbp
  mov edx, r14d
  mov r8d, PR_TCP
  mov r9d, [rbx + tc_t.rip]
  call ip_put
  mov eax, 1
.out:
  add rsp, 40
  pop r14
  pop rbp
  ret

; ── a connection's user (any host thread; a connection has one) ─────────────────────────────────

; rax = link_open(ecx = a port of the guest's): a connection to it, asked for.  It is open when its
; .state is TC_OPEN (link_wait until then), and won't be when it is TC_DEAD.  0: none to be had
link_open:
  push rbx
  push rsi
  sub rsp, 40
  mov esi, ecx
  lea rbx, [conns]
  mov edx, CONNS
.conn:
  xor eax, eax
  mov ecx, TW_HELD
  lock cmpxchg [rbx + tc_t.want], ecx
  je .held
  add rbx, tc_t_size
  dec edx
  jnz .conn
  xor eax, eax
  jmp .out
.held:
  cmp qword [rbx + tc_t.sbuf], 0                  ; its memory stays for the next one
  jne .memory
  mov ecx, TC_SEND + TC_RECV
  call os_valloc
  test rax, rax
  jz .none
  mov rcx, rax
  add rcx, TC_SEND
  mov [rbx + tc_t.rbuf], rcx
  mov [rbx + tc_t.sbuf], rax
  xor ecx, ecx                                    ; (it resets itself)
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [rbx + tc_t.event], rax
.memory:
  xor eax, eax
  mov [rbx + tc_t.err], eax
  mov [rbx + tc_t.una], rax
  mov [rbx + tc_t.got], rax
  mov [rbx + tc_t.eof], eax
  mov [rbx + tc_t.finack], eax
  mov [rbx + tc_t.resent], eax
  mov [rbx + tc_t.fin], eax
  mov [rbx + tc_t.put], rax
  mov [rbx + tc_t.taken], rax
  mov [rbx + tc_t.prompt], eax
  mov [rbx + tc_t.rport], esi
  rdtsc
  mov [rbx + tc_t.iss], eax
  mov eax, 1
  lock xadd [ports], eax
  and eax, PORT_N - 1
  neg eax
  add eax, PORT_TOP
  mov [rbx + tc_t.lport], eax
  lock inc dword [busy]
  mov dword [rbx + tc_t.want], TW_OPEN            ; (last: the link's from here)
  mov rax, rbx
  jmp .out
.none:
  mov dword [rbx + tc_t.want], TW_NONE
.out:
  BACK 40, rbx, rsi

; eax = link_put(rcx = a connection, rdx = bytes, r8d = how many): as many of them as there is room
; for, to be sent.  link_shut(rcx): they were the last
link_put:
  push rbx
  mov rbx, rcx
  mov rax, [rbx + tc_t.put]
  sub rax, [rbx + tc_t.una]
  mov ecx, TC_SEND
  sub ecx, eax
  cmp r8d, ecx
  cmova r8d, ecx
  push r8
  mov rcx, [rbx + tc_t.sbuf]
  mov r9, [rbx + tc_t.put]
  mov r10d, TC_SEND - 1
  call ring_in
  pop rax
  add [rbx + tc_t.put], rax
  pop rbx
  ret
link_shut:
  mov dword [rcx + tc_t.fin], 1
  ret

; eax = link_get(rcx = a connection, rdx = room, r8d = for how many bytes): what has come, as much
; as fits (0: nothing now; nothing ever, if .eof was 1 before)
link_get:
  push rbx
  mov rbx, rcx
  mov rax, [rbx + tc_t.got]
  sub rax, [rbx + tc_t.taken]
  cmp r8, rax
  cmova r8, rax
  push r8
  mov rcx, [rbx + tc_t.rbuf]
  mov r9, [rbx + tc_t.taken]
  mov r10d, TC_RECV - 1
  call ring_out
  pop rax
  add [rbx + tc_t.taken], rax
  pop rbx
  ret

; link_close(rcx = a connection): done with, ended or not; it isn't the caller's any more
link_close:
  mov dword [rcx + tc_t.want], TW_CLOSE
  ret

; link_wait(rcx = a connection, edx = its .news as it was when there was nothing to do, r8d = ms):
; until there is something new, or for that long
link_wait:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov eax, 1
  xchg [rbx + tc_t.waits], eax                    ; (locked: seen before .news is looked at)
  cmp edx, [rbx + tc_t.news]
  jne .out
  mov rcx, [rbx + tc_t.event]
  mov edx, r8d
  call WaitForSingleObject
.out:
  and dword [rbx + tc_t.waits], 0
  BACK 32, rbx

; ── the servers' side of UDP (one host thread: host/nfs.asm's) ──────────────────────────────────

; rax = link_udp(ecx = ms): the oldest datagram of the guest's that isn't answered (a ud_t), waited for
; that long at most (-1: for as long as it takes); 0: none.  The same one until link_answer
link_udp:
  push rbx
  push rsi
  sub rsp, 40
  mov esi, ecx
  rdtsc
  mov r8d, eax
.linger:
  mov ecx, [uq_done]
  cmp ecx, [uq_head]
  jne .one
  test esi, esi
  jz .none
  pause
  rdtsc
  sub eax, r8d
  cmp eax, UD_LINGER
  jb .linger
  mov rcx, [ud_event]
  test rcx, rcx
  jnz .sleep
  xor ecx, ecx                                    ; (it resets itself)
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [ud_event], rax
.sleep:
  mov eax, 1
  xchg [ud_waits], eax                            ; (then look again: the link does it the other way
  mov ecx, [uq_done]                              ; round)
  cmp ecx, [uq_head]
  jne .awake
  mov rcx, [ud_event]
  mov edx, esi
  call WaitForSingleObject
.awake:
  and dword [ud_waits], 0
  mov ecx, [uq_done]
  cmp ecx, [uq_head]
  je .none
.one:
  and ecx, UDN - 1
  lea rax, [uq]
  mov eax, [rax + rcx*4]
  imul rax, rax, ud_t_size
  mov rcx, [uds_ptr]
  add rax, rcx
  jmp .out
.none:
  xor eax, eax
.out:
  BACK 40, rbx, rsi

; link_answer(): that one is done with: its .alen bytes at .adata are the answer, if there are any.
; link_wake(): link_udp returns, if it is waiting
link_answer:
  inc dword [uq_done]
  ret
FOR_TOOLS link_wake
link_wake:
  mov rcx, [ud_event]
  test rcx, rcx
  jz .none
  jmp SetEvent
.none:
  ret
__SECT__
