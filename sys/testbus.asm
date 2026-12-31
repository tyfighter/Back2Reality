;
; testbus.asm - the minimal "system" used by the CPU tests
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A system module owns guest memory and devices and implements the two bus callbacks of the
;  R3000 bus contract (r3k.inc section 12).  This one is just enough to run test programs:
;
;      RAM    pa [0, ram_size)       the core reads and writes it directly (not with -g, below);
;                                    the callbacks only see RAM if a refill block straddles its
;                                    end (never, with the test configurations) - handled anyway
;      halt   pa 0x1F000000          a write records the halt code and the completion cycle and
;                                    stops the CPU (stop_fn(stop_arg0, stop_arg1))
;      putc   pa 0x1F000004          a write sends the low byte to stdout
;      clock  pa 0x1F000008          a write records the store's completion cycle (start); a read
;                                    returns latch - start (low 32 bits)
;      latch  pa 0x1F00000C          a write records the store's completion cycle (latch)
;      PROM   pa 0x1FC00000..+512K   read only
;      else   bus error on reads, writes ignored
;
;  One testbus_t per CPU: the halt state is per CPU.
;
;  The clock is for t_calib: IRIX measures the CPU's MHz by starting an 8254 counter with a
;  store, running a fixed loop and latching the counter with another store.  The clock does the
;  same with the bus's own cycle count, so a test can pin the number of cycles between the two
;  stores exactly.
;
;  The runner's -g makes RAM a bus device too (the CPU's ram_size 0: every refill and store
;  comes here), and -g 2 also grants the CPU every RAM line it stores to (r3k.inc section 12):
;  later stores to the line no longer come here.  Both must give the same results as plain RAM.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "image.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

extern GetStdHandle
extern WriteFile
extern r3k_wgrant

global testbus_read
global testbus_write

struc testbus_t
  .ram:          resq 1      ; host pointer to RAM
  .prom:         resq 1      ; host pointer to the 512 KB PROM
  .stop_fn:      resq 1      ; void stop_fn(stop_arg0, stop_arg1)  (Win64)
  .stop_arg0:    resq 1
  .stop_arg1:    resq 1
  .halt_cycle:   resq 1
  .ram_size:     resd 1
  .halted:       resd 1
  .halt_code:    resd 1
  .grant:        resd 1      ; 1: grant the CPU the RAM lines it stores to (-g 2)
  .cpu:          resq 1      ; the r3k_t (for .grant)
  .clk_start:    resq 1      ; cycle of the last store to the clock
  .clk_latch:    resq 1      ; cycle of the last store to the latch
endstruc

section .text

;
; int testbus_read(testbus_t *bus, u32 pa, u32 nwords, u32 *dst)
;   rcx = bus, edx = pa, r8d = nwords, r9 = dst
;
testbus_read:
  test r8d, r8d
  jz .ok
.word:
  mov eax, edx
  cmp eax, [rcx + testbus_t.ram_size]
  jb .ram
  cmp eax, TEST_CLOCK_PA
  je .clock
  sub eax, TEST_PROM_PA
  cmp eax, TEST_PROM_SIZE
  jae .error
  mov r10, [rcx + testbus_t.prom]
  mov eax, [r10 + rax]
  jmp .store
.clock:
  mov eax, [rcx + testbus_t.clk_latch]
  sub eax, [rcx + testbus_t.clk_start]
  jmp .store
.ram:
  mov r10, [rcx + testbus_t.ram]
  mov eax, [r10 + rax]
.store:
  mov [r9], eax
  add r9, 4
  add edx, 4
  dec r8d
  jnz .word
.ok:
  xor eax, eax                                    ; no extra latency
  ret
.error:
  mov eax, -1
  ret

;
; int testbus_write(testbus_t *bus, u32 pa, u32 data, u32 be, u64 cycle)
;   rcx = bus, edx = pa, r8d = data, r9d = be, [rsp + 40] = cycle
;
testbus_write:
  cmp edx, [rcx + testbus_t.ram_size]
  jb .ram
  cmp edx, TEST_HALT_PA
  je .halt
  cmp edx, TEST_PUTC_PA
  je .putc
  cmp edx, TEST_CLOCK_PA
  je .clk_start
  cmp edx, TEST_LATCH_PA
  je .clk_latch
  xor eax, eax
  ret
.clk_start:
  mov rax, [rsp + 40]
  mov [rcx + testbus_t.clk_start], rax
  xor eax, eax
  ret
.clk_latch:
  mov rax, [rsp + 40]
  mov [rcx + testbus_t.clk_latch], rax
  xor eax, eax
  ret
.ram:
  mov r10, [rcx + testbus_t.ram]
  mov eax, edx
  ; merge the enabled bytes: mask = byte lanes of be
  xor r11d, r11d
  test r9d, 1
  jz .b1
  or r11d, 0x000000FF
.b1:
  test r9d, 2
  jz .b2
  or r11d, 0x0000FF00
.b2:
  test r9d, 4
  jz .b3
  or r11d, 0x00FF0000
.b3:
  test r9d, 8
  jz .b4
  or r11d, 0xFF000000
.b4:
  and r8d, r11d
  andn r11d, r11d, [r10 + rax]
  or r8d, r11d
  mov [r10 + rax], r8d
  cmp dword [rcx + testbus_t.grant], 0
  je .done
  and eax, ~15
  lea r8, [r10 + rax]                             ; the line
  mov rcx, [rcx + testbus_t.cpu]
  call r3k_wgrant
.done:
  xor eax, eax
  ret
.halt:
  mov [rcx + testbus_t.halt_code], r8d
  mov rax, [rsp + 40]
  mov [rcx + testbus_t.halt_cycle], rax
  mov dword [rcx + testbus_t.halted], 1
  sub rsp, 40
  mov rax, [rcx + testbus_t.stop_fn]
  mov rdx, [rcx + testbus_t.stop_arg1]
  mov rcx, [rcx + testbus_t.stop_arg0]
  call rax
  add rsp, 40
  xor eax, eax
  ret
.putc:
  sub rsp, 56
  mov [rsp + 48], r8b                             ; the character
  mov ecx, -11                                    ; STD_OUTPUT_HANDLE
  call GetStdHandle
  mov rcx, rax
  lea rdx, [rsp + 48]
  mov r8d, 1
  lea r9, [rsp + 40]                              ; bytes written
  mov qword [rsp + 32], 0
  call WriteFile
  add rsp, 56
  xor eax, eax
  ret
