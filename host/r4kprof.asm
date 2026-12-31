;
; r4kprof.asm - a sampling profiler for the CPUs' thread or threads (b2r -z FILE; every board, on the core
; that the R4000, the R10000 and the R3000's fast core have in common: r4k/)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Why.  uProf names code by module, and the page JIT's blocks (r4k/r4kjit.asm) live in anonymous
;  memory: on IRIX 6.2 under the JIT, uProf named 0.73 s of a 30 s window in which the emulator's
;  one thread was busy throughout (2026-11-15, perl's Configure in the guest).  Nearly all of the
;  time was in blocks, and uProf can't say which.
;
;  What.  A host thread wakes every PROF_PERIOD (a high-resolution waitable timer), suspends the
;  CPU's thread, reads its context and resumes it.  A sample is the host rip, r13 (the run loop's
;  pc: the instruction's in the interpreter, the block's first in a block), r15 (now) and the
;  operation id of the record at r12 when r12 points into the decoded pages or the CPU's scratch
;  record (else 0xff).  The JIT logs every block it makes (r4k_ctx_t.jit_log: r4kjit.asm kj_log),
;  with the sample count at the time, so a rip in its memory names the block - and the guest
;  instruction - that was running.  tools/r4kprof.py reads the file with the link map
;  (build/b2r.map) for everything outside the JIT.
;
;  With a host thread per CPU every CPU's thread that isn't parked is sampled at
;  each tick, one after the other (2026-12-19, prof_threads; until then -z asked for one thread).
;
;  A rip that is neither in the executable nor in the JIT's memory is in Windows, waiting or waking:
;  such a sample has, where r15 would be, the address in the executable that it goes back to (.caller,
;  2026-12-19), so that the report can say who waits.
;
;  The file (-z FILE, written at exit):
;      header (128 bytes): "R4KPROF2", the module base, samples, log bytes, the JIT memory's
;                         start and end, the period (100 ns units), a sample's size (48), the
;                         TSC at prof_start, the TSC's ticks a second (against
;                         QueryPerformanceCounter, from prof_start to prof_finish), 1 (samples in
;                         Windows have their caller for r15; until 2026-12-19: 0), the bytes of the
;                         JIT's memory at the file's end (2026-12-25), 4 x 0
;      samples:           48 bytes each: rip, r13, r15, op (bits 7:0; the CPU's number in 63:32), the
;                         TSC, the guest's EntryHi (dq)
;      the block log:     r4kjit.asm kj_log's records
;      the exits by op:   256 qwords (r4k_ctx_t.jit_exitop)
;      the JIT's memory from its start to its end, if FILE's name ends in ".jit" (2026-12-25; 240 MB):
;                         tools/r4kprof.py --code then shows the host code with its samples
;  Until 2026-11-30 (version 1, "R4KPROF1"): a 64-byte header, the same fields to the period and
;  then 0, and 32-byte samples, without the TSC and EntryHi.  The TSC came for SGIQuake's frame
;  hitches: the sampler's timer runs slow under load (58 s of nominal samples in a 130 s run,
;  2026-11-16), so a sample's index times the period isn't its time.  With the TSC a sample lines
;  up with the pipe's timeline (-L: gfx/pstat.asm's events carry the TSC too), and EntryHi's ASID
;  tells the guest's processes apart (the kernel's samples carry the process it runs for).
;
;  Cost: SuspendThread / GetThreadContext / ResumeThread take some microseconds of the CPU thread
;  each; at 4 kHz that is a few percent of its time (GUESS: measure against a run without -z).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global prof_start, prof_finish, prof_threads, g_prof_n

extern CreateThread, SuspendThread, ResumeThread, GetThreadContext, GetCurrentThread
extern GetCurrentProcess, DuplicateHandle, CreateWaitableTimerExW, SetWaitableTimer
extern WaitForSingleObject, CreateFileA, WriteFile, CloseHandle, GetModuleHandleA
extern QueryPerformanceCounter, QueryPerformanceFrequency, VirtualQuery
extern os_valloc                                  ; (sys/osutil.asm)

PROF_MAX       equ 8 << 20                        ; samples at most (PROF_REC each: 384 MiB reserved)
PROF_REC       equ 48                             ; a sample's bytes
PROF_HDR       equ 128                            ; the header's
PROF_LOG_BYTES equ 512 << 20                      ; the block log (reserved; touched as it grows)
PROF_PERIOD    equ 2500                           ; 250 us (100 ns units): 4 kHz
PROF_DEPTH     equ 256                            ; .caller: the stack's quadwords looked at, at most
CTX_FLAGS      equ 0x100003                       ; CONTEXT_AMD64 | CONTROL | INTEGER
CX_FLAGS       equ 0x30                           ; CONTEXT's fields (winnt.h, x64)
CX_RSP         equ 0x98
CX_R12         equ 0xd8
CX_R13         equ 0xe0
CX_R15         equ 0xf0
CX_RIP         equ 0xf8

section .bss
alignb 16
prof_cx:       resb 1232                          ; the sampled thread's CONTEXT (16-aligned)
alignb 8
g_prof_n:      resq 1                             ; samples taken (the JIT's log reads it)
prof_buf:      resq 1
prof_log:      resq 1                             ; the block log's start
prof_ctx:      resq 1                             ; r4k_ctx_t *
prof_path:     resq 1
prof_cpu:      resq 1                             ; the CPU thread's handle
prof_thr:      resq 1                             ; the sampler's
prof_timer:    resq 1
prof_base:     resq 1                             ; the module's base (for the link map),
prof_size:     resq 1                             ; its size,
prof_text:     resq 1                             ; its code
prof_textn:    resq 1
prof_stop:     resd 1
prof_nthr:     resd 1                             ; the CPUs' own threads (0: the one thread, prof_cpu)
prof_handles:  resq 1                             ; their handles, u64 by CPU
prof_parks:    resq 1                             ; their park words, u32 by CPU (0: running)
prof_in:       resd 1                             ; 1: the sampler is at them
               resd 1
prof_tsc0:     resq 1                             ; the TSC and QPC at prof_start
prof_qpc0:     resq 1
prof_qpc1:     resq 1                             ; (prof_finish's, and QPC's rate)
prof_qpf:      resq 1
prof_t:        resq 1                             ; the sample being taken: the TSC, EntryHi
prof_ehi:      resq 1
prof_hdr:      resq PROF_HDR / 8

section .text

;
; prof_start(rcx = the file's path, rdx = r4k_ctx_t *) - from the main thread (the CPU's), before
; it runs.  rax = 0 if anything failed (no profile).
;
prof_start:
  push rbx
  sub rsp, 64
  mov [prof_path], rcx
  mov [prof_ctx], rdx
  mov ecx, PROF_MAX * PROF_REC                    ; the samples
  call os_valloc
  test rax, rax
  jz .fail
  mov [prof_buf], rax
  mov ecx, PROF_LOG_BYTES                         ; the block log
  call os_valloc
  test rax, rax
  jz .fail
  mov [prof_log], rax
  mov rbx, [prof_ctx]
  mov [rbx + r4k_ctx_t.jit_log], rax
  add rax, PROF_LOG_BYTES - 65536                 ; (room for the largest record)
  mov [rbx + r4k_ctx_t.jit_log_end], rax
  lea rax, [g_prof_n]
  mov [rbx + r4k_ctx_t.jit_log_tick], rax
  xor ecx, ecx
  call GetModuleHandleA
  mov [prof_base], rax
  mov ecx, [rax + 60]                             ; (the PE header: winnt.h IMAGE_NT_HEADERS64)
  add rcx, rax
  mov edx, [rcx + 24 + 56]                        ; SizeOfImage,
  mov [prof_size], rdx
  mov edx, [rcx + 24 + 4]                         ; SizeOfCode, BaseOfCode
  mov [prof_textn], rdx
  mov edx, [rcx + 24 + 20]
  add rdx, rax
  mov [prof_text], rdx
  call GetCurrentProcess                          ; the CPU thread: a real handle to this one
  mov rbx, rax
  call GetCurrentThread
  mov rcx, rbx
  mov rdx, rax
  mov r8, rbx
  lea r9, [prof_cpu]
  mov dword [rsp + 32], 0                         ; access (ignored: the same)
  mov dword [rsp + 40], 0                         ; not inheritable
  mov dword [rsp + 48], 2                         ; DUPLICATE_SAME_ACCESS
  call DuplicateHandle
  test eax, eax
  jz .fail
  xor ecx, ecx                                    ; the timer
  xor edx, edx
  mov r8d, 2                                      ; CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
  mov r9d, 0x1f0003                               ; TIMER_ALL_ACCESS
  call CreateWaitableTimerExW
  test rax, rax
  jz .fail
  mov [prof_timer], rax
  rdtsc                                           ; the TSC and QPC now, for the TSC's rate
  shl rdx, 32
  or rax, rdx
  mov [prof_tsc0], rax
  lea rcx, [prof_qpc0]
  call QueryPerformanceCounter
  xor ecx, ecx                                    ; the sampler
  mov edx, 65536
  lea r8, [prof_thread]
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateThread
  test rax, rax
  jz .fail
  mov [prof_thr], rax
  mov eax, 1
  jmp .out
.fail:
  mov rbx, [prof_ctx]                             ; (no log either)
  and qword [rbx + r4k_ctx_t.jit_log], 0
  xor eax, eax
.out:
  BACK 64, rbx

;
; prof_thread - the sampler (its own thread)
;
prof_thread:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 64
.next:
  cmp dword [prof_stop], 0
  jne .end
  mov qword [rsp + 56], -PROF_PERIOD              ; relative, 100 ns units
  mov rcx, [prof_timer]
  lea rdx, [rsp + 56]
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov dword [rsp + 40], 0
  call SetWaitableTimer
  mov rcx, [prof_timer]
  mov edx, 100
  call WaitForSingleObject
  mov rax, [g_prof_n]
  cmp rax, PROF_MAX
  jae .next                                       ; (full: nothing more is kept)
  mov dword [prof_in], 1
  mfence                                          ; (then how many: prof_threads)
  mov r12d, [prof_nthr]
  test r12d, r12d
  jnz .threads
  mov rdi, [prof_cpu]
  mov rcx, [prof_ctx]
  mov rsi, [rcx + r4k_ctx_t.cpu]
  xor r13d, r13d
  call .sample
  jmp .sampled
.threads:
  xor r13d, r13d
.cpu:
  mov rax, [prof_parks]
  cmp dword [rax + r13*4], 0                      ; (a parked one sleeps: it isn't woken for this)
  jne .cpu_next
  mov rax, [prof_handles]
  mov rdi, [rax + r13*8]
  lea rax, [g_node]
  mov rsi, [rax + r13*8]
  mov rsi, [rsi + node_t.cpu]
  call .sample
.cpu_next:
  inc r13d
  cmp r13d, r12d
  jb .cpu
.sampled:
  and dword [prof_in], 0
  jmp .next
.end:
  xor eax, eax
  BACK 64, rbx, rsi, rdi, r12, r13

; .sample: one sample of the thread whose handle is rdi, running the CPU rsi (r4k_t *, may be 0),
; number r13d
.sample:
  push r14
  sub rsp, 32
  mov rcx, rdi
  call SuspendThread
  cmp eax, -1
  je .s_out
  mov dword [prof_cx + CX_FLAGS], CTX_FLAGS
  mov rcx, rdi
  lea rdx, [prof_cx]
  call GetThreadContext
  mov ebx, eax                                    ; (0: failed)
  rdtsc                                           ; the sample's time, and the guest's EntryHi
  shl rdx, 32                                     ; (its ASID: the process), while the CPU's
  or rax, rdx                                     ; thread is held
  mov [prof_t], rax
  xor eax, eax
  test rsi, rsi
  jz .ehi
  mov rax, [rsi + r4k_t.cp0 + R4K_C0_ENTRYHI*8]
.ehi:
  mov [prof_ehi], rax
  ; the op at r12, if r12 is in the decoded pages (the arena) or the CPU's scratch record
  mov r14d, 0xff
  mov rax, [prof_cx + CX_R12]
  mov rcx, [prof_ctx]
  cmp rax, [rcx + r4k_ctx_t.arena]
  jb .notarena
  mov rdx, [rcx + r4k_ctx_t.limit]
  add rdx, R4K_PG_BYTES
  cmp rax, rdx
  jae .notarena
  movzx r14d, byte [rax]
  jmp .op
.notarena:
  test rsi, rsi
  jz .op
  lea rdx, [rsi + r4k_t.scratch]
  cmp rax, rdx
  jb .op
  add rdx, 16
  cmp rax, rdx
  jae .op
  movzx r14d, byte [rax]
.op:
  mov rax, [prof_cx + CX_RIP]                     ; in Windows: from where?
  mov rcx, rax
  sub rcx, [prof_base]
  cmp rcx, [prof_size]
  jb .ours
  mov rdx, [prof_ctx]
  sub rax, [rdx + r4k_ctx_t.jit]
  mov rcx, [rdx + r4k_ctx_t.jit_cell0]
  add rcx, 65536                                  ; (as tools/r4kprof.py)
  sub rcx, [rdx + r4k_ctx_t.jit]
  cmp rax, rcx
  jb .ours
  call .caller
  mov [prof_cx + CX_R15], rax
.ours:
  mov rcx, rdi
  call ResumeThread
  test ebx, ebx
  jz .s_out
  mov rax, [g_prof_n]
  cmp rax, PROF_MAX                               ; (full: nothing more is kept)
  jae .s_out
  imul rax, rax, PROF_REC
  add rax, [prof_buf]
  mov rcx, [prof_cx + CX_RIP]
  mov [rax], rcx
  mov rcx, [prof_cx + CX_R13]
  mov [rax + 8], rcx
  mov rcx, [prof_cx + CX_R15]
  mov [rax + 16], rcx
  mov [rax + 24], r14d
  mov [rax + 28], r13d
  mov rcx, [prof_t]
  mov [rax + 32], rcx
  mov rcx, [prof_ehi]
  mov [rax + 40], rcx
  inc qword [g_prof_n]
.s_out:
  add rsp, 32
  pop r14
  ret

; .caller: the sampled thread is in Windows: rax = the first quadword on its stack that is an address in
; the executable's code, where it goes back to; 0: none.  (Not a walk by unwind data: one left over from
; an earlier call can be taken for it.)
.caller:
  sub rsp, 88                                     ; (MEMORY_BASIC_INFORMATION, 48 bytes, at 32)
  mov rcx, [prof_cx + CX_RSP]
  lea rdx, [rsp + 32]
  mov r8d, 48
  call VirtualQuery
  test rax, rax
  jz .c_none
  mov rcx, [rsp + 32]                             ; to the stack's end: BaseAddress + RegionSize
  add rcx, [rsp + 32 + 24]
  mov rdx, [prof_cx + CX_RSP]
  mov r8d, PROF_DEPTH
.c_look:
  cmp rdx, rcx
  jae .c_none
  mov rax, [rdx]
  mov r9, rax
  sub r9, [prof_text]
  cmp r9, [prof_textn]
  jb .c_out
  add rdx, 8
  dec r8d
  jnz .c_look
.c_none:
  xor eax, eax
.c_out:
  add rsp, 88
  ret

; prof_threads(u64 *handles rcx, u32 *parks rdx, u32 n r8d): each of the n CPUs has a thread of its own
; from here on (sys/ip19.asm ip19_mt_start): their handles, and a word each that is 0 while it runs.
; n = 0: they are about to end; the sampler isn't at any of them once this returns (until then it may
; be, so the lists stay).
prof_threads:
  test r8d, r8d
  jz .n
  mov [prof_handles], rcx
  mov [prof_parks], rdx
.n:
  mov [prof_nthr], r8d
  mfence
.wait:
  cmp dword [prof_in], 0
  je .ret
  pause
  jmp .wait
.ret:
  ret

;
; prof_finish() - at exit, from the main thread: stop the sampler and write the file.
;
prof_finish:
  push rbx
  push rsi
  sub rsp, 72                                     ; (two pushes: 72 keeps the calls aligned)
  cmp qword [prof_thr], 0
  je .out
  mov dword [prof_stop], 1
  mov rcx, [prof_thr]
  mov edx, 2000
  call WaitForSingleObject
  mov rcx, [prof_path]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov qword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  je .out
  mov rbx, rax
  mov rsi, [prof_ctx]
  mov rax, 0x32464f52504b3452                     ; "R4KPROF2"
  mov [prof_hdr], rax
  mov rax, [prof_base]
  mov [prof_hdr + 8], rax
  mov rax, [g_prof_n]
  mov [prof_hdr + 16], rax
  mov rax, [rsi + r4k_ctx_t.jit_log]
  test rax, rax
  jz .nolog
  sub rax, [prof_log]
.nolog:
  mov [prof_hdr + 24], rax
  mov rax, [rsi + r4k_ctx_t.jit]
  mov [prof_hdr + 32], rax
  mov rax, [rsi + r4k_ctx_t.jit_cell0]            ; (2026-11-16: the blocks and their cold part)
  mov [prof_hdr + 40], rax
  mov qword [prof_hdr + 48], PROF_PERIOD
  mov qword [prof_hdr + 56], PROF_REC
  mov rax, [prof_tsc0]
  mov [prof_hdr + 64], rax
  lea rcx, [prof_qpc1]                            ; the TSC's rate: its ticks since prof_start
  call QueryPerformanceCounter                    ; over QPC's, times QPC's rate
  lea rcx, [prof_qpf]
  call QueryPerformanceFrequency
  rdtsc
  shl rdx, 32
  or rax, rdx
  sub rax, [prof_tsc0]
  mov rcx, [prof_qpc1]
  sub rcx, [prof_qpc0]
  jz .norate
  mul qword [prof_qpf]
  div rcx
  mov [prof_hdr + 72], rax
.norate:
  mov qword [prof_hdr + 80], 1
  mov rax, [prof_path]                            ; ".jit": the code, too
.e:
  inc rax
  cmp byte [rax + 4], 0
  jne .e
  xor ecx, ecx
  cmp dword [rax], '.jit'
  jne .nocode
  mov rcx, [prof_hdr + 40]
  sub rcx, [prof_hdr + 32]
.nocode:
  mov [prof_hdr + 88], rcx
  lea rdx, [prof_hdr]
  mov r8d, PROF_HDR
  call .write
  mov rdx, [prof_buf]
  mov r8, [g_prof_n]
  imul r8, r8, PROF_REC
  call .write
  mov rdx, [prof_log]
  mov r8, [prof_hdr + 24]
  call .write
  lea rdx, [rsi + r4k_ctx_t.jit_exitop]
  mov r8d, 256 * 8
  call .write
  mov rdx, [prof_hdr + 32]
  mov r8, [prof_hdr + 88]
  call .write
  mov rcx, rbx
  call CloseHandle
.out:
  BACK 72, rbx, rsi
; .write: WriteFile(rbx, rdx, r8) in pieces of at most 1 GiB (rsp + 8 is the caller's frame)
.write:
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov r12, rdx
  mov r13, r8
.w:
  test r13, r13
  jz .wd
  mov r8, r13
  mov eax, 1 << 30
  cmp r8, rax
  jbe .w1
  mov r8, rax
.w1:
  mov rdi, r8
  mov rcx, rbx
  mov rdx, r12
  lea r9, [rsp + 40]
  mov qword [rsp + 32], 0
  call WriteFile
  test eax, eax
  jz .wd
  add r12, rdi
  sub r13, rdi
  jmp .w
.wd:
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  ret
