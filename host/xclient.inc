;
; xclient.inc - B2R as a client of IRIX's X server (host/xclient.asm), as who uses it sees it
; (host/drop.asm, host/dragout.asm, test/droptest.py, test/dragouttest.py)
;

%ifndef XCLIENT_INC
%define XCLIENT_INC 1

; a number as it lies in a request or an answer
%define BE(x) ((((x) & 0xff) << 24) | (((x) & 0xff00) << 8) | (((x) >> 8) & 0xff00) | (((x) >> 24) & 0xff))

; a word of a request, at rdi: what a 32-bit register has, or a number
%macro PUT 1
  movbe [rdi], %1
  add rdi, 4
%endmacro
%macro PUTN 1
  mov dword [rdi], BE(%1)
  add rdi, 4
%endmacro

XSCREENS      equ 8                               ; the most screens looked at
XEVENTS       equ 64                              ; the events that can wait (a power of 2)
XREQ          equ 32 << 10                        ; requests that wait to go, bytes
XPKT          equ 320 << 10                       ; the longest answer, bytes: a server's greeting has
                                                  ;   up to 256 KiB, and a picture of some of the screen
                                                  ;   300 (host/drop.asm)
XSAID         equ 128                             ; why the server refuses: room for its words

; why nothing more comes of it (xc_t.err)
XE_NONE       equ 1                               ; all of the link's connections are used
XE_SILENT     equ 2                               ; IRIX doesn't answer
XE_NOX        equ 3                               ; it has no X server
XE_REFUSED    equ 4                               ; which doesn't let B2R in: .said has its reason
XE_BROKEN     equ 5                               ; the connection broke off
XE_LATE       equ 6                               ; the server takes longer than it may (.end)
XE_FAULT      equ 7                               ; its answers make no sense

; a client
struc xc_t
  .pkt:       resq 1                              ; the packet that came last: room for XPKT bytes, its
                                                  ;   user's
  .cn:        resq 1                              ; its connection (host/link.inc); 0: none
  .end:       resq 1                              ; ms (GetTickCount64): the server has to have
                                                  ;   answered by then
  .err:       resd 1                              ; XE_*; 0: all is well
  .seq:       resd 1                              ; the last request's number
  .time:      resd 1                              ; the server's, when a property of ours changed last
  .ids:       resd 1                              ; the numbers for what it makes: this one and on,
  .own:       resd 1                              ;   in these bits; the others say whose a thing is
  .screens:   resd 1                              ; the server's screens,
  .roots:     resd XSCREENS                       ;   and the window that each has behind all others
  .req_n:     resd 1                              ; bytes in .req
  .in:        resd 1                              ; 1: the server has let it in
  .given:     resd 1                              ; 1: the user waits for an XV_GIVEN too (xc_event)
  .got:       resd 1                              ; bytes of the packet that comes,
  .need:      resd 1                              ;   and how many it has, as far as is known
  .ev_put:    resd 1                              ; events kept so far, and given out
  .ev_get:    resd 1
  .said:      resb XSAID
  alignb 32
  .event:     resb 32                             ; the one given out last
  .events:    resb 32 * XEVENTS
  .req:       resb XREQ
endstruc

; events, by their first byte
XV_PROPERTY   equ 28                              ; PropertyNotify: one of our window's has changed (only
                                                  ;   .time tells of it)
XV_ASKED      equ 30                              ; SelectionRequest: a selection of ours is wanted
XV_GIVEN      equ 31                              ; SelectionNotify: ... the answer
XV_MESSAGE    equ 33                              ; ClientMessage
XV_SENT       equ 0x80                            ; (with it: another client has sent it)

; atoms that every server has
XA_ATOM       equ 4
XA_STRING     equ 31
XA_WM_NAME    equ 39
XA_WM_CLASS   equ 67

%endif
