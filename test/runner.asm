;
; runner.asm - r3ktest.exe, the test runner for the R3000 model
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Usage:   r3ktest [-q] [-r N] [-g N] [-Q N] [-F [-J [-S]] [-R]] <image.r3kt | directory> ...
;
;      -q     quiet: only print failures and the summary
;      -r N   run every image N times (benchmarking); results are checked every time
;      -g N   RAM through the bus callbacks (the CPU's ram_size 0): N = 1 plain, 2 with write
;             grants (sys/testbus.asm) - both must change nothing
;      -Q N   run in slices of N cycles (r3k_run's `end` every N): every hand-over at `end`
;             gets exercised - the core is exact across slices, so nothing may change
;      -F     the fast core (r3k_fx_run, docs/fast-core.md) from reset: registers, memory, COP0,
;             FGRs and the halt are checked; cycles, instret and Status.CM are not (it doesn't
;             model them)
;      -J     with -F: the fast core's page JIT (r4k/r4kjit.asm), translating at a pc's first
;             fetch (hot 1)
;      -S     with -F -J (2026-12-25): soft block ends, as the emulator has them (r4k_ctx_t.jit_soft):
;             an interrupt may come some instructions later than the image expects
;      -R     with -F: the fast core refills kuseg TLB misses itself when the UTLB vector holds
;             IRIX 5.3's handler (fx_ctx_t.refill, r3kfast.asm fx_refill; the table sys/irixfix.asm
;             gives the emulator, copied below).  Anything else at the vector runs as before
;
;  A directory argument means every *.r3kt file in it.  The exit code is the number of failed
;  tests (0 = all passed).  The summary line reports the emulated cycles per second.
;
;  For every image (test/image.inc): build the test machine (RAM, PROM, caches, the testbus
;  callbacks), reset the CPU, invalidate the caches and the TLB, apply the initial state, run
;  until the halt register is written or max_cycles is reached, then compare the expectations.
;  The comparison works on a *snapshot* (snap_t) of the architectural state.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r3k.inc"
%include "image.inc"

default rel
bits 64

extern GetStdHandle, WriteFile, ExitProcess, GetCommandLineA
extern CreateFileA, ReadFile, CloseHandle, GetFileSizeEx
extern VirtualAlloc, VirtualFree
extern FindFirstFileA, FindNextFileA, FindClose, GetFileAttributesA
extern QueryPerformanceCounter, QueryPerformanceFrequency
extern cpu_start

extern r3k_run, r3k_reset, r3k_stop, r3k_set_pins
extern r3k_flush_caches, r3k_clear_tlb, r3k_poke_cop0
extern r3k_fx_run, r3k_fx_ctx, r3k_fx_init, r3k_fx_jit, r3k_fx_soft, r3k_fx_stats, r3k_fx_written
extern ko_all, ko_max, ko_maxi, ko_made, ko_many, ko_failed, ko_dbg, ko_chk, ko_old ; (-K: test/ko.inc)
extern AddVectoredExceptionHandler

FJ_TEST_BYTES equ (8 << 20) + R3K_JIT_OWN         ; -F -J: the page JIT's memory per test
extern testbus_read, testbus_write

global main

; ── the snapshot the CPU is reduced to ──────────────────────────────────────────────────────────────
struc snap_t
  .regs:      resd 32
  .hi:        resd 1
  .lo:        resd 1
  .cop0:      resd 16
  .fgr:       resd 32
  .fcr31:     resd 1
              resd 1
  .instret:   resq 1
  .now:       resq 1
  .halted:    resd 1
  .halt_code: resd 1
  .halt_cycle: resq 1
endstruc

; ── a loaded test: the image and the machine built for it ───────────────────────────────────────
struc test_t
  .img:       resq 1      ; image bytes
  .img_size:  resq 1
  .path:      resq 1      ; file name (for messages)
  .ram:       resq 1
  .prom:      resq 1
  .icache:    resq 1
  .dcache:    resq 1
  .bus:       resb 96     ; testbus_t (88 bytes)
  .snap:      resb snap_t_size
              alignb 8
endstruc

; testbus_t layout (sys/testbus.asm)
TB_RAM        equ 0
TB_PROM       equ 8
TB_STOP_FN    equ 16
TB_STOP_ARG0  equ 24
TB_STOP_ARG1  equ 32
TB_HALT_CYCLE equ 40
TB_RAM_SIZE   equ 48
TB_HALTED     equ 52
TB_HALT_CODE  equ 56
TB_GRANT      equ 60
TB_CPU        equ 64

MAX_FILES     equ 65536

section .bss
alignb 64
hout:         resq 1
outlen:       resq 1
outbuf:       resb 65536
cmdline:      resb 65536
namebuf:      resb 16 * 1024 * 1024     ; storage for the expanded file names
nameptr:      resq 1
files:        resq MAX_FILES
nfiles:       resq 1
opt_quiet:    resq 1
opt_bus:      resq 1      ; -g: 1 = RAM through the bus callbacks, 2 = and write grants
opt_repeat:   resq 1
opt_jit:      resq 1      ; -J: the page JIT on (with -F)
opt_slice:    resq 1      ; -Q N: run in slices of N cycles (0: one slice)
opt_fast:     resq 1      ; -F: the fast core (r3k_fx_run)
opt_refill:   resq 1      ; -R: its native UTLB refills (with -F)
opt_soft:     resq 1      ; -S: soft block ends (with -F -J)
fx_mem:       resq 1      ; its shared context, for the test running
jit_mem:      resq 1      ; the page JIT's memory, for the test running
jit_blocks:   resq 1      ; its blocks, summed over the tests
n_pass:       resq 1
n_fail:       resq 1
n_skip:       resq 1
total_cycles: resq 1
total_ticks:  resq 1
qpc_freq:     resq 1
t0:           resq 1
t1:           resq 1
finddata:     resb 512
pattern:      resb 1024
tests:        resb test_t_size

section .rdata
; -R: IRIX 5.3's UTLB refill vector, MP and uniprocessor forms (fx_refill_t, r3k.inc section 14),
; as sys/irixfix.asm's irix_refill, which the emulator uses: the same words, kept alike by hand.
align 64
irix_refill:
  dd 11, 8, 2, 0
  dd 0x10000002, 0x401a2000, 0x03600008, 0x401b7000, 0x8f5a0000, 0x00000000, 0x409a1000
  dd 0x00000000, 0x42000006, 0x03600008, 0x42000010, 0
  dd 9, 7, 2, 0
  dd 0x401a2000, 0x401b7000, 0x8f5a0000, 0x00000000, 0x409a1000, 0x00000000, 0x42000006
  dd 0x03600008, 0x42000010, 0, 0, 0
  dd 0
s_pass:       db "PASS ", 0
s_fail:       db "FAIL ", 0
s_cycles:     db "  cycles=", 0
s_instret:    db " instret=", 0
s_nl:         db 13, 10, 0
s_nohalt:     db "    did not halt within max_cycles, now=", 0
s_badimg:     db "    not a valid R3KT image", 0
s_noload:     db "    cannot read file", 0
s_reg:        db "    r", 0
s_got:        db ": got ", 0
s_exp:        db " expected ", 0
s_hi:         db "    hi", 0
s_lo:         db "    lo", 0
s_cyc:        db "    cycles", 0
s_ins:        db "    instret", 0
s_halt:       db "    halt code", 0
s_cop0:       db "    cop0[", 0
s_fgr:        db "    fgr[", 0
s_fcr31:      db "    fcr31", 0
s_rbr:        db "]", 0
s_mem:        db "    memory at pa ", 0
s_summary1:   db "passed ", 0
s_summary2:   db ", failed ", 0
s_summary3:   db ", emulated cycles ", 0
s_skipped:    db ", skipped ", 0
s_skip:       db "SKIP ", 0
s_skipwhy:    db "    expectations are for the other partial store build", 13, 10, 0
s_summary4:   db ", ", 0
s_summary5:   db " Mcycles/s", 13, 10, 0
s_jit1:       db "page JIT: blocks ", 0
s_usage:      db "usage: r3ktest [-q] [-r N] [-g N] [-Q N] [-F [-J] [-R]] <image.r3kt | dir> ...", 13, 10, 0
s_glob:       db "\*.r3kt", 0
s_sep:        db "\", 0

section .text

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  output (buffered)
; ════════════════════════════════════════════════════════════════════════════════════════════════

; out_flush()
out_flush:
  sub rsp, 56
  mov r8, [outlen]
  test r8, r8
  jz .done
  mov rcx, [hout]
  lea rdx, [outbuf]
  lea r9, [rsp + 40]
  mov qword [rsp + 32], 0
  call WriteFile
  mov qword [outlen], 0
.done:
  add rsp, 56
  ret

; out_char(cl)
out_char:
  mov rax, [outlen]
  lea rdx, [outbuf]
  mov [rdx + rax], cl
  inc rax
  mov [outlen], rax
  cmp rax, 65000
  jae out_flush
  ret

; out_str(rcx = zero terminated)
out_str:
  push rbx
  sub rsp, 32
  mov rbx, rcx
.loop:
  movzx ecx, byte [rbx]
  test ecx, ecx
  jz .done
  call out_char
  inc rbx
  jmp .loop
.done:
  add rsp, 32
  pop rbx
  ret

; out_hex32(ecx)
out_hex32:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov esi, 8
.loop:
  rol ebx, 4
  mov ecx, ebx
  and ecx, 15
  add ecx, '0'
  cmp ecx, '9'
  jbe .digit
  add ecx, 'a' - '9' - 1
.digit:
  call out_char
  dec esi
  jnz .loop
  add rsp, 40
  pop rsi
  pop rbx
  ret

; out_dec(rcx = u64)
out_dec:
  push rbx
  sub rsp, 64
  mov rax, rcx
  lea rbx, [rsp + 63]
  mov byte [rbx], 0
  mov ecx, 10
.loop:
  xor edx, edx
  div rcx
  add dl, '0'
  dec rbx
  mov [rbx], dl
  test rax, rax
  jnz .loop
  mov rcx, rbx
  call out_str
  add rsp, 64
  pop rbx
  ret

; out_mismatch(rcx = label, edx = got, r8d = expected): "<label>: got X expected Y\r\n"
out_mismatch:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, edx
  mov esi, r8d
  call out_str
  lea rcx, [s_got]
  call out_str
  mov ecx, ebx
  call out_hex32
  lea rcx, [s_exp]
  call out_str
  mov ecx, esi
  call out_hex32
  lea rcx, [s_nl]
  call out_str
  add rsp, 40
  pop rsi
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  memory and files
; ════════════════════════════════════════════════════════════════════════════════════════════════

; rax = alloc(rcx = bytes), zeroed
alloc:
  sub rsp, 40
  mov rdx, rcx
  xor ecx, ecx
  mov r8d, 0x3000                                 ; MEM_COMMIT | MEM_RESERVE
  mov r9d, 4                                      ; PAGE_READWRITE
  call VirtualAlloc
  add rsp, 40
  ret
; rax = alloc_x(rcx = bytes), zeroed and executable (the page JIT's memory)
alloc_x:
  sub rsp, 40
  mov rdx, rcx
  xor ecx, ecx
  mov r8d, 0x3000                                 ; MEM_COMMIT | MEM_RESERVE
  mov r9d, 0x40                                   ; PAGE_EXECUTE_READWRITE
  call VirtualAlloc
  add rsp, 40
  ret
; free(rcx)
free:
  sub rsp, 40
  test rcx, rcx
  jz .done
  xor edx, edx
  mov r8d, 0x8000                                 ; MEM_RELEASE
  call VirtualFree
.done:
  add rsp, 40
  ret

; rax = buffer (0 on failure), rdx = size  ←  load_file(rcx = path)
load_file:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  xor esi, esi                                    ; buffer
  mov edx, 0x80000000                             ; GENERIC_READ
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 3                         ; OPEN_EXISTING
  mov qword [rsp + 40], 0x80                      ; FILE_ATTRIBUTE_NORMAL
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .fail
  mov rbx, rax
  mov rcx, rbx
  lea rdx, [rsp + 56]
  call GetFileSizeEx
  mov rcx, [rsp + 56]
  mov rdi, rcx
  call alloc
  mov rsi, rax
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  lea r9, [rsp + 56]
  mov qword [rsp + 32], 0
  call ReadFile
  mov rcx, rbx
  call CloseHandle
  mov rax, rsi
  mov rdx, rdi
  jmp .done
.fail:
  xor eax, eax
  xor edx, edx
.done:
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  command line
; ════════════════════════════════════════════════════════════════════════════════════════════════

; add_file(rcx = zero terminated path): copy into namebuf and append to files[]
add_file:
  mov rax, [nameptr]
  mov rdx, [nfiles]
  cmp rdx, MAX_FILES
  jae .done
  lea r8, [files]
  mov [r8 + rdx*8], rax
  inc rdx
  mov [nfiles], rdx
.copy:
  mov dl, [rcx]
  mov [rax], dl
  inc rcx
  inc rax
  test dl, dl
  jnz .copy
  mov [nameptr], rax
.done:
  ret

; add_path(rcx = argument): a directory adds all its *.r3kt files, anything else adds itself
add_path:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  call GetFileAttributesA
  cmp eax, -1
  je .file
  test eax, 0x10                                  ; FILE_ATTRIBUTE_DIRECTORY
  jz .file
  ; pattern = arg + "\*.r3kt"
  lea rdi, [pattern]
  mov rsi, rbx
.cp1:
  lodsb
  test al, al
  jz .cp1_done
  stosb
  jmp .cp1
.cp1_done:
  mov rsi, rdi                                    ; where the file name goes (after "dir\")
  lea rcx, [s_glob]
.cp2:
  mov al, [rcx]
  mov [rdi], al
  inc rcx
  inc rdi
  test al, al
  jnz .cp2
  inc rsi                                         ; keep the '\'
  lea rcx, [pattern]
  lea rdx, [finddata]
  call FindFirstFileA
  cmp rax, -1
  je .done
  mov rdi, rax                                    ; find handle
.found:
  ; pattern = "dir\" + cFileName
  lea rcx, [finddata + 44]
  mov rdx, rsi
.cp3:
  mov al, [rcx]
  mov [rdx], al
  inc rcx
  inc rdx
  test al, al
  jnz .cp3
  lea rcx, [pattern]
  call add_file
  mov rcx, rdi
  lea rdx, [finddata]
  call FindNextFileA
  test eax, eax
  jnz .found
  mov rcx, rdi
  call FindClose
  jmp .done
.file:
  mov rcx, rbx
  call add_file
.done:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; parse_args(): options and files from GetCommandLineA
parse_args:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  call GetCommandLineA
  mov rsi, rax
  lea rdi, [cmdline]
.copy:
  lodsb
  stosb
  test al, al
  jnz .copy
  lea rsi, [cmdline]
  xor ebx, ebx                                    ; argument index
.next:
  ; skip blanks
  mov al, [rsi]
  cmp al, ' '
  je .blank
  cmp al, 9
  je .blank
  test al, al
  jz .end
  ; token
  mov rdi, rsi
  cmp al, '"'
  jne .plain
  inc rsi
  mov rdi, rsi
.quoted:
  mov al, [rsi]
  test al, al
  jz .tok_end
  cmp al, '"'
  je .tok_end_q
  inc rsi
  jmp .quoted
.tok_end_q:
  mov byte [rsi], 0
  inc rsi
  jmp .token
.plain:
  mov al, [rsi]
  test al, al
  jz .token
  cmp al, ' '
  je .tok_end
  cmp al, 9
  je .tok_end
  inc rsi
  jmp .plain
.tok_end:
  test al, al
  jz .token
  mov byte [rsi], 0
  inc rsi
.token:                                           ; rdi = token
  inc ebx
  cmp ebx, 1
  je .next                                        ; argv[0]
  cmp byte [rdi], '-'
  jne .path
  mov al, [rdi + 1]
  cmp al, 'q'
  je .opt_q
  cmp al, 'r'
  je .opt_r
  cmp al, 'g'
  je .opt_g
  cmp al, 'J'
  je .opt_j
  cmp al, 'Q'
  je .opt_qs
  cmp al, 'F'
  je .opt_f
  cmp al, 'R'
  je .opt_refill
  cmp al, 'S'
  je .opt_s
  cmp al, 'K'
  je .opt_k
  cmp al, 'L'
  je .opt_k
  cmp al, 'W'
  je .opt_k
  jmp .next
.opt_k:
  mov rax, rdi
  call ko_opt
  jmp .next
.opt_f:
  mov qword [opt_fast], 1
  jmp .next
.opt_refill:
  mov qword [opt_refill], 1
  jmp .next
.opt_s:
  mov qword [opt_soft], 1
  mov dword [ko_old], 1                           ; (the images' handlers skip what takes an exception)
  jmp .next
.opt_qs:
  call .number
  mov [opt_slice], rax
  jmp .next
.opt_j:
  mov qword [opt_jit], 1
  jmp .next
.opt_g:
  call .number
  mov [opt_bus], rax
  jmp .next
.opt_q:
  mov qword [opt_quiet], 1
  jmp .next
.opt_r:
  call .number
  mov [opt_repeat], rax
  jmp .next
.path:
  mov rcx, rdi
  push rsi
  sub rsp, 8
  call add_path
  add rsp, 8
  pop rsi
  jmp .next
.blank:
  inc rsi
  jmp .next
.end:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret
; .number: the next token as a decimal number (rax)
.number:
.nb:
  mov al, [rsi]
  cmp al, ' '
  jne .nd
  inc rsi
  jmp .nb
.nd:
  xor eax, eax
.ndig:
  movzx ecx, byte [rsi]
  sub ecx, '0'
  cmp ecx, 9
  ja .ndone
  imul rax, rax, 10
  add rax, rcx
  inc rsi
  jmp .ndig
.ndone:
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  building the test machine
; ════════════════════════════════════════════════════════════════════════════════════════════════

; eax = 1 if ok, 0 if it failed (already reported), 2 if skipped ← prepare_test(rcx = test_t *,
;   rdx = path)
;   loads the image, validates it, allocates RAM/PROM/caches, loads the segments, sets up the
;   testbus (stop function left for run_test to fill in)
prepare_test:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov [rbx + test_t.path], rdx
  mov rcx, rdx
  call load_file
  mov [rbx + test_t.img], rax
  mov [rbx + test_t.img_size], rdx
  test rax, rax
  jz .noload
  mov r12, rax                                    ; r12 = image
  cmp rdx, IMG_HDR_SIZE
  jb .bad
  cmp dword [r12], IMG_MAGIC
  jne .bad
  cmp dword [r12 + 4], IMG_VERSION
  jne .bad
  ; Partial store behaviour is chosen when the core is assembled (r3k.inc R3K_PSTORE): an
  ; image whose expectations depend on it runs only on the matching build.
  mov eax, [r12 + IMG_FLAGS]
  and eax, IMG_FLAG_PSTORE
  shr eax, IMG_FLAG_PSTORE_SHIFT
  jz .pstore_ok
  cmp eax, R3K_PSTORE
  jne .skip
.pstore_ok:
  mov ecx, [r12 + IMG_RAM_SIZE]
  call alloc
  mov [rbx + test_t.ram], rax
  mov ecx, TEST_PROM_SIZE
  call alloc
  mov [rbx + test_t.prom], rax
  mov ecx, [r12 + IMG_ICACHE_SIZE]
  shl ecx, 2                                      ; 16 byte entries per 4 bytes of data
  call alloc
  mov [rbx + test_t.icache], rax
  mov ecx, [r12 + IMG_DCACHE_SIZE]
  add ecx, ecx                                    ; 8 byte entries per 4 bytes of data
  call alloc
  mov [rbx + test_t.dcache], rax
  ; segments
  mov r13d, [r12 + IMG_NSEG]
  mov esi, [r12 + IMG_SEG_OFF]
  add rsi, r12                                    ; segment table
.seg:
  test r13d, r13d
  jz .segs_done
  mov eax, [rsi]                                  ; paddr
  mov ecx, [rsi + 4]                              ; size
  mov edx, [rsi + 8]                              ; file offset
  cmp eax, TEST_PROM_PA
  jae .prom
  lea r8d, [rax + rcx]
  cmp r8d, [r12 + IMG_RAM_SIZE]
  ja .bad
  mov rdi, [rbx + test_t.ram]
  add rdi, rax
  jmp .copy
.prom:
  sub eax, TEST_PROM_PA
  lea r8d, [rax + rcx]
  cmp r8d, TEST_PROM_SIZE
  ja .bad
  mov rdi, [rbx + test_t.prom]
  add rdi, rax
.copy:
  push rsi
  lea rsi, [r12 + rdx]
  rep movsb
  pop rsi
  add rsi, 12
  dec r13d
  jmp .seg
.segs_done:
  ; the bus
  mov rax, [rbx + test_t.ram]
  mov [rbx + test_t.bus + TB_RAM], rax
  mov rax, [rbx + test_t.prom]
  mov [rbx + test_t.bus + TB_PROM], rax
  mov eax, [r12 + IMG_RAM_SIZE]
  mov [rbx + test_t.bus + TB_RAM_SIZE], eax
  mov dword [rbx + test_t.bus + TB_HALTED], 0
  mov eax, 1
  jmp .done
.noload:
  mov rcx, [rbx + test_t.path]
  call out_str
  lea rcx, [s_nl]
  call out_str
  lea rcx, [s_noload]
  call out_str
  lea rcx, [s_nl]
  call out_str
  xor eax, eax
  jmp .done
.bad:
  lea rcx, [s_fail]
  call out_str
  mov rcx, [rbx + test_t.path]
  call out_str
  lea rcx, [s_nl]
  call out_str
  lea rcx, [s_badimg]
  call out_str
  lea rcx, [s_nl]
  call out_str
  xor eax, eax
  jmp .done
.skip:                                            ; eax = 2: not for this build
  inc qword [n_skip]
  cmp qword [opt_quiet], 0
  jne .skip_quiet
  lea rcx, [s_skip]
  call out_str
  mov rcx, [rbx + test_t.path]
  call out_str
  lea rcx, [s_nl]
  call out_str
  lea rcx, [s_skipwhy]
  call out_str
.skip_quiet:
  mov eax, 2
.done:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; release_test(rcx = test_t *)
release_test:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rcx, [rbx + test_t.img]
  call free
  mov rcx, [rbx + test_t.ram]
  call free
  mov rcx, [rbx + test_t.prom]
  call free
  mov rcx, [rbx + test_t.icache]
  call free
  mov rcx, [rbx + test_t.dcache]
  call free
  xor eax, eax
  mov [rbx + test_t.img], rax
  mov [rbx + test_t.ram], rax
  mov [rbx + test_t.prom], rax
  mov [rbx + test_t.icache], rax
  mov [rbx + test_t.dcache], rax
  add rsp, 32
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  checking
; ════════════════════════════════════════════════════════════════════════════════════════════════

; check_test(rcx = test_t *): compare the snapshot with the expectations, print, count
check_test:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, rcx
  mov r12, [rbx + test_t.img]
  lea r13, [rbx + test_t.snap]
  xor r14d, r14d                                  ; failures in this test
  ; Mismatch lines are produced into the output buffer after the PASS/FAIL line, so first
  ; decide pass/fail silently, then print.  Two passes over the same checks: edi = 0 in the
  ; first, 1 in the second (printing) pass; r14d counts the mismatches.
  xor edi, edi                                    ; pass number
.pass:
  xor r14d, r14d
  ; halted?
  cmp dword [r13 + snap_t.halted], 0
  jne .halted
  inc r14d
  test edi, edi
  jz .halted
  lea rcx, [s_nohalt]
  call out_str
  mov rcx, [r13 + snap_t.now]
  call out_dec
  lea rcx, [s_nl]
  call out_str
.halted:
  mov eax, [r12 + IMG_EXP_FLAGS]
  test eax, IMG_EXP_HALT_F
  jz .c_regs
  mov edx, [r13 + snap_t.halt_code]
  mov r8d, [r12 + IMG_EXP_HALT]
  cmp edx, r8d
  je .c_regs
  inc r14d
  test edi, edi
  jz .c_regs
  lea rcx, [s_halt]
  call out_mismatch
.c_regs:
  test dword [r12 + IMG_EXP_FLAGS], IMG_EXP_REGS_F
  jz .c_hilo
  mov esi, 1
.reg:
  bt dword [r12 + IMG_EXP_REG_MASK], esi
  jnc .reg_next
  mov edx, [r13 + snap_t.regs + rsi*4]
  mov r8d, [r12 + IMG_EXP_REGS + rsi*4]
  cmp edx, r8d
  je .reg_next
  inc r14d
  test edi, edi
  jz .reg_next
  push rdx
  push r8
  lea rcx, [s_reg]
  call out_str
  mov ecx, esi
  call out_dec
  pop r8
  pop rdx
  push rdx
  push r8
  lea rcx, [s_nl + 2]                             ; empty label: the "r<n>" is already out
  call out_mismatch
  pop r8
  pop rdx
.reg_next:
  inc esi
  cmp esi, 32
  jb .reg
.c_hilo:
  test dword [r12 + IMG_EXP_FLAGS], IMG_EXP_HILO_F
  jz .c_cycles
  mov edx, [r13 + snap_t.hi]
  mov r8d, [r12 + IMG_EXP_HI]
  cmp edx, r8d
  je .c_lo
  inc r14d
  test edi, edi
  jz .c_lo
  lea rcx, [s_hi]
  call out_mismatch
.c_lo:
  mov edx, [r13 + snap_t.lo]
  mov r8d, [r12 + IMG_EXP_LO]
  cmp edx, r8d
  je .c_cycles
  inc r14d
  test edi, edi
  jz .c_cycles
  lea rcx, [s_lo]
  call out_mismatch
.c_cycles:
  cmp qword [opt_fast], 0
  jne .c_cop0                                     ; -F: no cycles, no instret (not modelled)
  test dword [r12 + IMG_EXP_FLAGS], IMG_EXP_CYCLES_F
  jz .c_instret
  mov edx, [r13 + snap_t.halt_cycle]
  mov r8d, [r12 + IMG_EXP_CYCLES]
  cmp edx, r8d
  je .c_instret
  inc r14d
  test edi, edi
  jz .c_instret
  lea rcx, [s_cyc]
  call out_mismatch
.c_instret:
  test dword [r12 + IMG_EXP_FLAGS], IMG_EXP_INSTRET_F
  jz .c_cop0
  mov edx, [r13 + snap_t.instret]
  mov r8d, [r12 + IMG_EXP_INSTRET]
  cmp edx, r8d
  je .c_cop0
  inc r14d
  test edi, edi
  jz .c_cop0
  lea rcx, [s_ins]
  call out_mismatch
.c_cop0:
  test dword [r12 + IMG_EXP_FLAGS], IMG_EXP_COP0_F
  jz .c_mem
  xor esi, esi
.cop0:
  bt dword [r12 + IMG_EXP_COP0_MASK], esi
  jnc .cop0_next
  mov edx, [r13 + snap_t.cop0 + rsi*4]
  mov r8d, [r12 + IMG_EXP_COP0 + rsi*4]
  cmp esi, R3K_C0_STATUS                          ; -F: Status.CM (bit 19) isn't modelled (it is
  jne .cop0_cmp                                   ; only set by isolated loads), so it isn't
  cmp qword [opt_fast], 0                         ; compared (docs/fast-core.md)
  je .cop0_cmp
  mov eax, edx
  xor eax, r8d
  test eax, ~0x00080000
  jz .cop0_next
.cop0_cmp:
  cmp edx, r8d
  je .cop0_next
  inc r14d
  test edi, edi
  jz .cop0_next
  push rdx
  push r8
  lea rcx, [s_cop0]
  call out_str
  mov ecx, esi
  call out_dec
  lea rcx, [s_rbr]
  call out_str
  pop r8
  pop rdx
  push rdx
  push r8
  lea rcx, [s_nl + 2]
  call out_mismatch
  pop r8
  pop rdx
.cop0_next:
  inc esi
  cmp esi, 16
  jb .cop0
.c_fgr:
  test dword [r12 + IMG_EXP_FLAGS], IMG_EXP_FGR_F
  jz .c_fcr31
  xor esi, esi
.fgr:
  bt dword [r12 + IMG_EXP_FGR_MASK], esi
  jnc .fgr_next
  mov edx, [r13 + snap_t.fgr + rsi*4]
  mov r8d, [r12 + IMG_EXP_FGR + rsi*4]
  cmp edx, r8d
  je .fgr_next
  inc r14d
  test edi, edi
  jz .fgr_next
  push rdx
  push r8
  lea rcx, [s_fgr]
  call out_str
  mov ecx, esi
  call out_dec
  lea rcx, [s_rbr]
  call out_str
  pop r8
  pop rdx
  push rdx
  push r8
  lea rcx, [s_nl + 2]
  call out_mismatch
  pop r8
  pop rdx
.fgr_next:
  inc esi
  cmp esi, 32
  jb .fgr
.c_fcr31:
  test dword [r12 + IMG_EXP_FLAGS], IMG_EXP_FCR31_F
  jz .c_mem
  mov edx, [r13 + snap_t.fcr31]
  mov r8d, [r12 + IMG_EXP_FCR31]
  cmp qword [opt_jit], 0                          ; -J: the page JIT writes no Cause and may leave
  je .fcr31                                       ; Flags.I set by an attempt (r4kjit.asm, COP1;
                                                  ; runner4.asm does the same)
  and edx, ~0x0003f004
  and r8d, ~0x0003f004
.fcr31:
  cmp edx, r8d
  je .c_mem
  inc r14d
  test edi, edi
  jz .c_mem
  lea rcx, [s_fcr31]
  call out_mismatch
.c_mem:
  mov esi, [r12 + IMG_NMEM]
  mov eax, [r12 + IMG_MEM_OFF]
  lea r9, [r12 + rax]                             ; memory check table
.mem:
  test esi, esi
  jz .checked
  mov eax, [r9]                                   ; paddr
  mov ecx, [r9 + 4]                               ; size
  mov edx, [r9 + 8]                               ; file offset
  mov r10, [rbx + test_t.ram]
  add r10, rax
  lea r11, [r12 + rdx]
  shr ecx, 2
.word:
  test ecx, ecx
  jz .mem_next
  mov edx, [r10]
  mov r8d, [r11]
  cmp edx, r8d
  jne .mem_bad
  add r10, 4
  add r11, 4
  dec ecx
  jmp .word
.mem_bad:
  inc r14d
  test edi, edi
  jz .mem_next
  push r9
  push rsi
  push rdx
  push r8
  lea rcx, [s_mem]
  call out_str
  mov rcx, r10
  sub rcx, [rbx + test_t.ram]
  call out_hex32
  pop r8
  pop rdx
  push rdx
  push r8
  lea rcx, [s_nl + 2]
  call out_mismatch
  pop r8
  pop rdx
  pop rsi
  pop r9
.mem_next:
  add r9, 12
  dec esi
  jmp .mem
.checked:
  test edi, edi
  jnz .finish
  ; first pass done: print the verdict line, then (if failed) run the printing pass
  test r14d, r14d
  jnz .failed
  inc qword [n_pass]
  cmp qword [opt_quiet], 0
  jne .out
  lea rcx, [s_pass]
  call out_str
  jmp .name
.failed:
  inc qword [n_fail]
  lea rcx, [s_fail]
  call out_str
.name:
  lea rcx, [r12 + IMG_NAME]
  call out_str
  lea rcx, [s_cycles]
  call out_str
  mov rcx, [r13 + snap_t.halt_cycle]
  call out_dec
  lea rcx, [s_instret]
  call out_str
  mov rcx, [r13 + snap_t.instret]
  call out_dec
  lea rcx, [s_nl]
  call out_str
  test r14d, r14d
  jz .out
  mov edi, 1
  jmp .pass
.finish:
.out:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  one CPU: configuration, initial state, snapshot
; ════════════════════════════════════════════════════════════════════════════════════════════════

; setup_cpu(rcx = test_t *, rdx = r3k_t *): configure the CPU for the test machine, reset it,
; invalidate caches and TLB, apply the image's initial state.  The testbus stop function is the
; caller's business.
setup_cpu:
  push rbx
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov r12, [rbx + test_t.img]
  mov r13, rdx                                    ; the CPU
  mov rax, [rbx + test_t.icache]
  mov [r13 + r3k_t.icache], rax
  mov eax, [r12 + IMG_ICACHE_SIZE]
  sub eax, 1
  and eax, ~3
  mov [r13 + r3k_t.icache_mask], eax
  mov rax, [rbx + test_t.dcache]
  mov [r13 + r3k_t.dcache], rax
  mov eax, [r12 + IMG_DCACHE_SIZE]
  sub eax, 1
  and eax, ~3
  mov [r13 + r3k_t.dcache_mask], eax
  mov rax, [rbx + test_t.ram]
  mov [r13 + r3k_t.ram], rax
  mov eax, [r12 + IMG_RAM_SIZE]
  mov [r13 + r3k_t.ram_size], eax
  mov eax, [r12 + IMG_IREFILL]
  mov [r13 + r3k_t.irefill], eax
  mov eax, [r12 + IMG_DREFILL]
  mov [r13 + r3k_t.drefill], eax
  mov eax, [r12 + IMG_RD_LAT]
  mov [r13 + r3k_t.rd_lat], eax
  mov eax, [r12 + IMG_RD_WORD]
  mov [r13 + r3k_t.rd_word], eax
  mov eax, [r12 + IMG_WR_LAT]
  mov [r13 + r3k_t.wr_lat], eax
  mov eax, [r12 + IMG_MULT_CYCLES]
  mov [r13 + r3k_t.mult_cycles], eax
  mov eax, [r12 + IMG_DIV_CYCLES]
  mov [r13 + r3k_t.div_cycles], eax
  mov eax, [r12 + IMG_PRID]
  mov [r13 + r3k_t.prid], eax
  mov eax, [r12 + IMG_FLAGS]
  and eax, IMG_FLAG_ISTREAM
  mov [r13 + r3k_t.istream], eax
  mov eax, [r12 + IMG_FCR0]
  mov [r13 + r3k_t.fcr0], eax
  mov eax, [r12 + IMG_FPINT]
  mov [r13 + r3k_t.fpint], eax
  lea rax, [rbx + test_t.bus]
  mov [r13 + r3k_t.bus_ctx], rax
  lea rax, [testbus_read]
  mov [r13 + r3k_t.bus_read], rax
  lea rax, [testbus_write]
  mov [r13 + r3k_t.bus_write], rax
  mov [rbx + test_t.bus + TB_CPU], r13
  mov dword [rbx + test_t.bus + TB_GRANT], 0
  cmp qword [opt_bus], 0
  je .bus_set
  mov dword [r13 + r3k_t.ram_size], 0             ; -g: RAM is on the bus
  cmp qword [opt_bus], 2
  jne .bus_set
  mov dword [rbx + test_t.bus + TB_GRANT], 1
.bus_set:
  ; reset and initial state
  mov rcx, r13
  call r3k_reset
  mov rcx, r13
  call r3k_flush_caches
  mov rcx, r13
  call r3k_clear_tlb
  mov eax, [r12 + IMG_INIT_PC]
  mov [r13 + r3k_t.fetch_pc], eax
  mov rcx, r13
  mov edx, R3K_C0_STATUS
  mov r8d, [r12 + IMG_INIT_STATUS]
  call r3k_poke_cop0
  mov ecx, 1
.init_reg:
  mov eax, [r12 + IMG_INIT_REGS + rcx*4]
  mov [r13 + r3k_t.regs + rcx*4], eax
  inc ecx
  cmp ecx, 32
  jb .init_reg
  mov eax, [r12 + IMG_INIT_HI]
  mov [r13 + r3k_t.hi], eax
  mov eax, [r12 + IMG_INIT_LO]
  mov [r13 + r3k_t.lo], eax
  xor ecx, ecx
.init_fgr:
  mov eax, [r12 + IMG_INIT_FGR + rcx*4]
  mov [r13 + r3k_t.fgr + rcx*4], eax
  inc ecx
  cmp ecx, 32
  jb .init_fgr
  mov eax, [r12 + IMG_INIT_FCR31]
  and eax, R3K_FCR31_WMASK & ~R3K_FCR31_CAUSE
  mov [r13 + r3k_t.fcr31], eax
  mov rcx, r13
  mov edx, [r12 + IMG_INIT_PINS]
  mov r8d, edx
  and edx, 63
  shr r8d, 8
  and r8d, 15
  call r3k_set_pins
  add rsp, 32
  pop r13
  pop r12
  pop rbx
  ret

; snapshot(rcx = test_t *, rdx = r3k_t *): the architectural state the checks look at
snapshot:
  push rsi
  push rdi
  mov r8, rcx
  mov r9, rdx
  lea rdi, [r8 + test_t.snap]
  lea rsi, [r9 + r3k_t.regs]
  mov ecx, 32
  rep movsd
  mov eax, [r9 + r3k_t.hi]
  mov [r8 + test_t.snap + snap_t.hi], eax
  mov eax, [r9 + r3k_t.lo]
  mov [r8 + test_t.snap + snap_t.lo], eax
  lea rdi, [r8 + test_t.snap + snap_t.cop0]
  lea rsi, [r9 + r3k_t.cop0]
  mov ecx, 16
  rep movsd
  lea rdi, [r8 + test_t.snap + snap_t.fgr]
  lea rsi, [r9 + r3k_t.fgr]
  mov ecx, 32
  rep movsd
  mov eax, [r9 + r3k_t.fcr31]
  mov [r8 + test_t.snap + snap_t.fcr31], eax
  mov rax, [r9 + r3k_t.stat_instret]
  mov [r8 + test_t.snap + snap_t.instret], rax
  mov rax, [r9 + r3k_t.now]
  mov [r8 + test_t.snap + snap_t.now], rax
  add [total_cycles], rax
  mov eax, [r8 + test_t.bus + TB_HALTED]
  mov [r8 + test_t.snap + snap_t.halted], eax
  mov eax, [r8 + test_t.bus + TB_HALT_CODE]
  mov [r8 + test_t.snap + snap_t.halt_code], eax
  mov rax, [r8 + test_t.bus + TB_HALT_CYCLE]
  mov [r8 + test_t.snap + snap_t.halt_cycle], rax
  pop rdi
  pop rsi
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  running a test
; ════════════════════════════════════════════════════════════════════════════════════════════════

; run_test(rcx = test_t *)
run_test:
  push rbx
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov r12, [rbx + test_t.img]
  mov ecx, r3k_t_size
  call alloc
  mov r13, rax                                    ; the CPU
  mov rcx, rbx
  mov rdx, r13
  call setup_cpu
  cmp qword [opt_fast], 0
  je .no_fast
  mov eax, [r12 + IMG_RAM_SIZE]                   ; -F: the fast core's context, 9 bytes per RAM
  shr eax, 12                                     ; page and the least it takes
  imul eax, eax, 9
  lea ecx, [rax + R3K_FX_MIN_BYTES + 4096]
  mov [rsp + 24], rcx                             ; (alloc uses none of our space)
  call alloc
  mov [fx_mem], rax
  mov rcx, rax
  mov rdx, [rsp + 24]
  mov r8d, [r12 + IMG_RAM_SIZE]
  and r8d, ~4095
  call r3k_fx_ctx
  cmp qword [opt_refill], 0                       ; -R: IRIX's refill handler
  je .no_refill
  mov rax, [fx_mem]
  lea rcx, [irix_refill]
  mov [rax + fx_ctx_t.refill], rcx
.no_refill:
  cmp qword [opt_jit], 0
  je .fx_attach
  mov ecx, FJ_TEST_BYTES                          ; -F -J: the page JIT's memory
  sub rsp, 16
  call alloc_x
  add rsp, 16
  mov [jit_mem], rax
  mov rcx, [fx_mem]
  mov rdx, rax
  mov r8d, FJ_TEST_BYTES
  mov r9d, 1                                      ; hot = 1: translate at the first fetch
  call r3k_fx_jit
  mov rcx, [fx_mem]
  mov rdx, [opt_soft]
  call r3k_fx_soft
.fx_attach:
  mov rcx, r13
  mov rdx, [fx_mem]
  call r3k_fx_init
.no_fast:
  lea rax, [r3k_stop]
  mov [rbx + test_t.bus + TB_STOP_FN], rax
  mov [rbx + test_t.bus + TB_STOP_ARG0], r13
  lea rcx, [t0]
  call QueryPerformanceCounter
.run:
  cmp dword [rbx + test_t.bus + TB_HALTED], 0
  jne .ran
  mov edx, [r12 + IMG_MAX_CYCLES]
  sub rdx, [r13 + r3k_t.now]
  jbe .ran
  mov rax, [opt_slice]                            ; -Q: at most a slice
  test rax, rax
  jz .whole
  cmp rdx, rax
  cmova rdx, rax
.whole:
  mov rax, [ko_w]                                 ; (-W)
  test rax, rax
  jz .long
  cmp rdx, rax
  cmova rdx, rax
.long:
  mov rcx, r13
  cmp qword [opt_fast], 0
  jne .fast
  call r3k_run
  jmp .run
.fast:
  call r3k_fx_run
  cmp qword [ko_w], 0
  je .run
  mov r9, [fx_mem]                                ; -W: a page of code is "written"; rbp, a device's then,
  mov rcx, [r9 + fx_ctx_t.code]                   ; is no address
  mov rdx, [r9 + fx_ctx_t.npages]
  call ko_page
  jc .run
  mov rcx, r9
  mov rdx, rax
  mov r8d, 4096
  push rbp
  mov ebp, 8
  call r3k_fx_written
  pop rbp
  jmp .run
.ran:
  lea rcx, [t1]
  call QueryPerformanceCounter
  mov rax, [t1]
  sub rax, [t0]
  add [total_ticks], rax
  mov rcx, rbx
  mov rdx, r13
  call snapshot
  mov rcx, [fx_mem]                               ; (-F -J: the page JIT's blocks)
  test rcx, rcx
  jz .no_fx
  call r3k_fx_stats
  mov rax, [fx_mem]
  mov rax, [rax + fx_ctx_t.jit_nblock]
  add [jit_blocks], rax
.no_fx:
  mov rcx, [jit_mem]
  call free
  mov qword [jit_mem], 0
  mov rcx, [fx_mem]
  call free
  mov qword [fx_mem], 0
  mov rcx, r13
  call free
  add rsp, 32
  pop r13
  pop r12
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  main
; ════════════════════════════════════════════════════════════════════════════════════════════════
main:
  sub rsp, 40
  call cpu_start                                  ; the host's CPU (sys/hostcpu.asm)
  mov ecx, -11
  call GetStdHandle
  mov [hout], rax
  lea rcx, [qpc_freq]
  call QueryPerformanceFrequency
  lea rax, [namebuf]
  mov [nameptr], rax
  mov qword [opt_repeat], 1
  call parse_args
  cmp qword [nfiles], 0
  je .usage
  mov rax, [opt_jit]                              ; -J and -R need -F (the page JIT and the
  or rax, [opt_refill]                            ; refills are the fast core's)
  jz .opts_ok
  cmp qword [opt_fast], 0
  je .usage
.opts_ok:
  mov r15, [opt_repeat]
.repeat:
  xor r14d, r14d                                  ; file index
.file:
  cmp r14, [nfiles]
  jae .files_done
  lea rbx, [tests]
  mov rcx, rbx
  lea rdx, [files]
  mov rdx, [rdx + r14*8]
  call prepare_test
  test eax, eax
  jz .prep_failed
  cmp eax, 2
  je .release                                     ; skipped
  mov rcx, rbx
  call run_test
  mov rcx, rbx
  call check_test
  jmp .release
.prep_failed:
  inc qword [n_fail]
.release:
  mov rcx, rbx
  call release_test
  call out_flush
  inc r14
  jmp .file
.files_done:
  dec r15
  jnz .repeat
  ; summary
  lea rcx, [s_summary1]
  call out_str
  mov rcx, [n_pass]
  call out_dec
  lea rcx, [s_summary2]
  call out_str
  mov rcx, [n_fail]
  call out_dec
  cmp qword [n_skip], 0
  je .no_skip
  lea rcx, [s_skipped]
  call out_str
  mov rcx, [n_skip]
  call out_dec
.no_skip:
  lea rcx, [s_summary3]
  call out_str
  mov rcx, [total_cycles]
  call out_dec
  lea rcx, [s_summary4]
  call out_str
  ; Mcycles/s = cycles * freq / ticks / 1e6
  mov rcx, [total_ticks]
  test rcx, rcx
  jz .no_rate
  mov rax, [total_cycles]
  cvtsi2sd xmm0, rax
  cvtsi2sd xmm1, qword [qpc_freq]
  mulsd xmm0, xmm1
  cvtsi2sd xmm1, rcx
  divsd xmm0, xmm1
  mov rax, 1000000
  cvtsi2sd xmm1, rax
  divsd xmm0, xmm1
  cvttsd2si rcx, xmm0
  call out_dec
.no_rate:
  lea rcx, [s_summary5]
  call out_str
  cmp qword [opt_jit], 0
  je .no_jit_stats
  lea rcx, [s_jit1]
  call out_str
  mov rcx, [jit_blocks]
  call out_dec
  lea rcx, [s_nl]
  call out_str
  cmp dword [ko_all], 0
  je .no_jit_stats
  call ko_sum
  cmp dword [kodump], 0
  je .no_jit_stats
  call ko_dump
.no_jit_stats:
  call out_flush
  mov rcx, [n_fail]
  call ExitProcess
.usage:
  lea rcx, [s_usage]
  call out_str
  call out_flush
  mov ecx, 1000
  call ExitProcess

%include "ko.inc"                                ; (ko_opt, ko_sum, ko_dump)
