;
; edit.asm - fields: texts that a person types; and Windows' clipboard
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  A field edits a text where it lies: UTF-16, its lines (Z_LINES) end with a 10.  Nothing is kept for each
;  field: only the one with the keyboard has a caret, chosen letters and a way back (Ctrl+Z), and those are here.
;  Whoever paints a field says where its text is and how many letters fit there (ed_field).
;
;  Letters are the 16-bit ones; the caret steps over both halves of a pair at once.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"

global ed_field, ed_key, ed_char, ed_mouse, ed_look, ed_focus, do_FIELD, clip_put, clip_get

extern os_valloc, os_vfree                        ; (sys/osutil.asm)
extern GetCaretBlinkTime

FIELD_H    equ 34                                 ; units: a field of one line
PADX       equ 11
PADY       equ 8                                  ;   and above the first of several lines
TEXTS      equ 1024                               ; letters: the longest text of a field
; what the last change was: typing on is one step back, not one for each letter
CH_NONE    equ 0
CH_TYPE    equ 1
CH_DELETE  equ 2
CH_OTHER   equ 3
; a field's own menu (CMD_FIELD with these)
DO_CUT     equ 0x8000
DO_COPY    equ 0x8001
DO_PASTE   equ 0x8002
DO_ALL     equ 0x8003

section .bss
alignb 16
ed_text:   resq 1                                 ; the text that these are about
ed_since:  resq 1                                 ; when the caret was moved: it is seen from then on for a while
ed_at:     resd 1                                 ; the caret is before this letter;
ed_from:   resd 1                                 ;   the letters from here to there are chosen
ed_push:   resd 1                                 ; the text is moved so far to the left, pixels (several lines: up)
ed_x:      resd 1                                 ; where the arrows up and down want to go, or -1
ed_kind:   resd 1                                 ; CH_*
ed_blink:  resd 1                                 ; 1: the caret is seen
undo_n:    resd 1                                 ; what was there before: where the caret was, 1: there is something
undo_there: resd 1
undo:      resw TEXTS
undo2:     resw TEXTS
alignb 16
boxes:     resb 64 * box_t_size
clip_test_ptr: array 4096 * 2                     ; a test's own clipboard
BOXES out, in, line, caret

section .text

; ── how one looks ─────────────────────────────────────────────────────────────────────────────
; ed_field(rcx = box_t, rdx = its text, r8d = how many letters it can have, with the 0 at its end, r9d = its number, argument 5 = Z_LINES or 0):
; a field, 34 units high; of several lines: as high as the box
FN ed_field, 32 + 48, rbx, rsi, rdi, r12, r13, r14, r15
  mov rsi, rdx
  mov edi, r8d
  mov ebx, r9d
  mov r12d, [rsp + %$args + 5 * 8]
  BOXCOPY out, rcx
  test r12d, r12d
  jnz .placed
  MIDDLE out, out, 0, FIELD_H
.placed:
  shl ebx, 16
  or ebx, CMD_FIELD
  lea rcx, [out]
  mov edx, ebx
  mov r8d, r12d
  or r8d, Z_FIELD | Z_RIGHT
  call zone
  test r11, r11
  jz .zoned
  mov [r11 + zone_t.data], rsi
  mov [r11 + zone_t.max], edi
.zoned:
  mov rax, [fr_now]
  xor r13d, r13d                                  ; 1: it has the keyboard
  cmp [rax + frame_t.focus], ebx
  sete r13b
  FILL out, C_FIELD, 5
  RING out, C_CTLEDGE, 5
  PAD in, out, 4, 0                               ; the line at its foot
  CUT b, line, in, 2
  mov eax, C_TRACK
  mov ecx, C_ACC
  test r13d, r13d
  cmovnz eax, ecx
  FILL line, eax
  PAD in, out, PADX, 1
  mov r14d, T_BODY
  test r12d, r12d
  jz .style
  PAD in, out, PADX, PADY
  mov r14d, T_PARA | T_WRAP
.style:
  test r13d, r13d
  jnz .editing
  test r12d, r12d
  jnz .lines
  TEXT in, r14d, C_TX, rsi
  OUT
.lines:                                           ; (what doesn't fit isn't seen)
  lea rcx, [in]
  call d_clip
  mov [rsp + 64], rax
  TEXT in, r14d, C_TX, rsi
  mov rax, [rsp + 64]
  mov [clip_now], rax
  OUT
.editing:
  cmp rsi, [ed_text]
  je .known
  mov rcx, rsi                                    ; (it was given the keyboard without a click)
  call choose_all
.known:
  lea rcx, [in]
  call d_clip
  mov [rsp + 64], rax
  mov r15d, [in + box_t.r]
  sub r15d, [in + box_t.l]
  ; the caret has to be seen: the text moves as far as that takes
  mov rcx, rsi
  mov edx, r14d
  mov r8d, [ed_at]
  mov r9d, r15d
  call tx_caret
  mov [caret + box_t.l], eax
  mov [caret + box_t.t], edx
  PX ecx, 20
  mov r8d, r15d                                   ; one line: from left to right,
  sub r8d, 2
  xor r9d, r9d
  test r12d, r12d
  jz .see
  mov eax, edx                                    ;   several: from the top down, a line's height
  mov r8d, [in + box_t.b]
  sub r8d, [in + box_t.t]
  mov r9d, ecx
.see:
  mov ecx, [ed_push]
  lea edx, [rax + r9]
  sub edx, r8d                                    ; at least so far,
  cmp ecx, edx
  cmovl ecx, edx
  cmp ecx, eax                                    ;   at most so far
  cmovg ecx, eax
  test ecx, ecx
  jns .pushed
  xor ecx, ecx
.pushed:
  mov [ed_push], ecx
  BOXCOPY line, in
  test r12d, r12d
  jnz .up
  sub [line + box_t.l], ecx
  mov eax, [in + box_t.b]                         ; halfway down
  sub eax, [in + box_t.t]
  PX edx, 20
  sub eax, edx
  sar eax, 1
  add [line + box_t.t], eax
  jmp .moved
.up:
  sub [line + box_t.t], ecx
.moved:
  ; what is chosen
  mov r8d, [ed_at]
  mov r9d, [ed_from]
  cmp r8d, r9d
  je .letters
  jb .order
  xchg r8d, r9d
.order:
  sub r9d, r8d
  mov rcx, rsi
  mov edx, r14d
  mov [rsp + 32], r15d
  lea rax, [boxes]
  mov [rsp + 40], rax
  call tx_boxes
  mov edi, eax
  lea r13, [boxes]
.box:
  dec edi
  js .letters
  movd xmm0, [line + box_t.l]
  pinsrd xmm0, [line + box_t.t], 1
  punpcklqdq xmm0, xmm0
  paddd xmm0, [r13]
  movups [caret], xmm0
  add r13, box_t_size
  mov eax, [th_now + C_ACC * 4]
  and eax, 0xffffff
  or eax, 0x66000000
  FILL caret, eax
  jmp .box
.letters:
  ; the text
  mov rcx, rsi
  mov edx, r14d
  xor r8d, r8d
  test r12d, r12d
  cmovnz r8d, r15d
  call tx_run
  test rax, rax
  jz .caret
  mov rcx, rax
  mov edx, C_TX
  mov r8d, [line + box_t.l]
  mov r9d, [line + box_t.t]
  call d_glyphs
.caret:
  mov rax, [fr_now]                               ; the caret, while the window is the one in front
  test dword [rax + frame_t.flags], FL_ACTIVE
  jz .clip
  call blink
  mov [ed_blink], eax
  test eax, eax
  jz .clip
  mov rcx, rsi
  mov edx, r14d
  mov r8d, [ed_at]
  mov r9d, r15d
  call tx_caret
  add eax, [line + box_t.l]
  add edx, [line + box_t.t]
  mov [caret + box_t.l], eax
  mov [caret + box_t.t], edx
  PX ecx, 1
  add eax, ecx
  mov [caret + box_t.r], eax
  PX eax, 20
  add eax, edx
  mov [caret + box_t.b], eax
  FILL caret, C_TX
.clip:
  mov rax, [rsp + 64]
  mov [clip_now], rax
FNEND

; blink -> eax = 1: the caret is seen now
FN blink, 32 + 16
  call GetCaretBlinkTime
  mov ecx, eax
  cmp eax, -1                                     ; (it is to stand still)
  je .seen
  test eax, eax
  jz .seen
  mov [rsp + 40], rcx
  call GetTickCount64
  mov rcx, [rsp + 40]
  sub rax, [ed_since]
  xor edx, edx
  div rcx
  not eax
  and eax, 1
  OUT
.seen:
  mov eax, 1
FNEND
; ed_look: (the clock's) the caret comes and goes
FN ed_look, 32, rbx
  mov rbx, [frames_ptr]
.frame:
  cmp qword [rbx + frame_t.hwnd], 0
  je .next
  test dword [rbx + frame_t.flags], FL_ACTIVE
  jz .next
  cmp word [rbx + frame_t.focus], CMD_FIELD
  je .this
.next:
  add rbx, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rbx, rax
  jb .frame
  OUT
.this:
  call blink
  cmp eax, [ed_blink]
  je .out
  mov rcx, rbx
  call fr_dirty
.out:
FNEND

; ed_focus(rcx = frame, edx = a field's number): it has the keyboard from now on, and all of its text is chosen
ed_focus:
  shl edx, 16
  or edx, CMD_FIELD
  mov [rcx + frame_t.focus], edx
  and qword [ed_text], 0
  jmp fr_dirty

; ── its text ──────────────────────────────────────────────────────────────────────────────────
; choose_all(rcx = a text): it is the one that is edited, and all of it is chosen
choose_all:
  call another
  mov eax, [text_n]
  mov [ed_at], eax
  mov dword [ed_from], 0
  ret
; another(rcx = a text): it is the one that is edited; text_n = how long it is
another:
  cmp rcx, [ed_text]
  je length
  mov [ed_text], rcx
  xor eax, eax
  mov [ed_at], eax
  mov [ed_from], eax
  mov [ed_push], eax
  mov [ed_kind], eax
  mov [undo_there], eax
length:                                           ; (keeps rcx, rdx, r8, r9; the caret within it)
  xor eax, eax
.letter:
  cmp word [rcx + rax * 2], 0
  je .have
  inc eax
  jmp .letter
.have:
  mov [text_n], eax
  cmp [ed_at], eax
  jbe .at
  mov [ed_at], eax
.at:
  cmp [ed_from], eax
  jbe .out
  mov [ed_from], eax
.out:
  ret
section .bss
alignb 4
text_n:    resd 1
section .text

; moved: the caret was: it is seen
moved:
  sub rsp, 40
  call GetTickCount64
  mov [ed_since], rax
  add rsp, 40
  ret

; keep(ecx = CH_*): before a change: the text as it is, for Ctrl+Z, unless this only goes on with the last one
keep:
  cmp ecx, CH_OTHER
  je .new
  cmp ecx, [ed_kind]
  je .out
.new:
  mov [ed_kind], ecx
  mov eax, [ed_at]
  mov [undo_n], eax
  mov dword [undo_there], 1
  mov rcx, [ed_text]
  lea rdx, [undo]
  mov r8d, TEXTS - 1
.letter:
  movzx eax, word [rcx]
  mov [rdx], ax
  add rcx, 2
  add rdx, 2
  test eax, eax
  jz .out
  dec r8d
  jnz .letter
  mov word [rdx], 0
.out:
  ret

; put_in(rcx = letters, edx = how many, r8d = CH_*, r9d = how many the field can have): instead of what is chosen; as many as
; there is room for
FN put_in, 32, rbx, rsi, rdi, r12, r13
  mov rsi, rcx
  mov ebx, edx
  mov r13d, r9d
  mov ecx, r8d
  call keep
  mov rcx, [ed_text]
  call length
  mov edi, [ed_at]                                ; edi: from here,
  mov r12d, [ed_from]                             ; r12d:   to here
  cmp edi, r12d
  jbe .order
  xchg edi, r12d
.order:
  mov eax, r13d                                   ; the room there is: max - 1 - what stays
  dec eax
  sub eax, [text_n]
  add eax, r12d
  sub eax, edi
  jns .room
  xor eax, eax
.room:
  cmp ebx, eax
  cmova ebx, eax
  ; what is behind goes to its place
  mov rcx, [ed_text]
  lea r8, [rcx + r12 * 2]
  lea r9d, [edi + ebx]
  lea r9, [rcx + r9 * 2]
  mov ecx, [text_n]
  sub ecx, r12d
  inc ecx                                         ; (with the 0)
  cmp r9, r8
  je .there
  ja .up
.down:
  mov ax, [r8]
  mov [r9], ax
  add r8, 2
  add r9, 2
  dec ecx
  jnz .down
  jmp .there
.up:
  dec ecx
  js .there
  mov ax, [r8 + rcx * 2]
  mov [r9 + rcx * 2], ax
  jmp .up
.there:
  mov rcx, [ed_text]
  lea r9, [rcx + rdi * 2]
  mov ecx, ebx
.letter:
  dec ecx
  js .done
  mov ax, [rsi + rcx * 2]
  mov [r9 + rcx * 2], ax
  jmp .letter
.done:
  lea eax, [edi + ebx]
  mov [ed_at], eax
  mov [ed_from], eax
  or dword [ed_x], -1
  call moved
FNEND

; steps: r8d = a letter's number -> r8d: the one before, after; words
before:
  mov rcx, [ed_text]
  test r8d, r8d
  jz .out
  dec r8d
  jz .out
  movzx eax, word [rcx + r8 * 2]
  and eax, 0xfc00
  cmp eax, 0xdc00                                 ; the second half of a pair
  jne .out
  dec r8d
.out:
  ret
after:
  mov rcx, [ed_text]
  cmp word [rcx + r8 * 2], 0
  je .out
  movzx eax, word [rcx + r8 * 2]
  inc r8d
  and eax, 0xfc00
  cmp eax, 0xd800
  jne .out
  cmp word [rcx + r8 * 2], 0
  je .out
  inc r8d
.out:
  ret
word_before:                                      ; back over what is no word, then to the word's beginning
  mov rcx, [ed_text]
.gap:
  test r8d, r8d
  jz .out
  movzx eax, word [rcx + r8 * 2 - 2]
  call is_word
  jnc .word
  dec r8d
  jmp .gap
.word:
  test r8d, r8d
  jz .out
  movzx eax, word [rcx + r8 * 2 - 2]
  call is_word
  jc .out
  dec r8d
  jmp .word
.out:
  ret
word_after:                                       ; to the word's end, then over what is no word
  mov rcx, [ed_text]
.word:
  movzx eax, word [rcx + r8 * 2]
  test eax, eax
  jz .out
  call is_word
  jc .gap
  inc r8d
  jmp .word
.gap:
  movzx eax, word [rcx + r8 * 2]
  test eax, eax
  jz .out
  call is_word
  jnc .out
  inc r8d
  jmp .gap
.out:
  ret
is_word:                                          ; ax = a letter -> CF: it isn't part of a word
  cmp eax, 0x80
  jae .yes
  lea edx, [rax - '0']
  cmp edx, 10
  jb .yes
  mov edx, eax
  or edx, 32
  sub edx, 'a'
  cmp edx, 26
  jb .yes
  cmp eax, '_'
  je .yes
  stc
  ret
.yes:
  clc
  ret

; ── the keyboard ──────────────────────────────────────────────────────────────────────────────
; ed_key(rcx = frame, rdx = the field's zone, r8d = a key) -> eax = 1: it was for the field
FN ed_key, 32 + 32, rbx, rsi, rdi, r12, r13, r14
  mov rbx, rdx
  mov edi, r8d
  mov eax, [rcx + frame_t.view + view_t.scale]
  mov [v_scale], eax
  mov rcx, [rbx + zone_t.data]
  mov rsi, rcx
  call another
  call .held
  mov r12d, eax                                   ; r12d: Shift is held, r13d: Ctrl
  mov ecx, VK_CONTROL
  call .down
  mov r13d, eax
  mov ecx, VK_MENU
  call .down
  test eax, eax
  jnz .no                                         ; (with Alt: not ours, nor Ctrl+Alt+Enter)
  mov r8d, [ed_at]
%macro KEY 2
  cmp edi, %1
  je %2
%endmacro
  KEY VK_LEFT, .left
  KEY VK_RIGHT, .right
  KEY VK_HOME, .home
  KEY VK_END, .end
  KEY VK_UP, .up
  KEY VK_DOWN, .downwards
  KEY VK_BACK, .back
  KEY VK_DELETE, .delete
  KEY VK_INSERT, .insert
  KEY VK_RETURN, .return
  test r13d, r13d
  jz .no
  KEY 'A', .all
  KEY 'C', .copy
  KEY 'X', .cut
  KEY 'V', .paste
  KEY 'Z', .undo
.no:
  xor eax, eax
  OUT
.held:
  mov ecx, VK_SHIFT
.down:                                            ; ecx = a key -> eax = 1: it is held down
  sub rsp, 40
  call GetKeyState
  movzx eax, ax
  shr eax, 15
  add rsp, 40
  ret
.return:                                          ; (in several lines it is a letter: ed_char)
  test dword [rbx + zone_t.flags], Z_LINES
  jz .no
  jmp .yes
.left:
  test r13d, r13d
  jnz .leftword
  test r12d, r12d
  jnz .leftone
  mov eax, [ed_from]
  cmp eax, r8d
  je .leftone
  cmp r8d, eax                                    ; to the left end of what is chosen
  cmova r8d, eax
  jmp .go
.leftone:
  call before
  jmp .go
.leftword:
  call word_before
  jmp .go
.right:
  test r13d, r13d
  jnz .rightword
  test r12d, r12d
  jnz .rightone
  mov eax, [ed_from]
  cmp eax, r8d
  je .rightone
  cmp r8d, eax
  cmovb r8d, eax
  jmp .go
.rightone:
  call after
  jmp .go
.rightword:
  call word_after
  jmp .go
.home:
  test r13d, r13d
  jnz .first
  test dword [rbx + zone_t.flags], Z_LINES
  jz .first
  call .where                                     ; the first letter of this line: at its left end
  mov r9d, edx
  xor r8d, r8d
  jmp .place
.first:
  xor r8d, r8d
  jmp .go
.end:
  test r13d, r13d
  jnz .last
  test dword [rbx + zone_t.flags], Z_LINES
  jz .last
  call .where
  mov r9d, edx
  mov r8d, 1 << 20
  jmp .place
.last:
  mov r8d, [text_n]
  jmp .go
.up:
  test dword [rbx + zone_t.flags], Z_LINES
  jz .no
  call .where
  mov r14d, -21
  jmp .otherline
.downwards:
  test dword [rbx + zone_t.flags], Z_LINES
  jz .no
  call .where
  mov r14d, 21
.otherline:
  mov ecx, [ed_x]                                 ; (from where it began to go up and down)
  test ecx, ecx
  jns .column
  mov ecx, eax
  mov [ed_x], ecx
.column:
  mov eax, [v_scale]
  imul eax, r14d
  sar eax, 16
  lea r9d, [rdx + rax]
  mov r8d, ecx
  mov r14d, ecx
  test r9d, r9d
  jns .hit
  xor r9d, r9d
  xor r8d, r8d
.hit:
  mov rcx, rsi
  mov edx, T_PARA | T_WRAP
  call .wide
  mov [rsp + 32], eax
  call tx_hit
  mov r8d, eax
  call .to
  mov [ed_x], r14d
  jmp .yes
.place:
  mov rcx, rsi
  mov edx, T_PARA | T_WRAP
  call .wide
  mov [rsp + 32], eax
  call tx_hit
  mov r8d, eax
.go:
  call .to
.yes:
  mov eax, 1
  OUT
.where:                                           ; the caret's place in several lines -> eax, edx, pixels
  sub rsp, 40
  call .wide
  mov r9d, eax
  mov rcx, rsi
  mov edx, T_PARA | T_WRAP
  mov r8d, [ed_at]
  call tx_caret
  PX ecx, 10                                      ; (halfway down its line)
  add edx, ecx
  add rsp, 40
  ret
.wide:                                            ; -> eax = how wide its lines are (keeps the others)
  mov eax, [v_scale]
  imul eax, PADX
  add eax, 0x8000
  sar eax, 16
  add eax, eax
  neg eax
  add eax, [rbx + zone_t.box + box_t.r]
  sub eax, [rbx + zone_t.box + box_t.l]
  ret
.to:                                              ; the caret goes before letter r8d; with Shift what it goes over is chosen
  mov [ed_at], r8d
  test r12d, r12d
  jnz .chosen
  mov [ed_from], r8d
.chosen:
  or dword [ed_x], -1
  mov dword [ed_kind], CH_NONE
  jmp moved
.back:
  mov eax, [ed_from]
  cmp eax, r8d
  jne .none
  call before
  test r13d, r13d
  jz .upto
  mov r8d, [ed_at]
  call word_before
.upto:
  mov [ed_from], r8d
  mov r8d, CH_DELETE
  jmp .remove
.delete:
  mov eax, [ed_from]
  cmp eax, r8d
  jne .deletethem
  call after
  test r13d, r13d
  jz .upto
  mov r8d, [ed_at]
  call word_after
  jmp .upto
.deletethem:
  test r12d, r12d                                 ; Shift+Delete: cut
  jnz .cut
.none:
  mov r8d, CH_OTHER
.remove:
  xor edx, edx
  mov r9d, [rbx + zone_t.max]
  call put_in
  jmp .yes
.insert:
  test r12d, r12d
  jnz .paste
  test r13d, r13d
  jnz .copy
  jmp .no
.all:
  mov rcx, rsi
  call choose_all
  jmp .yes
.copy:
  call copy
  jmp .yes
.cut:
  call copy
  mov eax, [ed_from]
  cmp eax, [ed_at]
  je .yes
  jmp .none
.paste:
  mov ecx, [rbx + zone_t.max]
  mov edx, [rbx + zone_t.flags]
  call paste
  jmp .yes
.undo:
  call back
  jmp .yes
FNEND

; copy: what is chosen, into the clipboard
FN copy, 32, rbx, rsi
  mov rcx, [ed_text]
  mov eax, [ed_at]
  mov edx, [ed_from]
  cmp eax, edx
  je .out
  jb .order
  xchg eax, edx
.order:
  lea rsi, [rcx + rdx * 2]                        ; its end, for a moment the text's
  lea rcx, [rcx + rax * 2]
  mov bx, [rsi]
  mov word [rsi], 0
  call clip_put
  mov [rsi], bx
.out:
FNEND
; paste(ecx = how many letters the field can have, edx = Z_*): what is in the clipboard, instead of what is chosen
FN paste, 32, rbx, rsi, rdi
  mov ebx, ecx
  mov edi, edx
  call clip_get
  mov rsi, rax
  test rax, rax
  jz .out
  xor edx, edx
.letter:
  movzx eax, word [rsi + rdx * 2]
  test eax, eax
  jz .put
  cmp eax, 10
  jne .next
  test edi, Z_LINES                               ; one line: up to its end
  jz .put
.next:
  inc edx
  jmp .letter
.put:
  mov rcx, rsi
  mov r8d, CH_OTHER
  mov r9d, ebx
  call put_in
  mov rcx, rsi
  call os_vfree
.out:
FNEND
; back: the text as it was before the last change; once more: as it is now
FN back, 32, rsi, rdi
  cmp dword [undo_there], 0
  je .out
  lea rcx, [undo2]
  mov rdx, [ed_text]
  mov r8d, TEXTS
  call w_copy
  mov rcx, [ed_text]
  lea rdx, [undo]
  mov r8d, TEXTS
  call w_copy
  lea rcx, [undo]
  lea rdx, [undo2]
  mov r8d, TEXTS
  call w_copy
  mov eax, [undo_n]
  mov ecx, [ed_at]
  mov [undo_n], ecx
  mov [ed_at], eax
  mov [ed_from], eax
  mov dword [ed_kind], CH_NONE
  mov rcx, [ed_text]
  call length
  call moved
.out:
FNEND

; ed_char(rcx = frame, rdx = the field's zone, r8d = a letter)
FN ed_char, 32 + 16, rbx
  mov rbx, rdx
  mov [rsp + 32], r8d
  mov rcx, [rbx + zone_t.data]
  call another
  mov eax, [rsp + 32]
  cmp eax, 13
  jne .letter
  test dword [rbx + zone_t.flags], Z_LINES
  jz .out
  mov dword [rsp + 32], 10
  jmp .put
.letter:
  cmp eax, 32                                     ; (what Ctrl makes of letters)
  jb .out
  cmp eax, 127
  je .out
.put:
  lea rcx, [rsp + 32]
  mov edx, 1
  mov r8d, CH_TYPE
  mov r9d, [rbx + zone_t.max]
  call put_in
.out:
FNEND

; ── the mouse ─────────────────────────────────────────────────────────────────────────────────
; ed_mouse(rcx = frame, rdx = the field's zone, r8d = A_DOWN, A_MOVE, A_UP, A_DOUBLE; A_CLICK: the Tab key came to it)
FN ed_mouse, 32 + 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov eax, [rcx + frame_t.view + view_t.scale]
  mov [v_scale], eax
  mov rcx, [rsi + zone_t.data]
  cmp edi, A_CLICK
  je .all
  cmp edi, A_UP
  je .out
  cmp edi, A_CANCEL
  je .out
  cmp rcx, [ed_text]                              ; (painted until now from its beginning)
  je .same
  call another
.same:
  ; which letter is there?
  PX eax, PADX
  mov r8d, [rbx + frame_t.mx]
  sub r8d, [rsi + zone_t.box + box_t.l]
  sub r8d, eax
  xor r9d, r9d
  mov edx, T_BODY
  test dword [rsi + zone_t.flags], Z_LINES
  jnz .lines
  add r8d, [ed_push]
  jmp .hit
.lines:
  mov ecx, [rsi + zone_t.box + box_t.r]
  sub ecx, [rsi + zone_t.box + box_t.l]
  sub ecx, eax
  sub ecx, eax
  mov [rsp + 32], ecx
  PX eax, PADY
  mov r9d, [rbx + frame_t.my]
  sub r9d, [rsi + zone_t.box + box_t.t]
  sub r9d, eax
  add r9d, [ed_push]
  mov edx, T_PARA | T_WRAP
.hit:
  mov rcx, [rsi + zone_t.data]
  call tx_hit
  mov r12d, eax
  cmp edi, A_DOUBLE
  je .word
  mov [ed_at], eax
  cmp edi, A_MOVE
  je .moved
  mov ecx, VK_SHIFT
  call GetKeyState
  test ax, ax
  js .moved
  mov [ed_from], r12d
.moved:
  or dword [ed_x], -1
  mov dword [ed_kind], CH_NONE
  call moved
.out:
  OUT
.word:                                            ; the word there
  mov r8d, r12d
  call word_after
  mov r12d, r8d
  mov rcx, [ed_text]                              ; (without the blanks behind it)
.blank:
  test r12d, r12d
  jz .end
  movzx eax, word [rcx + r12 * 2 - 2]
  call is_word
  jnc .end
  dec r12d
  jmp .blank
.end:
  mov r8d, r12d
  call word_before
  mov [ed_from], r8d
  mov [ed_at], r12d
  jmp .moved
.all:
  call choose_all
  jmp .moved
FNEND

; do_FIELD(rcx = frame, edx = a field's number, r8d = A_RIGHT: its menu; or DO_*: what that has)
FN do_FIELD, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  cmp esi, DO_CUT
  jae .do
  cmp r8d, A_RIGHT
  jne .out
  shl edx, 16
  or edx, CMD_FIELD
  mov [rbx + frame_t.focus], edx
  call menu_new
  mov edi, 0x40000                                ; (menu.asm IT_GREY: nothing is chosen)
  mov eax, [ed_at]
  xor ecx, ecx
  cmp eax, [ed_from]
  cmovne edi, ecx
  ENTRY "Cut", edi, ID(FIELD, DO_CUT)
  ENTRY "Copy", edi, ID(FIELD, DO_COPY)
  ENTRY "Paste", 0, ID(FIELD, DO_PASTE)
  call menu_line
  ENTRY "Select all", 0, ID(FIELD, DO_ALL)
  mov rcx, rbx
  xor edx, edx
  mov r8d, 160
  call menu_open
  OUT
.do:                                              ; for the field with the keyboard
  mov rcx, rbx
  call fr_focus
  test rax, rax
  jz .out
  test dword [rax + zone_t.flags], Z_FIELD
  jz .out
  mov rdi, rax
  mov rcx, [rdi + zone_t.data]
  call another
  cmp esi, DO_ALL
  je .all
  cmp esi, DO_PASTE
  je .paste
  call copy
  cmp esi, DO_CUT
  jne .out
  xor edx, edx
  mov r8d, CH_OTHER
  mov r9d, [rdi + zone_t.max]
  call put_in
  OUT
.paste:
  mov ecx, [rdi + zone_t.max]
  mov edx, [rdi + zone_t.flags]
  call paste
  OUT
.all:
  mov rcx, [ed_text]
  call choose_all
  call moved
.out:
FNEND

; ── the clipboard ─────────────────────────────────────────────────────────────────────────────
; clip_put(rcx = a text): into Windows' clipboard.  A test has a clipboard of its own: the desktops of one
; user share Windows'
FN clip_put, 32, rbx, rsi, rdi
  mov rsi, rcx
  cmp byte [shots], 0
  jne .test
  xor ecx, ecx
  call OpenClipboard
  test eax, eax
  jz .out
  call EmptyClipboard
  mov rcx, rsi
  call w_len
  lea rdx, [rax * 4 + 4]                          ; (each letter could be a line's end)
  mov ecx, 2                                      ; GMEM_MOVEABLE
  call GlobalAlloc
  mov rbx, rax
  test rax, rax
  jz .close
  mov rcx, rax
  call GlobalLock
  test rax, rax
  jz .close
  xor edx, edx                                    ; the letter before
.letter:
  movzx ecx, word [rsi]
  add rsi, 2
  cmp ecx, 10
  jne .put
  cmp edx, 13
  je .put
  mov word [rax], 13                              ; Windows' lines end with two
  add rax, 2
.put:
  mov [rax], cx
  add rax, 2
  mov edx, ecx
  test ecx, ecx
  jnz .letter
  mov rcx, rbx
  call GlobalUnlock
  mov ecx, 13                                     ; CF_UNICODETEXT
  mov rdx, rbx
  call SetClipboardData
.close:
  call CloseClipboard
.out:
  OUT
.test:
  mov rcx, [clip_test_ptr]
  mov rdx, rsi
  mov r8d, 4096
  call w_copy
FNEND

; clip_get() -> rax = the text in Windows' clipboard, for os_vfree, its lines ending with a 10; 0: there is none
FN clip_get, 32, rbx, rsi, rdi
  xor ebx, ebx
  mov rsi, [clip_test_ptr]
  cmp byte [shots], 0
  jne .copy
  xor ecx, ecx
  call OpenClipboard
  test eax, eax
  jz .out
  mov ecx, 13                                     ; CF_UNICODETEXT
  call GetClipboardData
  mov rdi, rax
  test rax, rax
  jz .close
  mov rcx, rax
  call GlobalLock
  mov rsi, rax
  test rax, rax
  jz .close
  call .copied
  mov rcx, rdi
  call GlobalUnlock
.close:
  call CloseClipboard
.out:
  mov rax, rbx
  OUT
.copy:
  call .copied
  jmp .out
.copied:
  sub rsp, 40
  mov rcx, rsi
  call w_len
  lea rcx, [rax * 2 + 2]
  call os_valloc
  mov rbx, rax
  test rax, rax
  jz .none
.letter:
  movzx ecx, word [rsi]
  add rsi, 2
  cmp ecx, 13
  jne .notcr
  cmp word [rsi], 10
  je .letter
  mov ecx, 10
.notcr:
  cmp ecx, 9                                      ; (a tab is a blank)
  jne .put
  mov ecx, 32
.put:
  mov [rax], cx
  add rax, 2
  test ecx, ecx
  jnz .letter
.none:
  add rsp, 40
  ret
FNEND
STEPS_OVER                                        ; (steps.inc)
