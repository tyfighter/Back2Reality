;
; net.asm - the IO3 board's Ethernet on the host's network: the LANCE's frames (sys/lance.asm) on a
; host adapter's wire and the guest's frames from it, through Npcap (b2r --ether NAME)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  What the guest needs to be on the LAN like any other machine: its frames sent with its own
;  station address, and the frames for that address (and the broadcasts and the multicasts it
;  asked for) handed back.  Windows lets a program do neither: only a driver under the protocols
;  can send from another address or take another address's frames.  Npcap (npcap.com, which the
;  user installs; free for personal use) is one: a signed NDIS light-weight filter driver with
;  libpcap's interface, wpcap.dll.  Installed without its WinPcap compatibility mode its DLLs are
;  only in System32\Npcap, so wpcap.dll is loaded from there by its full path (Packet.dll beside
;  it, LOAD_WITH_ALTERED_SEARCH_PATH).  Nothing links against it: without --ether nothing here
;  is loaded, and a machine without Npcap runs as before (the LANCE's frames go nowhere).
;
;  The adapter (--ether NAME): its Windows name ("Ethernet", Get-NetAdapter's Name), its
;  description, its GUID with the braces, or "auto": the first Ethernet adapter that is up and
;  has a default gateway (iphlpapi's GetAdaptersAddresses, loaded the same way).  Npcap's device
;  is \Device\NPF_{GUID}.
;
;  Two pcap handles on it:
;    the receive handle: promiscuous (the adapter must take frames for the guest's address, not
;      its own), immediate mode (each frame as it comes, not a buffer's worth), and a BPF program
;      in the driver so that only the guest's frames cross into the process (the host's own
;      traffic, gigabits of it, stays out): "(ether dst G or ether multicast) and not ether src
;      G", or with the LANCE's PROM bit "not ether src G".  G is the station address the guest's
;      initialization block loaded (PADR; the ID PROM's until the first INIT).  The guest's own
;      frames are left out: the LANCE receives what it sends only in loopback, which
;      sys/lance.asm does itself.  "ether multicast" includes the broadcast; the LANCE's logical
;      address filter (LADRF) is applied to the multicasts in sys/lance.asm.
;    the send handle: a program that takes nothing, so it captures nothing.  A handle of its own
;      so a send never waits for the receive thread's read to finish (whether one handle's read
;      and send would wait for each other wasn't checked: a precaution).
;
;  Two host threads, which never touch the LANCE or guest memory (sys/lance.asm runs under the
;  device lock, docs/cpu-threads.md):
;    rx_thread: pcap_next_ex, then each frame into the receive ring (RXN frames) ready for the
;      LANCE's receiver: lance_tick takes them (net_rx_peek / net_rx_pop).  A frame that finds
;      the ring full is dropped and counted.  The filter is changed here too, between reads
;      (net_filter only asks), so one thread owns the receive handle.
;    tx_thread: waits for net_tx_kick, then sends every frame in the send ring (TXN frames;
;      lance_tx leaves a frame in the guest's ring while this one is full).
;  Each ring has one writer and one reader; x86 keeps stores in order, so a frame is complete
;  when the reader sees the index that publishes it.
;
;  The receive thread makes each frame what the LANCE would have taken off the wire:
;    - The host's own sends to the guest come through Npcap before the adapter has done the work
;      Windows hands it (NDIS task offloads; on the 5GbE adapter of 2026-12-14: large send v2 for
;      IPv4 and IPv6, transmit checksums for IPv4 headers, TCP and UDP, and receive segment
;      coalescing, Get-NetAdapterLso / ChecksumOffload / Rsc).  So an IPv4 frame's header
;      checksum, and its TCP or UDP checksum unless it is a fragment, are made here, for every
;      frame (a correct checksum is made again unchanged; coalesced segments from other hosts
;      would carry the first one's).  An IPv4 TCP frame longer than 1514 bytes (a large send, or
;      coalesced) is cut into segments of at most 1500 bytes of IP: sequence numbers, IP ids, FIN
;      and PSH on the last only, CWR on the first only, checksums.  Other frames that long are
;      dropped and counted.
;    - Padded with zeros to 60 bytes, as the sender's adapter does on the wire.
;    - The FCS, the CRC-32 the Am7990 leaves in the buffer after the frame and counts in RMD3's
;      message length (IRIX 5.3's et3_poll calls a message under 64 bytes "too small" and one
;      over 1518 "too large": the FCS is counted).
;
;  The guest's sends: lance_tx gathers a frame from its descriptors and copies it into the send
;  ring (net_tx), without an FCS: the adapter adds its own, and pads a short frame.
;
;  Not modelled: the wire's 10 Mbit/s (frames go as fast as both sides take them), collisions,
;  the time a send takes (the LANCE gives the descriptor back at once).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)
default rel
bits 64

global net_open, net_report, net_check, net_crc, net_filter
global net_tx, net_tx_room, net_tx_kick, net_rx_peek, net_rx_pop
global g_net_on, g_net_taken, g_net_sent, g_net_unwanted, g_net_off

extern log_str, log_dec, log_hex8, log_char, log_nl, log_flush
extern GetSystemDirectoryA, LoadLibraryExA, LoadLibraryA, GetProcAddress
extern CreateThread, CreateEventA, SetEvent, WaitForSingleObject, CloseHandle, WideCharToMultiByte
extern os_valloc, os_vfree                        ; (sys/osutil.asm)

RXN         equ 1024                              ; frames the receive ring holds (a power of 2)
TXN         equ 256                               ; the send ring's
SLOT        equ 1536                              ; a ring entry: the frame's length (dd), and the
SLOT_DATA   equ 8                                 ; frame from +8 (1514 bytes, then the FCS)
ETH_MAX     equ 1514                              ; the longest frame on the wire, FCS not counted
ETH_MIN     equ 60                                ; the shortest (padded)
IP_MAX      equ 1500                              ; the longest IP datagram in a frame
SNAPLEN     equ 262144                            ; (a large send's frame: up to 64 KiB of IP)
KBUF        equ 8 << 20                           ; the driver's buffer for the receive handle
KBUF_TX     equ 64 << 10                          ; the send handle's (it captures nothing)
RX_WAIT     equ 100                               ; ms: a read's longest wait (a filter change waits
                                                  ; at most this long)
LOAD_WITH_ALTERED_SEARCH_PATH equ 8
GAA_FLAGS   equ 0x8e                              ; INCLUDE_GATEWAYS | SKIP_DNS_SERVER | SKIP_MULTICAST
                                                  ; | SKIP_ANYCAST
ERROR_BUFFER_OVERFLOW equ 111
; IP_ADAPTER_ADDRESSES (iphlpapi.h, x64; checked with offsetof, 2026-12-14)
AA_NEXT     equ 0x08
AA_NAME     equ 0x10                              ; char *: "{GUID}"
AA_DESC     equ 0x40                              ; wchar_t *
AA_FRIENDLY equ 0x48                              ; wchar_t *
AA_IFTYPE   equ 0x64                              ; 6: Ethernet
AA_OPER     equ 0x68                              ; 1: up
AA_GATEWAY  equ 0xd0                              ; the first gateway's record, or 0
; pcap_pkthdr (Windows: a 32-bit timeval): caplen at 8.  bpf_program: 16 bytes.
PH_CAPLEN   equ 8

; wpcap.dll's functions, in pc_fn by these offsets (pc_names' order)
P_CREATE    equ 0 * 8
P_SNAPLEN   equ 1 * 8
P_PROMISC   equ 2 * 8
P_TIMEOUT   equ 3 * 8
P_IMMEDIATE equ 4 * 8
P_BUFSIZE   equ 5 * 8
P_ACTIVATE  equ 6 * 8
P_GETERR    equ 7 * 8
P_COMPILE   equ 8 * 8
P_SETFILTER equ 9 * 8
P_FREECODE  equ 10 * 8
P_SEND      equ 11 * 8
P_NEXT      equ 12 * 8
P_VERSION   equ 13 * 8
P_STATUS    equ 14 * 8
P_COUNT     equ 15

section .rdata
pc_names:
  db "pcap_create", 0
  db "pcap_set_snaplen", 0
  db "pcap_set_promisc", 0
  db "pcap_set_timeout", 0
  db "pcap_set_immediate_mode", 0
  db "pcap_set_buffer_size", 0
  db "pcap_activate", 0
  db "pcap_geterr", 0
  db "pcap_compile", 0
  db "pcap_setfilter", 0
  db "pcap_freecode", 0
  db "pcap_sendpacket", 0
  db "pcap_next_ex", 0
  db "pcap_lib_version", 0
  db "pcap_statustostr", 0
  db 0
s_wpcap:    db "\Npcap\wpcap.dll", 0
s_iphlp:    db "iphlpapi.dll", 0
s_gaa:      db "GetAdaptersAddresses", 0
s_auto:     db "auto", 0
s_npf:      db "\Device\NPF_", 0
s_f_dst:    db "(ether dst ", 0
s_f_mc:     db " or ether multicast) and ", 0
s_f_src:    db "not ether src ", 0
s_f_none:   db "ether[0] & 0 != 0", 0             ; (the send handle's: never true)
s_pcfail:   db "net: Npcap: ", 0
s_rxerr:    db "net: receiving has stopped: ", 0
s_flterr:   db "net: the capture filter wasn't changed: ", 0

align 16
crc_tab:                                          ; the reflected CRC-32 (0xedb88320), a byte at a
%assign n 0                                       ; time (made at assembly)
%rep 256
  %assign c n
  %rep 8
    %if c & 1
      %assign c (c >> 1) ^ 0xedb88320
    %else
      %assign c c >> 1
    %endif
  %endrep
  dd c
  %assign n n + 1
%endrep

section .bss
alignb 64
rx_head:    resq 1                                ; frames the receive thread has put in the ring
            resb 56
rx_tail:    resq 1                                ; ... and the LANCE has taken (own cache lines)
            resb 56
tx_head:    resq 1                                ; frames the LANCE has put in the send ring
            resb 56
tx_tail:    resq 1                                ; ... and the send thread has sent
            resb 56
g_net_on:   resd 1                                ; 1: attached (--ether)
flt_req:    resd 1                                ; filter changes asked for (net_filter) ...
flt_done:   resd 1                                ; ... and made (rx_thread)
flt_prom:   resd 1                                ; the LANCE's PROM bit
flt_mac:    resb 8                                ; the guest's station address, wire order
net_err:    resd 1                                ; bit 0: rx_thread ended, bit 1: a filter failed
net_err_said: resd 1                              ; (the bits net_check has logged)
pc_fn:      resq P_COUNT
pc_rx:      resq 1                                ; the receive handle (pcap_t *)
pc_tx:      resq 1                                ; the send handle
tx_event:   resq 1
rx_ring:    resq 1
tx_ring:    resq 1
n_rx_in:    resq 1                                ; frames Npcap gave the receive thread
n_rx_q:     resq 1                                ; ... put in the ring (segments counted)
n_rx_split: resq 1                                ; segments cut from large frames
n_rx_big:   resq 1                                ; too large, not cut: dropped
n_rx_full:  resq 1                                ; the ring was full: dropped
g_net_sent: resq 1                                ; sent
n_tx_err:   resq 1                                ; pcap_sendpacket failed
g_net_taken: resq 1                               ; (sys/lance.asm) received into the guest's ring
g_net_unwanted: resq 1                            ; ... not for the LANCE's addresses
g_net_off:  resq 1                                ; ... while its receiver was off
net_errbuf: resb 256                              ; pcap_create's message
rx_errmsg:  resb 256                              ; the receive thread's last message
flt_str:    resb 128                              ; the filter's text
net_path:   resb 320
net_dev:    resb 128                              ; \Device\NPF_{GUID}
net_name:   resb 128                              ; the adapter's Windows name and description,
net_desc:   resb 128                              ; for the log
gaa_size:   resd 1

section .text

; ── small helpers ───────────────────────────────────────────────────────────────────────────────

; rdi = the end of the string copied from rsi to rdi (its zero not copied).  Clobbers al, rsi.
put_str:
  mov al, [rsi]
  test al, al
  jz .out
  mov [rdi], al
  inc rsi
  inc rdi
  jmp put_str
.out:
  mov byte [rdi], 0
  ret

; rdi = the end of the address at rsi (6 bytes) written as "xx:xx:xx:xx:xx:xx".  Clobbers rax, rcx,
; rdx, r8.
put_mac:
  xor ecx, ecx
  lea r8, [hexd]
.b:
  movzx eax, byte [rsi + rcx]
  mov edx, eax
  shr edx, 4
  movzx edx, byte [r8 + rdx]
  mov [rdi], dl
  and eax, 15
  movzx eax, byte [r8 + rax]
  mov [rdi + 1], al
  add rdi, 2
  inc ecx
  cmp ecx, 6
  je .out
  mov byte [rdi], ':'
  inc rdi
  jmp .b
.out:
  mov byte [rdi], 0
  ret
section .rdata
hexd: db "0123456789abcdef"
section .text

; log_mac(rcx = 6 bytes): "xx:xx:xx:xx:xx:xx" to the log
log_mac:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, rcx
  xor ebx, ebx
.b:
  mov cl, [rsi + rbx]
  call log_hex8
  inc ebx
  cmp ebx, 6
  je .out
  mov cl, ':'
  call log_char
  jmp .b
.out:
  BACK 40, rbx, rsi

; same_name(rcx = a text of the command line, rdx = a name of Windows', UTF-16) -> eax = 1: the same, but for
; the case of letters A to Z
SAME_MOST equ 1024
same_name:
  push rsi
  sub rsp, 64 + SAME_MOST
  mov rsi, rcx
  xor ecx, ecx                                    ; CP_ACP, as the command line is (GetCommandLineA)
  mov r8, rdx
  xor edx, edx
  mov r9d, -1
  lea rax, [rsp + 64]
  mov [rsp + 32], rax
  mov qword [rsp + 40], SAME_MOST
  mov qword [rsp + 48], 0
  mov qword [rsp + 56], 0
  call WideCharToMultiByte
  test eax, eax
  jz .out
  mov rcx, rsi
  lea rdx, [rsp + 64]
  call same_ci
.out:
  add rsp, 64 + SAME_MOST
  pop rsi
  ret

; eax = 1 when the strings at rcx and rdx are the same but for the case of letters A to Z.  Clobbers rcx,
; rdx, r9, r10.
same_ci:
  movzx r9d, byte [rcx]
  movzx r10d, byte [rdx]
  inc rdx
  inc rcx
  cmp r9d, 'A'
  jb .l1
  cmp r9d, 'Z'
  ja .l1
  or r9d, 0x20
.l1:
  cmp r10d, 'A'
  jb .l2
  cmp r10d, 'Z'
  ja .l2
  or r10d, 0x20
.l2:
  cmp r9d, r10d
  jne .no
  test r9d, r9d
  jnz same_ci
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; w2a(rcx = UTF-16 string or 0, rdx = out, 128 bytes): ASCII, other characters as '?'.  Clobbers
; rax, rcx, rdx, r8.
w2a:
  lea r8, [rdx + 127]
  test rcx, rcx
  jz .out
.c:
  cmp rdx, r8
  jae .out
  movzx eax, word [rcx]
  test eax, eax
  jz .out
  cmp eax, 0x7f
  jb .ok
  mov eax, '?'
.ok:
  mov [rdx], al
  inc rdx
  add rcx, 2
  jmp .c
.out:
  mov byte [rdx], 0
  ret

; mcopy(rcx = to, rdx = from, r8 = bytes).  Clobbers rcx.
mcopy:
  push rsi
  push rdi
  mov rdi, rcx
  mov rsi, rdx
  mov rcx, r8
  rep movsb
  pop rdi
  pop rsi
  ret

;
; u32 net_crc(rcx = bytes, edx = count): the CRC-32's register over them, reflected, from all ones,
; not complemented: the Ethernet FCS is its complement (low byte first on the wire), and the
; LANCE's logical address filter bit is its top 6 bits over a destination address (the Am7990
; manual's appendix B; IRIX 5.3's lance_ioctl hashes the same way).  Clobbers rcx, rdx, r8, r9.
;
net_crc:
  or eax, -1
  test edx, edx
  jz .out
  lea r9, [crc_tab]
.b:
  movzx r8d, byte [rcx]
  xor r8b, al
  shr eax, 8
  xor eax, [r9 + r8*4]
  inc rcx
  dec edx
  jnz .b
.out:
  ret

; rax = r8 + the bytes [rcx, rcx + edx) as big-endian 32-bit words, a last 1-3 bytes as the high
; bytes of one more: the Internet checksum's one's complement sum, folded by csum_fin (32-bit
; words and 16-bit words come to the same sum modulo 0xffff, for a region that starts on an even
; byte of the checksummed data).  Clobbers rcx, rdx, r8, r9.
csum_add:
  mov rax, r8
  mov r9d, edx
.q:
  cmp r9d, 4
  jb .tail
  mov edx, [rcx]
  bswap edx
  add rax, rdx
  add rcx, 4
  sub r9d, 4
  jmp .q
.tail:
  test r9d, r9d
  jz .out
  movzx edx, byte [rcx]
  shl edx, 24
  cmp r9d, 1
  je .add
  movzx r8d, byte [rcx + 1]
  shl r8d, 16
  or edx, r8d
  cmp r9d, 2
  je .add
  movzx r8d, byte [rcx + 2]
  shl r8d, 8
  or edx, r8d
.add:
  add rax, rdx
.out:
  ret

; eax = the checksum field for the sum in rax: folded to 16 bits, complemented.  Clobbers rdx.
csum_fin:
  mov rdx, rax
  shr rdx, 16
  jz .x
  movzx eax, ax
  add rax, rdx
  jmp csum_fin
.x:
  not eax
  and eax, 0xffff
  ret

; ── opening the adapter ─────────────────────────────────────────────────────────────────────────

;
; u32 net_open(rcx = the adapter's name or "auto", rdx = the guest's station address, 6 bytes in
; wire order): Npcap on the host adapter, the rings and the two threads.  0 when attached; else the
; reason is in the log.
;
net_open:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 64
  mov r12, rcx                                    ; the name
  mov eax, [rdx]                                  ; the first filter's address
  mov [flt_mac], eax
  mov ax, [rdx + 4]
  mov [flt_mac + 4], ax
  ; Npcap's wpcap.dll, by its full path
  lea rcx, [net_path]
  mov edx, 260
  call GetSystemDirectoryA
  test eax, eax
  jz .nonpcap
  cmp eax, 260
  jae .nonpcap
  lea rdi, [net_path]
  add rdi, rax
  lea rsi, [s_wpcap]
  call put_str
  lea rcx, [net_path]
  xor edx, edx
  mov r8d, LOAD_WITH_ALTERED_SEARCH_PATH
  call LoadLibraryExA
  test rax, rax
  jz .nonpcap
  mov r13, rax
  lea rsi, [pc_names]
  lea rdi, [pc_fn]
.fn:
  cmp byte [rsi], 0
  je .fns
  mov rcx, r13
  mov rdx, rsi
  call GetProcAddress
  test rax, rax
  jz .nofn
  mov [rdi], rax
  add rdi, 8
.skip:
  lodsb
  test al, al
  jnz .skip
  jmp .fn
.fns:
  ; the adapters
  lea rcx, [s_iphlp]
  call LoadLibraryA
  test rax, rax
  jz .noiphlp
  mov rcx, rax
  lea rdx, [s_gaa]
  call GetProcAddress
  test rax, rax
  jz .noiphlp
  mov r14, rax
  mov dword [gaa_size], 1 << 16
.gaa:
  mov ecx, [gaa_size]
  add ecx, 4096
  call os_valloc
  test rax, rax
  jz .nomem
  mov r15, rax
  xor ecx, ecx                                    ; AF_UNSPEC
  mov edx, GAA_FLAGS
  xor r8d, r8d
  mov r9, r15
  lea rax, [gaa_size]
  mov [rsp + 32], rax
  call r14
  cmp eax, ERROR_BUFFER_OVERFLOW
  jne .gaa_done
  mov rcx, r15                                    ; (gaa_size is now what it needs)
  call os_vfree
  jmp .gaa
.gaa_done:
  test eax, eax
  jnz .gaafail
  mov rcx, r12
  lea rdx, [s_auto]
  call same_ci
  mov esi, eax                                    ; 1: auto
  mov rbx, r15
.ad:
  test rbx, rbx
  jz .noad
  test esi, esi
  jz .byname
  cmp dword [rbx + AA_IFTYPE], 6
  jne .adnext
  cmp dword [rbx + AA_OPER], 1
  jne .adnext
  cmp qword [rbx + AA_GATEWAY], 0
  jne .found
  jmp .adnext
.byname:
  mov rcx, r12
  mov rdx, [rbx + AA_NAME]
  call same_ci
  test eax, eax
  jnz .found
  mov rdx, [rbx + AA_FRIENDLY]
  test rdx, rdx
  jz .bydesc
  mov rcx, r12
  call same_name
  test eax, eax
  jnz .found
.bydesc:
  mov rdx, [rbx + AA_DESC]
  test rdx, rdx
  jz .adnext
  mov rcx, r12
  call same_name
  test eax, eax
  jnz .found
.adnext:
  mov rbx, [rbx + AA_NEXT]
  jmp .ad
.found:
  mov rcx, [rbx + AA_FRIENDLY]
  lea rdx, [net_name]
  call w2a
  mov rcx, [rbx + AA_DESC]
  lea rdx, [net_desc]
  call w2a
  lea rdi, [net_dev]
  lea rsi, [s_npf]
  call put_str
  mov rsi, [rbx + AA_NAME]
  call put_str
  mov rcx, r15
  call os_vfree
  ; the receive handle
  lea rcx, [net_dev]
  lea rdx, [net_errbuf]
  call [pc_fn + P_CREATE]
  test rax, rax
  jz .pcfail_create
  mov [pc_rx], rax
  mov rcx, rax
  mov edx, SNAPLEN
  call [pc_fn + P_SNAPLEN]
  mov rcx, [pc_rx]
  mov edx, 1
  call [pc_fn + P_PROMISC]
  mov rcx, [pc_rx]
  mov edx, RX_WAIT
  call [pc_fn + P_TIMEOUT]
  mov rcx, [pc_rx]
  mov edx, 1
  call [pc_fn + P_IMMEDIATE]
  mov rcx, [pc_rx]
  mov edx, KBUF
  call [pc_fn + P_BUFSIZE]
  mov rcx, [pc_rx]
  call activate
  test eax, eax
  jnz .fail
  call rx_set_filter
  test eax, eax
  jnz .fltfail
  ; the send handle: captures nothing
  lea rcx, [net_dev]
  lea rdx, [net_errbuf]
  call [pc_fn + P_CREATE]
  test rax, rax
  jz .pcfail_create
  mov [pc_tx], rax
  mov rcx, rax
  mov edx, 128
  call [pc_fn + P_SNAPLEN]
  mov rcx, [pc_tx]
  mov edx, RX_WAIT
  call [pc_fn + P_TIMEOUT]
  mov rcx, [pc_tx]
  mov edx, KBUF_TX
  call [pc_fn + P_BUFSIZE]
  mov rcx, [pc_tx]
  call activate
  test eax, eax
  jnz .fail
  mov rcx, [pc_tx]
  lea rdx, [s_f_none]
  xor r8d, r8d
  call set_filter
  test eax, eax
  jnz .fltfail
  ; the rings, the send thread's event, the threads
  mov ecx, (RXN + TXN) * SLOT
  call os_valloc
  test rax, rax
  jz .nomem
  mov [rx_ring], rax
  add rax, RXN * SLOT
  mov [tx_ring], rax
  xor ecx, ecx
  xor edx, edx                                    ; auto-reset
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  test rax, rax
  jz .nothread
  mov [tx_event], rax
  lea r8, [rx_thread]
  call start_thread
  test eax, eax
  jz .nothread
  lea r8, [tx_thread]
  call start_thread
  test eax, eax
  jz .nothread
  mov dword [g_net_on], 1
  ; "net: the LANCE is on Ethernet (its description); the guest is 08:00:69:15:00:01; Npcap
  ; version ..." (the host's own address and GUID stay out of the log)
  LOG "net: the LANCE is on ", TEXT net_name, " (", TEXT net_desc, "); the guest is "
  lea rcx, [flt_mac]
  call log_mac
  LOG "; "
  call [pc_fn + P_VERSION]
  LOG STR rax, NL, FLUSH
  xor eax, eax
  jmp .out
.nonpcap:
  LOG "net: --ether needs Npcap (npcap.com): no ", TEXT net_path
  jmp .fail_nl
.nofn:
  LOG "net: Npcap's wpcap.dll has no ", STR rsi
  jmp .fail_nl
.noiphlp:
  LOG "net: no GetAdaptersAddresses in iphlpapi.dll"
  jmp .fail_nl
.gaafail:
  mov ebx, eax
  LOG "net: GetAdaptersAddresses failed: ", DEC ebx
  jmp .fail_nl
.noad:
  test esi, esi
  jz .noname
  LOG "net: --ether auto: no Ethernet adapter is up with a default gateway", NL
  jmp .list
.noname:
  LOG "net: --ether: no host adapter called ", STR r12, NL
.list:                                            ; every adapter: name  (description)  {GUID}
  LOG "net: the host's adapters (--ether takes the name, the description or the {GUID}):", NL
  mov rbx, r15
.li:
  test rbx, rbx
  jz .fail
  LOG "net:   "
  mov rcx, [rbx + AA_FRIENDLY]
  lea rdx, [net_name]
  call w2a
  LOG TEXT net_name, "  ("
  mov rcx, [rbx + AA_DESC]
  lea rdx, [net_desc]
  call w2a
  LOG TEXT net_desc, ")  ", STR qword [rbx + AA_NAME], NL
  mov rbx, [rbx + AA_NEXT]
  jmp .li
.pcfail_create:
  lea rcx, [s_pcfail]
  call log_str
  lea rcx, [net_errbuf]
  call log_str
  jmp .fail_nl
.fltfail:
  lea rcx, [s_pcfail]
  call log_str
  lea rcx, [rx_errmsg]
  call log_str
  jmp .fail_nl
.nomem:
  LOG "net: no memory for the rings"
  jmp .fail_nl
.nothread:
  LOG "net: a thread couldn't be made"
.fail_nl:
  call log_nl
.fail:
  call log_flush
  mov eax, 1
.out:
  BACK 64, rbx, rsi, rdi, r12, r13, r14, r15

; eax = 0 when pcap_activate(rcx) succeeded (a warning is logged), else 1 with its message logged
activate:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  call [pc_fn + P_ACTIVATE]
  test eax, eax
  jz .ok
  mov esi, eax
  lea rcx, [s_pcfail]
  test esi, esi
  jns .warn
  call log_str
  jmp .say
.warn:
  LOG "net: Npcap's warning: "
.say:
  mov ecx, esi
  call [pc_fn + P_STATUS]
  LOG STR rax, ": "
  mov rcx, rbx
  call [pc_fn + P_GETERR]
  LOG STR rax, NL
  test esi, esi
  jns .ok
  mov eax, 1
  jmp .out
.ok:
  xor eax, eax
.out:
  BACK 40, rbx, rsi

; eax = 1 when the thread at r8 was made (it runs on without its handle)
start_thread:
  sub rsp, 56
  xor ecx, ecx
  xor edx, edx
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateThread
  test rax, rax
  jz .no
  mov rcx, rax
  call CloseHandle
  mov eax, 1
  jmp .out
.no:
  xor eax, eax
.out:
  add rsp, 56
  ret

; eax = 0 when the BPF program in text rdx is the filter of handle rcx, optimized when r8d = 1 (not
; for the send handle's, which libpcap's optimizer would refuse: "expression rejects all
; packets"); else -1, with pcap's message in rx_errmsg
set_filter:
  push rbx
  push rsi
  sub rsp, 72                                     ; [rsp + 48]: the bpf_program
  mov rbx, rcx
  mov r9d, r8d
  mov r8, rdx
  lea rdx, [rsp + 48]
  mov rcx, rbx
  or dword [rsp + 32], -1                         ; PCAP_NETMASK_UNKNOWN
  call [pc_fn + P_COMPILE]
  test eax, eax
  jnz .err
  mov rcx, rbx
  lea rdx, [rsp + 48]
  call [pc_fn + P_SETFILTER]
  mov esi, eax
  lea rcx, [rsp + 48]
  call [pc_fn + P_FREECODE]
  test esi, esi
  jnz .err
  xor eax, eax
  jmp .out
.err:
  mov rcx, rbx
  call [pc_fn + P_GETERR]
  lea rdx, [rx_errmsg]
  xor ecx, ecx
.cp:
  mov r8b, [rax + rcx]
  mov [rdx + rcx], r8b
  test r8b, r8b
  jz .cpd
  inc ecx
  cmp ecx, 255
  jb .cp
  mov byte [rdx + rcx], 0
.cpd:
  or eax, -1
.out:
  BACK 72, rbx, rsi

; eax = 0 when the receive handle's filter is the one for flt_mac and flt_prom (above)
rx_set_filter:
  push rsi
  push rdi
  sub rsp, 40
  lea rdi, [flt_str]
  cmp dword [flt_prom], 0
  jne .src
  lea rsi, [s_f_dst]
  call put_str
  lea rsi, [flt_mac]
  call put_mac
  lea rsi, [s_f_mc]
  call put_str
.src:
  lea rsi, [s_f_src]
  call put_str
  lea rsi, [flt_mac]
  call put_mac
  mov rcx, [pc_rx]
  lea rdx, [flt_str]
  mov r8d, 1
  call set_filter
  add rsp, 40
  pop rdi
  pop rsi
  ret

; ── the LANCE's side (under the device lock) ────────────────────────────────────────────────────

;
; void net_filter(rcx = the station address (6 bytes, wire order), edx = the PROM bit): the receive
; filter for an INIT's initialization block; the receive thread makes it between reads
;
net_filter:
  neg edx
  sbb edx, edx
  and edx, 1
  mov eax, [rcx]
  cmp eax, [flt_mac]
  jne .new
  mov ax, [rcx + 4]
  cmp ax, [flt_mac + 4]
  jne .new
  cmp edx, [flt_prom]
  je .out
.new:
  mov eax, [rcx]
  mov [flt_mac], eax
  mov ax, [rcx + 4]
  mov [flt_mac + 4], ax
  mov [flt_prom], edx
  inc dword [flt_req]
.out:
  ret

; u32 net_tx_room(): 1 while the send ring has room for a frame
net_tx_room:
  mov rax, [tx_head]
  sub rax, [tx_tail]
  cmp rax, TXN
  setb al
  movzx eax, al
  ret

; void net_tx(rcx = a frame, edx = its length, FCS not included): into the send ring (after
; net_tx_room); net_tx_kick sends.  A frame longer than the wire's is cut (babble isn't modelled).
net_tx:
  push rsi
  push rdi
  mov rax, [tx_head]
  and eax, TXN - 1
  imul rax, rax, SLOT
  add rax, [tx_ring]
  cmp edx, ETH_MAX
  jbe .len
  mov edx, ETH_MAX
.len:
  mov [rax], edx
  lea rdi, [rax + SLOT_DATA]
  mov rsi, rcx
  mov ecx, edx
  rep movsb
  inc qword [tx_head]                             ; (published: the frame is written)
  pop rdi
  pop rsi
  ret

; void net_tx_kick(): the send thread looks at its ring
net_tx_kick:
  sub rsp, 40
  mov rcx, [tx_event]
  call SetEvent
  add rsp, 40
  ret

; rax = the oldest frame in the receive ring: its length (with the FCS) at [rax], the frame at
; rax + 8; 0 when the ring is empty
net_rx_peek:
  mov rax, [rx_tail]
  cmp rax, [rx_head]
  je .none
  and eax, RXN - 1
  imul rax, rax, SLOT
  add rax, [rx_ring]
  ret
.none:
  xor eax, eax
  ret

; void net_rx_pop(): that frame is done with
net_rx_pop:
  inc qword [rx_tail]
  ret

; void net_check(): a receive thread's trouble to the log, once
net_check:
  mov eax, [net_err]
  cmp eax, [net_err_said]
  jne .say
  ret
.say:
  push rbx
  sub rsp, 32
  mov ebx, eax
  xor eax, [net_err_said]
  mov [net_err_said], ebx
  lea rcx, [s_rxerr]
  test eax, 1
  jnz .msg
  lea rcx, [s_flterr]
.msg:
  call log_str
  lea rcx, [rx_errmsg]
  call log_str
  call log_nl
  BACK 32, rbx

; void net_report(): the counts, at the run's end (attached only)
net_report:
  cmp dword [g_net_on], 0
  jne .go
  ret
.go:
  sub rsp, 40
  call net_check
  LOG "net: sent ", DEC qword [g_net_sent], " frames (", DEC qword [n_tx_err], \
      " failed); received ", DEC qword [n_rx_q], " for the guest (", DEC qword [n_rx_split], \
      " segments cut from large ones, ", DEC qword [n_rx_big], " too large, ", \
      DEC qword [n_rx_full], " lost to a full ring); the LANCE took ", DEC qword [g_net_taken], \
      ", ", DEC qword [g_net_unwanted], " not for it, ", DEC qword [g_net_off], \
      " while it wasn't receiving", NL
  add rsp, 40
  ret

; ── the receive thread ──────────────────────────────────────────────────────────────────────────

; DWORD rx_thread(void *): pcap_next_ex until an error (logged by net_check)
rx_thread:
  push rbx
  push rsi
  push rdi
  sub rsp, 48                                     ; [rsp + 32] the header, [rsp + 40] the frame
.loop:
  mov eax, [flt_req]
  cmp eax, [flt_done]
  je .read
  mov [flt_done], eax                             ; (a change asked for meanwhile: the next time)
  call rx_set_filter
  test eax, eax
  jz .read
  or dword [net_err], 2
.read:
  mov rcx, [pc_rx]
  lea rdx, [rsp + 32]
  lea r8, [rsp + 40]
  call [pc_fn + P_NEXT]
  cmp eax, 1
  je .got
  test eax, eax
  jz .loop                                        ; (the wait ended with nothing)
  mov rcx, [pc_rx]                                ; an error: the message, then the thread ends
  call [pc_fn + P_GETERR]
  lea rdx, [rx_errmsg]
  xor ecx, ecx
.cp:
  mov r8b, [rax + rcx]
  mov [rdx + rcx], r8b
  test r8b, r8b
  jz .cpd
  inc ecx
  cmp ecx, 255
  jb .cp
  mov byte [rdx + rcx], 0
.cpd:
  or dword [net_err], 1
  xor eax, eax
  BACK 48, rbx, rsi, rdi
.got:
  inc qword [n_rx_in]
  mov rax, [rsp + 32]
  mov edx, [rax + PH_CAPLEN]
  mov rcx, [rsp + 40]
  call rx_frame
  jmp .loop

; rax = the receive ring's next free entry, or 0 when it is full.  Clobbers rcx.
rx_slot:
  mov rax, [rx_head]
  mov rcx, rax
  sub rcx, [rx_tail]
  cmp rcx, RXN
  jae .full
  and eax, RXN - 1
  imul rax, rax, SLOT
  add rax, [rx_ring]
  ret
.full:
  xor eax, eax
  ret

; rx_frame(rcx = a frame Npcap gave, edx = its length): into the receive ring as the wire would
; have brought it
rx_frame:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rsi, rcx
  mov r12d, edx
  cmp r12d, 14
  jb .out
  cmp r12d, ETH_MAX
  ja .big
  call rx_slot
  test rax, rax
  jz .full
  mov rbx, rax
  lea rdi, [rbx + SLOT_DATA]
  mov ecx, r12d
  rep movsb
  lea rcx, [rbx + SLOT_DATA]
  mov edx, r12d
  call fix_sums
  mov rcx, rbx
  mov edx, r12d
  call rx_finish
  jmp .out
.big:
  mov rcx, rsi
  mov edx, r12d
  call rx_split
  test eax, eax
  jnz .out
  inc qword [n_rx_big]
  jmp .out
.full:
  inc qword [n_rx_full]
.out:
  BACK 40, rbx, rsi, rdi, r12

; rx_finish(rcx = the ring entry, edx = the frame's length in it): padded to 60 bytes, the FCS
; after it, its length with the FCS, published
rx_finish:
  push rbx
  push rdi
  push r12
  sub rsp, 32
  mov rbx, rcx
  mov r12d, edx
  cmp r12d, ETH_MIN
  jae .padded
  lea rdi, [rbx + SLOT_DATA + r12]
  mov ecx, ETH_MIN
  sub ecx, r12d
  xor eax, eax
  rep stosb
  mov r12d, ETH_MIN
.padded:
  lea rcx, [rbx + SLOT_DATA]
  mov edx, r12d
  call net_crc
  not eax
  mov [rbx + SLOT_DATA + r12], eax                ; the FCS, its low byte first on the wire
  add r12d, 4
  mov [rbx], r12d
  inc qword [rx_head]                             ; (published: the frame is written)
  inc qword [n_rx_q]
  add rsp, 32
  pop r12
  pop rdi
  pop rbx
  ret

; fix_sums(rcx = a frame, edx = its length): an IPv4 frame's header checksum, and its TCP or UDP
; checksum unless it is a fragment (whose checksum covers the whole datagram), made over what the
; frame holds (header comment: the host's sends come before the adapter's offloads).  Other frames
; are left alone.
fix_sums:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12d, edx
  cmp r12d, 14 + 20
  jb .out
  cmp word [rcx + 12], 0x0008                     ; EtherType 0x0800: IPv4
  jne .out
  lea rbx, [rcx + 14]
  movzx eax, byte [rbx]
  mov edx, eax
  shr edx, 4
  cmp edx, 4
  jne .out
  and eax, 15
  shl eax, 2                                      ; the header's length
  cmp eax, 20
  jb .out
  mov esi, eax
  movzx edi, word [rbx + 2]
  rol di, 8                                       ; the datagram's
  cmp edi, esi
  jb .out
  lea eax, [rdi + 14]
  cmp eax, r12d
  ja .out                                         ; (more than the frame holds: left alone)
  mov word [rbx + 10], 0
  mov rcx, rbx
  mov edx, esi
  xor r8d, r8d
  call csum_add
  call csum_fin
  rol ax, 8
  mov [rbx + 10], ax
  movzx eax, word [rbx + 6]
  test eax, 0xff3f                                ; MF, the fragment offset (big-endian 0x3fff)
  jnz .out
  movzx eax, byte [rbx + 9]
  lea r13, [rbx + rsi + 16]                       ; TCP: the checksum at +16, 20 bytes at least
  mov ecx, 20
  cmp eax, 6
  je .l4
  lea r13, [rbx + rsi + 6]                        ; UDP: at +6, 8 bytes
  mov ecx, 8
  cmp eax, 17
  jne .out
.l4:
  sub edi, esi                                    ; the TCP or UDP length
  cmp edi, ecx
  jb .out
  mov word [r13], 0
  shl eax, 16                                     ; the pseudo-header: the addresses, the protocol,
  or eax, edi                                     ; the length
  mov r8d, eax
  lea rcx, [rbx + 12]
  mov edx, 8
  call csum_add
  mov r8, rax
  lea rcx, [rbx + rsi]
  mov edx, edi
  call csum_add
  call csum_fin
  cmp byte [rbx + 9], 17
  jne .store
  test eax, eax                                   ; (UDP: 0 means "none"; a sum of 0 is sent as
  jnz .store                                      ; all ones)
  mov eax, 0xffff
.store:
  rol ax, 8
  mov [r13], ax
.out:
  BACK 32, rbx, rsi, rdi, r12, r13

; eax = 1 when the frame at rcx, edx bytes (longer than the wire's), was an IPv4 TCP segment and
; went into the ring as segments of at most IP_MAX bytes of IP (or met a full ring: counted);
; 0 when it isn't one (the caller drops it)
rx_split:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 64                                     ; [rsp + 32] the headers' length, + 36 the
  mov rsi, rcx                                    ; payload's, + 40 the most a segment carries,
  mov r12d, edx                                   ; + 44 the sequence number, + 48 the IP id,
  cmp word [rsi + 12], 0x0008                     ; + 52 this segment's payload
  jne .no
  movzx eax, byte [rsi + 14]
  mov edx, eax
  shr edx, 4
  cmp edx, 4
  jne .no
  and eax, 15
  shl eax, 2
  cmp eax, 20
  jb .no
  mov r13d, eax                                   ; the IP header's length
  cmp byte [rsi + 14 + 9], 6                      ; TCP
  jne .no
  movzx eax, word [rsi + 14 + 6]
  test eax, 0xff3f                                ; not a fragment (big-endian 0x3fff)
  jnz .no
  lea eax, [r13 + 14 + 20]
  cmp eax, r12d
  ja .no
  lea rbx, [rsi + r13 + 14]                       ; the TCP header
  movzx eax, byte [rbx + 12]
  shr eax, 4
  shl eax, 2
  cmp eax, 20
  jb .no
  mov r14d, eax                                   ; its length
  lea eax, [r13 + r14 + 14]
  cmp eax, r12d
  jae .no
  mov [rsp + 32], eax
  mov ecx, r12d
  sub ecx, eax
  mov [rsp + 36], ecx
  mov eax, IP_MAX
  sub eax, r13d
  sub eax, r14d
  mov [rsp + 40], eax
  mov eax, [rbx + 4]
  bswap eax
  mov [rsp + 44], eax
  movzx eax, word [rsi + 14 + 4]
  rol ax, 8
  mov [rsp + 48], eax
  xor r15d, r15d                                  ; the payload sent so far
.seg:
  call rx_slot
  test rax, rax
  jz .full
  mov rdi, rax
  mov eax, [rsp + 36]
  sub eax, r15d
  cmp eax, [rsp + 40]
  jbe .n
  mov eax, [rsp + 40]
.n:
  mov [rsp + 52], eax
  lea rcx, [rdi + SLOT_DATA]                      ; the headers, then this segment's payload
  mov rdx, rsi
  mov r8d, [rsp + 32]
  call mcopy
  mov eax, [rsp + 32]
  lea rcx, [rdi + SLOT_DATA + rax]
  lea rdx, [rsi + rax]
  add rdx, r15
  mov r8d, [rsp + 52]
  call mcopy
  lea rbx, [rdi + SLOT_DATA + 14]                 ; its IP header: length, id, checksum
  mov eax, r13d
  add eax, r14d
  add eax, [rsp + 52]
  rol ax, 8
  mov [rbx + 2], ax
  mov eax, [rsp + 48]
  rol ax, 8
  mov [rbx + 4], ax
  inc dword [rsp + 48]
  mov word [rbx + 10], 0
  mov rcx, rbx
  mov edx, r13d
  xor r8d, r8d
  call csum_add
  call csum_fin
  rol ax, 8
  mov [rbx + 10], ax
  lea rbx, [rdi + r13 + SLOT_DATA + 14]           ; its TCP header: sequence number, flags
  mov eax, [rsp + 44]
  add eax, r15d
  bswap eax
  mov [rbx + 4], eax
  mov al, [rbx + 13]
  test r15d, r15d
  jz .first
  and al, 0x7f                                    ; CWR on the first only
.first:
  mov edx, r15d
  add edx, [rsp + 52]
  cmp edx, [rsp + 36]
  je .last
  and al, 0xf6                                    ; FIN and PSH on the last only
.last:
  mov [rbx + 13], al
  mov word [rbx + 16], 0                          ; its checksum
  mov r8d, r14d
  add r8d, [rsp + 52]
  or r8d, 6 << 16
  lea rcx, [rdi + SLOT_DATA + 14 + 12]
  mov edx, 8
  call csum_add
  mov r8, rax
  mov rcx, rbx
  mov edx, r14d
  add edx, [rsp + 52]
  call csum_add
  call csum_fin
  rol ax, 8
  mov [rbx + 16], ax
  mov rcx, rdi
  mov edx, [rsp + 32]
  add edx, [rsp + 52]
  call rx_finish
  inc qword [n_rx_split]
  add r15d, [rsp + 52]
  cmp r15d, [rsp + 36]
  jb .seg
  mov eax, 1
  jmp .out
.full:
  inc qword [n_rx_full]
  mov eax, 1
  jmp .out
.no:
  xor eax, eax
.out:
  BACK 64, rbx, rsi, rdi, r12, r13, r14, r15

; ── the send thread ─────────────────────────────────────────────────────────────────────────────

; DWORD tx_thread(void *): every frame in the send ring, at each net_tx_kick.  Never returns.
tx_thread:
  push rbx
  sub rsp, 32
.wait:
  mov rcx, [tx_event]
  mov edx, -1                                     ; INFINITE
  call WaitForSingleObject
.next:
  mov rax, [tx_tail]
  cmp rax, [tx_head]
  je .wait
  and eax, TXN - 1
  imul rax, rax, SLOT
  add rax, [tx_ring]
  mov rbx, rax
  mov rcx, [pc_tx]
  lea rdx, [rbx + SLOT_DATA]
  mov r8d, [rbx]
  call [pc_fn + P_SEND]
  test eax, eax
  jnz .err
  inc qword [g_net_sent]
  jmp .sent
.err:
  inc qword [n_tx_err]
.sent:
  inc qword [tx_tail]
  jmp .next
