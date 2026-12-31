;
; link.inc - the connections and datagrams of B2R's own machine on the guest's Ethernet
; (host/link.asm), as the code that uses them sees them (host/copy.asm, host/nfs.asm,
; test/linktest.py)
;

%ifndef LINK_INC
%define LINK_INC 1

TC_SEND     equ 1 << 20                           ; bytes a connection holds to be sent, or sent and
                                                  ;   not acknowledged (a power of 2)
TC_RECV     equ 1 << 18                           ; ... received and not yet read (a power of 2)

; tc_t.state, the link's word for where a connection is
TC_FREE     equ 0
TC_ASKED    equ 1                                 ; the guest has been asked, and hasn't answered
TC_OPEN     equ 2
TC_DEAD     equ 3                                 ; over before its time: .err says why

; tc_t.err
LE_SILENT   equ 1                                 ; the guest doesn't answer
LE_REFUSED  equ 2                                 ; nothing listens at that port
LE_RESET    equ 3                                 ; the guest broke it off

; tc_t.want, what the user asks of the link
TW_NONE     equ 0
TW_OPEN     equ 1
TW_CLOSE    equ 2
TW_HELD     equ 3                                 ; being filled in (link_open)

; Each field has one writer: the link (the thread that runs the devices) or the connection's user.
; The counts of bytes are of the stream from its start, so they never wrap
struc tc_t
  ; given by link_open
  .lport:     resd 1                              ; our port and the guest's
  .rport:     resd 1
  .iss:       resd 1                              ; our first sequence number: the SYN's, so the one
                                                  ;   before the stream's first byte's
  ; the link's, and nobody else's business
  .irs:       resd 1                              ; the guest's first sequence number
  .rip:       resd 1                              ; its address, as it lies in a packet
  .mss:       resd 1                              ; the most bytes the guest takes in a segment
  .wnd:       resd 1                              ; the guest's window, and the largest it has been
  .wmax:      resd 1
  .nxt:       resq 1                              ; bytes sent; after a timeout again from .una on
  .top:       resq 1                              ; ... sent at most
  .edge:      resq 1                              ; where the window ends that the guest was told of
  .told:      resq 1                              ; the bytes last acknowledged to it
  .due:       resq 1                              ; ms: when to send again (0: nothing to wait for)
  .ackat:     resq 1                              ; ms: when to acknowledge at the latest
  .rto:       resd 1                              ; ms: how long to wait for an acknowledgement
  .tries:     resd 1                              ; how often it has been waited for in vain
  .dups:      resd 1                              ; acknowledgements that said nothing new
  .ackdue:    resd 1                              ; 0, 1: by .ackat, 2: now
  .finsent:   resd 1                              ; our end of the stream has been sent
  .force:     resd 1                              ; send something, whatever the window
  ; the link's, for the user to read
  alignb 64
  .state:     resd 1                              ; TC_*
  .err:       resd 1                              ; LE_*, with TC_DEAD
  .una:       resq 1                              ; bytes the guest has acknowledged
  .got:       resq 1                              ; bytes received
  .eof:       resd 1                              ; 1: and there won't be more
  .finack:    resd 1                              ; 1: the guest has our end of the stream
  .news:      resd 1                              ; counts up when something has happened
  .resent:    resd 1                              ; how often something was sent again
  ; the user's
  alignb 64
  .want:      resd 1                              ; TW_*
  .fin:       resd 1                              ; 1: nothing comes after .put
  .put:       resq 1                              ; bytes given to send
  .taken:     resq 1                              ; bytes read
  .waits:     resd 1                              ; 1: waiting for .event
  .prompt:    resd 1                              ; 1: what is given goes at once, also a little
  .sbuf:      resq 1                              ; TC_SEND bytes, then TC_RECV
  .rbuf:      resq 1
  .event:     resq 1                              ; set when .news moves and .waits is 1
  alignb 64
endstruc

; ── a datagram of the guest's for this machine's own servers (UDP), and what they answer ──
; link_udp gives them in their order, link_answer is done with one.  All but .alen and .ans is the
; link's
UDN         equ 32                                ; how many it keeps (a power of 2)
UD_ROOM     equ 9216                              ; the longest, and the longest answer, with UDP's
                                                  ;   header (a multiple of 64)
UDP_HEAD    equ 8
PORT_RPC    equ 0x6f00                            ; 111, the portmapper's, and 2049, NFS's: as words
PORT_NFS    equ 0x0108                            ;   in a packet

UD_FREE     equ 0
UD_PART     equ 1                                 ; its pieces are coming
UD_CAME     equ 2                                 ; whole: the server's until its answer has gone
UD_KEPT     equ 3                                 ; the answer is kept, should it be asked again

struc ud_t
  .state:     resd 1                              ; UD_*
  .ip:        resd 1                              ; whose it is (an address, as it lies in a packet),
  .port:      resd 1                              ;   from which port,
  .to:        resd 1                              ;   for which of ours (both as they lie)
  .id:        resd 1                              ; its pieces' number
  .last:      resd 1                              ; its bytes (0: the last piece hasn't come)
  .top:       resd 1                              ; where the furthest piece ends
  .eights:    resd 1                              ; how many eights of bytes have come
  .at:        resq 1                              ; ms: when it came, or its answer went
  .again:     resd 1                              ; 1: the answer is to go once more
  .len:       resd 1                              ; the bytes at .data
  .alen:      resd 1                              ; the answer's bytes at .adata (0: there is none)
  alignb 64
  .map:       resb UD_ROOM / 64                   ; which eights have come
  alignb 64
  .req:       resb UDP_HEAD                       ; the datagram
  .data:      resb UD_ROOM - UDP_HEAD
  .ans:       resb UDP_HEAD                       ; the answer
  .adata:     resb UD_ROOM - UDP_HEAD
  alignb 64
endstruc

%endif
