;
; plainmem.asm - memory for the test libraries, which have no start and so no range (sys/mem.asm):
; a region and a block are each an allocation of Windows' own, which a test can count and make fail
; (test/droptest.asm, test/dragouttest.asm), and past whose end a module faults
;

default rel
bits 64

global mem_get, mem_take, mem_give, mem_commit

extern VirtualAlloc, VirtualFree

section .text

; mem_get(rcx = bytes, edx = MEM_..., r8 = its name) -> rax = zeroed memory, edx = 0, or 0
mem_get:
  sub rsp, 40
  mov rdx, rcx
  call mem_take
  xor edx, edx
  add rsp, 40
  ret

; mem_take(rcx = bytes of addresses, rdx = how many of them have memory) -> rax = there, or 0
mem_take:
  sub rsp, 40
  mov [rsp + 48], rdx                             ; (the caller's shadow space)
  mov r8d, 0x2000                                 ; MEM_RESERVE
  mov eax, 0x3000                                 ; MEM_RESERVE | MEM_COMMIT
  cmp rcx, rdx
  cmove r8d, eax
  mov rdx, rcx
  xor ecx, ecx
  mov r9d, 4                                      ; PAGE_READWRITE
  mov [rsp + 56], r8d
  call VirtualAlloc
  test rax, rax
  jz .out
  mov rdx, [rsp + 48]
  cmp dword [rsp + 56], 0x2000
  jne .out
  test rdx, rdx
  jz .out
  mov [rsp + 56], rax
  mov rcx, rax
  call mem_commit
  test rax, rax
  mov rcx, [rsp + 56]
  jz .none
  mov rax, rcx
.out:
  add rsp, 40
  ret
.none:
  call mem_give
  xor eax, eax
  jmp .out

; mem_commit(rcx = an address in what mem_take gave, rdx = bytes) -> rax: 0: there is no memory
mem_commit:
  mov r8d, 0x1000                                 ; MEM_COMMIT
  mov r9d, 4
  jmp VirtualAlloc

; mem_give(rcx = what mem_take gave) -> eax = 1, or 0
mem_give:
  xor edx, edx
  mov r8d, 0x8000                                 ; MEM_RELEASE
  jmp VirtualFree
