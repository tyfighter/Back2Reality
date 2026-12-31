;
; runner4.asm - build\r4ktest.exe: runs .r4kt test images on the R4000 core and checks them
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  r4ktest [-q] [-J] [-S] [-I] [-F] [-M] [-t] [-cN] PATH...   PATH: an image, or a directory (every *.r4kt in it)
;          [-K...] [-LN] [-WN]: test/ko.inc
;
;  For each image (r4k/r4k.inc section 13): a fresh CPU with the image's configuration, its
;  segments in RAM and the PROM, its initial state; the test machine's bus (halt, putc, pins, clock
;  and run's end at 0x1f000000/4/8/c/10, the PROM at 0x1fc00000, bus errors elsewhere); runs until
;  the halt register is written or max_cycles pass; then compares every expectation the image has and
;  prints one line
;  (PASS, or FAIL with the first mismatches).  -q prints only failures and the summary.  The exit
;  code is the number of failures.  -I (2026-12-17): IRIX 6.5's refills done natively (the IP19's
;  r4k_t.refill_fn and refill_lite, sys/irixr4k.asm), counted on the PASS line.  -F (2026-12-22): the FPU as
;  under IRIX (r4k_t.fp_ieee): for images made with fuzz4.py --ieee-safe.  -M (2026-12-22): the
;  context as under threads (r4k_threads, r4k.inc 15), with its one CPU: the blocks' other forms.
;  -S (2026-12-25): soft block ends (r4k_ctx_t.jit_soft), as the emulator has them: a block runs whenever
;  the check isn't due, and a region (-K) gives registers up that a user program doesn't read again.  An
;  interrupt then comes some instructions later than the image expects.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"

default rel
bits 64

global main
extern r4k_core, r4k_reset, r4k_run, r4k_stop, r4k_set_pins, r4k_poke_cop0
%ifdef TEST_R10K
extern r4k_cache_mem, r4k_cache_mode
%endif
extern r4k_ctx_init, r4k_attach, r4k_rom, r4k_jit, r4k_count_src, r4k_threads, r4k_sync, r4k_flush, r4k_written
extern ko_all, ko_max, ko_maxi, ko_made, ko_many, ko_failed, ko_dbg ; (-K: the JIT's second tier, r4k/r4kopt.asm)
extern ko_chk, ko_old
%ifdef TEST_R10K                                  ; (r10ktest.exe: the R10000's kernel's)
%define irix65_refill irix65_r10k_refill
%define irix65_refill_lite irix65_r10k_refill_lite
CORE        equ R4K_CORE_R10000
FCR31_WMASK equ R10K_FCR31_WMASK
RANDOM_TOP  equ R10K_TLB_ENTRIES - 1
%else
CORE        equ R4K_CORE_R4000
FCR31_WMASK equ R4K_FCR31_WMASK
RANDOM_TOP  equ R4K_TLB_ENTRIES - 1
%endif
extern irix65_refill, irix65_refill_lite         ; (-I: sys/irixr4k.asm, sys/irixr10k.asm)
extern GetCommandLineA, GetStdHandle, WriteFile, ExitProcess, CreateFileA, ReadFile, CloseHandle
extern GetFileSize, VirtualAlloc, VirtualFree, FindFirstFileA, FindNextFileA, FindClose
extern GetFileAttributesA, AddVectoredExceptionHandler
extern cpu_start

MEM_COMMIT_RESERVE equ 0x3000
MEM_RELEASE        equ 0x8000
PAGE_READWRITE     equ 4
GENERIC_WRITE      equ 0x40000000
CREATE_ALWAYS      equ 2
GENERIC_READ       equ 0x80000000
OPEN_EXISTING      equ 3
FILE_ATTRIBUTE_DIRECTORY equ 0x10
INVALID_FILE_ATTRIBUTES equ -1

PROM_PA            equ 0x1fc00000
PROM_BYTES         equ 0x00100000
HALT_PA            equ 0x1f000000
PUTC_PA            equ 0x1f000004
PINS_PA            equ 0x1f000008
CLOCK_PA           equ 0x1f00000c                 ; the test machine's clock moves on by the word written (.clock)
ENDRUN_PA          equ 0x1f000010                 ; the run ends there: the next one looks at that clock
CHECK_PA           equ 0x1f000100                 ; the log's sum: another one ends the test
EMPTY_PA           equ 0x1f000104                 ; the test ends if posted words still wait
POST_PA            equ 0x1f010000                 ; the log, R4K_POST_SPAN bytes: posted stores (r4k.inc 12, 13)
POST_MAX           equ 13                         ; (their buffer)
CTX_BYTES          equ 64 << 20
JIT_BYTES          equ (32 << 20) + R4K_JIT_OWN   ; -J: the page JIT's memory (shared by the images)
SLICE              equ 100000

; image header offsets (r4k.inc section 13)
IH_RAM             equ 64
IH_MAXCYC          equ 72
IH_PC              equ 80
IH_STATUS          equ 88
IH_PRID            equ 96
IH_CONFIG          equ 100
IH_FCR0            equ 104
IH_PINS            equ 108
IH_FLAGS           equ 112
IH_NSEG            equ 116
IH_SEGOFF          equ 120
IH_REGS            equ 128
IH_HI              equ 384
IH_LO              equ 392
IH_FPR             equ 400
IH_FCR31           equ 656
IH_XREGMASK        equ 664
IH_XFPRMASK        equ 672
IH_XREGS           equ 680
IH_XHI             equ 936
IH_XLO             equ 944
IH_XFPR            equ 952
IH_XFCR31          equ 1208
IH_XHALT           equ 1212
IH_XCP0MASK        equ 1216
IH_XCP0            equ 1224
IH_NMEM            equ 1480
IH_MEMOFF          equ 1488
IH_XINSTRET        equ 1496

section .bss
alignb 64
g_cpu:      resb r4k_t_size
hout:       resq 1
img:        resq 1                                ; the image's bytes
img_len:    resq 1
ram:        resq 1
prom:       resq 1
ctx:        resq 1
tags:       resq 3
t_clock:    resq 1                                ; the test machine's clock (r4k_count_src), in cycles
halted:     resd 1
halt_code:  resd 1
quiet:      resd 1
tracing:    resd 1                                ; -t: the instruction trace (rt_trace)
stopat:     resq 1                                ; -cN: stop at cycle N and dump RAM (rt_dump)
jitmem:     resq 1                                ; -J: the page JIT's memory (r4k_jit)
irix65:     resd 1                                ; -I: IRIX 6.5's refills natively
soft:       resd 1                                ; -S: soft block ends
fpieee:     resb 1                                ; -F: r4k_t.fp_ieee
threads:    resb 1                                ; -M
            alignb 4
posts:      resq 1                                ; the log's whole words, over every image, and those of them
postsi:     resq 1                                ; that came by the bus, not from a block
jposts:     resq 1                                ; -J: stores made for the window (r4k_t.stat_post)
postsum:    resd 1                                ; the log's sum
jithot:     resd 1                                ; -JN: N
            alignb 8
jblocks:    resq 1                                ; -J: blocks made, and pcs that couldn't start
jnone:      resq 1                                ; one, over every image
line_open:  resd 1
snap:       resq 34                               ; the GPRs, HI and LO at the last trace line
npass:      resd 1
nfail:      resd 1
nerr:       resd 1                                ; mismatches in the current image
argbuf:     resb 4096
pathbuf:    resb 1024
finddata:   resb 400
outbuf:     resb 4096
outpos:     resd 1
name:       resb 64

section .text

; ── output ──────────────────────────────────────────────────────────────────────────────────────
; out_str rcx = NUL-terminated string; out_hex64 rcx; out_dec rcx; out_flush.  All keep rbx, rsi,
; rdi, rbp, r12-r15.
out_char:                                         ; cl
  mov eax, [outpos]
  lea rdx, [outbuf]
  mov [rdx + rax], cl
  inc eax
  mov [outpos], eax
  cmp eax, 4000
  jae out_flush
  ret
out_str:
  push rsi
  mov rsi, rcx
.l:
  movzx ecx, byte [rsi]
  test ecx, ecx
  jz .d
  call out_char
  inc rsi
  jmp .l
.d:
  pop rsi
  ret
out_hex64:
  push rsi
  push rdi
  mov rsi, rcx
  mov edi, 16
.l:
  rol rsi, 4
  mov ecx, esi
  and ecx, 15
  add ecx, '0'
  cmp ecx, '9'
  jbe .p
  add ecx, 'a' - '9' - 1
.p:
  call out_char
  dec edi
  jnz .l
  pop rdi
  pop rsi
  ret
out_dec:
  push rsi
  push rdi
  sub rsp, 40
  mov rax, rcx
  lea rdi, [rsp + 32]
  mov byte [rdi], 0
  mov rsi, 10
.l:
  xor edx, edx
  div rsi
  add dl, '0'
  dec rdi
  mov [rdi], dl
  test rax, rax
  jnz .l
  mov rcx, rdi
  call out_str
  add rsp, 40
  pop rdi
  pop rsi
  ret
out_flush:
  push rbx
  sub rsp, 48
  mov r8d, [outpos]
  test r8d, r8d
  jz .d
  mov rcx, [hout]
  lea rdx, [outbuf]
  lea r9, [rsp + 40]
  mov qword [rsp + 32], 0
  call WriteFile
  mov dword [outpos], 0
.d:
  add rsp, 48
  pop rbx
  ret

; ── the test machine's bus (Win64: ctx = the CPU) ───────────────────────────────────────────────
; int tb_post(cpu): the posted words (r4k.inc 12) into the log.  0.  Keeps rcx, rdx, r8, r9
tb_post:
  push rbx
  push rdx
  mov r10d, [rcx + r4k_t.post_n]
  mov dword [rcx + r4k_t.post_n], 0
  lea r11, [rcx + r4k_t.post_data]
  cmp r10d, POST_MAX + 1
  ja .over
  cmp qword [r11 + 8*(POST_MAX + 1)], 0
  jne .over
  add [posts], r10
  xor eax, eax
.word:
  cmp eax, r10d
  jae .done
  mov edx, [r11 + rax*8]
  or edx, 15 << 16
  imul ebx, [postsum], 33
  add ebx, edx
  add ebx, [r11 + rax*8 + 4]
  mov [postsum], ebx
  inc eax
  jmp .word
.over:                                            ; (more than the buffer has room for)
  mov dword [halt_code], 0xbad70000
  mov dword [halted], 1
.done:
  pop rdx
  pop rbx
  xor eax, eax
  ret
; int tb_read(cpu, u64 pa, u32 nwords, u32 *dst)
tb_read:
  call tb_post
  mov rax, rdx
  sub rax, PROM_PA
  jb .err
  cmp rax, PROM_BYTES - 8
  ja .err
  mov r10, [prom]
  mov r11d, [r10 + rax]
  mov [r9], r11d
  cmp r8d, 2
  jne .ok
  mov r11d, [r10 + rax + 4]
  mov [r9 + 4], r11d
.ok:
  xor eax, eax
  ret
.err:
  mov eax, -1
  ret
; int tb_write(cpu, u64 pa, u32 data, u32 be, u64 cycle)
tb_write:
  lea rax, [rdx - POST_PA]
  cmp rax, R4K_POST_SPAN
  jae .device
  cmp r9d, 15
  jne .part
  mov r10d, [rcx + r4k_t.post_n]                  ; a whole word for the log: behind those posted
  mov [rcx + r10*8 + r4k_t.post_data], eax
  mov [rcx + r10*8 + r4k_t.post_data + 4], r8d
  inc r10d
  mov [rcx + r4k_t.post_n], r10d
  inc qword [postsi]
  and eax, 0xff << 5
  cmp eax, 0xff << 5
  je tb_post
  cmp r10d, POST_MAX
  jae tb_post
  xor eax, eax
  ret
.part:                                            ; a part of one
  call tb_post
  mov eax, 0x01010101
  pdep eax, r9d, eax
  imul eax, eax, 255
  and r8d, eax
  sub edx, POST_PA
  shl r9d, 16
  or edx, r9d
  imul eax, [postsum], 33
  add eax, edx
  add eax, r8d
  mov [postsum], eax
  xor eax, eax
  ret
.device:
  sub rsp, 40
  cmp rdx, EMPTY_PA
  jne .posted
  cmp dword [rcx + r4k_t.post_n], 0
  mov r8d, 0xbad60000
  jne .halt
.posted:
  call tb_post
  cmp rdx, CHECK_PA
  je .check
  cmp rdx, HALT_PA
  je .halt
  cmp rdx, PUTC_PA
  je .putc
  cmp rdx, PINS_PA
  je .pins
  cmp rdx, CLOCK_PA
  je .clock
  cmp rdx, ENDRUN_PA
  je .endrun
  jmp .done
.clock:
  mov eax, r8d
  add [t_clock], rax
  jmp .done
.endrun:
  call r4k_stop
  jmp .done
.check:
  mov eax, [postsum]
  mov dword [postsum], 0
  cmp eax, r8d
  mov r8d, 0xbad50000
  je .done
.halt:
  mov [halt_code], r8d
  mov dword [halted], 1
  call r4k_stop
  jmp .done
.putc:
  mov ecx, r8d
  and ecx, 0xff
  call out_char
  jmp .done
.pins:
  mov edx, r8d
  call r4k_set_pins
.done:
  xor eax, eax
  add rsp, 40
  ret

; ── one image ───────────────────────────────────────────────────────────────────────────────────

; alloc_x rcx = bytes → rax: zeroed executable memory (the page JIT's), or 0
alloc_x:
  sub rsp, 40
  mov rdx, rcx
  xor ecx, ecx
  mov r8d, MEM_COMMIT_RESERVE
  mov r9d, 0x40                                   ; PAGE_EXECUTE_READWRITE
  call VirtualAlloc
  add rsp, 40
  ret
; alloc rcx = bytes → rax (zeroed), or 0
alloc:
  sub rsp, 40
  mov rdx, rcx
  xor ecx, ecx
  mov r8d, MEM_COMMIT_RESERVE
  mov r9d, PAGE_READWRITE
  call VirtualAlloc
  add rsp, 40
  ret
free:
  test rcx, rcx
  jz .d
  sub rsp, 40
  xor edx, edx
  mov r8d, MEM_RELEASE
  call VirtualFree
  add rsp, 40
.d:
  ret

; load_file: pathbuf → img, img_len; rax = 1 ok, 0 failed
load_file:
  push rbx
  push rsi
  sub rsp, 72
  lea rcx, [pathbuf]
  mov edx, GENERIC_READ
  mov r8d, 1                                      ; share read
  xor r9d, r9d
  mov dword [rsp + 32], OPEN_EXISTING
  mov dword [rsp + 40], 0
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .fail
  mov rbx, rax
  mov rcx, rbx
  xor edx, edx
  call GetFileSize
  mov esi, eax
  mov [img_len], rsi
  lea rcx, [rsi + 4096]
  call alloc
  mov [img], rax
  mov rcx, rbx
  mov rdx, rax
  mov r8d, esi
  lea r9, [rsp + 64]
  mov qword [rsp + 32], 0
  call ReadFile
  mov rcx, rbx
  call CloseHandle
  mov eax, 1
  jmp .out
.fail:
  xor eax, eax
.out:
  add rsp, 72
  pop rsi
  pop rbx
  ret

; mismatch: print "  WHAT got X want Y" (rcx = label, rdx = got, r8 = want) and count it
mismatch:
  push rsi
  push rdi
  sub rsp, 40
  mov rsi, rdx
  mov rdi, r8
  cmp dword [nerr], 0                             ; the first: the image's FAIL line first
  jne .h
  push rcx
  sub rsp, 8
  lea rcx, [s_fail]
  call out_str
  lea rcx, [name]
  call out_str
  lea rcx, [s_nl]
  call out_str
  add rsp, 8
  pop rcx
.h:
  inc dword [nerr]
  cmp dword [nerr], 8
  ja .q
  push rcx
  sub rsp, 8
  lea rcx, [s_sp2]
  call out_str
  add rsp, 8
  pop rcx
  call out_str
  lea rcx, [s_got]
  call out_str
  mov rcx, rsi
  call out_hex64
  lea rcx, [s_want]
  call out_str
  mov rcx, rdi
  call out_hex64
  lea rcx, [s_nl]
  call out_str
.q:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; label for register n: "rNN" etc., built in lbl
mklabel:                                          ; rcx = prefix (string), edx = n → rcx = lbl
  push rsi
  push rdi
  lea rdi, [lbl]
  mov rsi, rcx
.c:
  mov al, [rsi]
  test al, al
  jz .n
  mov [rdi], al
  inc rsi
  inc rdi
  jmp .c
.n:
  mov eax, edx
  xor edx, edx
  mov ecx, 10
  div ecx
  add al, '0'
  add dl, '0'
  mov [rdi], al
  mov [rdi + 1], dl
  mov byte [rdi + 2], 0
  lea rcx, [lbl]
  pop rdi
  pop rsi
  ret

run_image:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov dword [nerr], 0
  call load_file
  test eax, eax
  jz .badfile
  mov rbx, [img]
  cmp dword [rbx], R4KT_MAGIC
  jne .badfile
  ; the name
  lea rsi, [rbx + 8]
  lea rdi, [name]
  mov ecx, 56
  rep movsb
  mov byte [name + 56], 0
  ; memory
  mov rcx, [rbx + IH_RAM]
  call alloc
  mov [ram], rax
  mov ecx, PROM_BYTES
  call alloc
  mov [prom], rax
  mov rcx, CTX_BYTES
  call alloc
  mov [ctx], rax
  ; the CPU
  lea rdi, [g_cpu]
  mov ecx, r4k_t_size / 8
  xor eax, eax
  rep stosq
  lea r12, [g_cpu]
  mov rax, [ram]
  mov [r12 + r4k_t.ram], rax
  mov rax, [rbx + IH_RAM]
  mov [r12 + r4k_t.ram_size], rax
  mov eax, [rbx + IH_PRID]
  mov [r12 + r4k_t.prid], eax
  mov eax, [rbx + IH_CONFIG]
  mov [r12 + r4k_t.config], eax
  mov eax, [rbx + IH_FCR0]
  mov [r12 + r4k_t.fcr0], eax
  mov eax, [rbx + IH_FLAGS]
  and eax, 1
  mov [r12 + r4k_t.timer_on], eax
  mov dword [r12 + r4k_t.io_lat], 0
  mov [r12 + r4k_t.bus_ctx], r12
  lea rax, [tb_read]
  mov [r12 + r4k_t.bus_read], rax
  lea rax, [tb_write]
  mov [r12 + r4k_t.bus_write], rax
  mov dword [r12 + r4k_t.post_n], 0               ; posted stores: the log, flushed as the Onyx's write
  mov qword [r12 + r4k_t.post_pa], POST_PA        ; gatherer is
  lea rax, [tb_post]
  mov [r12 + r4k_t.post_fn], rax
  mov dword [r12 + r4k_t.post_max], POST_MAX
  mov dword [r12 + r4k_t.post_mask], 0xff << 5
  mov dword [r12 + r4k_t.post_key], 0xff << 5
  mov dword [postsum], 0
%ifdef TEST_R10K
  ; caches from Config (r10k.inc 6): I = 4 KiB << IC (bits 31:29) and D = 4 KiB << DC (28:26), lines of
  ; 64 and 32 bytes; S = 512 KiB << SS (18:16), lines of 64 << SB (13); and their arrays
  mov r13d, [rbx + IH_CONFIG]
  mov ecx, r13d
  shr ecx, 29
  mov eax, 4096
  shl eax, cl
  mov [r12 + r4k_t.size_i], eax
  mov dword [r12 + r4k_t.line_i], 64
  mov ecx, r13d
  shr ecx, 26
  and ecx, 7
  mov eax, 4096
  shl eax, cl
  mov [r12 + r4k_t.size_d], eax
  mov dword [r12 + r4k_t.line_d], 32
  mov ecx, r13d
  shr ecx, 16
  and ecx, 7
  mov eax, 512 << 10
  shl eax, cl
  mov [r12 + r4k_t.size_s], eax
  mov ecx, r13d
  shr ecx, 13
  and ecx, 1
  mov eax, 64
  shl eax, cl
  mov [r12 + r4k_t.line_s], eax
  mov rcx, r12
  xor edx, edx
  call r4k_cache_mem
  mov rcx, rax
  call alloc
  mov [tags], rax
  mov rcx, r12
  mov rdx, rax
  call r4k_cache_mem
%else
  ; caches from Config: I = 4 KiB << IC, line 16 << IB; D likewise; S = 1 MiB, line 16 << SB
  mov r13d, [rbx + IH_CONFIG]
  mov ecx, r13d
  shr ecx, 9
  and ecx, 7
  mov eax, 4096
  shl eax, cl
  mov [r12 + r4k_t.size_i], eax
  mov ecx, r13d
  shr ecx, 5
  and ecx, 1
  mov eax, 16
  shl eax, cl
  mov [r12 + r4k_t.line_i], eax
  mov ecx, r13d
  shr ecx, 6
  and ecx, 7
  mov eax, 4096
  shl eax, cl
  mov [r12 + r4k_t.size_d], eax
  mov ecx, r13d
  shr ecx, 4
  and ecx, 1
  mov eax, 16
  shl eax, cl
  mov [r12 + r4k_t.line_d], eax
  bt r13d, 17
  jc .nosc
  mov dword [r12 + r4k_t.size_s], 1 << 20
  mov ecx, r13d
  shr ecx, 22
  and ecx, 3
  mov eax, 16
  shl eax, cl
  mov [r12 + r4k_t.line_s], eax
.nosc:
  mov ecx, (1 << 20) / 4                          ; tag arrays (a u32 per 16 bytes at most)
  call alloc
  mov [tags], rax
  mov [r12 + r4k_t.tag_i], rax
  mov ecx, (1 << 20) / 4
  call alloc
  mov [tags + 8], rax
  mov [r12 + r4k_t.tag_d], rax
  mov ecx, (1 << 20) / 4
  call alloc
  mov [tags + 16], rax
  cmp dword [r12 + r4k_t.size_s], 0
  je .ns
  mov [r12 + r4k_t.tag_s], rax
.ns:
%endif
  ; segments
  mov r13d, [rbx + IH_NSEG]
  mov r14, [rbx + IH_SEGOFF]
  add r14, rbx
.seg:
  test r13d, r13d
  jz .segdone
  mov rax, [r14]                                  ; pa
  mov ecx, [r14 + 8]                              ; size
  mov esi, [r14 + 12]                             ; file offset
  add rsi, rbx
  mov rdx, rax
  sub rdx, PROM_PA
  jb .toram
  cmp rdx, PROM_BYTES
  jae .toram
  mov rdi, [prom]
  add rdi, rdx
  jmp .copy
.toram:
  lea rdx, [rax + rcx]
  cmp rdx, [rbx + IH_RAM]
  ja .badseg
  mov rdi, [ram]
  add rdi, rax
.copy:
  rep movsb
  add r14, 16
  dec r13d
  jmp .seg
.segdone:
  ; reset, decoded pages, the PROM window
  mov rcx, r12
  call r4k_reset
  mov rcx, [ctx]
  mov rdx, CTX_BYTES
  mov r8, [rbx + IH_RAM]
  call r4k_ctx_init
  mov rcx, r12
  mov rdx, [ctx]
  call r4k_attach
  mov rcx, [ctx]
  mov rdx, [prom]
  mov r8d, PROM_PA
  mov r9d, PROM_BYTES
  call r4k_rom
  mov rdx, [jitmem]                               ; -J: blocks from the first fetch of a pc; -JN: from
  test rdx, rdx                                   ; the Nth, so what the interpreter notes is there
  jz .nojit
  mov rcx, [ctx]
  mov r8, JIT_BYTES
  mov r9d, [jithot]
  call r4k_jit
  mov rcx, [ctx]
  mov eax, [soft]
  mov [rcx + r4k_ctx_t.jit_soft], rax
.nojit:
  cmp dword [irix65], 0                           ; -I: IRIX 6.5's refills natively
  je .noirix
  lea rax, [irix65_refill]
  mov [r12 + r4k_t.refill_fn], rax
  lea rax, [irix65_refill_lite]
  mov [r12 + r4k_t.refill_lite], rax
.noirix:
  mov al, [fpieee]
  mov [r12 + r4k_t.fp_ieee], al
%ifdef TEST_R10K                                  ; the caches' arrays out of the way (r4k.inc 13,
                                                  ; flags bit 2)
  test byte [rbx + IH_FLAGS], 4
  jz .arrays
  mov rcx, r12
  xor edx, edx
  call r4k_cache_mode
.arrays:
%endif
  movzx edx, byte [threads]                       ; -M
  mov rcx, [ctx]
  call r4k_threads
  ; the initial state
  mov rax, [rbx + IH_PC]
  mov [r12 + r4k_t.pc], rax
  mov rcx, r12
  mov edx, R4K_C0_STATUS
  mov r8, [rbx + IH_STATUS]
  call r4k_poke_cop0
  mov ecx, 1
.ir:
  mov rax, [rbx + IH_REGS + rcx*8]
  mov [r12 + r4k_t.regs + rcx*8], rax
  inc ecx
  cmp ecx, 32
  jb .ir
  mov rax, [rbx + IH_HI]
  mov [r12 + r4k_t.hi], rax
  mov rax, [rbx + IH_LO]
  mov [r12 + r4k_t.lo], rax
  xor ecx, ecx
.if:
  mov rax, [rbx + IH_FPR + rcx*8]
  mov [r12 + r4k_t.fpr + rcx*8], rax
  inc ecx
  cmp ecx, 32
  jb .if
  mov eax, [rbx + IH_FCR31]
  and eax, FCR31_WMASK
  mov [r12 + r4k_t.fcr31], eax
  mov rcx, r12
  mov edx, [rbx + IH_PINS]
  call r4k_set_pins
  test byte [rbx + IH_FLAGS], 2                   ; Count on the test machine's clock
  jz .noclock
  mov rax, 0x3fffffff0                            ; (from where its low half soon comes round)
  mov [t_clock], rax
  mov rcx, r12
  lea rdx, [t_clock]
  call r4k_count_src
.noclock:
  ; -cN: the run ends at cycle N
  mov rax, [stopat]
  test rax, rax
  jz .nostop
  mov [rbx + IH_MAXCYC], rax
.nostop:
  ; -t: every instruction through rt_trace
  cmp dword [tracing], 0
  je .notrace
  lea rax, [rt_trace]
  mov [r12 + r4k_t.trace_fn], rax
  mov qword [r12 + r4k_t.trace_left], -1
  mov dword [line_open], 0
  xor ecx, ecx
  lea rdx, [snap]
.snap:
  mov rax, [r12 + r4k_t.regs + rcx*8]
  mov [rdx + rcx*8], rax
  inc ecx
  cmp ecx, 32
  jb .snap
  mov rax, [r12 + r4k_t.hi]
  mov [rdx + 32*8], rax
  mov rax, [r12 + r4k_t.lo]
  mov [rdx + 33*8], rax
.notrace:
  ; run
  mov dword [halted], 0
.run:
  cmp dword [halted], 0
  jne .ran
  mov rax, [r12 + r4k_t.now]
  cmp rax, [rbx + IH_MAXCYC]
  jae .timeout
  mov rdx, [rbx + IH_MAXCYC]
  sub rdx, rax
  cmp rdx, SLICE
  jbe .sl
  mov edx, SLICE
.sl:
  mov rax, [ko_w]                                 ; (-W)
  test rax, rax
  jz .sl0
  cmp rdx, rax
  cmova rdx, rax
.sl0:
  cmp byte [threads], 0                           ; -M: what the system does between runs
  je .sl1
  mov [rsp + 32], rdx
  mov rcx, [ctx]
  cmp dword [rcx + r4k_ctx_t.flush_req], 0
  je .noflush
  call r4k_flush
.noflush:
  mov rcx, r12
  call r4k_sync
  mov rdx, [rsp + 32]
.sl1:
  mov rcx, r12
  call r4k_run
  mov rcx, r12
  call tb_post
  cmp qword [ko_w], 0
  je .run
  mov r9, [ctx]                                   ; -W: a page of code is "written"; rbp, a device's then,
  mov rcx, [r9 + r4k_ctx_t.code]                  ; is no address
  mov rdx, [r9 + r4k_ctx_t.npages]
  call ko_page
  jc .run
  mov rcx, r9
  mov rdx, rax
  mov r8d, 4096
  push rbp
  mov ebp, 8
  call r4k_written
  pop rbp
  jmp .run
.timeout:
  cmp qword [stopat], 0                           ; -cN: RAM to build\r4kdump.bin, no verdict
  je .tmo
  cmp dword [tracing], 0
  je .nt
  call rt_changes
.nt:
  call rt_dump
  jmp .cleanup
.tmo:
  lea rcx, [s_fail]
  call out_str
  lea rcx, [name]
  call out_str
  lea rcx, [s_timeout]
  call out_str
  mov rcx, [r12 + r4k_t.pc]
  call out_hex64
  lea rcx, [s_nl]
  call out_str
  inc dword [nfail]
  jmp .cleanup
.ran:
  cmp dword [tracing], 0                          ; (-t: the last line's changes)
  je .ran2
  call rt_changes
.ran2:
  ; ── compare ───────────────────────────────────────────────────────────────────────────────────
  mov r13, [rbx + IH_XREGMASK]
  mov r14d, 1
.cr:
  bt r13, r14
  jnc .crn
  mov rdx, [r12 + r4k_t.regs + r14*8]
  mov r8, [rbx + IH_XREGS + r14*8]
  cmp rdx, r8
  je .crn
  push rdx
  push r8
  lea rcx, [s_r]
  mov edx, r14d
  call mklabel
  pop r8
  pop rdx
  call mismatch
.crn:
  inc r14d
  cmp r14d, 32
  jb .cr
  bt r13, 32
  jnc .nhi
  lea rcx, [s_hi]
  mov rdx, [r12 + r4k_t.hi]
  mov r8, [rbx + IH_XHI]
  cmp rdx, r8
  je .nhi
  call mismatch
.nhi:
  bt r13, 33
  jnc .nlo
  lea rcx, [s_lo]
  mov rdx, [r12 + r4k_t.lo]
  mov r8, [rbx + IH_XLO]
  cmp rdx, r8
  je .nlo
  call mismatch
.nlo:
  bt r13, 34
  jnc .nfc
  lea rcx, [s_fcr31]
  mov edx, [r12 + r4k_t.fcr31]
  mov r8d, [rbx + IH_XFCR31]
  cmp qword [jitmem], 0                           ; -J: the JIT's FP operations write no Cause
  je .fcx                                         ; and leave Inexact in MXCSR (r4kjit.asm COP1,
  and edx, ~0x0003f004                            ; FOLD_I; an exit's attempt may leave it too):
  and r8d, ~0x0003f004                            ; Cause and Flags.I aren't compared
.fcx:
  cmp rdx, r8
  je .nfc
  call mismatch
.nfc:
  mov r13, [rbx + IH_XFPRMASK]
  xor r14d, r14d
.cf:
  bt r13, r14
  jnc .cfn
  mov rdx, [r12 + r4k_t.fpr + r14*8]
  mov r8, [rbx + IH_XFPR + r14*8]
  cmp rdx, r8
  je .cfn
  push rdx
  push r8
  lea rcx, [s_f]
  mov edx, r14d
  call mklabel
  pop r8
  pop rdx
  call mismatch
.cfn:
  inc r14d
  cmp r14d, 32
  jb .cf
  ; CP0: the value the next instruction would read (Count and Random computed at t = now)
  mov r13, [rbx + IH_XCP0MASK]
  xor r14d, r14d
.cc:
  bt r13, r14
  jnc .ccn
  mov rdx, [r12 + r4k_t.cp0 + r14*8]
  cmp r14d, R4K_C0_COUNT
  jne .ncount
  mov rdx, [r12 + r4k_t.now]
  cmp qword [r12 + r4k_t.count_src], 0
  cmovne rdx, [t_clock]
  sub rdx, [r12 + r4k_t.count_base]
  mov edx, edx
.ncount:
  cmp r14d, R4K_C0_RANDOM
  jne .nrandom
  call peek_random
  mov rdx, rax
.nrandom:
  mov r8, [rbx + IH_XCP0 + r14*8]
  cmp rdx, r8
  je .ccn
  push rdx
  push r8
  lea rcx, [s_cp0]
  mov edx, r14d
  call mklabel
  pop r8
  pop rdx
  call mismatch
.ccn:
  inc r14d
  cmp r14d, 32
  jb .cc
  ; halt code
  lea rcx, [s_halt]
  mov edx, [halt_code]
  mov r8d, [rbx + IH_XHALT]
  cmp edx, r8d
  je .hok
  call mismatch
.hok:
  ; instret
  mov r8, [rbx + IH_XINSTRET]
  test r8, r8
  jz .iok
  mov rdx, [r12 + r4k_t.stat_instret]
  lea rcx, [s_instret]
  cmp rdx, r8
  je .iok
  call mismatch
.iok:
  ; memory checks (word by word)
  mov r13d, [rbx + IH_NMEM]
  mov r14, [rbx + IH_MEMOFF]
  add r14, rbx
.mem:
  test r13d, r13d
  jz .memdone
  mov r15, [r14]                                  ; pa
  mov esi, [r14 + 8]                              ; size
  mov edi, [r14 + 12]
  add rdi, rbx                                    ; expected words
.mw:
  test esi, esi
  jz .mnext
  mov rax, [ram]
  mov edx, [rax + r15]
  mov r8d, [rdi]
  cmp edx, r8d
  je .mwn
  push rdx
  push r8
  lea rcx, [s_mem]
  call out_memlabel
  pop r8
  pop rdx
  call mismatch
.mwn:
  add r15, 4
  add rdi, 4
  sub esi, 4
  jmp .mw
.mnext:
  add r14, 16
  dec r13d
  jmp .mem
.memdone:
  cmp dword [nerr], 0
  jne .failed
  inc dword [npass]
  cmp dword [quiet], 0
  jne .cleanup
  lea rcx, [s_pass]
  call out_str
  lea rcx, [name]
  call out_str
  lea rcx, [s_paren]
  call out_str
  mov rcx, [r12 + r4k_t.stat_instret]
  call out_dec
  lea rcx, [s_insns]
  call out_str
  cmp dword [irix65], 0                           ; -I: the refills done natively
  je .closed
  lea rcx, [s_native]
  call out_str
  mov rcx, [r12 + r4k_t.stat_refill]
  call out_dec
.closed:
  lea rcx, [s_close]
  call out_str
  jmp .cleanup
.failed:
  inc dword [nfail]                               ; (mismatch printed the FAIL line)
  jmp .cleanup
.badseg:
.badfile:
  lea rcx, [s_bad]
  call out_str
  lea rcx, [pathbuf]
  call out_str
  lea rcx, [s_nl]
  call out_str
  inc dword [nfail]
.cleanup:
  mov rax, [ctx]                                  ; (-J: the context's JIT statistics)
  test rax, rax
  jz .nostat
  mov rcx, [rax + r4k_ctx_t.jit_nblock]
  add [jblocks], rcx
  mov rcx, [rax + r4k_ctx_t.jit_nnone]
  add [jnone], rcx
  mov rcx, [rax + r4k_ctx_t.cpu]
  mov rcx, [rcx + r4k_t.stat_post]
  add [jposts], rcx
.nostat:
  mov rcx, [img]
  call free
  mov rcx, [ram]
  call free
  mov rcx, [prom]
  call free
  mov rcx, [ctx]
  call free
  mov rcx, [tags]
  call free
  mov rcx, [tags + 8]
  call free
  mov rcx, [tags + 16]
  call free
  xor eax, eax
  mov [img], rax
  mov [ram], rax
  mov [prom], rax
  mov [ctx], rax
  mov [tags], rax
  mov [tags + 8], rax
  mov [tags + 16], rax
  call out_flush
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; out_memlabel: rcx = "mem " prefix → rcx = "mem XXXXXXXX" for pa r15 (in lbl)
out_memlabel:
  push rsi
  push rdi
  lea rdi, [lbl]
  mov rsi, rcx
.c:
  mov al, [rsi]
  test al, al
  jz .h
  mov [rdi], al
  inc rsi
  inc rdi
  jmp .c
.h:
  mov rax, r15
  mov ecx, 8
.d:
  rol eax, 4
  mov edx, eax
  and edx, 15
  add edx, '0'
  cmp edx, '9'
  jbe .p
  add edx, 'a' - '9' - 1
.p:
  mov [rdi], dl
  inc rdi
  dec ecx
  jnz .d
  mov byte [rdi], 0
  lea rcx, [lbl]
  pop rdi
  pop rsi
  ret

; peek_random → rax: Random as the next instruction (t = now) would read it
peek_random:
  push rcx
  push rdx
  lea r9, [g_cpu]
  mov ecx, [r9 + r4k_t.cp0 + 8*R4K_C0_WIRED]
  and ecx, 63
  mov eax, RANDOM_TOP
  cmp ecx, eax
  jae .d
  mov rax, [r9 + r4k_t.now]
  sub rax, [r9 + r4k_t.random_epoch]
  neg ecx
  add ecx, RANDOM_TOP + 1
  xor edx, edx
  div rcx
  mov eax, RANDOM_TOP
  sub eax, edx
.d:
  pop rdx
  pop rcx
  ret

; ── main ────────────────────────────────────────────────────────────────────────────────────────
main:
  sub rsp, 56
  call cpu_start                                  ; the host's CPU (sys/hostcpu.asm)
  mov ecx, CORE
  call r4k_core
  mov ecx, -11
  call GetStdHandle
  mov [hout], rax
  call GetCommandLineA
  ; copy the command line, then walk its arguments (skipping the program's name)
  mov rsi, rax
  lea rdi, [argbuf]
.cp:
  mov al, [rsi]
  mov [rdi], al
  inc rsi
  inc rdi
  test al, al
  jnz .cp
  lea rsi, [argbuf]
  call next_arg                                   ; the program
.arg:
  call next_arg                                   ; → rax = the argument (NUL-terminated) or 0
  test rax, rax
  jz .done
  cmp word [rax], '-q'
  jne .t
  mov dword [quiet], 1
  jmp .arg
.t:
  cmp word [rax], '-t'
  jne .c
  mov dword [tracing], 1
  jmp .arg
.c:
  cmp word [rax], '-I'
  jne .cj
  mov dword [irix65], 1
  jmp .arg
.cj:
  cmp word [rax], '-S'
  jne .cs
  mov dword [soft], 1
  mov dword [ko_old], 1                           ; (the images' handlers skip what takes an exception)
  jmp .arg
.cs:
  cmp word [rax], '-M'
  jne .cj0
  mov byte [threads], 1
  jmp .arg
.cj0:
  cmp word [rax], '-F'
  jne .cj1
  mov byte [fpieee], 1
  jmp .arg
.cj1:
  cmp word [rax], '-J'
  jne .c2
  movzx ecx, byte [rax + 2]
  sub ecx, '0'
  mov edx, 1
  cmp ecx, 9
  cmova ecx, edx
  mov [jithot], ecx
  mov rcx, JIT_BYTES                              ; (executable: the blocks run there)
  call alloc_x
  mov [jitmem], rax
  jmp .arg
.c2:
  cmp word [rax], '-K'                            ; -K, -L, -W: test/ko.inc
  je .ck
  cmp word [rax], '-L'
  je .ck
  cmp word [rax], '-W'
  jne .c4
.ck:
  call ko_opt
  jmp .arg
.c4:
  cmp word [rax], '-c'
  jne .path
  add rax, 2                                      ; -cN: N decimal
  xor ecx, ecx
.cd:
  movzx edx, byte [rax]
  sub edx, '0'
  cmp edx, 9
  ja .cdone
  imul rcx, rcx, 10
  add rcx, rdx
  inc rax
  jmp .cd
.cdone:
  mov [stopat], rcx
  jmp .arg
.path:
  mov rbx, rax
  mov rcx, rax
  call GetFileAttributesA
  cmp eax, INVALID_FILE_ATTRIBUTES
  je .file
  test eax, FILE_ATTRIBUTE_DIRECTORY
  jnz .dir
.file:
  mov rcx, rbx
  call setpath
  call run_image
  jmp .arg
.dir:
  ; every *.r4kt in it
  mov rcx, rbx
  lea rdx, [s_pattern]
  call setpath2                                   ; pathbuf = dir \ *.r4kt
  lea rcx, [pathbuf]
  lea rdx, [finddata]
  call FindFirstFileA
  cmp rax, -1
  je .arg
  mov r12, rax
.f:
  mov rcx, rbx
  lea rdx, [finddata + 44]                        ; cFileName
  call setpath2
  call run_image
  mov rcx, r12
  lea rdx, [finddata]
  call FindNextFileA
  test eax, eax
  jnz .f
  mov rcx, r12
  call FindClose
  jmp .arg
.done:
  cmp dword [kodump], 0
  je .nodump
  call ko_dump
.nodump:
  lea rcx, [s_sum1]
  call out_str
  mov ecx, [npass]
  call out_dec
  lea rcx, [s_sum2]
  call out_str
  mov ecx, [nfail]
  call out_dec
  lea rcx, [s_sum3]
  call out_str
  cmp qword [jitmem], 0
  je .nj
  lea rcx, [s_jit1]
  call out_str
  mov rcx, [jblocks]
  call out_dec
  lea rcx, [s_jit2]
  call out_str
  mov rcx, [jnone]
  call out_dec
  lea rcx, [s_jit3]
  call out_str
  call ko_sum
  mov rcx, [posts]
  test rcx, rcx
  jz .nj
  call out_dec
  lea rcx, [s_post1]
  call out_str
  mov rcx, [posts]
  sub rcx, [postsi]
  call out_dec
  lea rcx, [s_post2]
  call out_str
  mov rcx, [jposts]
  call out_dec
  lea rcx, [s_post3]
  call out_str
.nj:
  call out_flush
  mov ecx, [nfail]
  call ExitProcess

;
; rt_trace(r4k_t *rcx, u64 pc rdx, u32 word r8d, u64 now r9) - -t, r4k_t.trace_fn: one line per
; instruction, "NOW PC WORD", ended by the GPRs, HI and LO it changed (" rN=VALUE", " hi=", " lo=")
; when the next instruction comes (rt_changes)
;
rt_trace:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov r12, rdx
  mov r13d, r8d
  mov rdi, r9
  call rt_changes
  mov rcx, rdi
  call out_dec
  mov cl, ' '
  call out_char
  mov rcx, r12
  call out_hex64
  mov cl, ' '
  call out_char
  mov r12, r13
  shl r12, 32
  mov esi, 8
.w:
  rol r12, 4
  mov ecx, r12d
  and ecx, 15
  add ecx, '0'
  cmp ecx, '9'
  jbe .p
  add ecx, 'a' - '9' - 1
.p:
  call out_char
  dec esi
  jnz .w
  mov dword [line_open], 1
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; rt_dump: (-cN) the test RAM, guest byte order, to build\r4kdump.bin
rt_dump:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rbx, [img]
  mov rsi, [ram]
  mov rdi, [rbx + IH_RAM]
  xor ecx, ecx                                    ; host words to guest byte order, in place
.sw:
  mov eax, [rsi + rcx]
  bswap eax
  mov [rsi + rcx], eax
  add rcx, 4
  cmp rcx, rdi
  jb .sw
  lea rcx, [s_dump]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov qword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileA
  mov rbx, rax
  mov rcx, rax
  mov rdx, rsi
  mov r8d, edi
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call WriteFile
  mov rcx, rbx
  call CloseHandle
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret

; rt_changes: the open line's changes and its end
rt_changes:
  push rbx
  push rsi
  push r12
  push r13
  sub rsp, 8
  lea rbx, [g_cpu]
  lea rsi, [snap]
  cmp dword [line_open], 0
  je .out
  mov r12d, 1
.r:
  cmp r12d, 32
  jb .gpr
  mov rax, [rbx + r4k_t.hi]
  lea r13, [s_hi]
  je .cmp
  mov rax, [rbx + r4k_t.lo]
  lea r13, [s_lo]
  jmp .cmp
.gpr:
  mov rax, [rbx + r4k_t.regs + r12*8]
  xor r13d, r13d
.cmp:
  cmp rax, [rsi + r12*8]
  je .n
  mov [rsi + r12*8], rax
  mov cl, ' '
  call out_char
  test r13, r13
  jz .num
  mov rcx, r13
  call out_str
  jmp .eq
.num:
  lea rcx, [s_r]
  call out_str
  mov ecx, r12d
  call out_dec
.eq:
  mov cl, '='
  call out_char
  mov rcx, [rsi + r12*8]
  call out_hex64
.n:
  inc r12d
  cmp r12d, 34
  jb .r
  lea rcx, [s_nl]
  call out_str
  mov dword [line_open], 0
.out:
  add rsp, 8
  pop r13
  pop r12
  pop rsi
  pop rbx
  ret

; next_arg: rsi = the parse position → rax = the next argument (NUL-terminated in place) or 0
next_arg:
.sk:
  mov al, [rsi]
  cmp al, ' '
  je .s1
  cmp al, 9
  jne .st
.s1:
  inc rsi
  jmp .sk
.st:
  test al, al
  jz .none
  cmp al, '"'
  jne .plain
  inc rsi
  mov rax, rsi
.q:
  mov dl, [rsi]
  test dl, dl
  jz .end
  inc rsi
  cmp dl, '"'
  jne .q
  mov byte [rsi - 1], 0
  ret
.plain:
  mov rax, rsi
.p:
  mov dl, [rsi]
  test dl, dl
  jz .end
  cmp dl, ' '
  je .cut
  cmp dl, 9
  je .cut
  inc rsi
  jmp .p
.cut:
  mov byte [rsi], 0
  inc rsi
.end:
  ret
.none:
  xor eax, eax
  ret

; setpath rcx = string → pathbuf; setpath2 rcx = dir, rdx = name → pathbuf = dir\name
setpath:
  lea rdi, [pathbuf]
.c:
  mov al, [rcx]
  mov [rdi], al
  inc rcx
  inc rdi
  test al, al
  jnz .c
  ret
setpath2:
  lea rdi, [pathbuf]
.c:
  mov al, [rcx]
  test al, al
  jz .sep
  mov [rdi], al
  inc rcx
  inc rdi
  jmp .c
.sep:
  mov byte [rdi], '\'
  inc rdi
.n:
  mov al, [rdx]
  mov [rdi], al
  inc rdx
  inc rdi
  test al, al
  jnz .n
  ret

section .data
s_pattern:  db "*.r4kt", 0
s_dump:     db "build\r4kdump.bin", 0
s_pass:     db "PASS ", 0
s_fail:     db "FAIL ", 0
s_bad:      db "BAD IMAGE ", 0
s_timeout:  db ": no halt, pc ", 0
s_paren:    db " (", 0
s_insns:    db " instructions", 0
s_native:   db ", native refills ", 0
s_close:    db ")", 13, 10, 0
s_nl:       db 13, 10, 0
s_sp2:      db "    ", 0
s_got:      db " got ", 0
s_want:     db " want ", 0
s_r:        db "r", 0
s_f:        db "f", 0
s_cp0:      db "cp0.", 0
s_hi:       db "hi", 0
s_lo:       db "lo", 0
s_fcr31:    db "fcr31", 0
s_halt:     db "halt", 0
s_instret:  db "instret", 0
s_mem:      db "mem ", 0
s_sum1:     db "r4ktest: ", 0
s_sum2:     db " passed, ", 0
s_sum3:     db " failed", 13, 10, 0
s_jit1:     db "JIT: ", 0
s_jit2:     db " blocks, ", 0
s_jit3:     db " pcs left to the interpreter", 13, 10, 0
s_post1:    db " words in the log, ", 0
s_post2:    db " of them posted by blocks (", 0
s_post3:    db " stores made for it)", 13, 10, 0
section .bss
lbl:        resb 64

%include "ko.inc"                                ; (ko_opt, ko_sum, ko_dump)
