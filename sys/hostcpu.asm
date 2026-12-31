;
; hostcpu.asm - which host CPU this is, and the code that goes with it (docs/host-cpu.md)
;
; cpu_init looks at CPUID and XCR0 and puts the program's code for AVX-512 (hostcpu.inc, V4) out of use
; where the CPU, or Windows, doesn't have it.  cpu_start, which b2r.exe and the other programs call
; first thing, is cpu_init and, where the program can't run, a message and its end: until then nothing else
; may run, as all other code counts on x86-64-v3.  This file is assembled for the first x86-64.
;
; The environment variable B2R_CPU=v3 (and b2r.exe's option --host-cpu v3) has a CPU with AVX-512
; taken for one without it, for tests.  Each piece of code that is out of use is overwritten with
; breakpoints, so such a run also shows that none of it is reached.
;
default rel
bits 64
%include "hostcpu.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
cpu x64 noevex

global cpu_init, cpu_start, cpu_tier, cpu_name
global v3_last                                    ; (behind all of a program's code)
extern ptrs_start                                 ; (ptrs.asm)
extern VirtualProtect, FlushInstructionCache, GetCurrentProcess, GetEnvironmentVariableA
extern GetStdHandle, WriteFile, ExitProcess, LoadLibraryA, GetProcAddress, GetConsoleProcessList
extern __ImageBase

section .cpufx$a rdata align=4                    ; (the linker puts the .cpufx$ sections together in the
fx_first:                                         ; order of their names)
section .cpufx$z rdata align=4
fx_last:
section .v3text$a rdata align=16                  ; ... and what V4_ELSE has
v3_first:
section .v3text$z rdata align=16
v3_last:
  db 0

section .rdata
s_env:      db "B2R_CPU", 0
%macro NEED 4                                     ; a feature: the leaf (0: 1's ecx, 1: 7's ebx, 2: 0x80000001's
  dd %1, 1 << %2, %3                              ; ecx), its bit, the tier that needs it, its name
  db %4
  times 12 - (%strlen(%4)) db 0
%endmacro
align 4
features:
  NEED 0,  0, CPU_V3, "SSE3"
  NEED 0,  9, CPU_V3, "SSSE3"
  NEED 0, 12, CPU_V3, "FMA"
  NEED 0, 13, CPU_V3, "CMPXCHG16B"
  NEED 0, 19, CPU_V3, "SSE4.1"
  NEED 0, 20, CPU_V3, "SSE4.2"
  NEED 0, 22, CPU_V3, "MOVBE"
  NEED 0, 23, CPU_V3, "POPCNT"
  NEED 0, 27, CPU_V3, "OSXSAVE"
  NEED 0, 28, CPU_V3, "AVX"
  NEED 0, 29, CPU_V3, "F16C"
  NEED 1,  3, CPU_V3, "BMI1"
  NEED 1,  5, CPU_V3, "AVX2"
  NEED 1,  8, CPU_V3, "BMI2"
  NEED 2,  5, CPU_V3, "LZCNT"
  NEED 1, 16, CPU_V4, "AVX512F"
  NEED 1, 17, CPU_V4, "AVX512DQ"
  NEED 1, 28, CPU_V4, "AVX512CD"
  NEED 1, 30, CPU_V4, "AVX512BW"
  NEED 1, 31, CPU_V4, "AVX512VL"
features_end:

section .data
cpu_tier:   dd CPU_V4                             ; (what a program without cpu_init has)
section .bss
alignb 16
cpu_name:   resb 64                               ; the CPU's name as it gives it, ASCIZ

section .text
;
; u32 cpu_init(u32 most ecx) - most: CPU_V3: no AVX-512 even if there is; else 0.
;   out: eax = cpu_tier; or 0: this CPU, or this Windows, can't run the emulator, and rdx = what it lacks (ASCIZ)
; Once more with CPU_V3 is fine, before the program has other threads.
;
CI_FEAT     equ 32                                ; the features there are, by leaf
CI_ENV      equ 48
CI_SIZE     equ 72
cpu_init:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, CI_SIZE
  mov r12d, ecx
  ; the features
  xor eax, eax
  mov [rsp + CI_FEAT + 4], eax
  mov [rsp + CI_FEAT + 8], eax
  cpuid
  mov esi, eax                                    ; (the last leaf)
  mov eax, 1
  xor ecx, ecx
  cpuid
  mov [rsp + CI_FEAT], ecx
  cmp esi, 7
  jb .ext
  mov eax, 7
  xor ecx, ecx
  cpuid
  mov [rsp + CI_FEAT + 4], ebx
.ext:
  mov eax, 0x80000000
  cpuid
  mov esi, eax
  cmp esi, 0x80000001
  jb .xcr
  mov eax, 0x80000001
  xor ecx, ecx
  cpuid
  mov [rsp + CI_FEAT + 8], ecx
  cmp esi, 0x80000004
  jb .xcr
  xor esi, esi                                    ; the name
  lea rdi, [cpu_name]
.name:
  mov eax, 0x80000002
  add eax, esi
  xor ecx, ecx
  cpuid
  mov [rdi], eax
  mov [rdi + 4], ebx
  mov [rdi + 8], ecx
  mov [rdi + 12], edx
  add rdi, 16
  inc esi
  cmp esi, 3
  jb .name
  lea rsi, [cpu_name]                             ; (48 bytes, with spaces on either side)
  mov rdi, rsi
  mov rdx, rsi                                    ; (behind the last character that isn't one)
.trim:
  lodsb
  test al, al
  jz .trimmed
  cmp al, ' '
  jne .char
  cmp rdi, rdx                                    ; (one more in a row: at most one is kept)
  jne .trim
  lea rcx, [cpu_name]
  cmp rdi, rcx
  je .trim
  stosb
  jmp .trim
.char:
  stosb
  mov rdx, rdi
  jmp .trim
.trimmed:
  mov byte [rdx], 0
.xcr:                                             ; what the system saves: xmm and ymm registers, ...
  test dword [rsp + CI_FEAT], 1 << 27
  jz .look
  xor ecx, ecx
  db 0x0f, 0x01, 0xd0                             ; xgetbv (newer than this file's CPU)
  mov ecx, eax
  and ecx, 6
  cmp ecx, 6
  je .avx
  and dword [rsp + CI_FEAT], ~(1 << 28)           ; (no AVX, then)
.avx:
  and eax, 0xe6                                   ; ... the mask registers and all of the zmm ones
  cmp eax, 0xe6
  je .look
  and dword [rsp + CI_FEAT + 4], ~(1 << 16)
.look:
  mov ebx, CPU_V4
  lea rsi, [features]
  lea rdi, [features_end]
.f:
  mov eax, [rsi]
  mov eax, [rsp + CI_FEAT + rax*4]
  test eax, [rsi + 4]
  jnz .fn
  lea rdx, [rsi + 12]
  xor eax, eax
  cmp dword [rsi + 8], CPU_V3
  je .out                                         ; (it can't run)
  mov ebx, CPU_V3
.fn:
  add rsi, 24
  cmp rsi, rdi
  jb .f
  ; ... and what was asked for
  cmp r12d, CPU_V3
  je .v3
  lea rcx, [s_env]
  lea rdx, [rsp + CI_ENV]
  mov r8d, 16
  call GetEnvironmentVariableA
  cmp eax, 2
  jne .tier
  cmp word [rsp + CI_ENV], "v3"
  jne .tier
.v3:
  mov ebx, CPU_V3
.tier:
  mov [cpu_tier], ebx
  mov eax, ebx
  cmp ebx, CPU_V4
  jae .out
  ; the code beside that for AVX-512 can run, ...
  lea rcx, [v3_first]
  lea rdx, [v3_last + 1]
  sub rdx, rcx
  mov r8d, 0x20                                   ; PAGE_EXECUTE_READ
  lea r9, [rsp + CI_ENV]
  call VirtualProtect
  test eax, eax
  jz .fail
  ; ... and that for AVX-512 goes out of use
  lea rsi, [fx_first]
.site:
  lea rax, [fx_last]
  cmp rsi, rax
  jae .flush
  mov eax, [rsi]
  test eax, eax                                   ; (between two files' records there may be zeros)
  jz .next
  lea rbx, [__ImageBase]
  lea rdi, [rbx + rax]                            ; rdi = its place, r12 = its end
  mov eax, [rsi + 8]
  lea r12, [rbx + rax]
  mov rcx, rdi
  mov rdx, r12
  sub rdx, rdi
  mov r8d, 0x40                                   ; PAGE_EXECUTE_READWRITE
  lea r9, [rsp + CI_ENV]
  call VirtualProtect
  test eax, eax
  jz .fail
  mov eax, [rsi + 4]
  add rax, rbx
  lea rcx, [rdi + 5]
  sub rax, rcx
  mov byte [rdi], 0xe9
  mov [rdi + 1], eax
.int3:
  cmp rcx, r12
  jae .prot
  mov byte [rcx], 0xcc
  inc rcx
  jmp .int3
.prot:
  mov rcx, rdi
  mov rdx, r12
  sub rdx, rdi
  mov r8d, [rsp + CI_ENV]
  lea r9, [rsp + CI_ENV]
  call VirtualProtect
.next:
  add rsi, 12
  jmp .site
.flush:
  call GetCurrentProcess
  mov rcx, rax
  xor edx, edx
  xor r8d, r8d
  call FlushInstructionCache
  mov eax, CPU_V3
.out:
  add rsp, CI_SIZE
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.fail:
  lea rdx, [s_prot]
  xor eax, eax
  jmp .out

; cpu_start() - what a program calls before anything else: the tables of addresses (ptrs.inc),
; cpu_init, and where the program can't run a line on the standard error that says why, a message
; box too after a double click, and the process's end (exit code 3).  Clobbers the volatile
; registers.
cpu_start:
  push rsi
  push rdi
  sub rsp, 56
  call ptrs_start
  xor ecx, ecx
  call cpu_init
  test eax, eax
  jnz .ok
  lea rdi, [s_line]                               ; "This CPU has no AVX2: it needs ... (its name)"
  lea rsi, [s_no1]
  call .put
  mov rsi, rdx
  call .put
  lea rsi, [s_no2]
  call .put
  lea rsi, [cpu_name]
  call .put
  lea rsi, [s_no3]
  call .put
  mov ecx, -12                                    ; STD_ERROR_HANDLE
  call GetStdHandle
  mov rcx, rax
  lea rdx, [s_line]
  mov r8, rdi
  sub r8, rdx
  lea r9, [rsp + 48]
  mov qword [rsp + 32], 0
  call WriteFile
  test eax, eax
  jz .box                                         ; (a double click: there is no standard error,
  lea rcx, [rsp + 48]
  mov edx, 1
  call GetConsoleProcessList
  cmp eax, 1                                      ; or it is a console that Windows has made for us alone,
  jne .end                                        ; and that goes with us)
.box:
  mov byte [rdi], 0
  lea rcx, [s_user]
  call LoadLibraryA
  mov rcx, rax
  lea rdx, [s_box]
  call GetProcAddress
  test rax, rax
  jz .end
  xor ecx, ecx
  lea rdx, [s_line]
  lea r8, [s_name]
  mov r9d, 0x10                                   ; MB_ICONERROR
  call rax
.end:
  mov ecx, 3
  call ExitProcess
.ok:
  add rsp, 56
  pop rdi
  pop rsi
  ret
.put:                                             ; the ASCIZ at rsi to rdi, without its 0
  mov al, [rsi]
  test al, al
  jz .put_end
  mov [rdi], al
  inc rsi
  inc rdi
  jmp .put
.put_end:
  ret
section .rdata
s_prot:     db "VirtualProtect", 0
s_user:     db "user32.dll", 0
s_box:      db "MessageBoxA", 0
s_name:     db "Back2Reality", 0
s_no1:      db "This program can't run on this CPU, or under this Windows: it needs AVX2, BMI2, FMA, F16C, LZCNT and "
            db "MOVBE (Intel since Haswell, AMD since Zen), and there is no ", 0
s_no2:      db ".  The CPU: ", 0
s_no3:      db 13, 10, 0
section .bss
s_line:     resb 384
