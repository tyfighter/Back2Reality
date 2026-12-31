;
; kbd.asm - the IRIS keyboard on DUART0 channel A of CPU 0
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The device (IRIX keyboard(7), gfx_kb.h): 600 baud, eight data bits and odd parity (the DUART
;  model ignores parity).  One byte per key transition: the key's code (0-109, keyboard(7)'s
;  table; gfx/screen.asm also sends 111, for the 102nd key), with bit 7 set for the upstroke.  The
;  CPU sends it control bytes:
;    bit 0 clear: bit 1 short beep, 2 long beep, 3 click disable, 4 return the configuration,
;                 5 / 6 lights ds1 / ds2, 7 enable auto-repeat
;    bit 0 set:   lights ds1-ds7
;  Only "return the configuration" answers: two bytes, 110 (0x6e: gfx_kb.h CONFIG_BYTE_NEWKB)
;  and the keyboard's DIP switch byte, here 0 (GUESS: the kernel's kbd_types[0] is the standard,
;  US, key map).  Lights, beeps and clicks are dropped.
;
;  The host side: the RealityEngine window's key messages, translated to keyboard codes there
;  (gfx/screen.asm g_kb_ring: bit 7 = up; Windows' auto-repeat isn't passed on - the X server
;  repeats keys itself).  Bytes go to the DUART as it takes them: the configuration
;  reply first, then keys.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global kbd_tx, kbd_poll

extern g_kb_ring, g_kb_head, g_kb_tail          ; gfx/screen.asm

KB_RING      equ 64                             ; (as gfx/screen.asm)
KB_CONFIG    equ 0x6e                           ; the configuration reply's first byte
KB_DIP       equ 0x00                           ; and its second: the DIP switches (GUESS: US)

section .rdata

section .bss
rep_buf:     resb 4                             ; the configuration reply being sent
rep_i:       resd 1                             ; its next byte
rep_n:       resd 1                             ; its length (rep_i == rep_n: none)

section .text

; void kbd_tx(u32 byte ecx): a control byte from the CPU
kbd_tx:
  test ecx, 1
  jnz .out                                        ; lights
  test ecx, 0x10
  jz .out                                         ; beeps, click, auto-repeat: nothing to say
  mov byte [rep_buf], KB_CONFIG
  mov byte [rep_buf + 1], KB_DIP
  and dword [rep_i], 0
  mov dword [rep_n], 2
  test dword [g_trace], TRACE_DUART
  jz .out
  sub rsp, 40
  LOG "kbd: configuration request", NL
  add rsp, 40
.out:
  ret

; kbd_poll(): feed the keyboard's bytes to DUART0 channel A while it takes them.  Called every ms of
; the device clock (host/b2r.asm dev_due), in every mode.
kbd_poll:
  push rbx
  sub rsp, 32
.reply:
  mov eax, [rep_i]
  cmp eax, [rep_n]
  jae .keys
  lea rdx, [rep_buf]
  movzx r9d, byte [rdx + rax]
  call offer
  test eax, eax
  jz .done
  inc dword [rep_i]
  jmp .reply
.keys:
  mov ebx, [g_kb_head]
  cmp ebx, [g_kb_tail]
  je .done
  lea rdx, [g_kb_ring]
  movzx r9d, byte [rdx + rbx]
  call offer
  test eax, eax
  jz .done
  inc ebx
  and ebx, KB_RING - 1
  mov [g_kb_head], ebx
  jmp .keys
.done:
  BACK 32, rbx

; offer(r9d = byte): duart_rx on CPU 0's DUART0 channel A; eax = 1 if taken
offer:
  sub rsp, 40
  mov rcx, [g_node]
  xor edx, edx                                    ; DUART0
  xor r8d, r8d                                    ; channel A
  call duart_rx
  add rsp, 40
  ret
