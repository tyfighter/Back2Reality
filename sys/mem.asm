;
; mem.asm - the emulator's memory: one range of address space, all of it given out here
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  All the memory the emulator has of its own is in one range of addresses, and no other module asks
;  Windows for any (Ty's idea, 2026-12-08; docs/system.md 3.10).  The range is MEM_SPAN bytes at
;  MEM_BASE: addresses, which cost no memory until
;  something is made in them.  It has three parts, each at a fixed place:
;
;    MEM_BASE      the guest's RAM, 16 GiB at most: a host address less the base is the guest's
;                  physical address
;    MEM_REGIONS   on: what lasts a run (mem_get, mem.inc MEM_GET): a block for each CPU and each
;                  RealityEngine pipe, the decoded pages, the translators' code, the modules' arrays
;    MEM_BLOCKS    on: what comes and goes (mem_take, mem_give; sys/osutil.asm os_valloc and
;                  os_reserve): a file read, a capture, a copy's lists
;
;  The program is right in front of it: b2r.exe is linked for the 16 MiB before MEM_BASE
;  (build.ps1), and what variables a module has besides its arrays (mem.inc) are in the program's
;  own data.  So everything that changes in a run is at the same address every run: the bases are
;  fixed, and a program asks for its regions in the same order.  (With the base taken, the range is
;  anywhere: several runs of a test program at once in one process, test/inproc.asm.)
;
;  Outside it are only Windows' own things: the disk and CD images and the page shared with the
;  interface, which are views of files and of shared memory; what the clipboard and a drag take
;  over; the threads' stacks; Vulkan's and the drivers' memory.
;
;  A region starts at a multiple of 2 MiB, with at least 64 KiB of nothing before it: what runs
;  past a region's end faults, as past an allocation of its own.  Regions aren't given back.
;  A block starts at a multiple of 64 KiB, in the first place that is large enough, and has as much
;  of nothing behind it.  Given back, its memory is Windows' again and its addresses are free.
;  g_mem_tab lists the regions and g_blk_tab the blocks (tools/livestate.py mem).
;
;  2 MiB pages.  A region made with MEM_LARGE has them if this process may: Windows has such pages,
;  and the user holds "Lock pages in memory" (mem_start).  They are locked in RAM and made all at
;  once, so they are for what is used all over at random: an R4000's 128 MiB of guest RAM is 32,768
;  pages of 4 KiB, eight times what the host's second-level TLB holds, and 64 of 2 MiB.
;
;  Windows doesn't make 2 MiB pages inside a reservation: VirtualAlloc with MEM_COMMIT and
;  MEM_LARGE_PAGES there succeeds and gives 4 KiB ones (seen 2026-12-10, Windows 11 26300).  So the
;  range is held in one of two ways:
;    - an emulator's is a placeholder (VirtualAlloc2, Windows 10 1803 on): a region is split off it
;      (VirtualFree with MEM_PRESERVE_PLACEHOLDER) and replaced by memory of either kind; the
;      blocks' part is replaced at the start by a plain reservation, in which pages are committed;
;    - a test program's is a plain reservation as a whole.  test/inproc.asm, which frees what a run
;      leaves, sees that one call.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global mem_start, g_mem_base, g_mem_end, g_mem_n, g_mem_tab, g_blk_n, g_blk_tab

extern VirtualAlloc, VirtualFree, GetLargePageMinimum, GetCurrentProcess, GetLastError
extern LoadLibraryA, GetProcAddress, ExitProcess, AcquireSRWLockExclusive, ReleaseSRWLockExclusive
extern log_str, log_dec, log_nl, log_flush        ; (sys/log.asm)

global mem_get, mem_take, mem_give, mem_commit, mem_arrays

MEM_BASE     equ 1 << 44                          ; 16 TiB: nothing of Windows' is near
MEM_SPAN     equ 64 << 30
MEM_ALIGN    equ 2 << 20                          ; a region's start: a multiple of this ...
MEM_GAP      equ 64 << 10                         ; ... at least this far past the last one's end
MEM_REGIONS  equ (16 << 30) + MEM_ALIGN           ; the regions' part, from the base (the Onyx's RAM
                                                  ; is 16 GiB at most)
MEM_BLOCKS   equ 32 << 30                         ; the blocks'
MEM_MAX      equ 120                              ; regions

struc region_t                                    ; a region (g_mem_tab)
  .at:     resq 1                                 ; its address
  .bytes:  resq 1                                 ; its size: what was asked for, in whole 64 KiB
  .name:   resq 1                                 ; its name, a string
  .flags:  resd 1                                 ; MEM_..., MEM_LARGE only if it has 2 MiB pages
           resd 1
endstruc

struc blk_t                                       ; a block (g_blk_tab: by their addresses)
  .at:     resq 1                                 ; its address
  .bytes:  resq 1                                 ; its addresses, in whole 64 KiB
  .who:    resq 1                                 ; who asked for it: an address in the program
endstruc
BLK_UNIT     equ 64 << 10
BLK_ROOM     equ 1 << 20                          ; the table's memory, first in the blocks' part
BLK_MAX      equ BLK_ROOM / blk_t_size

section .bss
alignb 8
g_mem_base: resq 1                                ; the range (0: there is none yet)
g_mem_end:  resq 1                                ; ... where it ends
mem_next:   resq 1                                ; where the next region goes
mem_alloc2: resq 1                                ; VirtualAlloc2 when the range is a placeholder
mem_large:  resq 1                                ; the large pages' size, 0: none to be had
mem_lock:   resq 1                                ; (SRWLOCK) the regions: two threads may ask
blk_lock:   resq 1                                ; (SRWLOCK) the blocks
g_blk_tab:  resq 1                                ; the blocks: blk_t[BLK_MAX], in the range itself
g_blk_n:    resd 1                                ; ... how many
g_mem_n:    resd 1                                ; the regions: how many
g_mem_tab:  resb MEM_MAX * region_t_size

section .rdata
s_kernel:   db "kernelbase.dll", 0
s_alloc2:   db "VirtualAlloc2", 0
s_advapi:   db "advapi32.dll", 0
s_opentok:  db "OpenProcessToken", 0
s_lookpriv: db "LookupPrivilegeValueA", 0
s_adjpriv:  db "AdjustTokenPrivileges", 0
s_lockmem:  db "SeLockMemoryPrivilege", 0
s_noplace:  db "mem: no addresses for the emulator's memory", 0
s_nomem:    db "mem: no memory for ", 0
s_nomem2:   db " (MiB: ", 0
s_nomem3:   db ")", 0

section .text

; ── the range ───────────────────────────────────────────────────────────────────────────────────

; mem_start(ecx = 1: an emulator's, 0: a test program's): a program's first call: the range, whether
; regions may have 2 MiB pages, and the modules' arrays (mem.inc).  Without the addresses the
; program ends, saying so
mem_start:
  sub rsp, 40
  test ecx, ecx
  jz .plain
  lea rcx, [s_kernel]
  call LoadLibraryA
  test rax, rax
  jz .plain                                       ; (an older Windows)
  mov rcx, rax
  lea rdx, [s_alloc2]
  call GetProcAddress
  test rax, rax
  jz .plain
  mov [mem_alloc2], rax
  mov rdx, MEM_BASE
  mov r8, MEM_SPAN
  mov r9d, 0x42000                                ; MEM_RESERVE | MEM_RESERVE_PLACEHOLDER
  mov r10d, 1                                     ; PAGE_NOACCESS
  call alloc2
  test rax, rax
  jnz .split
  xor edx, edx                                    ; its place is taken: anywhere
  mov r8, MEM_SPAN
  mov r9d, 0x42000
  mov r10d, 1
  call alloc2
  test rax, rax
  jz .none
.split:                                           ; the blocks' part: a reservation in the
  call range_at                                   ; placeholder's place
  mov rcx, [g_blk_tab]
  mov rdx, [g_mem_end]
  sub rdx, rcx
  mov r8d, 0x8002                                 ; MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER
  call VirtualFree
  test eax, eax
  jz .none
  mov rdx, [g_blk_tab]
  mov r8, [g_mem_end]
  sub r8, rdx
  mov r9d, 0x6000                                 ; MEM_RESERVE | MEM_REPLACE_PLACEHOLDER
  mov r10d, 4                                     ; PAGE_READWRITE
  call alloc2
  test rax, rax
  jz .none
  call large_allowed
  mov [mem_large], rax
  jmp .table
.plain:
  mov rcx, MEM_BASE
  mov rdx, MEM_SPAN
  mov r8d, 0x2000                                 ; MEM_RESERVE
  mov r9d, 1                                      ; PAGE_NOACCESS
  call VirtualAlloc
  test rax, rax
  jnz .at
  xor ecx, ecx
  mov rdx, MEM_SPAN
  mov r8d, 0x2000
  mov r9d, 1
  call VirtualAlloc
  test rax, rax
  jz .none
.at:
  call range_at
.table:
  mov rcx, [g_blk_tab]
  mov edx, BLK_ROOM
  call mem_commit
  test rax, rax
  jz .none
  MEM_ARRAYS all, 0, "modules' arrays"
  add rsp, 40
  ret
.none:
  lea rcx, [s_noplace]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess

; range_at(rax = the range's address): its parts
range_at:
  mov rcx, MEM_SPAN
  add rcx, rax
  mov [g_mem_end], rcx
  add rax, MEM_ALIGN - 1                          ; (away from MEM_BASE it may be at any 64 KiB)
  and rax, -MEM_ALIGN
  mov [g_mem_base], rax
  mov rcx, MEM_REGIONS
  add rcx, rax
  mov [mem_next], rcx
  mov rcx, MEM_BLOCKS
  add rcx, rax
  mov [g_blk_tab], rcx
  ret

; alloc2(rdx = an address, 0: any, r8 = bytes, r9d = MEM_..., r10d = PAGE_...) -> rax = there, or 0:
; VirtualAlloc2 for this process, with no extended parameters
alloc2:
  sub rsp, 56
  xor ecx, ecx
  mov [rsp + 32], r10
  mov [rsp + 40], rcx
  mov [rsp + 48], rcx
  call [mem_alloc2]
  add rsp, 56
  ret

; large_allowed() -> rax = the large pages' size if this process may have them, else 0: Windows has
; them, and the user holds SeLockMemoryPrivilege, which a process must enable in its own token
; first (advapi32 through LoadLibraryA, so no build links another library)
large_allowed:
  push rbx
  push rsi
  sub rsp, 104                                    ; [32], [40]: args 5-6; [48] the token; [56] a
  call GetLargePageMinimum                        ; TOKEN_PRIVILEGES (count, LUID, attributes);
  test rax, rax                                   ; [72] [80] [88] the three functions
  jz .no
  mov rsi, rax
  lea rcx, [s_advapi]
  call LoadLibraryA
  test rax, rax
  jz .no
  mov rbx, rax
  mov rcx, rbx
  lea rdx, [s_opentok]
  call GetProcAddress
  test rax, rax
  jz .no
  mov [rsp + 72], rax
  mov rcx, rbx
  lea rdx, [s_lookpriv]
  call GetProcAddress
  test rax, rax
  jz .no
  mov [rsp + 80], rax
  mov rcx, rbx
  lea rdx, [s_adjpriv]
  call GetProcAddress
  test rax, rax
  jz .no
  mov [rsp + 88], rax
  call GetCurrentProcess
  mov rcx, rax
  mov edx, 0x28                                   ; TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY
  lea r8, [rsp + 48]
  call [rsp + 72]                                 ; OpenProcessToken
  test eax, eax
  jz .no
  mov dword [rsp + 56], 1                         ; one privilege
  xor ecx, ecx
  lea rdx, [s_lockmem]
  lea r8, [rsp + 60]                              ; its LUID
  call [rsp + 80]                                 ; LookupPrivilegeValueA
  test eax, eax
  jz .no
  mov dword [rsp + 68], 2                         ; SE_PRIVILEGE_ENABLED
  mov rcx, [rsp + 48]
  xor edx, edx
  lea r8, [rsp + 56]
  xor r9d, r9d
  and qword [rsp + 32], 0
  and qword [rsp + 40], 0
  call [rsp + 88]                                 ; AdjustTokenPrivileges
  test eax, eax
  jz .no
  call GetLastError                               ; (ERROR_NOT_ALL_ASSIGNED: the user doesn't
  test eax, eax                                   ; hold it)
  jnz .no
  mov rax, rsi
  jmp .out
.no:
  xor eax, eax
.out:
  BACK 104, rbx, rsi

; ── what lasts a run ────────────────────────────────────────────────────────────────────────────

; mem_get(rcx = bytes, edx = MEM_..., r8 = its name) -> rax = a new region, zeroed; edx = 1 when it
; is on 2 MiB pages, else 0.  Without the memory for it the program ends, saying so
mem_get:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12, rcx                                    ; r12 = its bytes
  mov esi, edx                                    ; esi = its flags
  mov r13, r8                                     ; r13 = its name
  lea rcx, [mem_lock]
  call AcquireSRWLockExclusive
  mov ecx, MEM_GAP                                ; its size, in whole 64 KiB (Windows' unit for
  mov rax, [mem_large]                            ; reservations), or in whole 2 MiB pages
  test rax, rax
  jnz .large
  and esi, ~MEM_LARGE
.large:
  test esi, MEM_LARGE
  cmovnz rcx, rax
  lea r12, [r12 + rcx - 1]
  neg rcx
  and r12, rcx
  mov rdi, [mem_next]                             ; rdi = its address
  mov rcx, MEM_BLOCKS
  test esi, MEM_RAM
  jz .place
  mov rdi, [g_mem_base]
  mov rcx, MEM_REGIONS
.place:
  lea rax, [rdi + r12]
  sub rax, [g_mem_base]
  cmp rax, rcx
  ja .fail
  cmp dword [g_mem_n], MEM_MAX
  jae .fail
  mov ebx, 4                                      ; ebx = PAGE_READWRITE ...
  test esi, MEM_CODE
  jz .protection
  mov ebx, 0x40                                   ; ... or PAGE_EXECUTE_READWRITE
.protection:
  cmp qword [mem_alloc2], 0
  jne .split
  mov rcx, rdi                                    ; a plain reservation: its pages committed
  mov rdx, r12
  mov r8d, 0x1000                                 ; MEM_COMMIT
  mov r9d, ebx
  call VirtualAlloc
  test rax, rax
  jz .fail
  jmp .made
.split:                                           ; a placeholder: its part split off, ...
  mov rcx, rdi
  mov rdx, r12
  mov r8d, 0x8002                                 ; MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER
  call VirtualFree
  test eax, eax
  jz .fail
.replace:                                         ; ... and memory put in its place
  mov rdx, rdi
  mov r8, r12
  mov r9d, 0x7000                                 ; MEM_RESERVE | MEM_COMMIT |
  test esi, MEM_LARGE                             ; MEM_REPLACE_PLACEHOLDER
  jz .pages
  or r9d, 0x20000000                              ; MEM_LARGE_PAGES
.pages:
  mov r10d, ebx
  call alloc2
  test rax, rax
  jnz .made
  test esi, MEM_LARGE                             ; (too few 2 MiB pages free just now: small ones)
  jz .fail
  and esi, ~MEM_LARGE
  jmp .replace
.made:
  mov eax, [g_mem_n]
  inc dword [g_mem_n]
  imul eax, eax, region_t_size
  lea rcx, [g_mem_tab]
  add rcx, rax
  mov [rcx + region_t.at], rdi
  mov [rcx + region_t.bytes], r12
  mov [rcx + region_t.name], r13
  mov [rcx + region_t.flags], esi
  test esi, MEM_RAM
  jnz .done
  lea rax, [rdi + r12 + MEM_GAP + MEM_ALIGN - 1]
  and rax, -MEM_ALIGN
  mov [mem_next], rax
.done:
  lea rcx, [mem_lock]
  call ReleaseSRWLockExclusive
  mov rax, rdi
  xor edx, edx
  test esi, MEM_LARGE
  setnz dl
  BACK 32, rbx, rsi, rdi, r12, r13
.fail:
  lea rcx, [s_nomem]
  call log_str
  mov rcx, r13
  call log_str
  lea rcx, [s_nomem2]
  call log_str
  mov rcx, r12
  add rcx, (1 << 20) - 1
  shr rcx, 20
  call log_dec
  lea rcx, [s_nomem3]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 1
  call ExitProcess

; mem_arrays(rcx, rdx = a group's records (marray_t): the first, behind the last, r8 = the region's
; name, r9d = MEM_...): the group's arrays, one behind another in a new region, and their pointers
mem_arrays:
  push rsi
  push rdi
  push r12
  sub rsp, 32
  mov rsi, rcx
  mov rdi, rdx
  mov edx, r9d
; NEXT_ARRAY: rax = the place of rsi's array, from the end of what is before it, rax; ecx = its
; bytes
%macro NEXT_ARRAY 0
  mov ecx, [rsi + marray_t.ptr]
  shr ecx, MARRAY_PTR
  dec rax
  shr rax, cl
  inc rax
  shl rax, cl
  mov ecx, [rsi + marray_t.bytes]
%endmacro
  mov r12, rsi
  xor eax, eax                                    ; what they take
  cmp rsi, rdi
  je .out                                         ; (nothing here has any)
.size:
  NEXT_ARRAY
  add rax, rcx
  add rsi, marray_t_size
  cmp rsi, rdi
  jb .size
  lea rcx, [rax + 64]                             ; (a wide load may run past the last one's end)
  call mem_get
  mov rsi, r12
  lea rdx, [__ImageBase]
.array:
  NEXT_ARRAY
  mov r8d, [rsi + marray_t.ptr]
  and r8d, (1 << MARRAY_PTR) - 1
  mov [rdx + r8], rax
  add rax, rcx
  add rsi, marray_t_size
  cmp rsi, rdi
  jb .array
.out:
  add rsp, 32
  pop r12
  pop rdi
  pop rsi
  ret

; ── what comes and goes ─────────────────────────────────────────────────────────────────────────

; mem_take(rcx = bytes of addresses, rdx = how many of them have memory from the start, r8 = who
; asks: an address in the program) -> rax = a new block, zeros where it has memory (mem_commit gives
; it more), or 0
mem_take:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov r12, rdx                                    ; r12 = the bytes with memory
  mov r13, r8                                     ; r13 = who asks
  lea rbx, [rcx + BLK_UNIT - 1]                   ; rbx = its addresses, in whole 64 KiB
  and rbx, -BLK_UNIT
  jz .none
  mov rax, MEM_SPAN
  cmp rcx, rax
  ja .none
  lea rcx, [blk_lock]
  call AcquireSRWLockExclusive
  mov rsi, [g_blk_tab]                            ; rsi = a block, edi = how many from it on
  mov edi, [g_blk_n]
  cmp edi, BLK_MAX
  jae .full
  lea rax, [rsi + BLK_ROOM + BLK_UNIT]            ; rax = the place before it, from its start
  lea rdx, [rbx + BLK_UNIT]
.look:
  test edi, edi
  jz .last
  mov rcx, [rsi + blk_t.at]
  sub rcx, rax
  cmp rcx, rdx
  jae .here
  mov rax, [rsi + blk_t.at]
  add rax, [rsi + blk_t.bytes]
  add rax, BLK_UNIT
  add rsi, blk_t_size
  dec edi
  jmp .look
.last:
  lea rcx, [rax + rbx]
  cmp rcx, [g_mem_end]
  ja .full
.here:
  lea rcx, [rdi + rdi*2]                          ; the blocks behind it, one place up in the table
.up:
  dec rcx
  js .in
  mov rdx, [rsi + rcx*8]
  mov [rsi + rcx*8 + blk_t_size], rdx
  jmp .up
.in:
  mov [rsi + blk_t.at], rax
  mov [rsi + blk_t.bytes], rbx
  mov [rsi + blk_t.who], r13
  inc dword [g_blk_n]
  mov rbx, rax                                    ; rbx = it
  lea rcx, [blk_lock]
  call ReleaseSRWLockExclusive
  test r12, r12
  jz .out
  mov rcx, rbx
  mov rdx, r12
  call mem_commit
  test rax, rax
  jnz .out
  mov rcx, rbx                                    ; (no memory for it)
  call mem_give
  jmp .none
.full:
  lea rcx, [blk_lock]
  call ReleaseSRWLockExclusive
.none:
  xor ebx, ebx
.out:
  mov rax, rbx
  BACK 32, rbx, rsi, rdi, r12, r13

; mem_commit(rcx = an address in a block, rdx = bytes) -> rax: 0: there is no memory; else those
; bytes have some: zeros, where they had none
mem_commit:
  mov r8d, 0x1000                                 ; MEM_COMMIT
  mov r9d, 4                                      ; PAGE_READWRITE
  jmp VirtualAlloc

; mem_give(rcx = a block): it goes: its memory and its addresses.  -> eax = 1, or 0: there is none
mem_give:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  lea rcx, [blk_lock]
  call AcquireSRWLockExclusive
  mov rsi, [g_blk_tab]
  mov edi, [g_blk_n]
.look:
  sub edi, 1
  jc .none
  cmp [rsi + blk_t.at], rbx
  je .it
  add rsi, blk_t_size
  jmp .look
.it:
  mov rcx, rbx
  mov rdx, [rsi + blk_t.bytes]
  mov r8d, 0x4000                                 ; MEM_DECOMMIT
  call VirtualFree
  lea rcx, [rdi + rdi*2]                          ; the blocks behind it, one place down
  mov rdi, rsi
  add rsi, blk_t_size
  rep movsq
  dec dword [g_blk_n]
  mov ebx, 1
  jmp .out
.none:
  xor ebx, ebx
.out:
  lea rcx, [blk_lock]
  call ReleaseSRWLockExclusive
  mov eax, ebx
  BACK 32, rbx, rsi, rdi
