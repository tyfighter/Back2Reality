;
; irixcurtest.asm - sys/irixcur.asm on a made-up guest RAM: both IRIX layouts of venice_data (5.3's
; and 6.2's) found among decoys, the cursor drawn where the formula puts it between retraces, and
; dropped when a load disagrees; and a second pipe's venice_data told from the first's
;
;  build/irixcurtest.exe (build.ps1 -Test runs it) prints each check and exits with the number that
;  failed.  The RAM is the emulator's form: host-native 32-bit words, the byte at a at a ^ 3, the
;  halfword at a ^ 2, all of it first filled with an LCG's words.  Each venice_data's fields are
;  made-up numbers, and the fields the formula must not read (the other channels' records,
;  vof_width) hold other numbers, so a layout or a cur_at that read the wrong field would fail.  The
;  positions the checks expect are worked out by hand from sys/irixcur.asm's formula (its header),
;  in the comments.
;
;  The decoys, earlier in RAM than the real ones: 6.2's register pointers and 5.3's, each with a
;  formula that gives another position; and the real 6.2 venice_data itself, whose pointers 5.3's
;  layout (tried first) matches 0x40 on, which the search must turn down by the formula.
;
%include "pipe.inc"                               ; (gfx/: a RealityEngine pipe's state)
default rel
bits 64

extern GetStdHandle, WriteFile, ExitProcess
extern irixcur_load, irixcur_tick, irixcur_reset, irixcur_report
global g_ram, g_ram_size, g_pipes, g_npipes, g_dg_cur_x, g_dg_cur_y, gfx_cur_show
global log_str, log_hex32, log_dec, log_nl, log_char, log_hex8, log_hex64, log_flush
global main

RAM_SIZE equ 4 << 20
VD62     equ 0x123000                             ; the real venice_datas' pa
VD53     equ 0x2a0000
VD53B    equ 0x300000                             ; (pipe 1's)
DECOY62  equ 0x040000                             ; 6.2's pointers, the formula wrong
DECOY53  equ 0x080000                             ; 5.3's

%macro W 2                                        ; the word at pa %1 = %2
  mov dword [rbx + (%1)], %2
%endmacro
%macro B 2                                        ; the byte
  mov byte [rbx + ((%1) ^ 3)], %2
%endmacro
%macro H 2                                        ; the halfword
  mov word [rbx + ((%1) ^ 2)], %2
%endmacro
%macro CHECK 3                                    ; the check's name, what it got, what it wants
  lea rcx, [%%name]
  mov edx, %2
  mov r8d, %3
  call check
  jmp %%over
%%name: db %1, 0
%%over:
%endmacro
%macro SHOWN 0                                    ; a present: what irixcur_tick draws
  mov dword [shown_n], 0
  call irixcur_tick
%endmacro

section .bss
alignb 16
ram:        resb RAM_SIZE
g_ram:      resq 1
hout:       resq 1
g_ram_size: resq 1
alignb 64
pipe:                                             ; a pipe's state: sys/irixcur.asm uses its own part
chip_x:     resd 1                                ; and these, the chips' position the "kernel" just
chip_y:     resd 1                                ; loaded (gfx/pipe.inc: the names are offsets into
g_dg_cur_x  equ chip_x - pipe                     ; it)
g_dg_cur_y  equ chip_y - pipe
            resb pipe_t_size - 8
alignb 64
pipe1:      resb pipe_t_size                      ; a second pipe's
shown_x:    resd 1                                ; gfx_cur_show's last
shown_y:    resd 1
shown_n:    resd 1                                ;   and how many since SHOWN
fails:      resd 1
written:    resd 1
buf:        resb 32

section .data
align 8
g_pipes:    dq pipe, pipe1
g_npipes:   dd 1

section .rdata
hexd:       db "0123456789abcdef"
s_ok:       db "ok    ", 0
s_fail:     db "FAIL  ", 0
s_got:      db ": got ", 0
s_want:     db ", want ", 0
s_nl:       db 13, 10
s_sum:      db "irixcurtest: checks failed: ", 0

section .text

main:
  sub rsp, 40
  mov ecx, -11                                    ; STD_OUTPUT_HANDLE
  call GetStdHandle
  mov [hout], rax
  lea rbp, [pipe]
  call irixcur_reset                              ; (a kernel starting: it may search)
  lea rbx, [ram]
  mov [g_ram], rbx
  mov qword [g_ram_size], RAM_SIZE
  mov eax, 0x1234567                              ; the noise
  xor ecx, ecx
.noise:
  imul eax, eax, 1103515245
  add eax, 12345
  mov [rbx + rcx], eax
  add ecx, 4
  cmp ecx, RAM_SIZE
  jb .noise

  ; ── the decoys: their formulas give (1, 0) and (7, 0) ──────────────────────────────────────────
  W DECOY62 + 0xa20, 0x9f020700                   ; VCWRITE_ADDR, VCWRITE_DATA, VER_RET_SEQ_BUF
  W DECOY62 + 0xa24, 0x9f020704
  W DECOY62 + 0xa40, 0x9f020800
  B DECOY62 + 0xa90, 1                            ; headNumber 1
  W DECOY62 + 0x580, 1                            ; cposx; the rest 0
  W DECOY62 + 0x584, 0
  W DECOY62 + 0x614, 0
  W DECOY62 + 0x618, 0
  W DECOY62 + 0x628, 0
  W DECOY62 + 0x62c, 0
  H DECOY62 + 0x8a, 0
  W DECOY62 + 0xc0 + 0x88 + 8, 0
  W DECOY62 + 0xc0 + 0x88 + 0xc, 0
  W DECOY62 + 0xc0 + 0x88 + 0x14, 0
  W DECOY53 + 0x9e0, 0x9f030700
  W DECOY53 + 0x9e4, 0x9f030704
  W DECOY53 + 0xa00, 0x9f030800
  B DECOY53 + 0xa50, 0
  W DECOY53 + 0x57c, 7
  W DECOY53 + 0x580, 0
  W DECOY53 + 0x610, 0
  W DECOY53 + 0x614, 0
  W DECOY53 + 0x624, 0
  W DECOY53 + 0x628, 0
  H DECOY53 + 0x82, 0
  W DECOY53 + 0xb8 + 8, 0
  W DECOY53 + 0xb8 + 0xc, 0
  W DECOY53 + 0xb8 + 0x14, 0

  ; ── IRIX 6.2's venice_data ─────────────────────────────────────────────────────────────────────
  W VD62 + 0xa20, 0x9f000700
  W VD62 + 0xa24, 0x9f000704
  W VD62 + 0xa40, 0x9f000800
  W VD62 + 0x580, 500                             ; cposx, cposy
  W VD62 + 0x584, 300
  W VD62 + 0x614, 0x10a                           ; cfudgex, cfudgey
  W VD62 + 0x618, 0x22
  W VD62 + 0x628, 0xf                             ; cursor_attrib.hotx, .hoty
  W VD62 + 0x62c, 0x10
  B VD62 + 0xa90, 2                               ; currentCursorHead.headNumber: channel 2
  H VD62 + 0x8a, 0x400                            ; info.gfx_info.ypmax
  W VD62 + 0xc0 + 2 * 0x88 + 8, 0x30              ; vof_head_info[2]: pan_x, pan_y, vof_width
  W VD62 + 0xc0 + 2 * 0x88 + 0xc, 0x25            ;   (not read), vof_height
  W VD62 + 0xc0 + 2 * 0x88 + 0x10, 0x500
  W VD62 + 0xc0 + 2 * 0x88 + 0x14, 0x3ff
  W VD62 + 0xc0 + 8, 0x99                         ; vof_head_info[0]: not the cursor's channel
  W VD62 + 0xc0 + 0xc, 0x77
  W VD62 + 0xc0 + 0x14, 0x55

  ; x = 500 + 0x10a - 0xf - 0x30 = 703 = 0x2bf
  ; y = 300 + 0x22 - 0x10 + 0x25 + 0x3ff - 0x400 = 354 = 0x162
  mov dword [chip_x], 0x2bf
  mov dword [chip_y], 0x162
  call irixcur_load
  SHOWN
  CHECK "6.2: found among the decoys, the cursor drawn", [shown_n], 1
  CHECK "6.2: x", [shown_x], 0x2bf
  CHECK "6.2: y", [shown_y], 0x162

  W VD62 + 0x580, 510                             ; the mouse moves before the next retrace
  W VD62 + 0x584, 290
  SHOWN
  CHECK "6.2: x between retraces", [shown_x], 0x2c9
  CHECK "6.2: y between retraces", [shown_y], 0x158

  mov dword [chip_x], 0x2c9                   ; the next retrace loads it
  mov dword [chip_y], 0x158
  call irixcur_load
  SHOWN
  CHECK "6.2: the next load agrees", [shown_n], 1

  mov dword [chip_x], 0x111                   ; a load the formula doesn't give
  call irixcur_load
  SHOWN
  CHECK "a load that disagrees: not drawn", [shown_n], 0

  mov dword [chip_x], 0x2c9                   ; one that agrees again (no search)
  call irixcur_load
  SHOWN
  CHECK "agreeing again: drawn again", [shown_n], 1

  ; ── IRIX 5.3's venice_data: found only after the pipe's reset ──────────────────────────────────
  W VD62 + 0xa20, 0                               ; (6.2's gone)
  W VD62 + 0xa24, 0
  W VD62 + 0xa40, 0
  W VD53 + 0x9e0, 0x9f010700                      ; VCWRITE_ADDR, VCWRITE_FIFO, VER_RET_SEQ_BUF
  W VD53 + 0x9e4, 0x9f010708
  W VD53 + 0xa00, 0x9f010800
  W VD53 + 0x57c, 640                             ; cposx, cposy
  W VD53 + 0x580, 10
  W VD53 + 0x610, 0x100                           ; cfudgex, cfudgey
  W VD53 + 0x614, 0x30
  W VD53 + 0x624, 2                               ; hotx, hoty
  W VD53 + 0x628, 3
  B VD53 + 0xa50, 0                               ; headNumber: channel 0
  H VD53 + 0x82, 0x400                            ; ypmax
  W VD53 + 0xb8 + 8, 0x20                         ; vof_head_info[0]: pan_x, pan_y, vof_width
  W VD53 + 0xb8 + 0xc, 0x11                       ;   (not read), vof_height
  W VD53 + 0xb8 + 0x10, 0x500
  W VD53 + 0xb8 + 0x14, 0x300
  W VD53 + 0xb8 + 0x88 + 8, 0x99                  ; vof_head_info[1]
  W VD53 + 0xb8 + 0x88 + 0xc, 0x77
  W VD53 + 0xb8 + 0x88 + 0x14, 0x55

  ; x = 640 + 0x100 - 2 - 0x20 = 862 = 0x35e
  ; y = 10 + 0x30 - 3 + 0x11 + 0x300 - 0x400 = -184: 0xf48 in 12 bits
  mov dword [chip_x], 0x35e
  mov dword [chip_y], 0xf48
  call irixcur_load
  SHOWN
  CHECK "another kernel, no reset: no search, not drawn", [shown_n], 0

  call irixcur_reset
  call irixcur_load
  SHOWN
  CHECK "5.3 (after the reset): found, the cursor drawn", [shown_n], 1
  CHECK "5.3: x", [shown_x], 0x35e
  CHECK "5.3: y (12 bits)", [shown_y], 0xf48

  ; ── the pipe reset again: a PROM draws a cursor of its own now, this kernel's x and y still in RAM
  call irixcur_reset
  SHOWN
  CHECK "a reset: the old kernel's place not shown", [shown_n], 0
  call irixcur_load
  SHOWN
  CHECK "a load that agrees after it: drawn again", [shown_n], 1

  ; ── a second pipe: the same kernel's venice_data for its board, after the first's in RAM, both
  ; cursors at one position: the first's is another pipe's ────────────────────────────────────────
  xor ecx, ecx
.copy:
  mov eax, [rbx + VD53 + rcx]
  mov [rbx + VD53B + rcx], eax
  add ecx, 4
  cmp ecx, 0xa54
  jb .copy
  W VD53B + 0x9e0, 0x9f410700                     ; its registers
  W VD53B + 0x9e4, 0x9f410708
  W VD53B + 0xa00, 0x9f410800
  mov dword [g_npipes], 2
  lea rbp, [pipe1]
  call irixcur_reset
  mov dword [pipe1 + (chip_x - pipe)], 0x35e
  mov dword [pipe1 + (chip_y - pipe)], 0xf48
  call irixcur_load
  SHOWN
  CHECK "a second pipe: found, the cursor drawn", [shown_n], 1
  W VD53B + 0x57c, 650                            ; its own moves, not the first's
  SHOWN
  CHECK "a second pipe: x is its own board's", [shown_x], 0x368
  lea rbp, [pipe]
  SHOWN
  CHECK "the first pipe's is where it was", [shown_x], 0x35e
  mov dword [g_npipes], 1

  ; ── no venice_data: the search finds nothing ───────────────────────────────────────────────────
  W VD53 + 0x9e0, 0
  W VD53B + 0x9e0, 0
  call irixcur_reset
  mov dword [chip_x], 0x123                   ; (far from the decoys' (1, 0) and (7, 0))
  mov dword [chip_y], 0x456
  call irixcur_load
  SHOWN
  CHECK "no venice_data: not drawn", [shown_n], 0

  call irixcur_report
  lea rcx, [s_sum]
  call log_str
  mov ecx, [fails]
  call log_dec
  call log_nl
  mov ecx, [fails]
  call ExitProcess

; check(rcx = the check's name, edx = got, r8d = want): "ok" or "FAIL ...: got, want"
check:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  cmp esi, edi
  jne .fail
  lea rcx, [s_ok]
  call log_str
  mov rcx, rbx
  call log_str
  call log_nl
  jmp .out
.fail:
  inc dword [fails]
  lea rcx, [s_fail]
  call log_str
  mov rcx, rbx
  call log_str
  lea rcx, [s_got]
  call log_str
  mov ecx, esi
  call log_hex32
  lea rcx, [s_want]
  call log_str
  mov ecx, edi
  call log_hex32
  call log_nl
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; What sys/irixcur.asm calls: gfx/raster.asm's gfx_cur_show and sys/log.asm's routines

; gfx_cur_show(ecx = x, edx = y) -> eax = 1: recorded
gfx_cur_show:
  mov [shown_x], ecx
  mov [shown_y], edx
  inc dword [shown_n]
  mov eax, 1
  ret

; out(rcx = bytes, edx = count): to stdout
out:
  sub rsp, 56
  mov r8d, edx
  mov rdx, rcx
  mov rcx, [hout]
  lea r9, [written]
  mov qword [rsp + 32], 0
  call WriteFile
  add rsp, 56
  ret

log_str:                                          ; (rcx = a zero-terminated string)
  mov rdx, rcx
.len:
  cmp byte [rdx], 0
  je .go
  inc rdx
  jmp .len
.go:
  sub rdx, rcx
  jmp out

log_char:                                         ; (cl)
  lea rdx, [buf]
  mov [rdx], cl
  mov rcx, rdx
  mov edx, 1
  jmp out

log_hex32:                                        ; (ecx)
  lea r8, [buf]
  lea r9, [hexd]
  mov edx, 8
.d:
  rol ecx, 4
  mov eax, ecx
  and eax, 15
  mov al, [r9 + rax]
  mov [r8], al
  inc r8
  dec edx
  jnz .d
  lea rcx, [buf]
  mov edx, 8
  jmp out

log_dec:                                          ; (ecx, unsigned)
  lea r8, [buf + 24]
  mov eax, ecx
  mov ecx, 10
  xor r9d, r9d
.d:
  xor edx, edx
  div ecx
  add dl, '0'
  dec r8
  mov [r8], dl
  inc r9d
  test eax, eax
  jnz .d
  mov rcx, r8
  mov edx, r9d
  jmp out

log_nl:
  lea rcx, [s_nl]
  mov edx, 2
  jmp out

log_hex8:                                         ; (sys/logf.asm knows these; irixcur.asm has no use for
log_hex64:                                        ; them)
log_flush:
  ret
