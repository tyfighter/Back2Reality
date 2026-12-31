;
; pipes.asm - the RealityEngine pipes: each one's block of state and arrays made (gfx/pipe.inc)
;
; ═════════════════════════════════════════════════════════════════════════════════════════════════
;  g_pipes lists the pipes' blocks, g_npipes of them, pipe 0's first.  A machine has one to three:
;  a SkyWriter's backplane takes two RealityEngines (its boards in MP Bus slots 12 and 13:
;  sys/mpg.asm), an Onyx three (two behind its IO4, the third behind a second IO4: sys/io4.asm),
;  and gfx/pipe.inc PIPES_MAX is how many this emulator can have.
;
;  pipe_new allocates a pipe_t and the pipe's arrays behind it, as one region, and gives it its
;  starting values: what the modules' PIPE_STATE blocks left in .parray, a record an array, {u16 its
;  pointer's offset, u16 which power of two its alignment is, u32 bytes}, and in .pinit, one a
;  declaration with values, {u16 offset, u16 bytes, the bytes}.  The linker joins every module's
;  .parray$m between this one's .parray$a and .parray$z, and .pinit$m the same.
;
;  pipe_path names a pipe's file: pipe 0's as the command line has it, pipe n's with _pn before
;  the extension (a trace, a screenshot, a capture).
; ═════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "pipe.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global pipe_new, pipe_path, g_pipes, g_npipes, g_pipe_no

section .pinit$a rdata align=1
pinit_first:
section .pinit$z rdata align=1
pinit_last:
section .parray$a rdata align=4
parray_first:
section .parray$z rdata align=4
parray_last:

struc parray_t
  .ptr:    resw 1                                 ; its pointer's offset in pipe_t
  .align:  resw 1                                 ; the power of two
  .bytes:  resd 1
endstruc

section .bss
alignb 8
g_pipes:  resq PIPES_MAX                          ; the pipes' blocks, pipe 0's first (0: no such
                                                  ; pipe)
g_npipes: resd 1                                  ; how many

PATH_MAX  equ 512                                 ; (the command line is 4000 bytes; a longer name
                                                  ; is cut off)
PIPE_STATE pipes
g_pipe_no: resd 1                                 ; which pipe this is: its place in g_pipes
path:      resb PATH_MAX                          ; pipe_path's
PIPE_STATE_END

section .text

; NEXT_ARRAY: rax = the array at rsi's place (its record), from the end of what is before it, rax;
; then rcx = its bytes
%macro NEXT_ARRAY 0
  mov cl, [rsi + parray_t.align]
  dec rax
  shr rax, cl
  inc rax
  shl rax, cl
  mov ecx, [rsi + parray_t.bytes]
%endmacro

; pipe_new() -> rbp = the next pipe's block, its starting values and its arrays' addresses in it and
; the rest zero, in g_pipes (at most PIPES_MAX calls).  A program's first call comes before anything
; of a pipe's: its thread keeps rbp from here on.
pipe_new:
  push rsi
  push rdi
  sub rsp, 40
  mov eax, pipe_t_size                            ; what it takes with its arrays
  lea rsi, [parray_first]
  lea rdx, [parray_last]
.size:
  NEXT_ARRAY
  add rax, rcx
  add rsi, parray_t_size
  cmp rsi, rdx
  jb .size
  lea rcx, [rax + 64]                             ; (a wide load may run past the last one's end)
  MEM_GET rcx, 0, "RealityEngine pipe"
  mov rbp, rax
  mov eax, pipe_t_size                            ; the arrays' places (a region starts at a
  lea rsi, [parray_first]                         ; multiple of 2 MiB)
  lea rdx, [parray_last]
.array:
  NEXT_ARRAY
  movzx edi, word [rsi + parray_t.ptr]
  lea r8, [rbp + rax]
  mov [rbp + rdi], r8
  add rax, rcx
  add rsi, parray_t_size
  cmp rsi, rdx
  jb .array
  mov ecx, [g_npipes]
  lea rdx, [g_pipes]
  mov [rdx + rcx*8], rbp
  inc dword [g_npipes]
  mov [g_pipe_no], ecx
  lea rsi, [pinit_first]
  lea rdx, [pinit_last]
.record:
  cmp rsi, rdx
  jae .done
  movzx eax, word [rsi]                           ; its offset
  movzx ecx, word [rsi + 2]                       ; its bytes
  add rsi, 4
  lea rdi, [rbp + rax]
  rep movsb
  jmp .record
.done:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; char *pipe_path(char *path rcx) -> rax: the pipe's file of that name, until the next call: for
; pipe 0 the path itself, for pipe n the path with _pn before its extension (the last '.' after
; any directory; at its end without one)
pipe_path:
  mov rax, rcx
  cmp dword [g_pipe_no], 0
  je .ret
  push rsi
  push rdi
  mov rsi, rcx
  xor edx, edx                                    ; the extension's place, 0 none
.scan:
  mov al, [rcx]
  test al, al
  jz .ended
  cmp al, '.'
  cmove rdx, rcx
  cmp al, '\'
  je .dir
  cmp al, '/'
  jne .more
.dir:
  xor edx, edx
.more:
  inc rcx
  jmp .scan
.ended:
  test rdx, rdx
  cmovz rdx, rcx                                  ; (none: the string's end)
  lea rdi, [path]
  mov ecx, PATH_MAX - 4
.copy:
  cmp rsi, rdx
  jne .char
  mov word [rdi], '_p'
  mov eax, [g_pipe_no]
  add al, '0'
  mov [rdi + 2], al
  add rdi, 3
  xor edx, edx                                    ; (once)
.char:
  mov al, [rsi]
  mov [rdi], al
  test al, al
  jz .done
  inc rsi
  inc rdi
  dec ecx
  jnz .copy
  mov byte [rdi], 0
.done:
  lea rax, [path]
  pop rdi
  pop rsi
.ret:
  ret

PIPE_STATE_FITS PS_PIPES
