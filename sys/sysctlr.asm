;
; sysctlr.asm - the Onyx's system controller: the front panel's, as the CPUs' UARTs reach it
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A microcontroller of its own that switches the machine's power, watches its voltages, its
;  temperature and its blowers, keeps the serial number and the debug switches, and has the panel's
;  display and buttons.  It talks to the boot master's CC UART (sys/ip19.asm) at 9600 baud.  What it
;  says and takes: IRIX's sysctlr.h, IRIX 6.5.5, and the IP19 PROM's side of it
;  (0xbfc01bd4 the arbitration, 0xbfc04470 its messages, 0xbfc044b8 the switches, 0xbfc0457c the
;  panel): CONFIRMED there; docs/ip19.md "The system controller".
;
;  The arbitration.  After a reset every CPU waits for a byte '@' | its number on its board ('P' |
;  number in manufacturing mode); the first one to answer 'K' is the boot master, and the others
;  become its slaves.  Here: while there is no boot master, a CPU that listens is asked every
;  ASK_TICKS of the bus clock.  The byte 0x12 after a ^X starts it again.
;
;  Then, from the boot master:
;      ^X S cmd [LL] data LF         set:  M a message for the display, P the CPUs' states, T the
;                                    time, D the debug switches, S the serial number, O power off,
;                                    H the CPUs' histogram, Z snooze, K clear the log, C the length
;                                    check on or off
;      ^X G seq cmd [LL] LF          get:  R seq cmd [LL] data NUL comes back
;      ^Z                            forget a half command
;  (LL: two hex digits, the message's length without ^X and the terminator, only with the length
;  check on.)
;
;  What it says of itself is made up but healthy: the voltages a running machine has, 26.5 degrees,
;  the blowers turning.  The power-off command ends the run as switching the machine off would.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global sc_from_cpu, sc_next, sc_reset, sc_key_off
global g_sc_switches

ASK_TICKS       equ 476190                        ; 10 ms of the bus clock
Q_SIZE          equ 8192                          ; answers waiting for the boot master (a power of 2)
CMD_MAX         equ 1024

section .data
align 8
master:      dd -1                                ; the boot master's CPU number; -1: none yet
g_sc_switches: dd 0                               ; the debug switches ("virtual DIP switches")

section .bss
alignb 8
asked_at:    resq MAX_CPUS                        ; the bus clock of each CPU's last '@'
q_head:      resd 1                               ; (the bytes read so far; the tail: put so far)
q_tail:      resd 1
cmd_n:       resd 1                               ; the command's bytes so far (after the ^X)
cmd_in:      resd 1                               ; 1: between a ^X and its LF
lenmode:     resd 1                               ; the length check is on
cmd_buf:     resb CMD_MAX + 1
queue_ptr:   array Q_SIZE
serial:      resb 64
panel_last:  resb CMD_MAX + 1                     ; the display's last message

section .rdata
a_env:       db "48.10;12.05;5.02;1.62;-5.21;-12.04;26.5;1400;1400;100;2.06;28.0;20.0;"
             db "1450;1380;1450;1380;0;0;0;0;0;0;0;0;0", 0
a_serial:    db "S00019", 0                       ; (made up: a machine of this emulator's)
a_empty:     db 0

section .text

; void sc_reset(): the machine was reset: the arbitration again
sc_reset:
  mov dword [master], -1
  mov dword [cmd_in], 0
  mov dword [cmd_n], 0
  mov dword [q_head], 0
  mov dword [q_tail], 0
  mov dword [lenmode], 0                          ; (IRIX turns it on, the PROMs never do)
  ret

; i32 sc_next(u32 cpu ecx, u64 now rdx): the next byte for this CPU's UART, or -1
sc_next:
  cmp dword [master], -1
  je .ask
  cmp ecx, [master]
  jne .none
  mov eax, [q_head]
  cmp eax, [q_tail]
  je .none
  inc dword [q_head]
  and eax, Q_SIZE - 1
  mov r8, [queue_ptr]
  movzx eax, byte [r8 + rax]
  ret
.ask:
  lea r8, [asked_at]
  mov rax, rdx
  sub rax, [r8 + rcx*8]
  cmp rax, ASK_TICKS
  jb .none
  mov [r8 + rcx*8], rdx
  mov eax, ecx
  and eax, 3
  or eax, '@'
  ret
.none:
  mov eax, -1
  ret

; put(al): a byte for the boot master (dropped when nobody has read Q_SIZE of them)
put:
  mov r8d, [q_tail]
  mov r9d, r8d
  sub r9d, [q_head]
  cmp r9d, Q_SIZE
  jae .ret
  inc dword [q_tail]
  and r8d, Q_SIZE - 1
  mov r9, [queue_ptr]
  mov [r9 + r8], al
.ret:
  ret

; void sc_key_off(): the panel's key switch turned off: the alarm that has IRIX's sysctlrd shut
; the system down and switch the power off
sc_key_off:
  cmp dword [master], -1
  je .ret
  mov al, 'A'
  call put
  mov al, 'O'
  call put
  cmp dword [lenmode], 0
  je .end
  mov al, '0'
  call put
  mov al, '4'
  call put
.end:
  xor eax, eax
  call put
.ret:
  ret

; void sc_from_cpu(u32 cpu ecx, u8 byte edx): a byte a CPU's UART has sent
sc_from_cpu:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  movzx esi, dl
  cmp dword [master], -1
  jne .talk
  cmp esi, 'K'                                    ; the answer to '@'
  jne .arb
  mov [master], ebx
  LOG "b2r: the boot master is CPU ", DEC ebx, NL
  jmp .out
.arb:                                             ; (a CPU that gave up waiting talks anyway: it is
  cmp esi, 0x18                                   ; the boot master then)
  jne .out
  mov [master], ebx
.talk:
  cmp ebx, [master]
  jne .out
  cmp dword [cmd_in], 0
  jne .in
  cmp esi, 0x18
  jne .out
  mov dword [cmd_in], 1
  and dword [cmd_n], 0
  jmp .out
.in:
  cmp esi, 0x1a                                   ; ^Z: forget it
  je .forget
  cmp esi, 0x18                                   ; another ^X: a new one
  jne .not_x
  and dword [cmd_n], 0
  jmp .out
.not_x:
  mov eax, [cmd_n]
  test eax, eax
  jnz .byte
  cmp esi, 0x12                                   ; ^X ^R: the arbitration again
  jne .byte
  or dword [master], -1
  jmp .forget
.byte:
  cmp esi, 10
  je .end
  cmp eax, CMD_MAX
  jae .out
  lea rcx, [cmd_buf]
  mov [rcx + rax], sil
  inc dword [cmd_n]
  jmp .out
.end:
  mov eax, [cmd_n]
  lea rcx, [cmd_buf]
  mov byte [rcx + rax], 0
  and dword [cmd_in], 0
  call command
  jmp .out
.forget:
  and dword [cmd_in], 0
.out:
  BACK 40, rbx, rsi

; command(): cmd_buf has a whole one, NUL ended, cmd_n bytes
command:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  lea rsi, [cmd_buf]
  mov ebx, [cmd_n]
  cmp ebx, 2
  jb .out
  mov al, [rsi]
  cmp al, 'S'
  je .set
  cmp al, 'G'
  jne .out
  ; a question: its number, what of
  cmp ebx, 3
  jb .out
  movzx edi, byte [rsi + 2]
  lea rdx, [a_env]
  cmp edi, 'E'
  je .answer
  lea rdx, [serial]
  cmp byte [rdx], 0
  jne .ser
  lea rdx, [a_serial]
.ser:
  cmp edi, 'S'
  je .answer
  cmp edi, 'D'
  je .switches
  cmp edi, 'P'
  je .panel
  cmp edi, 'C'
  je .check
  lea rdx, [a_empty]                              ; (the log: none; the time: none, the kernel has
  jmp .answer                                     ; the IO4's)
.switches:                                        ; four hex digits
  lea rdx, [rsp + 24]
  mov eax, [g_sc_switches]
  mov ecx, 4
.hex:
  rol ax, 4
  mov r8d, eax
  and r8d, 15
  add r8d, '0'
  cmp r8d, '9'
  jbe .digit
  add r8d, 'A' - '9' - 1
.digit:
  mov [rdx], r8b
  inc rdx
  dec ecx
  jnz .hex
  mov byte [rdx], 0
  lea rdx, [rsp + 24]
  jmp .answer
.panel:                                           ; 'E': the deskside's, 20 characters by 2
  mov word [rsp + 24], 'E'
  lea rdx, [rsp + 24]
  jmp .answer
.check:
  mov eax, 'N'
  cmp dword [lenmode], 0
  je .cn
  mov eax, 'Y'
.cn:
  mov [rsp + 24], eax
  lea rdx, [rsp + 24]
.answer:                                          ; rdx = the text: R seq cmd [LL] text NUL
  mov rbx, rdx
  mov al, 'R'
  call put
  mov al, [rsi + 1]
  call put
  mov al, [rsi + 2]
  call put
  cmp dword [lenmode], 0
  je .text
  xor ecx, ecx
.len:
  cmp byte [rbx + rcx], 0
  je .lend
  inc ecx
  jmp .len
.lend:
  add ecx, 5                                      ; R, seq, cmd, LL
  mov eax, ecx
  shr eax, 4
  call .nibble
  mov eax, ecx
  call .nibble
.text:
  mov al, [rbx]
  call put
  cmp byte [rbx], 0
  je .out
  inc rbx
  jmp .text
.nibble:                                          ; (eax bits 3:0: a hex digit; keeps ecx)
  and eax, 15
  add eax, '0'
  cmp eax, '9'
  jbe .nd
  add eax, 'A' - '9' - 1
.nd:
  jmp put
.set:                                             ; rsi + 2 (or 4, past the length): its data
  movzx eax, byte [rsi + 1]
  lea rdi, [rsi + 2]
  cmp dword [lenmode], 0
  je .data
  cmp ebx, 4
  jb .out
  add rdi, 2
.data:
  cmp eax, 'M'
  je .message
  cmp eax, 'O'
  je .off
  cmp eax, 'D'
  je .setsw
  cmp eax, 'S'
  je .setser
  cmp eax, 'C'
  jne .out
  xor dword [lenmode], 1
  jmp .out
.message:                                         ; to the log, as the panel would show it: once
  lea rcx, [panel_last]
  xor edx, edx
.same:
  mov al, [rdi + rdx]
  cmp al, [rcx + rdx]
  jne .new
  inc edx
  test al, al
  jnz .same
  jmp .out
.new:
  mov al, [rdi + rdx]
  mov [rcx + rdx], al
  inc edx
  test al, al
  jnz .new
  LOG "panel: ", STR rdi, NL
  jmp .out
.off:
  LOG "b2r: the system controller switches the power off", NL
  mov rax, [g_node]                               ; (no IRIX is up any more: host/b2r.asm os_up)
  and dword [rax + node_t.pit + pit_t.host], 0
  mov dword [g_quit], 1
  jmp .out
.setsw:
  xor eax, eax
.sw:
  movzx ecx, byte [rdi]
  inc rdi
  sub ecx, '0'
  cmp ecx, 9
  jbe .swd
  or ecx, 0x20
  sub ecx, 'a' - '0' - 10
  cmp ecx, 10
  jb .swend
  cmp ecx, 15
  ja .swend
.swd:
  shl eax, 4
  or eax, ecx
  jmp .sw
.swend:
  mov [g_sc_switches], eax
  jmp .out
.setser:
  lea rcx, [serial]
  xor edx, edx
.sc:
  mov al, [rdi + rdx]
  mov [rcx + rdx], al
  inc edx
  cmp edx, 63
  jae .out
  test al, al
  jnz .sc
.out:
  BACK 32, rbx, rsi, rdi
