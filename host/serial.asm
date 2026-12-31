;
; serial.asm - what the Audio/Serial Option's ports lead to on the computer: --aso-port 72,COM3
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  IRIX calls the board's six ports ttyd72 to ttyd77 (ASO_MAKEDEV); the option's number is that one.
;  A port leads to
;      COMn          a serial port of the computer's: its rate, its form and its lines follow what the
;                    guest sets (RTS, DTR and a break out; CTS and the carrier in)
;      pipe:NAME     a named pipe that B2R makes, \\.\pipe\NAME, for a terminal program (PuTTY and
;                    others take a pipe's name as a serial line).  Only this computer's programs may
;                    open it, one at a time; while one has it open the port has a carrier.  While the
;                    guest has RTS off nothing is read from it, and what the program writes waits: so
;                    the ports with the hardware handshake (ttyf72 to ttyf77) lose nothing
;      loop          a plug that joins the lines to each other (sys/asoser.asm: nothing here)
;
;  sys/asoser.asm calls this once a millisecond for a port that is open, under the device lock, so
;  nothing here waits: a COM port is asked how much has come before it is read, its sends are
;  overlapped, and the pipe is one whose calls come back at once.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global ser_open, ser_read, ser_room, ser_put, ser_kick, ser_set, ser_lines, ser_state

extern CreateFileA, SetCommState, SetCommTimeouts, SetupComm, EscapeCommFunction, GetCommModemStatus
extern ClearCommError, CreateNamedPipeA, ConnectNamedPipe, DisconnectNamedPipe, ReadFile, WriteFile
extern GetOverlappedResult, CreateEventA, CloseHandle, GetLastError
extern asoser_plug

NPORT           equ 6
FIRST           equ 72                            ; port 0's name in IRIX
OUTN            equ 4096                          ; characters that wait to go out (a power of 2)
RCHUNK          equ 20                            ; as sys/asoser.asm's

; the lines, as sys/asoser.asm has them
L_RTS           equ 0x80
L_CTS           equ 0x40
L_BRK           equ 0x20
L_ERR           equ 0x10
L_DTR           equ 0x04
L_CD            equ 0x01
C_CSTOPB        equ 0x0040                        ; termio's bits
C_PARENB        equ 0x0100
C_PARODD        equ 0x0200
C_RTSCTS        equ 0x200000                      ; (CNEW_RTSCTS)

KIND_COM        equ 1
KIND_PIPE       equ 2
STATUS_PENDING  equ 0x103
LISTEN_EVERY    equ 32                            ; how often a pipe looks for a program, ms

; the functions of EscapeCommFunction, GetCommModemStatus' bits, ClearCommError's
SETRTS          equ 3
CLRRTS          equ 4
SETDTR          equ 5
CLRDTR          equ 6
SETBREAK        equ 8
CLRBREAK        equ 9
MS_CTS_ON       equ 0x10
MS_RLSD_ON      equ 0x80
CE_RXPARITY     equ 0x04
CE_FRAME        equ 0x08
CE_BREAK        equ 0x10

struc hp_t
  .h:       resq 1                                ; the handle, 0: none
  .kind:    resd 1
  .con:     resd 1                                ; the pipe: a program has it open
  .ask:     resd 1                                ;   until the next look for one
  .lines:   resd 1                                ; what the guest has on
  .head:    resd 1                                ; the characters to go out: taken up to, put up to
  .tail:    resd 1
  .busy:    resd 1                                ; a send is under way: how many
  .flags:   resd 1                                ; what is wrong with the next character that comes
  .rov:     resb 32                               ; the reads' and the sends' OVERLAPPED
  .wov:     resb 32
  .dcb:     resb 32
  .out:     resb OUTN
endstruc

section .bss
hp_ptr:      array hp_t_size * NPORT
name:        resb 80
got:         resd 1
comstat:     resd 4                               ; ClearCommError's errors, and its COMSTAT (3 dwords):
                                                  ; the second has what waits to be read
inb:         resb 32

section .rdata
s_dev:       db "\\.\", 0
s_pipe:      db "\\.\pipe\", 0
s_loop:      db "loop", 0
; COMMTIMEOUTS: a read gives what is there and never waits; a send takes its time
align 4
timeouts:    dd -1, 0, 0, 0, 0

section .text

; u32 ser_open(char *rcx): "72,COM3", "73,pipe:NAME", "74,loop": 1, or 0: not a port of the board's, or
; Windows has nothing by that name to give
ser_open:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 72
  mov rsi, rcx
  xor r12d, r12d                                  ; the number
.digit:
  movzx eax, byte [rsi]
  sub eax, '0'
  cmp eax, 9
  ja .number
  imul r12d, r12d, 10
  add r12d, eax
  inc rsi
  jmp .digit
.number:
  cmp byte [rsi], ','
  jne .no
  inc rsi
  sub r12d, FIRST
  cmp r12d, NPORT
  jae .no
  imul eax, r12d, hp_t_size
  mov rbx, [hp_ptr]
  add rbx, rax
  cmp dword [rsi], 'loop'
  jne .notloop
  cmp byte [rsi + 4], 0
  jne .notloop
  mov edi, 1
  jmp .set
.notloop:
  cmp dword [rsi], 'pipe'
  jne .com
  cmp byte [rsi + 4], ':'
  je .pipe
.com:
  lea rdx, [s_dev]
  call make_name
  jz .no
  lea rcx, [name]
  mov edx, 0xc0000000                             ; read and write
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 3                         ; OPEN_EXISTING
  mov dword [rsp + 40], 0x40000000                ; FILE_FLAG_OVERLAPPED
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .no
  mov [rbx + hp_t.h], rax
  mov dword [rbx + hp_t.kind], KIND_COM
  mov rcx, rax
  mov edx, 4096
  mov r8d, 4096
  call SetupComm
  mov rcx, [rbx + hp_t.h]
  lea rdx, [timeouts]
  call SetCommTimeouts
  test eax, eax
  jz .close                                       ; (not a serial port)
  lea rsi, [rbx + hp_t.rov]
  call .event
  lea rsi, [rbx + hp_t.wov]
  call .event
  mov edi, 2
  jmp .set
.pipe:
  add rsi, 5
  cmp byte [rsi], 0
  je .no
  lea rdx, [s_pipe]
  call make_name
  jz .no
  lea rcx, [name]
  mov edx, 3                                      ; PIPE_ACCESS_DUPLEX
  mov r8d, 1 | 8                                  ; bytes, PIPE_NOWAIT, PIPE_REJECT_REMOTE_CLIENTS
  mov r9d, 1                                      ; one at a time
  mov dword [rsp + 32], OUTN
  mov dword [rsp + 40], OUTN
  mov dword [rsp + 48], 0
  mov qword [rsp + 56], 0
  call CreateNamedPipeA
  cmp rax, -1
  je .no
  mov [rbx + hp_t.h], rax
  mov dword [rbx + hp_t.kind], KIND_PIPE
  mov edi, 2
.set:
  lea rax, [asoser_plug]
  mov [rax + r12*4], edi
  mov eax, 1
  jmp .out
.close:
  mov rcx, [rbx + hp_t.h]
  call CloseHandle
  and qword [rbx + hp_t.h], 0
.no:
  xor eax, eax
.out:
  BACK 72, rbx, rsi, rdi, r12
.event:                                           ; [rsi]'s event
  sub rsp, 40
  xor ecx, ecx
  mov edx, 1
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [rsi + 24], rax
  add rsp, 40
  ret

; make_name(rdx = how it begins, rsi = the rest): in name.  ZF set: too long.  Clobbers rax, rcx, rdx.
make_name:
  lea rcx, [name]
.head:
  mov al, [rdx]
  test al, al
  jz .rest
  mov [rcx], al
  inc rcx
  inc rdx
  jmp .head
.rest:
  mov rdx, rsi
.char:
  mov al, [rdx]
  mov [rcx], al
  test al, al
  jz .end
  inc rcx
  inc rdx
  lea rax, [name + 79]
  cmp rcx, rax
  jne .char
  xor eax, eax
  ret
.end:
  test rcx, rcx
  ret

; HP: rbx = port ecx's hp_t
%macro HP 0
  imul ecx, ecx, hp_t_size
  mov rbx, [hp_ptr]
  add rbx, rcx
%endmacro

; u32 ser_read(u32 port ecx, u16 *to rdx, u32 at most r8d): the characters that have come, each with its
; flags (L_BRK, L_ERR) in the upper half: how many
ser_read:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  HP
  mov rdi, rdx
  mov esi, r8d
  cmp esi, RCHUNK
  jbe .fits
  mov esi, RCHUNK
.fits:
  cmp dword [rbx + hp_t.kind], KIND_PIPE
  je .pipe
  mov rcx, [rbx + hp_t.h]
  test rcx, rcx
  jz .none
  mov dword [comstat + 8], 0
  lea rdx, [comstat]
  lea r8, [comstat + 4]
  call ClearCommError
  test eax, eax
  jz .none
  mov eax, [comstat]
  test eax, CE_BREAK
  jz .nobrk
  mov word [rdi], L_BRK << 8
  mov eax, 1
  jmp .out
.nobrk:
  test eax, CE_FRAME | CE_RXPARITY
  jz .noerr
  mov dword [rbx + hp_t.flags], L_ERR << 8
.noerr:
  mov eax, [comstat + 8]
  cmp esi, eax
  cmova esi, eax
  test esi, esi
  jz .none
  mov dword [got], 0
  mov rcx, [rbx + hp_t.h]
  lea rdx, [inb]
  mov r8d, esi
  lea r9, [got]
  lea rax, [rbx + hp_t.rov]
  mov [rsp + 32], rax
  call ReadFile
  test eax, eax
  jnz .got
  call GetLastError
  cmp eax, 997                                    ; ERROR_IO_PENDING
  jne .none
  mov rcx, [rbx + hp_t.h]                         ; (they are there: it doesn't wait)
  lea rdx, [rbx + hp_t.rov]
  lea r8, [got]
  mov r9d, 1
  call GetOverlappedResult
  jmp .got
.pipe:
  cmp dword [rbx + hp_t.con], 0
  je .none
  test dword [rbx + hp_t.lines], L_RTS
  jz .none
  mov dword [got], 0
  mov rcx, [rbx + hp_t.h]
  lea rdx, [inb]
  mov r8d, esi
  lea r9, [got]
  mov qword [rsp + 32], 0
  call ReadFile
  test eax, eax
  jnz .got
  call GetLastError
  cmp eax, 232                                    ; ERROR_NO_DATA
  je .none
  call pipe_gone
  jmp .none
.got:
  xor ecx, ecx
  lea rdx, [inb]
.char:
  cmp ecx, [got]
  jae .count
  movzx eax, byte [rdx + rcx]
  or eax, [rbx + hp_t.flags]
  and dword [rbx + hp_t.flags], 0
  mov [rdi + rcx*2], ax
  inc ecx
  jmp .char
.count:
  mov eax, ecx
  jmp .out
.none:
  xor eax, eax
.out:
  BACK 48, rbx, rsi, rdi

; pipe_gone(rbx = port): its program has closed the pipe: another may open it
pipe_gone:
  sub rsp, 40
  mov dword [rbx + hp_t.con], 0
  mov dword [rbx + hp_t.ask], 0
  mov eax, [rbx + hp_t.head]
  mov [rbx + hp_t.tail], eax
  mov rcx, [rbx + hp_t.h]
  call DisconnectNamedPipe
  add rsp, 40
  ret

; u32 ser_room(u32 port ecx): the characters it takes now
ser_room:
  push rbx
  HP
  mov eax, OUTN - 1
  add eax, [rbx + hp_t.head]
  sub eax, [rbx + hp_t.tail]
  pop rbx
  ret

; void ser_put(u32 port ecx, u32 character edx): it is to go out (with ser_kick)
ser_put:
  push rbx
  HP
  mov eax, [rbx + hp_t.tail]
  sub eax, [rbx + hp_t.head]
  cmp eax, OUTN
  jae .out                                        ; (no room: ser_room said so)
  mov eax, [rbx + hp_t.tail]
  inc dword [rbx + hp_t.tail]
  and eax, OUTN - 1
  mov [rbx + hp_t.out + rax], dl
.out:
  pop rbx
  ret

; void ser_kick(u32 port ecx): what is to go out goes
ser_kick:
  push rbx
  push rsi
  sub rsp, 56
  HP
  cmp dword [rbx + hp_t.busy], 0                  ; the send before: is it done?
  je .free
  cmp dword [rbx + hp_t.wov], STATUS_PENDING
  je .out
  and dword [rbx + hp_t.busy], 0
  mov eax, [rbx + hp_t.wov + 8]                   ; (InternalHigh: how many went)
  add [rbx + hp_t.head], eax
.free:
  mov esi, [rbx + hp_t.tail]
  sub esi, [rbx + hp_t.head]
  jz .out
  mov rcx, [rbx + hp_t.h]
  test rcx, rcx
  jz .out
  mov eax, [rbx + hp_t.head]
  and eax, OUTN - 1
  mov r8d, OUTN                                   ; (up to the ring's end)
  sub r8d, eax
  cmp r8d, esi
  cmova r8d, esi
  lea rdx, [rbx + hp_t.out + rax]
  cmp dword [rbx + hp_t.kind], KIND_PIPE
  je .pipe
  mov [rbx + hp_t.busy], r8d
  xor r9d, r9d
  lea rax, [rbx + hp_t.wov]
  mov [rsp + 32], rax
  call WriteFile
  test eax, eax
  jnz .out
  call GetLastError
  cmp eax, 997
  je .out
  mov eax, [rbx + hp_t.busy]                      ; (it can't be sent: gone, as on a loose cable)
  add [rbx + hp_t.head], eax
  and dword [rbx + hp_t.busy], 0
  jmp .out
.pipe:
  cmp dword [rbx + hp_t.con], 0
  jne .send
  mov eax, [rbx + hp_t.tail]                      ; (nobody at the other end: gone)
  mov [rbx + hp_t.head], eax
  jmp .out
.send:
  mov dword [got], 0
  lea r9, [got]
  mov qword [rsp + 32], 0
  call WriteFile
  test eax, eax
  jz .gone
  mov eax, [got]
  add [rbx + hp_t.head], eax
  jmp .out
.gone:
  call pipe_gone
.out:
  BACK 56, rbx, rsi

; void ser_set(u32 port ecx, u32 baud edx, u32 cflag r8d): a COM port's rate and form
ser_set:
  push rbx
  sub rsp, 32
  HP
  cmp dword [rbx + hp_t.kind], KIND_COM
  jne .out
  test edx, edx
  jz .out                                         ; (B0: its lines hang up)
  xor eax, eax
  lea rcx, [rbx + hp_t.dcb]
  mov [rcx], rax
  mov [rcx + 8], rax
  mov [rcx + 16], rax
  mov [rcx + 24], rax
  mov dword [rcx], 28                             ; DCBlength, BaudRate, the flags: fBinary
  mov [rcx + 4], edx
  mov dword [rcx + 8], 1
  test dword [rbx + hp_t.lines], L_DTR            ; fDtrControl, fRtsControl: on or off as they are
  jz .nodtr
  or dword [rcx + 8], 1 << 4
.nodtr:
  test dword [rbx + hp_t.lines], L_RTS
  jz .norts
  or dword [rcx + 8], 1 << 12
.norts:
  test r8d, C_RTSCTS                              ; fOutxCtsFlow: Windows stops at the very character
  jz .nocts
  or dword [rcx + 8], 1 << 2
.nocts:
  mov eax, r8d                                    ; ByteSize
  shr eax, 4
  and eax, 3
  add eax, 5
  mov [rcx + 18], al
  test r8d, C_PARENB                              ; Parity: 1 odd, 2 even
  jz .nopar
  or dword [rcx + 8], 1 << 1
  mov byte [rcx + 19], 2
  test r8d, C_PARODD
  jz .nopar
  mov byte [rcx + 19], 1
.nopar:
  test r8d, C_CSTOPB                              ; StopBits: 0 one, 2 two
  jz .onestop
  mov byte [rcx + 20], 2
.onestop:
  mov rdx, rcx
  mov rcx, [rbx + hp_t.h]
  call SetCommState
.out:
  BACK 32, rbx

; void ser_lines(u32 port ecx, u32 lines edx): RTS, DTR and a break as the guest has them
ser_lines:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  HP
  mov esi, edx
  mov edi, [rbx + hp_t.lines]
  xor edi, edx                                    ; (what has changed)
  mov [rbx + hp_t.lines], edx
  cmp dword [rbx + hp_t.kind], KIND_COM
  jne .out
  mov edx, SETDTR
  mov eax, CLRDTR
  mov ecx, L_DTR
  call .line
  mov edx, SETRTS
  mov eax, CLRRTS
  mov ecx, L_RTS
  call .line
  test edi, L_BRK                                 ; (never ended when none was begun)
  jz .out
  mov edx, SETBREAK
  mov eax, CLRBREAK
  mov ecx, L_BRK
  call .line
.out:
  BACK 32, rbx, rsi, rdi
.line:                                            ; esi & ecx ? edx : eax
  test esi, ecx
  cmovz edx, eax
  mov rcx, [rbx + hp_t.h]
  jmp EscapeCommFunction

; u32 ser_state(u32 port ecx): the other side's lines: L_CTS, L_CD
ser_state:
  push rbx
  sub rsp, 32
  HP
  cmp dword [rbx + hp_t.kind], KIND_COM
  je .com
  cmp dword [rbx + hp_t.con], 0
  jne .connected
  dec dword [rbx + hp_t.ask]
  jns .off
  mov dword [rbx + hp_t.ask], LISTEN_EVERY
  mov rcx, [rbx + hp_t.h]
  xor edx, edx
  call ConnectNamedPipe
  test eax, eax
  jnz .off                                        ; (it listens now)
  call GetLastError
  cmp eax, 535                                    ; ERROR_PIPE_CONNECTED
  je .new
  cmp eax, 232                                    ; ERROR_NO_DATA: one came and has gone
  jne .off
  call pipe_gone
  jmp .off
.new:
  mov dword [rbx + hp_t.con], 1
.connected:
  mov eax, L_CTS | L_CD
  jmp .out
.com:
  mov dword [got], 0
  mov rcx, [rbx + hp_t.h]
  lea rdx, [got]
  call GetCommModemStatus
  mov ecx, [got]
  xor eax, eax
  test ecx, MS_CTS_ON
  jz .nocts
  or eax, L_CTS
.nocts:
  test ecx, MS_RLSD_ON
  jz .out
  or eax, L_CD
  jmp .out
.off:
  xor eax, eax
.out:
  BACK 32, rbx
