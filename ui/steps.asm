;
; steps.asm - steps_run: carries out a row of steps (steps.inc)
;
;   A page laid out by steps takes 0.95 to 1.07 of the processor's cycles that it took by calls, 0.1
; to 0.3 ms (MEASURED 2026-12-29), and it is painted when something changes: good for that, not for
; what runs all the time.
;

%include "ui.inc"

global steps_run

extern s_letters                                  ; (kit.asm)
extern menu_add                                   ; (menu.asm)
extern a_row, segs, toggle                        ; (settings.asm)

section .text

; steps_run(on the stack: the RVA of the module's boxes, and where the call would return to: there
; the row is): goes on behind the row.  rax and r11 are the last step's; the other general registers
; keep their values
steps_run:
  push r15                                        ; all of them, the lowest number first in memory
  push r14
  push r13
  push r12
  push r11
  push r10
  push r9
  push r8
  push rdi
  push rsi
  push rbp
  push rsp
  push rbx
  push rdx
  push rcx
  push rax
  add qword [rsp + 4 * 8], 13 * 8                 ; (rsp as the caller has it)
  mov rbp, rsp
  mov edi, [rbp + 16 * 8]                         ; rdi = the boxes, rsi = the row
  mov rsi, [rbp + 17 * 8]
  lea r12, [__ImageBase]
  add rdi, r12
  sub rsp, 32
  and rsp, -16                                    ; (also in a routine that hasn't aligned it itself)
  movzx eax, byte [rsi]                           ; r15 = its end
  inc rsi
  lea r15, [rsi + rax]
.step:
  xor eax, eax
  lodsb
  test eax, eax                                   ; (STEP_LETTERS)
  jz .letters
  lea r14, [rax + rax * 4]
  lea rax, [table - 5]
  add r14, rax
  movzx r13d, byte [r14 + 4]                      ; what its arguments are, two bits each: STK_*
  lea rax, [k_away]
  mov [rsp], rax
  xor eax, eax
  mov [rsp + 8], rax
  mov [rsp + 16], rax
  mov [rsp + 24], rax
  xor ebx, ebx
.argument:
  mov ecx, r13d
  and ecx, 3                                      ; (STK__: as it is)
  jz .next
  call .value
  mov [rsp + rbx * 8], rax
.next:
  inc ebx
  shr r13d, 2
  jnz .argument
  mov rcx, [rsp]
  mov rdx, [rsp + 8]
  mov r8, [rsp + 16]
  mov r9, [rsp + 24]
  mov eax, [r14]
  add rax, r12
  call rax
  mov [rbp], rax
.stepped:
  cmp rsi, r15
  jb .step
  mov [rbp + 17 * 8], rsi
  mov rsp, rbp
  pop rax
  pop rcx
  pop rdx
  pop rbx
  pop rbp                                         ; (rsp's)
  pop rbp
  pop rsi
  pop rdi
  pop r8
  pop r9
  pop r10
  pop r12                                         ; (r11's)
  pop r12
  pop r13
  pop r14
  pop r15
  lea rsp, [rsp + 8]
  ret
.letters:
  call s_letters
  jmp .stepped

; the argument at rsi, ecx = STK_* -> rax; clobbers rdx, r8
.value:
  cmp ecx, STK_T
  jne .byte
  lodsd                                           ; one of our texts
.ours:
  add rax, r12
  ret
.byte:
  xor eax, eax
  lodsb
  cmp al, STA_REG
  jae .other
  cmp ecx, STK_N
  je .is
  shl eax, 4                                      ; a box: which one
  add rax, rdi
.is:
  ret
.other:
  mov edx, eax
  and edx, 15
  lea r8, [rbp + rdx * 8]                         ; that register, as it was when the row began
  cmp al, STA_WORD
  jb .load
  cmp al, STA_NEAR
  jae .from
  movsx rax, word [rsi]
  lea rsi, [rsi + 2]
  sub edx, 1
  jb .is                                          ; (STA_WORD)
  mov eax, [rsi - 2]
  lea rsi, [rsi + 2]
  je .is                                          ; (STA_DWORD)
  dec edx
  jnz .ours                                       ; (STA_PLACE)
  lea r8, [r12 + rax]
.load:                                            ; r8 = where it is
  cmp ecx, STK_N
  mov eax, [r8]
  je .is
  mov rax, [r8]
  ret
.from:
  mov r8, [r8]
  cmp al, STA_AT
  jae .at
  cmp ecx, STK_N
  je .id
.at:
  movsx rdx, word [rsi]
  add rsi, 2
  add r8, rdx
  cmp al, STA_AT
  jae .load
  mov rax, r8
  ret
.id:
  mov eax, r8d
  shl eax, 16
  lodsb
  ret

box_copy:                                         ; BOXCOPY
  movups xmm0, [rdx]
  movups [rcx], xmm0
  mov rax, [rbp]                                  ; (what rax was)
  ret

text_down:                                        ; TEXTDOWN
  push rcx
  sub rsp, 32
  call d_text
  add rsp, 32
  pop rcx
  add [rcx + box_t.t], edx
  ret

section .rdata
; by step: its routine, and what its arguments are
STK__ equ 0
STK_B equ 1
STK_N equ 2
STK_T equ 3
%unmacro ST 6
%macro ST 6
  dd %6 wrt ..imagebase
  db STK_%2 | STK_%3 << 2 | STK_%4 << 4 | STK_%5 << 6
%endmacro
table:
  STEP_LIST
