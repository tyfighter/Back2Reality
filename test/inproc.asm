;
; inproc.asm - a test program (getest, gfxview, r3ktest) as a function of another process
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A regression runs these programs hundreds of times.  As processes each one is made and ended
;  through the kernel, and each gfxview makes a Vulkan device of its own (2026-12-10, Ty: one
;  process and one graphics context for the whole run).  So build.ps1 links each program's objects
;  a second time, with this one, into a DLL (build\inproc\NAME.dll); tools/re/inproc.py loads it
;  into the regression's own process and calls inproc_run for each run.
;
;  The program itself isn't changed and doesn't know.  What it gets from its process it asks Windows
;  for, and the linker takes those calls from here, since an object's names come before a library's:
;
;    ExitProcess                  the run ends, not the process
;    GetCommandLineA, GetEnvironmentVariableA, GetStdHandle
;                                 the run's own command line, variables and three files (job_t)
;    GetModuleHandleA             the DLL, where a program means its exe
;    AddVectoredExceptionHandler  the program's handler sees its own threads' faults only
;    VirtualAlloc, CreateFileA, CreateThread and the rest that make something
;                                 done by Windows and noted (recs), so that what a run leaves for
;                                 its process's end to close is closed when the run ends
;    WriteFile                    a file named "mem:ADDRESS" is a buffer of the caller's (mem_t)
;    vkQueueSubmit                (gfxview's, -dVIEWER) under the caller's lock: the viewers at once
;                                 share one device's queue
;
;  The rest of what a process has at its start is its variables as the file has them, which is the
;  caller's: it loads the DLL anew for each run, or (gfxview's, whose Vulkan device stays) writes
;  them back.  Runs at once are copies of the DLL, each loaded from a file of its own.
;
;  The run has a thread of its own, so ending is that thread's end wherever it is called from.  A
;  fault in one of the run's threads ends the run (job_t.how), after the program's own handler has
;  said where it was (getest's crash_report): one failed check, not the end of the regression.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

default rel
bits 64

extern main                                       ; the program: getest.asm, gfxview.asm, runner.asm
extern __ImageBase                                ; the DLL's base (link.exe's)

; what stands in for Windows' (above), and what is Windows'
global ExitProcess, GetCommandLineA, GetEnvironmentVariableA, GetStdHandle, GetModuleHandleA
global AddVectoredExceptionHandler, VirtualAlloc, VirtualFree, CreateFileA, CreateFileMappingA
global MapViewOfFile, UnmapViewOfFile, CreateEventA, CreateWaitableTimerExW, CreateThread
global CloseHandle, WriteFile
extern GetModuleHandleW, GetProcAddress, GetCurrentThreadId, ExitThread, TerminateThread
extern SetEvent, WaitForSingleObject, RemoveVectoredExceptionHandler

global inproc_run

; One run, as the caller (tools/re/inproc.py Job) describes it
struc job_t
  .cmd:   resq 1                                  ; the command line; the program writes in it
  .env:   resq 1                                  ; "NAME=VALUE" strings, an empty one last (0: none)
  .in:    resq 1                                  ; GetStdHandle's three
  .out:   resq 1
  .err:   resq 1
  .lock:  resq 1                                  ; an SRWLOCK for vkQueueSubmit (0: none needed)
  .ms:    resd 1                                  ; how long it may take (-1: any time)
  .code:  resd 1                                  ; filled in: its exit code
  .how:   resd 1                                  ; filled in: HOW_...
endstruc
HOW_ENDED equ 0                                   ; it ended by itself
HOW_FAULT equ 1                                   ; a thread of its faulted: .code the exception's
HOW_LATE  equ 2                                   ; it ran past .ms and was stopped

; A "mem:ADDRESS" file (ADDRESS: 16 hex digits): the caller's region, reserved for .cap bytes and
; committed as it is written, MEM_STEP at a time, so that a buffer as large as any dump costs the
; dumps it holds (2026-12-14: tools/re/inproc.py's frames, 128 MiB each, committed in full, took 27
; GiB of the machine's commit at a regression's peak; the commit left was near none for most of a
; run, and getest's pipe writes failed then, 0xC000009A)
struc mem_t
  .cap:   resq 1                                  ; the bytes it can hold
  .len:   resq 1                                  ; the bytes it does
  .done:  resq 1                                  ; the bytes from mem_t's start committed (pages)
          resq 1                                  ; (the data 32-byte aligned)
  .data:
endstruc
MEM_STEP  equ 1 << 20
MEM_BIT   equ 62                                  ; its handle: the address with this bit set

; What the run has made and not closed
struc rec_t
  .value: resq 1                                  ; a handle or an address
  .kind:  resd 1                                  ; K_... (0: a free entry)
  .id:    resd 1                                  ; a thread's id
endstruc
K_HANDLE  equ 1
K_THREAD  equ 2
K_VIEW    equ 3                                   ; a file's view
K_REGION  equ 4                                   ; memory
REC_MAX   equ 1024

EXC_BREAK equ 0x80000003                          ; a breakpoint: the validation layer's BREAK
STACK     equ 1 << 20                             ; the run's thread's, as the linker gives an exe's

; The Windows functions called through these wrappers, found by name when a run starts: calling
; them by their own names would be calling the wrappers
%macro REALS 1-*
%rep %0
  %defstr _name %1
section .rdata
n_%1: db _name, 0
section .bss
alignb 8
r_%1: resq 1
  %rotate 1
%endrep
section .rdata
align 8
real_tab:
%rep %0
  dq n_%1, r_%1
  %rotate 1
%endrep
  dq 0
%endmacro

REALS AddVectoredExceptionHandler, VirtualAlloc, VirtualFree, CreateFileA, CreateFileMappingA, \
      MapViewOfFile, UnmapViewOfFile, CreateEventA, CreateWaitableTimerExW, CreateThread, \
      CloseHandle, WriteFile
align 2
s_kernel32: dw __utf16__("kernel32.dll"), 0
%ifdef VIEWER
s_vulkan:   dw __utf16__("vulkan-1.dll"), 0
n_submit:   db "vkQueueSubmit", 0
%endif

section .bss
alignb 8
job:      resq 1                                  ; this run's job_t
ended:    resq 1                                  ; event: the run is over
own_veh:  resq 1                                  ; the program's exception handler
recs:     resb REC_MAX * rec_t_size
rec_lock: resd 1                                  ; 1 while a thread writes recs
over:     resd 1                                  ; 1 once something has ended the run
ender:    resd 1                                  ; the thread that did
faulted:  resd 1                                  ; its fault's code
%ifdef VIEWER
r_submit: resq 1
%endif

section .text

; ── the run ──────────────────────────────────────────────────────────────────────────────────────

; u32 inproc_run(job_t *rcx) -> eax = its .how: the program run to its end
inproc_run:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rbx, rcx
  mov [job], rcx
  mov dword [rbx + job_t.code], -1
  mov dword [rbx + job_t.how], HOW_ENDED
  lea rcx, [s_kernel32]                           ; the real functions
  call GetModuleHandleW
  mov rdi, rax
  lea rsi, [real_tab]
.find:
  mov rdx, [rsi]
  test rdx, rdx
  jz .found
  mov rcx, rdi
  call GetProcAddress
  mov rdx, [rsi + 8]
  mov [rdx], rax
  add rsi, 16
  jmp .find
.found:
%ifdef VIEWER
  lea rcx, [s_vulkan]
  call GetModuleHandleW
  mov rcx, rax
  lea rdx, [n_submit]
  call GetProcAddress
  mov [r_submit], rax
%endif
  xor ecx, ecx
  mov edx, 1                                      ; (it stays set)
  xor r8d, r8d
  xor r9d, r9d
  call [r_CreateEventA]
  mov [ended], rax
  mov ecx, 1                                      ; (before any other handler)
  lea rdx, [veh]
  call [r_AddVectoredExceptionHandler]
  mov rsi, rax
  xor ecx, ecx
  mov edx, STACK
  lea r8, [run_thread]
  xor r9d, r9d
  mov dword [rsp + 32], 0x10000                   ; STACK_SIZE_PARAM_IS_A_RESERVATION
  mov qword [rsp + 40], 0
  call CreateThread
  test rax, rax
  jz .over                                        ; (.code -1)
  mov rcx, [ended]
  mov edx, [rbx + job_t.ms]
  call WaitForSingleObject
  test eax, eax
  jz .over
  mov dword [rbx + job_t.how], HOW_LATE
.over:
  call stop_threads
  mov rcx, rsi
  call RemoveVectoredExceptionHandler
  call close_all
  mov rcx, [ended]
  call [r_CloseHandle]
  mov eax, [rbx + job_t.how]
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret

; the run's thread
run_thread:
  sub rsp, 40
  call main
  mov ecx, eax                                    ; (a program that returns instead)
  call ExitProcess

; ExitProcess(ecx = code): the run is over, and this thread with it.  A run ends once: what a
; second thread calls it with is not the run's.  (No frame of its own to return to: crash_end and
; run_thread come here with any stack that is aligned for a call.)
ExitProcess:
  sub rsp, 40
  mov eax, 1
  xchg [over], eax
  test eax, eax
  jnz .end
  mov rax, [job]
  mov [rax + job_t.code], ecx
  call GetCurrentThreadId
  mov [ender], eax
  mov rcx, [ended]
  call SetEvent
.end:
  xor ecx, ecx
  call ExitThread

; stop_threads(): the run's threads ended: the one that ended the run by itself (it is on its way
; out, and killed in the middle of that it could leave the loader's lock held), the others, which
; a process's end would have killed where they are, killed
stop_threads:
  push rbx
  push rsi
  sub rsp, 40
  lea rbx, [recs]
  mov esi, REC_MAX
.each:
  cmp dword [rbx + rec_t.kind], K_THREAD
  jne .next
  mov eax, [rbx + rec_t.id]
  cmp eax, [ender]
  jne .kill
  mov rcx, [rbx + rec_t.value]
  mov edx, 5000
  call WaitForSingleObject
  test eax, eax
  jz .next
.kill:
  mov rcx, [rbx + rec_t.value]
  mov edx, 1
  call TerminateThread
  mov rcx, [rbx + rec_t.value]
  mov edx, 5000
  call WaitForSingleObject
.next:
  add rbx, rec_t_size
  dec esi
  jnz .each
  add rsp, 40
  pop rsi
  pop rbx
  ret

; close_all(): what the run made and left closed, unmapped and freed
close_all:
  push rbx
  push rsi
  sub rsp, 40
  lea rbx, [recs]
  mov esi, REC_MAX
.each:
  mov eax, [rbx + rec_t.kind]
  mov rcx, [rbx + rec_t.value]
  test eax, eax
  jz .next
  cmp eax, K_VIEW
  je .view
  ja .region
  call [r_CloseHandle]
  jmp .next
.view:
  call [r_UnmapViewOfFile]
  jmp .next
.region:
  xor edx, edx
  mov r8d, 0x8000                                 ; MEM_RELEASE
  call [r_VirtualFree]
.next:
  add rbx, rec_t_size
  dec esi
  jnz .each
  add rsp, 40
  pop rsi
  pop rbx
  ret

; veh(rcx = EXCEPTION_POINTERS *) -> eax = -1 (go on, at crash_end) or 0 (not ours): the first
; handler of every exception in the process.  Ours are the run's threads', and of those what ends
; a process: the faults below.  (Not every error: a C++ exception, 0xE06D7363, is the driver's or
; the validation layer's own business.)
veh:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov rax, [rbx]
  mov edx, [rax]                                  ; the exception's code
  cmp edx, EXC_BREAK
  je .fault
  lea r8, [faults]
.code:
  mov eax, [r8]
  test eax, eax
  jz .pass
  add r8, 4
  cmp eax, edx
  jne .code
.fault:
  call GetCurrentThreadId
  lea rdx, [recs]
  mov ecx, REC_MAX
.thread:
  cmp dword [rdx + rec_t.kind], K_THREAD
  jne .next
  cmp [rdx + rec_t.id], eax
  je .ours
.next:
  add rdx, rec_t_size
  dec ecx
  jnz .thread
.pass:
  xor eax, eax
  jmp .out
.ours:
  mov rax, [own_veh]                              ; the program's own handler (getest's report)
  test rax, rax
  jz .told
  mov rcx, rbx
  call rax
.told:
  mov rax, [rbx]
  mov eax, [rax]
  mov [faulted], eax
  mov rax, [job]
  mov dword [rax + job_t.how], HOW_FAULT
  mov rdx, [rbx + 8]                              ; its CONTEXT: Rip
  lea rax, [crash_end]
  mov [rdx + 0xf8], rax
  mov eax, -1                                     ; EXCEPTION_CONTINUE_EXECUTION
.out:
  add rsp, 32
  pop rbx
  ret
section .rdata
align 4
faults:                                           ; what ends a process:
  dd 0xC0000005, 0xC0000006                       ; an access violation, a page that can't be read
  dd 0xC000001D, 0xC0000096                       ; an illegal, a privileged instruction
  dd 0xC0000094, 0xC0000095, 0xC00000FD           ; a division, its overflow, the stack's end
  dd 0
section .text

; crash_end: where a thread that faulted goes on
crash_end:
  and rsp, -16
  sub rsp, 32
  cld
  mov ecx, [faulted]
  call ExitProcess

; ── what a program asks of its process ───────────────────────────────────────────────────────────

GetCommandLineA:
  mov rax, [job]
  mov rax, [rax + job_t.cmd]
  ret

; GetStdHandle(ecx): -10 input, -11 output, -12 error
GetStdHandle:
  mov rax, [job]
  mov edx, -10
  sub edx, ecx
  cmp edx, 2
  ja .none
  mov rax, [rax + job_t.in + rdx*8]
  ret
.none:
  xor eax, eax
  ret

; GetModuleHandleA(rcx): a program's own (0), all these ask for
GetModuleHandleA:
  lea rax, [__ImageBase]
  ret

AddVectoredExceptionHandler:
  mov [own_veh], rdx
  mov rax, rdx
  ret

; GetEnvironmentVariableA(rcx = name, rdx = buffer, r8d = its size) -> eax = the value's length,
; the size it needs when the buffer is too small, 0 when it isn't set
GetEnvironmentVariableA:
  push rbx
  push rsi
  push rdi
  mov r10, rcx
  mov rdi, rdx
  mov rax, [job]
  mov rsi, [rax + job_t.env]
  test rsi, rsi
  jz .none
.each:
  cmp byte [rsi], 0
  je .none
  xor eax, eax
.name:
  mov dl, [r10 + rax]
  test dl, dl
  jz .name_end
  cmp dl, [rsi + rax]
  jne .next
  inc rax
  jmp .name
.name_end:
  cmp byte [rsi + rax], '='
  jne .next
  lea rsi, [rsi + rax + 1]
  xor eax, eax
.len:
  cmp byte [rsi + rax], 0
  je .value
  inc eax
  jmp .len
.value:
  cmp eax, r8d
  jae .small
  lea ecx, [rax + 1]
  rep movsb
  jmp .out
.small:
  inc eax
  jmp .out
.next:
  inc rsi
  cmp byte [rsi - 1], 0
  jne .next
  jmp .each
.none:
  xor eax, eax
.out:
  pop rdi
  pop rsi
  pop rbx
  ret

; ── what it makes, noted ─────────────────────────────────────────────────────────────────────────

; rec_add(rax = a handle or an address, edx = its kind, r9d = a thread's id): noted.  Keeps rax
rec_add:
  mov ecx, 1
  xchg [rec_lock], ecx
  test ecx, ecx
  jz .in
  pause
  jmp rec_add
.in:
  lea r8, [recs]
  mov ecx, REC_MAX
.find:
  cmp dword [r8 + rec_t.kind], 0
  je .put
  add r8, rec_t_size
  dec ecx
  jnz .find
  jmp .out                                        ; (no room: it lasts as long as the process)
.put:
  mov [r8 + rec_t.value], rax
  mov [r8 + rec_t.id], r9d
  mov [r8 + rec_t.kind], edx
.out:
  mov dword [rec_lock], 0
  ret

; rec_del(rcx = a handle or an address): no longer the run's to close.  Keeps rcx, rdx, r8, r9
rec_del:
  mov eax, 1
  xchg [rec_lock], eax
  test eax, eax
  jz .in
  pause
  jmp rec_del
.in:
  lea r10, [recs]
  mov eax, REC_MAX
.find:
  cmp dword [r10 + rec_t.kind], 0
  je .next
  cmp [r10 + rec_t.value], rcx
  je .del
.next:
  add r10, rec_t_size
  dec eax
  jnz .find
  jmp .out
.del:
  mov dword [r10 + rec_t.kind], 0
.out:
  mov dword [rec_lock], 0
  ret

; MAKES name, n, kind: the Windows function called with the same arguments, n of them on the
; stack, and what it made noted (0 and -1: it failed)
%macro MAKES 3
%1:
  sub rsp, 72
%assign _i 0
%rep %2
  mov rax, [rsp + 72 + 40 + _i*8]
  mov [rsp + 32 + _i*8], rax
%assign _i _i+1
%endrep
  call [r_%1]
  lea rcx, [rax - 1]
  cmp rcx, -3
  ja %%out
  mov edx, %3
  call rec_add
%%out:
  add rsp, 72
  ret
%endmacro

MAKES CreateFileMappingA, 2, K_HANDLE
MAKES CreateEventA, 0, K_HANDLE
MAKES CreateWaitableTimerExW, 0, K_HANDLE
MAKES MapViewOfFile, 1, K_VIEW

; VirtualAlloc(rcx = address, rdx = bytes, r8d = type, r9d = protection): a region reserved is
; noted; pages committed in one already are part of it
VirtualAlloc:
  sub rsp, 40
  mov [rsp + 32], r8d
  call [r_VirtualAlloc]
  test rax, rax
  jz .out
  test dword [rsp + 32], 0x2000                   ; MEM_RESERVE
  jz .out
  mov edx, K_REGION
  call rec_add
.out:
  add rsp, 40
  ret

; VirtualFree(rcx = address, rdx = bytes, r8d = type)
VirtualFree:
  test r8d, 0x8000                                ; MEM_RELEASE
  jz .go
  call rec_del
.go:
  jmp [r_VirtualFree]

UnmapViewOfFile:
  call rec_del
  jmp [r_UnmapViewOfFile]

; CreateThread(rcx, rdx, r8, r9, flags, &id): the id noted too (veh, stop_threads)
CreateThread:
  sub rsp, 72
  mov eax, [rsp + 72 + 40]
  mov [rsp + 32], eax
  lea rax, [rsp + 56]
  mov [rsp + 40], rax
  call [r_CreateThread]
  test rax, rax
  jz .out
  mov r9d, [rsp + 56]
  mov rdx, [rsp + 72 + 48]
  test rdx, rdx
  jz .note
  mov [rdx], r9d
.note:
  mov edx, K_THREAD
  call rec_add
.out:
  add rsp, 72
  ret

; CloseHandle(rcx): but the run's three files are the caller's, and a "mem:" file has nothing to
; close
CloseHandle:
  mov rax, [job]
  cmp rcx, [rax + job_t.in]
  je .yes
  cmp rcx, [rax + job_t.out]
  je .yes
  cmp rcx, [rax + job_t.err]
  je .yes
  bt rcx, MEM_BIT
  jc .yes
  call rec_del
  jmp [r_CloseHandle]
.yes:
  mov eax, 1
  ret

; ── files in memory ──────────────────────────────────────────────────────────────────────────────

; CreateFileA(rcx = path, ...): "mem:ADDRESS" opens the caller's buffer there (mem_t), empty
CreateFileA:
  cmp dword [rcx], 'mem:'
  jne .file
  xor eax, eax
  mov edx, 4
.digit:
  movzx r8d, byte [rcx + rdx]
  or r8d, 0x20                                    ; (a letter's lower case; a digit has it set)
  sub r8d, '0'
  cmp r8d, 10
  jb .put
  sub r8d, 'a' - '0' - 10
.put:
  shl rax, 4
  or rax, r8
  inc edx
  cmp edx, 20
  jb .digit
  mov qword [rax + mem_t.len], 0
  bts rax, MEM_BIT
  ret
.file:
%define r_make_file r_CreateFileA
MAKES make_file, 3, K_HANDLE

; WriteFile(rcx = handle, rdx = from, r8d = bytes, r9 = &written, overlapped)
WriteFile:
  cmp rcx, -1
  je .file
  btr rcx, MEM_BIT
  jc .mem
.file:
  jmp [r_WriteFile]
.mem:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx                                    ; rbx: the mem_t
  mov rsi, rdx
  mov edi, r8d                                    ; rdi: the bytes
  mov r12, r9
  mov rax, [rbx + mem_t.len]
  add rax, rdi
  cmp rax, [rbx + mem_t.cap]
  ja .full
  add rax, mem_t_size                             ; the write's end from mem_t's start: committed?
  cmp rax, [rbx + mem_t.done]
  jbe .copy
  add rax, MEM_STEP - 1                           ; no: the pages through it and on to a MEM_STEP,
  and rax, -MEM_STEP                              ; as far as the region goes
  mov rdx, [rbx + mem_t.cap]
  add rdx, mem_t_size + 4095
  and rdx, -4096
  cmp rax, rdx
  cmova rax, rdx
  mov [rsp + 32], rax
  mov rcx, [rbx + mem_t.done]
  mov rdx, rax
  sub rdx, rcx
  add rcx, rbx
  mov r8d, 0x1000                                 ; MEM_COMMIT
  mov r9d, 4                                      ; PAGE_READWRITE
  call [r_VirtualAlloc]
  test rax, rax
  jz .full                                        ; (no commit: the write fails, as a full one's)
  mov rax, [rsp + 32]
  mov [rbx + mem_t.done], rax
.copy:
  mov ecx, edi
  mov rax, [rbx + mem_t.len]
  lea rdx, [rax + rcx]
  mov [rbx + mem_t.len], rdx
  mov [r12], ecx
  lea rdi, [rbx + mem_t.data + rax]
  rep movsb
  mov eax, 1
  jmp .out
.full:
  mov dword [r12], 0
  xor eax, eax
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ── Vulkan's queue ───────────────────────────────────────────────────────────────────────────────

%ifdef VIEWER
global vkQueueSubmit
extern AcquireSRWLockExclusive, ReleaseSRWLockExclusive
; vkQueueSubmit(rcx = queue, edx = count, r8 = submits, r9 = fence) -> eax = result: a queue takes
; one thread's call at a time (VkQueue is externally synchronized)
vkQueueSubmit:
  push rbx
  sub rsp, 64
  mov [rsp + 32], rcx
  mov [rsp + 40], rdx
  mov [rsp + 48], r8
  mov [rsp + 56], r9
  mov rbx, [job]
  mov rbx, [rbx + job_t.lock]
  test rbx, rbx
  jz .go
  mov rcx, rbx
  call AcquireSRWLockExclusive
.go:
  mov rcx, [rsp + 32]
  mov edx, [rsp + 40]
  mov r8, [rsp + 48]
  mov r9, [rsp + 56]
  call [r_submit]
  test rbx, rbx
  jz .out
  mov [rsp + 32], eax
  mov rcx, rbx
  call ReleaseSRWLockExclusive
  mov eax, [rsp + 32]
.out:
  add rsp, 64
  pop rbx
  ret
%endif
