;
; xclient.asm - B2R as a client of IRIX's X server, as any machine on its Ethernet could be: what
; host/drop.asm and host/dragout.asm need of X's protocol, over B2R's own link (host/link.asm).
; docs/files.md "Drops"
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  X is a protocol, the same one in every release of IRIX's, and the server listens for it at TCP's
;  port 6000.  So nothing of B2R's has to be in IRIX to look at the windows there, to ask them
;  something, and to answer.
;
;  Who is let in.  SGI's Xsession of 5.3 and 6.2 runs "xhost +": everybody is (tried on both,
;  2026-12-15).  6.5's lets in only the machines that /etc/X0.hosts lists, and B2R's set-up puts our
;  address there (tools/guest/setup; tried on 6.5.22, 2026-12-17).  Where we aren't among them, B2R
;  gets a refusal and the server's reason for it (XE_REFUSED): it has nothing to show who it is, and looks
;  for nothing.
;
;  The wire.  The client says which byte comes first in a word; it is the high one here, as in
;  IRIX.  Requests have no number in them: both sides count them from 1, and an answer or an error
;  says which one it is for.  Many requests have no answer.  They wait in .req until there is
;  something to wait for (xc_reply, xc_event), or xc_send; so what follows one another needs one
;  segment, and one round trip.
;  Events come at any time, also before an answer: they are kept (xc_event).
;
;  rbx is the client's xc_t in all of this: one thread's, and zeros at first but for .pkt.
;
;  Nothing waits for ever.  The server has time for an answer until .end (xc_limit).  When that is
;  over, or the connection is, .err is set, and from then on everything returns at once and with
;  nothing.  So a user does what it has to do and looks at .err when nothing has come of it.
;
;  An error of X's for a request without an answer is nobody's business: a window can go at any
;  moment, and what was to be done with it is then nothing.
;
;  Every length that comes is the server's word, and is checked before it is used.
;
;  Source: "X Window System Protocol, Version 11, Release 6", appendix B (the encoding).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "link.inc"
%include "xclient.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

global xc_open, xc_close, xc_limit, xc_req, xc_send, xc_reply, xc_event
global xc_atoms, xc_known, xc_prop, xc_set, xc_mail, xc_why

extern link_open, link_put, link_get, link_shut, link_close, link_wait ; (host/link.asm)
extern GetTickCount64

X_PORT        equ 6000
PIECE         equ 16000                           ; a property's bytes in one request: a server takes
                                                  ;   4096 words at least
CLOSE_MS      equ 1000                            ; ms that the server has to end its side

; requests
XR_PROP_SET   equ 18                              ; ChangeProperty
XR_PROP_GET   equ 20
XR_ATOM       equ 16                              ; InternAtom
XR_MAIL       equ 25                              ; SendEvent

section .rdata
WSTR w_none,    "all of B2R's connections to IRIX are in use"
WSTR w_silent,  "IRIX's X server doesn't answer"
WSTR w_nox,     "IRIX has no X server running"
WSTR w_refused, "IRIX's X server doesn't let B2R in: "
WSTR w_broken,  "the connection to IRIX's X server broke off"
WSTR w_late,    "IRIX's X server takes too long"
WSTR w_fault,   "what IRIX's X server says makes no sense"
align 8, db 0
xc_why:       ADDRS w_none, w_silent, w_nox, w_refused, w_broken, w_late, w_fault ; .err in words, by XE_*
                                                  ;   from 1 (.said goes after w_refused)

section .text

; xc_limit(ecx = ms): the server has that long from now
xc_limit:
  push rcx
  sub rsp, 32
  call GetTickCount64
  mov ecx, [rsp + 32]
  add rax, rcx
  mov [rbx + xc_t.end], rax
  add rsp, 40
  ret

; ── what goes ───────────────────────────────────────────────────────────────────────────────────

; rdi = xc_req(eax = a request of X's, and its second byte * 256, ecx = its words): a request, up to
; its first word, which the caller writes from rdi on.  Its number is .seq then
xc_req:
  push rax
  push rcx
  sub rsp, 40
  mov edx, [rbx + xc_t.req_n]
  lea edx, [rdx + rcx*4]
  cmp edx, XREQ
  jbe .room
  call xc_send
.room:
  mov ecx, [rsp + 40]
  mov eax, [rsp + 48]
  add rsp, 56
  mov edx, [rbx + xc_t.req_n]
  lea rdi, [rbx + xc_t.req]
  add rdi, rdx
  lea edx, [rdx + rcx*4]
  mov [rbx + xc_t.req_n], edx
  mov [rdi], ax
  movbe [rdi + 2], cx
  add rdi, 4
  inc dword [rbx + xc_t.seq]
  ret

; xc_send(): the requests so far are sent
xc_send:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  lea rsi, [rbx + xc_t.req]
  mov edi, [rbx + xc_t.req_n]
  and dword [rbx + xc_t.req_n], 0
.more:
  test edi, edi
  jz .out
  cmp dword [rbx + xc_t.err], 0
  jne .out
  mov rcx, [rbx + xc_t.cn]
  mov r12d, [rcx + tc_t.news]
  mov rdx, rsi
  mov r8d, edi
  call link_put
  mov eax, eax
  add rsi, rax
  sub edi, eax
  test eax, eax
  jnz .more
  call over
  test eax, eax
  jnz .broken
  mov edx, r12d                                   ; no room: when the server has taken some
  mov r8, [rbx + xc_t.end]
  call pause
  test eax, eax
  jnz .more
  mov dword [rbx + xc_t.err], XE_LATE
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret
.broken:
  mov dword [rbx + xc_t.err], XE_BROKEN
  jmp .out

; eax = over(): not 0: the server has ended its side, or the connection is gone.  What has come before
; that can still be read
over:
  mov rcx, [rbx + xc_t.cn]
  xor eax, eax
  cmp dword [rcx + tc_t.state], TC_DEAD
  sete al
  or eax, [rcx + tc_t.eof]
  ret

; eax = pause(edx = the connection's .news when there was nothing to do, r8 = until when, ms): until
; there is something new, for a tenth of a second at most: 1; 0: it is as late as that already
pause:
  push rsi
  push rdi
  sub rsp, 40
  mov esi, edx
  mov rdi, r8
  call GetTickCount64
  mov r8, rdi
  sub r8, rax
  mov eax, 0
  jle .out
  mov eax, 100
  cmp r8, rax
  cmova r8, rax
  mov rcx, [rbx + xc_t.cn]
  mov edx, esi
  call link_wait
  mov eax, 1
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; ── what comes ──────────────────────────────────────────────────────────────────────────────────

; eax = packet(rcx = until when, ms): 1: the next packet is in .pkt; 0: it isn't there by then, or .err.
; (What has come of it stays, for the next time)
packet:
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov rdi, rcx
.more:
  cmp dword [rbx + xc_t.err], 0
  jne .none
  mov rsi, [rbx + xc_t.cn]
  mov r12d, [rsi + tc_t.news]
  call over                                       ; (before link_get: so there is nothing after it)
  mov r13d, eax
  mov eax, [rbx + xc_t.got]
  mov rdx, [rbx + xc_t.pkt]
  add rdx, rax
  mov r8d, [rbx + xc_t.need]
  sub r8d, eax
  mov rcx, rsi
  call link_get
  test eax, eax
  jz .empty
  add eax, [rbx + xc_t.got]
  mov [rbx + xc_t.got], eax
  cmp eax, [rbx + xc_t.need]
  jne .more

  ; how long is it?  Its first bytes say so
  mov rcx, [rbx + xc_t.pkt]
  movbe dx, [rcx + 6]
  movzx eax, dx
  mov edx, 8
  cmp dword [rbx + xc_t.in], 0                    ; (a greeting has 8 bytes, then so many words)
  je .long
  xor eax, eax
  mov edx, 32                                     ; (all else has 32, and only an answer has more)
  cmp byte [rcx], 1
  jne .long
  movbe eax, [rcx + 4]
.long:
  cmp eax, (XPKT - 32) / 4
  ja .fault
  lea eax, [rdx + rax*4]
  mov [rbx + xc_t.need], eax
  cmp eax, [rbx + xc_t.got]
  jne .more
  and dword [rbx + xc_t.got], 0
  mov dword [rbx + xc_t.need], 32
  mov eax, 1
  jmp .out
.empty:
  test r13d, r13d
  jnz .broken
  mov edx, r12d
  mov r8, rdi
  call pause
  test eax, eax
  jnz .more
.none:
  xor eax, eax
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret
.fault:
  mov dword [rbx + xc_t.err], XE_FAULT
  jmp .none
.broken:
  mov dword [rbx + xc_t.err], XE_BROKEN
  jmp .none

; keep(): the event in .pkt is kept for xc_event, if it is one that somebody here waits for: another
; program asks for a selection of ours, or has sent us a message, or (.given) has answered for one of
; its own.  Or it is only the time
keep:
  mov rcx, [rbx + xc_t.pkt]
  cmp byte [rcx], XV_PROPERTY
  jne .event
  movbe eax, [rcx + 12]
  mov [rbx + xc_t.time], eax
  ret
.event:
  cmp byte [rcx], XV_ASKED
  je .wanted
  cmp byte [rcx], XV_MESSAGE | XV_SENT
  je .wanted
  cmp dword [rbx + xc_t.given], 0
  je .ret
  mov al, [rcx]                                   ; (the server's own, when nobody has the selection)
  and al, ~XV_SENT
  cmp al, XV_GIVEN
  je .wanted
.ret:
  ret
.wanted:
  mov eax, [rbx + xc_t.ev_put]
  mov edx, eax
  sub edx, [rbx + xc_t.ev_get]
  cmp edx, XEVENTS
  jae .full
  and eax, XEVENTS - 1
  shl eax, 5
  movups xmm0, [rcx]
  movups xmm1, [rcx + 16]
  movups [rbx + rax + xc_t.events], xmm0
  movups [rbx + rax + xc_t.events + 16], xmm1
  inc dword [rbx + xc_t.ev_put]
  ret
.full:                                            ; (nobody sends us that many at once)
  mov dword [rbx + xc_t.err], XE_FAULT
  ret

; rax = xc_event(ecx = ms): the next event, XV_ASKED, XV_MESSAGE | XV_SENT, or with .given XV_GIVEN, 32
; bytes, until the next call of this; 0: none has come in that time, or .err
xc_event:
  push rsi
  sub rsp, 32
  mov esi, ecx
  call xc_send
  call GetTickCount64
  add rsi, rax
.next:
  mov eax, [rbx + xc_t.ev_get]
  cmp eax, [rbx + xc_t.ev_put]
  jne .have
  mov rcx, rsi
  call packet
  test eax, eax
  jz .out
  call keep                                       ; (not an error)
  jmp .next
.have:
  inc dword [rbx + xc_t.ev_get]
  and eax, XEVENTS - 1
  shl eax, 5
  movups xmm0, [rbx + rax + xc_t.events]
  movups xmm1, [rbx + rax + xc_t.events + 16]
  lea rax, [rbx + xc_t.event]
  movups [rax], xmm0
  movups [rax + 16], xmm1
.out:
  add rsp, 32
  pop rsi
  ret

; rax = xc_reply(ecx = a request's number): its answer, until something else is waited for; 0: there
; is none, but an error, or .err
xc_reply:
  push rsi
  sub rsp, 32
  mov esi, ecx
  call xc_send
.next:
  mov rcx, [rbx + xc_t.end]
  call packet
  test eax, eax
  jz .late
  mov rax, [rbx + xc_t.pkt]
  cmp byte [rax], 1
  ja .event
  movbe dx, [rax + 2]
  cmp dx, si
  jne .next
  cmp byte [rax], 1
  je .out
  xor eax, eax
.out:
  add rsp, 32
  pop rsi
  ret
.event:
  call keep
  jmp .next
.late:
  cmp dword [rbx + xc_t.err], 0
  jne .out
  mov dword [rbx + xc_t.err], XE_LATE
  jmp .out

; ── the connection ──────────────────────────────────────────────────────────────────────────────

; eax = xc_open(): the client is connected, and knows the screens.  0, or .err
xc_open:
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov ecx, X_PORT
  call link_open
  mov [rbx + xc_t.cn], rax
  mov edx, XE_NONE
  test rax, rax
  jz .err
  mov rsi, rax
  mov dword [rsi + tc_t.prompt], 1                ; (questions and answers, not a stream)
.wait:
  mov r12d, [rsi + tc_t.news]
  mov eax, [rsi + tc_t.state]
  cmp eax, TC_OPEN
  je .open
  cmp eax, TC_DEAD
  je .dead
  mov edx, r12d
  mov r8, [rbx + xc_t.end]
  call pause
  test eax, eax
  jnz .wait
.silent:
  mov edx, XE_SILENT
  jmp .err
.dead:
  mov eax, [rsi + tc_t.err]
  cmp eax, LE_SILENT
  je .silent
  mov edx, XE_NOX
  cmp eax, LE_REFUSED
  je .err
  mov edx, XE_BROKEN
.err:
  mov [rbx + xc_t.err], edx
.out:
  mov eax, [rbx + xc_t.err]
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

.open:                                            ; the high byte first, version 11.0, and nothing to
  mov dword [rbx + xc_t.req], 'B' | 11 << 24      ; show who it is (zeros)
  mov dword [rbx + xc_t.req_n], 12
  mov dword [rbx + xc_t.need], 8
  call xc_send
  mov rcx, [rbx + xc_t.end]
  call packet
  test eax, eax
  jnz .greeting
  cmp dword [rbx + xc_t.err], 0
  jne .out
  jmp .silent
.greeting:
  mov dword [rbx + xc_t.in], 1
  mov rsi, [rbx + xc_t.pkt]
  movbe ax, [rsi + 6]
  movzx eax, ax
  lea r13d, [rax*4 + 8]                           ; its bytes
  cmp byte [rsi], 1
  jne .refused

  ; our numbers, then the screens: they come after the maker's name and the kinds of picture (8 bytes
  ; each), and each has its depths after it, with their visuals (24 bytes each)
  mov edx, XE_FAULT
  movbe eax, [rsi + 12]
  mov [rbx + xc_t.ids], eax
  movbe eax, [rsi + 16]
  mov [rbx + xc_t.own], eax
  movzx edi, byte [rsi + 28]                      ; (0: that ends where there is no next one, as do all
  movbe ax, [rsi + 24]                            ; greetings that are too short)
  movzx ecx, ax
  add ecx, 3
  and ecx, ~3
  movzx eax, byte [rsi + 29]
  lea ecx, [rcx + rax*8 + 40]                     ; ecx = where the next one is
.screen:
  lea eax, [rcx + 40]
  cmp eax, r13d
  ja .err
  mov r8d, [rbx + xc_t.screens]
  cmp r8d, XSCREENS
  jae .depths
  movbe eax, [rsi + rcx]
  mov [rbx + r8*4 + xc_t.roots], eax
  inc dword [rbx + xc_t.screens]
.depths:
  movzx eax, byte [rsi + rcx + 39]
  add ecx, 40
.depth:
  dec eax
  js .last
  lea r8d, [rcx + 8]
  cmp r8d, r13d
  ja .err
  movbe r9w, [rsi + rcx + 2]
  movzx r9d, r9w
  imul r9d, r9d, 24
  lea ecx, [r8 + r9]
  jmp .depth
.last:
  dec edi
  jnz .screen
  jmp .out

.refused:                                         ; why: its words, as far as there is room.  (What comes
  movzx ecx, byte [rsi + 1]                       ; after them in the packet is anything)
  mov eax, XSAID - 1
  cmp ecx, eax
  cmova ecx, eax
  add rsi, 8
  lea rdi, [rbx + xc_t.said]
  rep movsb
  mov edx, XE_REFUSED
  jmp .err

; xc_close(): the server is done with; what it was asked for goes first
xc_close:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  mov rsi, [rbx + xc_t.cn]
  test rsi, rsi
  jz .out
  call xc_send
  cmp dword [rbx + xc_t.err], 0
  jne .close
  mov rcx, rsi
  call link_shut
  call GetTickCount64
  lea rdi, [rax + CLOSE_MS]
.wait:                                            ; until it has ended its side, so that none of this is
  mov r12d, [rsi + tc_t.news]                     ; lost by a reset
  call over
  test eax, eax
  jnz .close
  mov edx, r12d
  mov r8, rdi
  call pause
  test eax, eax
  jnz .wait
.close:
  mov rcx, rsi
  call link_close
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret

; ── atoms, properties, events for others ────────────────────────────────────────────────────────

; xc_atoms(rcx = names, each with its 0, and one 0 more, rdx = room for a dword for each): their atoms
xc_atoms:
  push rsi
  push rdi
  push rbp
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rsi, rcx
  mov r12, rdx
  mov r13d, [rbx + xc_t.seq]
  xor r14d, r14d
.name:
  cmp byte [rsi], 0
  je .asked
  mov eax, XR_ATOM
  call ask
  inc r14d
  jmp .name
.asked:                                           ; all at once, and the answers come in their order
  test r14d, r14d
  jz .out
  inc r13d
  mov ecx, r13d
  call xc_reply
  xor ecx, ecx
  test rax, rax
  jz .put
  movbe ecx, [rax + 8]
.put:
  mov [r12], ecx
  add r12, 4
  dec r14d
  jmp .asked
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rbp
  pop rdi
  pop rsi
  ret

; eax = xc_known(rcx = a name, with its 0): its atom, if a program has asked for that before; 0: none has,
; or .err
xc_known:
  push rsi
  sub rsp, 32
  mov rsi, rcx
  mov eax, XR_ATOM | 1 << 8
  call ask
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .out
  movbe eax, [rax + 8]
.out:
  add rsp, 32
  pop rsi
  ret

; ask(rsi = a name, with its 0, eax = InternAtom, and what is to be so): the server is asked for its atom.
; rsi is after it then
ask:
  push rdi
  push rbp
  sub rsp, 40
  xor ebp, ebp
.len:
  inc ebp
  cmp byte [rsi + rbp], 0
  jne .len
  lea ecx, [rbp + 2*4 + 3]
  shr ecx, 2
  call xc_req
  mov eax, ebp                                    ; (its bytes, 16 bits, and 16 that say nothing)
  shl eax, 16
  PUT eax
  lea ecx, [rbp - 1]                              ; (its last word is zeros to the end)
  and ecx, ~3
  and dword [rdi + rcx], 0
  mov ecx, ebp
  rep movsb
  inc rsi
  add rsp, 40
  pop rbp
  pop rdi
  ret

; rax = xc_prop(ecx = a window, edx = a property, r8d = words): its value, as many words of it as that,
; until the next answer; ecx = its bytes, edx = its type, r8d = 8, 16 or 32: the bits of a piece of
; it.  0: it hasn't got it, or is gone, or .err.  With bit 31 of r8d set the window hasn't got it any
; more after that, if it was all of it
xc_prop:
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov esi, ecx
  mov r12d, edx
  mov r13d, r8d
  mov eax, r8d
  shr eax, 31
  shl eax, 8
  or eax, XR_PROP_GET
  and r13d, 0x7fffffff
  mov ecx, 6
  call xc_req
  PUT esi
  PUT r12d
  PUTN 0                                          ; (of any type, from its start)
  PUTN 0
  PUT r13d
  mov ecx, [rbx + xc_t.seq]
  call xc_reply
  test rax, rax
  jz .out
  mov r10, rax
  xor eax, eax
  movbe edx, [r10 + 8]
  test edx, edx
  jz .out
  movzx r8d, byte [r10 + 1]
  movbe ecx, [r10 + 16]
  imul rcx, r8
  shr rcx, 3
  movbe r11d, [r10 + 4]                           ; (no more than has come)
  shl r11, 2
  cmp rcx, r11
  ja .out
  lea rax, [r10 + 32]
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
  ret

; xc_set(ecx = a window, edx = a property, r8d = its type, r9 = its value, as it is on the wire, r10d =
; its bytes, eax = 8, 16 or 32): the window gets it.  In pieces, if it is long
xc_set:
  push rsi
  push rdi
  push rbp
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48                                     ; + 32: the second byte, + 36: this piece
  mov r12d, ecx
  mov r13d, edx
  mov r14d, r8d
  mov rsi, r9
  mov r15d, r10d
  mov ebp, eax
  and dword [rsp + 32], 0                         ; the first replaces what there was, the rest goes
.piece:                                           ; after it
  mov eax, PIECE
  cmp r15d, eax
  cmovb eax, r15d
  mov [rsp + 36], eax
  lea ecx, [rax + 6*4 + 3]
  shr ecx, 2
  mov eax, [rsp + 32]
  shl eax, 8
  or eax, XR_PROP_SET
  call xc_req
  PUT r12d
  PUT r13d
  PUT r14d
  mov [rdi], ebp                                  ; (a byte, and three that say nothing)
  mov eax, [rsp + 36]
  shl eax, 3
  xor edx, edx
  div ebp
  add rdi, 4
  PUT eax
  mov ecx, [rsp + 36]
  sub r15d, ecx
  test ecx, ecx
  jz .out
  lea eax, [rcx - 1]
  and eax, ~3
  and dword [rdi + rax], 0
  rep movsb
  mov dword [rsp + 32], 2
  test r15d, r15d
  jnz .piece
.out:
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rbp
  pop rdi
  pop rsi
  ret

; rdi = xc_mail(ecx = a window): an event for who made that window: its 32 bytes, zeros so far
xc_mail:
  push rcx
  mov eax, XR_MAIL
  mov ecx, 3 + 32/4
  call xc_req
  pop rcx
  PUT ecx
  PUTN 0
  xorps xmm0, xmm0
  movups [rdi], xmm0
  movups [rdi + 16], xmm0
  ret
