;
; linktest.asm - host/link.asm without the emulator, as a DLL: what it needs of the other modules, for
; test/linktest.py, which plays the guest (build.ps1 -Test)
;
;  The devices' clock is g_dev_now, which the test moves itself: g_cpu_hz is 1000, so it counts ms.
;
default rel
bits 64

global g_node, g_cpu_hz, g_dev_host, g_dev_now, net_crc

section .data
align 8
g_node:     dq 0                                  ; (not looked at on host time)
g_dev_now:  dq 1
g_dev_host: dd 1
g_cpu_hz:   dd 1000

section .text

; u32 net_crc(rcx = bytes, edx = count): as host/net.asm's, a bit at a time
net_crc:
  mov eax, -1
  test edx, edx
  jz .out
.byte:
  xor al, [rcx]
  mov r8d, 8
.bit:
  shr eax, 1
  jnc .zero
  xor eax, 0xedb88320
.zero:
  dec r8d
  jnz .bit
  inc rcx
  dec edx
  jnz .byte
.out:
  ret
