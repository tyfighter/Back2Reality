;
; ko.inc - the test programs' options for the JIT's second tier (r4k/r4kopt.asm); for test/r4k/runner4.asm and
; test/runner.asm
;
;   -K    after -J: a region at every block, as soon as the block is made
;   -Kf   the same, and no address check in them passes: every load and store that has one leaves its region
;   -KN   the first N regions of the run only: which one makes a test fail?
;   -KNw  and at the end the last one's code to build/ko.bin; when the run crashes, the same and the
;         registers to build/ko_crash.bin
;   -LN   the last one of -KN takes N instructions at most: which one is it?
;   -WN   (without -K too) runs of N cycles, and after each a device has "written" a page of code, the next one each
;         time: the same words, but the page's blocks and the regions with words of it die
;

section .bss
kodump:     resd 1                                ; -KNw
ko_w:       resq 1                                ; -WN
ko_wat:     resq 1                                ; ... the page that was the last one
section .rdata
s_kobin:    db "build/ko.bin", 0
s_kocrash:  db "build/ko_crash.bin", 0
s_ko1:      db " regions, ", 0
s_ko2:      db " given up, ", 0
s_ko3:      db " of five pages or more", 13, 10, 0
section .text

; ko_opt: rax = an option that starts with -K, -L or -W.  Clobbers rax, rcx, rdx, r8-r11.
ko_opt:
  cmp byte [rax + 1], 'L'
  je .l
  cmp byte [rax + 1], 'W'
  je .wr
  mov dword [ko_all], 1
  call .number
  mov [ko_max], rcx
  cmp byte [rax], 'f'
  jne .w
  inc rax
  mov dword [ko_chk], 1
.w:
  cmp byte [rax], 'w'
  jne .out
  mov dword [kodump], 1
  push rbx
  mov rbx, rsp
  and rsp, -16
  sub rsp, 32
  mov ecx, 1
  lea rdx, [ko_crashed]
  call AddVectoredExceptionHandler
  mov rsp, rbx
  pop rbx
.out:
  ret
.l:
  call .number
  mov [ko_maxi], ecx
  ret
.wr:
  call .number
  mov [ko_w], rcx
  ret
.number:                                          ; the digits from [rax + 2] on -> rcx, rax behind them
  add rax, 2
  xor ecx, ecx
.d:
  movzx edx, byte [rax]
  sub edx, '0'
  cmp edx, 9
  ja .out
  imul rcx, rcx, 10
  add rcx, rdx
  inc rax
  jmp .d

; ko_page: (-W) rcx = the core's code[], rdx = its npages -> rax = the pa of the next page that is decoded; CF = 1: none.
; Clobbers r8.
ko_page:
  mov r8, rdx
.n:
  mov rax, [ko_wat]
  inc rax
  cmp rax, rdx
  jb .in
  xor eax, eax
.in:
  mov [ko_wat], rax
  cmp byte [rcx + rax], 0
  jne .got
  dec r8
  jnz .n
  stc
  ret
.got:
  shl rax, 12
  clc
  ret

; ko_sum: "N regions, M given up" for the summary (out_str, out_dec: rcx)
ko_sum:
  sub rsp, 40
  mov rcx, [ko_made]
  call out_dec
  lea rcx, [s_ko1]
  call out_str
  mov rcx, [ko_failed]
  call out_dec
  lea rcx, [s_ko2]
  call out_str
  mov rcx, [ko_many]
  call out_dec
  lea rcx, [s_ko3]
  call out_str
  add rsp, 40
  ret

; ko_crashed: (-KNw; a vectored exception handler) the region, and the registers of the fault (CONTEXT's rax ..
; r15, rip)
ko_crashed:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rsi, [rcx + 8]
  call ko_dump
  lea rcx, [s_kocrash]
  call ko_dump.create
  lea rdx, [rsi + 0x78]
  mov r8d, 17*8
  call ko_dump.w
  mov rcx, rbx
  call CloseHandle
  mov ecx, 3
  call ExitProcess

; ko_dump: the last region made: ko_dbg's 8 qwords, its code, its stubs, then its instructions (ko_i: 64 bytes
; each) and where each one's code starts (ko_io)
ko_dump:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  lea rcx, [s_kobin]
  call .create
  lea rsi, [ko_dbg]
  mov rdx, rsi
  mov r8d, 64
  call .w
  mov rdx, [rsi]
  mov r8, [rsi + 8]
  sub r8, rdx
  call .w
  mov rdx, [rsi + 16]
  mov r8, [rsi + 24]
  sub r8, rdx
  call .w
  mov rdx, [rsi + 48]
  mov r8, [rsi + 40]
  shl r8, 6
  call .w
  mov rdx, [rsi + 56]
  mov r8, [rsi + 40]
  shl r8, 2
  call .w
  mov rcx, rbx
  call CloseHandle
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret
.create:                                          ; rcx = a name -> rbx = the file
  sub rsp, 72
  mov edx, 0x40000000                             ; (GENERIC_WRITE)
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 2                         ; (CREATE_ALWAYS)
  mov qword [rsp + 40], 0
  mov qword [rsp + 48], 0
  call CreateFileA
  mov rbx, rax
  add rsp, 72
  ret
.w:                                               ; rdx, r8 bytes
  sub rsp, 56
  mov rcx, rbx
  lea r9, [rsp + 48]
  mov qword [rsp + 32], 0
  call WriteFile
  add rsp, 56
  ret
