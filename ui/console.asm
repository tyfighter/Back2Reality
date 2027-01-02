;
; console.asm - a machine's serial console, as a tab: a terminal of 80 by 24 letters, with what has gone by above it
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  SGI's machines have a terminal on their first serial port: the PROM talks there when there is no
;  RealityEngine (or when it is told to), and IRIX has a login there.  The machine keeps the last of what
;  was said in its page (host/page.inc .con), so a console that is opened late still shows it.
;
;  The terminal is DEC's VT100, as IRIX expects one there: programs such as vi place the cursor, clear
;  and shift lines with its sequences.  Those are kept to the last 24 lines; what they push out at
;  the top stays above, and can be scrolled back to.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"

global con_paint, con_key, con_char, con_more, con_free
global do_CON, do_CONCOPY, do_CONPASTE, do_CONTEXT, tx_64

extern clip_put, clip_get                         ; (edit.asm)
extern os_valloc, os_vfree                        ; (sys/osutil.asm)

COLS       equ 80
ROWS       equ 24
LINES      equ 4096                               ; what is kept, a power of two
PART       equ 2                                  ; which of its frame's scrolled parts it is
CON_BACK   equ 0xff0c0c0c
CON_TEXT   equ 0xffd6d6d6
CON_BOLD   equ 0xffffffff
CON_CHOSEN equ 0xff3b5a78
AT_BOLD    equ 1                                  ; how a letter looks
AT_LINE    equ 2                                  ;   underlined
AT_TURNED  equ 4                                  ;   dark on light

struc con_t
  .cells:   resq 1                                ; LINES * COLS letters: a byte each, and one how it looks
  .seen:    resq 1                                ; the bytes of the page's that are in it
  .top:     resd 1                                ; the number of the line that the screen begins with
  .last:    resd 1                                ; ... of the last one that anything was ever on
  .row:     resd 1                                ; the cursor
  .col:     resd 1
  .wrap:    resd 1                                ; 1: the last column is filled: the next letter goes to the next line
  .look:    resd 1                                ; AT_*
  .high:    resd 1                                ; the rows that scroll: from this one
  .low:     resd 1                                ;   to this one
  .srow:    resd 1                                ; ESC 7's
  .scol:    resd 1
  .slook:   resd 1
  .state:   resd 1                                ; where in a sequence: IN_*
  .args_n:  resd 1
  .args:    resd 8
  .asks:    resd 1                                ; 1: the sequence began with a "?"
  .set:     resd 1                                ; the set of letters: 0 as usual, 1 lines
  .keys:    resd 1                                ; 1: the arrow keys are ESC O, not ESC [
  .hides:   resd 1                                ; 1: no cursor
  .at:      resd 1                                ; how far it is scrolled, pixels,
  .up:      resd 1                                ;   and 1: that isn't the end: it stays there when more is said
  .from:    resd 1                                ; the letters that are chosen with the mouse: line * 128 + column,
  .to:      resd 1                                ;   to before this one; the same: none
  .paste:   resq 1                                ; what is still to be typed,
  .paste_at: resq 1                               ;   and from where on
  .pad:     resd 1
endstruc
IN_TEXT    equ 0                                  ; .state
IN_ESC     equ 1
IN_CSI     equ 2
IN_SET     equ 3                                  ; the letter after ESC ( or the like
IN_TALK    equ 4                                  ; a text for the terminal itself, up to ESC \ or a bell

section .rdata
WSTR w_says,   "The machine's serial console: what you type goes to it"
; what the set of lines has for ` to ~
align 2, db 0
lines:     dw 0x25c6, 0x2592, 0x2409, 0x240c, 0x240d, 0x240a, 0xb0, 0xb1, 0x2424, 0x240b, 0x2518, 0x2510, 0x250c, 0x2514
           dw 0x253c, 0x23ba, 0x23bb, 0x2500, 0x23bc, 0x23bd, 0x251c, 0x2524, 0x2534, 0x252c, 0x2502, 0x2264, 0x2265
           dw 0x3c0, 0x2260, 0xa3, 0xb7

section .bss
alignb 16
BOXES view, row, part, cell, mark
line_h:    resd 1                                 ; a line's height, pixels,
cell_w:    resd 1                                 ;   and a letter's width, pixels * 65536
frame_of:  resq 1                                 ; the frame a choice is made in
text_x:    resd 1                                 ; where the first letter is
text_y:    resd 1
run_text:  resw COLS + 8

section .text

; tx_64(edx = T_CON or T_MONO) -> eax = how wide 64 letters of it are, pixels
tx_64:
  LEAW rcx, "0000000000000000000000000000000000000000000000000000000000000000"
  jmp tx_width

; con_of(ecx = a machine) -> rax = its con_t, with all in it that was said; 0: there is no memory for one, or it doesn't run
FN con_of, 32, rbx, rsi, rdi
  MACH rbx, ecx
  mov rdi, [rbx + mach_t.page]
  xor eax, eax
  test rdi, rdi
  jz .out
  mov rsi, [rbx + mach_t.con]
  test rsi, rsi
  jnz .there
  mov ecx, con_t_size + LINES * COLS * 2
  call os_valloc
  test rax, rax
  jz .out
  mov rsi, rax
  mov [rbx + mach_t.con], rax
  lea rcx, [rax + con_t_size]
  mov [rsi + con_t.cells], rcx
  mov dword [rsi + con_t.low], ROWS - 1
.there:
  mov rcx, rsi
  mov rdx, rdi
  call feed
  mov rax, rsi
.out:
FNEND

; con_free(ecx = a machine): it is off, and so is its console
FN con_free, 32, rbx
  MACH rbx, ecx
  mov rcx, [rbx + mach_t.con]
  test rcx, rcx
  jz .out
  mov rcx, [rcx + con_t.paste]
  test rcx, rcx
  jz .con
  call os_vfree
.con:
  mov rcx, [rbx + mach_t.con]
  and qword [rbx + mach_t.con], 0
  call os_vfree
.out:
FNEND

; ── the terminal ──────────────────────────────────────────────────────────────────────────────
; In these rbx = con_t.  line_at(eax = a row of the screen) -> rdi = its first letter (keeps the rest but rax)
line_at:
  add eax, [rbx + con_t.top]
; line_no(eax = a line's number) -> rdi
line_no:
  and eax, LINES - 1
  imul eax, eax, COLS * 2
  mov rdi, [rbx + con_t.cells]
  add rdi, rax
  ret

; blank(rdi = a letter, ecx = how many): nothing there
blank:
  xor eax, eax
  rep stosw
  ret

; used: the line that the cursor is on counts as one that something was on
used:
  mov eax, [rbx + con_t.top]
  add eax, [rbx + con_t.row]
  cmp eax, [rbx + con_t.last]
  jbe .out
  mov [rbx + con_t.last], eax
.out:
  ret

; scroll_up(r8d = the first row, r9d = the last): the first goes, and a blank one comes at the last.  All the screen: the first goes
; on above it.  scroll_part: it is gone in any case
scroll_up:
  test r8d, r8d
  jnz scroll_part
  cmp r9d, ROWS - 1
  jne scroll_part
  inc dword [rbx + con_t.top]
  mov eax, ROWS - 1
  call line_at
  mov ecx, COLS
  jmp blank
scroll_part:
  push rsi
.line:
  cmp r8d, r9d
  jae .last
  lea eax, [r8 + 1]
  call line_at
  mov rsi, rdi
  mov eax, r8d
  call line_at
  mov ecx, COLS / 4
  rep movsq
  inc r8d
  jmp .line
.last:
  pop rsi
  mov eax, r9d
  call line_at
  mov ecx, COLS
  jmp blank

; scroll_down(r8d = the first row, r9d = the last): a blank one comes at the first, and the last goes
scroll_down:
  push rsi
.line:
  cmp r9d, r8d
  jbe .first
  lea eax, [r9 - 1]
  call line_at
  mov rsi, rdi
  mov eax, r9d
  call line_at
  mov ecx, COLS / 4
  rep movsq
  dec r9d
  jmp .line
.first:
  pop rsi
  mov eax, r8d
  call line_at
  mov ecx, COLS
  jmp blank

; down: the cursor to the next line; at the end of the rows that scroll, they do
down:
  mov eax, [rbx + con_t.row]
  cmp eax, [rbx + con_t.low]
  je .scroll
  cmp eax, ROWS - 1
  jae .out
  inc dword [rbx + con_t.row]
  jmp used
.scroll:
  mov r8d, [rbx + con_t.high]
  mov r9d, eax
  call scroll_up
  jmp used
.out:
  ret

; feed(rcx = con_t, rdx = page_t): what the machine has said since
FN feed, 32, rbx, rsi, rdi, r12, r13
  mov rbx, rcx
  mov r12, rdx
  mov r13, [rdx + page_t.con_n]
  mov rsi, [rbx + con_t.seen]
  mov rax, r13
  sub rax, rsi
  jz .out
  cmp rax, PAGE_CON - 4096                        ; (what is older is gone, or may go while we read)
  jbe .byte
  lea rsi, [r13 - (PAGE_CON - 4096)]
.byte:
  mov eax, esi
  and eax, PAGE_CON - 1
  movzx eax, byte [r12 + page_t.con + rax]
  inc rsi
  call letter
  cmp rsi, r13
  jb .byte
  mov [rbx + con_t.seen], rsi
  and dword [rbx + con_t.from], 0                 ; (what was chosen may be something else now)
  and dword [rbx + con_t.to], 0
.out:
FNEND

; letter(eax = a byte; rbx = con_t): the terminal takes it.  Keeps rsi and r12 on
letter:
  mov ecx, [rbx + con_t.state]
  test ecx, ecx
  jnz .inside
  cmp eax, ' '
  jb .control
  cmp eax, 0x7f
  je .ret
  cmp dword [rbx + con_t.wrap], 0
  je .put
  push rax
  and dword [rbx + con_t.wrap], 0
  and dword [rbx + con_t.col], 0
  call down
  pop rax
.put:
  cmp dword [rbx + con_t.set], 0
  je .plain
  lea ecx, [rax - 0x60]
  cmp ecx, 0x7e - 0x60
  ja .plain
  lea eax, [rcx + 1]                              ; (1 to 31: lines)
.plain:
  mov edx, eax
  mov eax, [rbx + con_t.row]
  call line_at
  mov eax, [rbx + con_t.col]
  mov dh, [rbx + con_t.look]
  mov [rdi + rax * 2], dx
  cmp eax, COLS - 1
  jae .full
  inc dword [rbx + con_t.col]
  jmp used
.full:
  mov dword [rbx + con_t.wrap], 1
  jmp used
.control:
  cmp eax, 27
  je .escape
  cmp eax, 13
  je .return
  cmp eax, 8
  je .back
  cmp eax, 9
  je .tab
  cmp eax, 14                                     ; (the other set of letters, and the usual one)
  je .out14
  cmp eax, 15
  je .in15
  sub eax, 10                                     ; 10, 11, 12: the next line
  cmp eax, 2
  ja .ret
  and dword [rbx + con_t.wrap], 0
  jmp down
.escape:
  mov dword [rbx + con_t.state], IN_ESC
.ret:
  ret
.return:
  mov dword [rbx + con_t.col], 0
  mov dword [rbx + con_t.wrap], 0
  ret
.back:
  and dword [rbx + con_t.wrap], 0
  sub dword [rbx + con_t.col], 1
  jns .ret
  mov dword [rbx + con_t.col], 0
  ret
.tab:
  mov eax, [rbx + con_t.col]
  or eax, 7
  inc eax
  mov ecx, COLS - 1
  cmp eax, ecx
  cmova eax, ecx
  mov [rbx + con_t.col], eax
  ret
.out14:
  mov dword [rbx + con_t.set], 1
  ret
.in15:
  mov dword [rbx + con_t.set], 0
  ret

.inside:
  cmp ecx, IN_CSI
  je .csi
  jb .esc
  cmp ecx, IN_SET
  je .chooses
  cmp eax, 7                                      ; a text for the terminal: up to its end
  je .over
  cmp eax, 27
  jne .ret
  mov dword [rbx + con_t.state], IN_ESC           ; (its backslash is no sequence that we know)
  ret
.chooses:
  cmp eax, '0'
  sete al
  movzx eax, al
  mov [rbx + con_t.set], eax
.over:
  mov dword [rbx + con_t.state], IN_TEXT
  ret
.esc:
  mov dword [rbx + con_t.state], IN_TEXT
  cmp eax, '['
  je .begin
  cmp eax, '('
  je .sets
  cmp eax, ')'
  je .sets
  cmp eax, '#'
  je .sets
  cmp eax, ']'
  je .talk
  cmp eax, 'P'
  je .talk
  cmp eax, 'D'
  je down
  cmp eax, 'E'
  je .nextline
  cmp eax, 'M'
  je .upline
  cmp eax, '7'
  je .save
  cmp eax, '8'
  je .restore
  cmp eax, 'c'
  je .anew
  ret
.begin:
  mov dword [rbx + con_t.state], IN_CSI
  mov dword [rbx + con_t.args_n], 0
  mov dword [rbx + con_t.args], 0
  mov dword [rbx + con_t.asks], 0
  ret
.sets:
  mov dword [rbx + con_t.state], IN_SET
  ret
.talk:
  mov dword [rbx + con_t.state], IN_TALK
  ret
.nextline:
  and dword [rbx + con_t.col], 0
  jmp down
.upline:                                          ; the line above; at the first of those that scroll, they do
  mov eax, [rbx + con_t.row]
  cmp eax, [rbx + con_t.high]
  je .downwards
  sub dword [rbx + con_t.row], 1
  jns .ret
  mov dword [rbx + con_t.row], 0
  ret
.downwards:
  mov r8d, eax
  mov r9d, [rbx + con_t.low]
  jmp scroll_down
.save:
  mov eax, [rbx + con_t.row]
  mov [rbx + con_t.srow], eax
  mov eax, [rbx + con_t.col]
  mov [rbx + con_t.scol], eax
  mov eax, [rbx + con_t.look]
  mov [rbx + con_t.slook], eax
  ret
.restore:
  mov eax, [rbx + con_t.srow]
  mov [rbx + con_t.row], eax
  mov eax, [rbx + con_t.scol]
  mov [rbx + con_t.col], eax
  mov eax, [rbx + con_t.slook]
  mov [rbx + con_t.look], eax
  mov dword [rbx + con_t.wrap], 0
  ret
.anew:
  xor eax, eax
  mov [rbx + con_t.row], eax
  mov [rbx + con_t.col], eax
  mov [rbx + con_t.look], eax
  mov [rbx + con_t.wrap], eax
  mov [rbx + con_t.set], eax
  mov [rbx + con_t.keys], eax
  mov [rbx + con_t.hides], eax
  mov [rbx + con_t.high], eax
  mov dword [rbx + con_t.low], ROWS - 1
  mov dword [rbx + con_t.args], 2
  jmp .clear

; ESC [ numbers, and a letter that says what to do
.csi:
  cmp eax, '?'
  jne .digit
  mov dword [rbx + con_t.asks], 1
  ret
.digit:
  lea edx, [rax - '0']
  cmp edx, 9
  ja .notdigit
  mov ecx, [rbx + con_t.args_n]
  imul eax, [rbx + con_t.args + rcx * 4], 10
  add eax, edx
  cmp eax, 9999
  ja .ret
  mov [rbx + con_t.args + rcx * 4], eax
  ret
.notdigit:
  cmp eax, ';'
  jne .does
  mov ecx, [rbx + con_t.args_n]
  cmp ecx, 7
  jae .ret
  inc ecx
  mov [rbx + con_t.args_n], ecx
  mov dword [rbx + con_t.args + rcx * 4], 0
  ret
.does:
  cmp eax, 27                                     ; (broken off)
  je .escape
  cmp eax, '@'
  jb .ret
  mov dword [rbx + con_t.state], IN_TEXT
  mov ecx, [rbx + con_t.args]                     ; the first number, 1 if there is none
  mov edx, 1
  test ecx, ecx
  cmovz ecx, edx
  cmp eax, 'm'
  je .looks
  and dword [rbx + con_t.wrap], 0
  cmp eax, 'H'
  je .place
  cmp eax, 'f'
  je .place
  cmp eax, 'A'
  je .cup
  cmp eax, 'B'
  je .cdown
  cmp eax, 'C'
  je .cright
  cmp eax, 'D'
  je .cleft
  cmp eax, 'G'
  je .column
  cmp eax, 'd'
  je .toline
  cmp eax, 'J'
  je .clear
  cmp eax, 'K'
  je .clearline
  cmp eax, 'L'
  je .insert
  cmp eax, 'M'
  je .delete
  cmp eax, 'P'
  je .letters_out
  cmp eax, '@'
  je .letters_in
  cmp eax, 'X'
  je .rub
  cmp eax, 'r'
  je .region
  cmp eax, 'h'
  je .switch_on
  cmp eax, 'l'
  je .switch_off
  cmp eax, 's'
  je .save
  cmp eax, 'u'
  je .restore
  ret
.place:
  dec ecx
  mov edx, ROWS - 1
  cmp ecx, edx
  cmova ecx, edx
  mov [rbx + con_t.row], ecx
  xor ecx, ecx
  cmp dword [rbx + con_t.args_n], 1
  jb .placed
  mov ecx, [rbx + con_t.args + 4]
  sub ecx, 1
  adc ecx, 0
.placed:
  mov edx, COLS - 1
  cmp ecx, edx
  cmova ecx, edx
  mov [rbx + con_t.col], ecx
  jmp used
.cup:
  mov eax, [rbx + con_t.row]
  sub eax, ecx
  mov ecx, 0
  cmovs eax, ecx
  mov [rbx + con_t.row], eax
  ret
.cdown:
  add ecx, [rbx + con_t.row]
.setrow:
  mov edx, ROWS - 1
  cmp ecx, edx
  cmova ecx, edx
  mov [rbx + con_t.row], ecx
  jmp used
.toline:
  dec ecx
  jmp .setrow
.cright:
  add ecx, [rbx + con_t.col]
  jmp .placed
.cleft:
  mov eax, [rbx + con_t.col]
  sub eax, ecx
  mov ecx, 0
  cmovns ecx, eax
  jmp .placed
.column:
  dec ecx
  jmp .placed
.clear:                                           ; 0: from the cursor on, 1: up to it, 2: all
  mov ecx, [rbx + con_t.args]
  cmp ecx, 1
  je .clearabove
  ja .clearall
  call .clearline
  mov r8d, [rbx + con_t.row]
.clearnext:
  inc r8d
  cmp r8d, ROWS
  jae .ret
  mov eax, r8d
  call line_at
  mov ecx, COLS
  call blank
  jmp .clearnext
.clearabove:
  call .clearline
  mov r8d, [rbx + con_t.row]
.clearbefore:
  dec r8d
  js .ret
  mov eax, r8d
  call line_at
  mov ecx, COLS
  call blank
  jmp .clearbefore
.clearall:                                        ; what was there stays above
  mov eax, [rbx + con_t.last]
  sub eax, [rbx + con_t.top]
  js .ret
  inc eax
  cmp eax, 2                                      ; (nothing but a line or so: not worth keeping)
  jb .wipe
  add [rbx + con_t.top], eax
  mov eax, [rbx + con_t.top]
  add eax, [rbx + con_t.row]
  mov [rbx + con_t.last], eax
.wipe:
  or r8d, -1
  jmp .clearnext
.clearline:                                       ; (args: 0: from the cursor on, 1: up to it, 2: all)
  mov eax, [rbx + con_t.row]
  call line_at
  mov ecx, COLS
  mov eax, [rbx + con_t.args]
  cmp eax, 1
  ja blank
  mov edx, [rbx + con_t.col]
  je .clearto
  lea rdi, [rdi + rdx * 2]
  sub ecx, edx
  jmp blank
.clearto:
  lea ecx, [rdx + 1]
  jmp blank
.insert:                                          ; lines: blank ones come at the cursor's
  mov eax, ROWS
  cmp ecx, eax
  cmova ecx, eax
.insertone:
  push rcx
  mov r8d, [rbx + con_t.row]
  mov r9d, [rbx + con_t.low]
  call scroll_down
  pop rcx
  dec ecx
  jnz .insertone
  ret
.delete:
  mov eax, ROWS
  cmp ecx, eax
  cmova ecx, eax
.deleteone:
  push rcx
  mov r8d, [rbx + con_t.row]
  mov r9d, [rbx + con_t.low]
  call scroll_part
  pop rcx
  dec ecx
  jnz .deleteone
  ret
.letters_out:                                     ; letters go at the cursor, the rest of the line moves up
  mov eax, COLS
  sub eax, [rbx + con_t.col]
  cmp ecx, eax
  cmova ecx, eax
  mov r8d, eax
  sub r8d, ecx                                    ; how many move
  mov r9d, ecx
  mov eax, [rbx + con_t.row]
  call line_at
  mov eax, [rbx + con_t.col]
  lea rdi, [rdi + rax * 2]
  push rsi
  lea rsi, [rdi + r9 * 2]
  mov ecx, r8d
  rep movsw
  pop rsi
  mov ecx, r9d
  jmp blank
.letters_in:                                      ; room for letters at the cursor
  mov eax, COLS
  sub eax, [rbx + con_t.col]
  cmp ecx, eax
  cmova ecx, eax
  mov r8d, eax
  sub r8d, ecx
  mov r9d, ecx
  mov eax, [rbx + con_t.row]
  call line_at
.room:
  dec r8d
  js .roomy
  mov eax, [rbx + con_t.col]
  add eax, r8d
  mov dx, [rdi + rax * 2]
  add eax, r9d
  mov [rdi + rax * 2], dx
  jmp .room
.roomy:
  mov eax, [rbx + con_t.col]
  lea rdi, [rdi + rax * 2]
  mov ecx, r9d
  jmp blank
.rub:
  mov eax, COLS
  sub eax, [rbx + con_t.col]
  cmp ecx, eax
  cmova ecx, eax
  mov eax, [rbx + con_t.row]
  call line_at
  mov eax, [rbx + con_t.col]
  lea rdi, [rdi + rax * 2]
  jmp blank
.region:
  dec ecx
  mov edx, ROWS
  cmp dword [rbx + con_t.args_n], 1
  jb .bottom
  mov eax, [rbx + con_t.args + 4]
  test eax, eax
  jz .bottom
  cmp eax, edx
  cmovb edx, eax
.bottom:
  dec edx
  cmp ecx, edx
  jae .ret
  mov [rbx + con_t.high], ecx
  mov [rbx + con_t.low], edx
  mov dword [rbx + con_t.row], 0
  mov dword [rbx + con_t.col], 0
  ret
.switch_on:
  mov edx, 1
  jmp .switch
.switch_off:
  xor edx, edx
.switch:
  cmp dword [rbx + con_t.asks], 0
  je .ret
  mov ecx, [rbx + con_t.args]
  cmp ecx, 1
  je .arrows
  cmp ecx, 25
  jne .ret
  xor edx, 1
  mov [rbx + con_t.hides], edx
  ret
.arrows:
  mov [rbx + con_t.keys], edx
  ret
.looks:                                           ; how letters look from here on
  xor ecx, ecx
.look:
  mov eax, [rbx + con_t.args + rcx * 4]
  mov edx, [rbx + con_t.look]
  test eax, eax
  jz .usual
  cmp eax, 1
  je .bold
  cmp eax, 4
  je .underlined
  cmp eax, 7
  je .turned
  cmp eax, 22
  je .notbold
  cmp eax, 24
  je .notlined
  cmp eax, 27
  je .notturned
  jmp .looked
.usual:
  xor edx, edx
  jmp .looked
.bold:
  or edx, AT_BOLD
  jmp .looked
.underlined:
  or edx, AT_LINE
  jmp .looked
.turned:
  or edx, AT_TURNED
  jmp .looked
.notbold:
  and edx, ~AT_BOLD
  jmp .looked
.notlined:
  and edx, ~AT_LINE
  jmp .looked
.notturned:
  and edx, ~AT_TURNED
.looked:
  mov [rbx + con_t.look], edx
  inc ecx
  cmp ecx, [rbx + con_t.args_n]
  jbe .look
  ret

; ── typing ────────────────────────────────────────────────────────────────────────────────────
; type(rcx = page_t, edx = a byte) -> eax = 1: the machine will get it; 0: there is no room yet
type:
  mov eax, [rcx + page_t.keys_in]
  mov r8d, eax
  sub r8d, [rcx + page_t.keys_out]
  cmp r8d, PAGE_KEYS
  jae .full
  mov r8d, eax
  and r8d, PAGE_KEYS - 1
  mov [rcx + page_t.keys + r8], dl
  inc eax
  mov [rcx + page_t.keys_in], eax
  mov eax, 1
  ret
.full:
  xor eax, eax
  ret

; con_char(ecx = a machine, edx = a letter): typed on its console
FN con_char, 32, rbx
  MACH rbx, ecx
  mov rcx, [rbx + mach_t.page]
  test rcx, rcx
  jz .out
  cmp edx, 0xff                                   ; (the serial line has bytes)
  ja .out
  call type
  mov rax, [rbx + mach_t.con]
  test rax, rax
  jz .out
  and dword [rax + con_t.up], 0                   ; (the end is seen again)
.out:
FNEND

; con_key(ecx = a machine, edx = a key) -> eax = 1: it is the console's
FN con_key, 32 + 16, rbx, rsi, rdi
  mov esi, edx
  MACH rbx, ecx
  mov edi, ecx
  mov ecx, VK_CONTROL
  call GetKeyState
  mov [rsp + 40], ax
  mov ecx, VK_SHIFT
  call GetKeyState
  mov [rsp + 42], ax
  test ax, ax
  jns .notshift
  cmp esi, 0x2d                                   ; Shift+Ins, Ctrl+Shift+V: paste
  je .paste
  test word [rsp + 40], 0x8000
  jz .notshift
  cmp esi, 'V'
  je .paste
  cmp esi, 'C'
  je .copy
.notshift:
  mov rax, [rbx + mach_t.con]
  test rax, rax
  jz .out
  cmp esi, 0x21                                   ; Page Up, Page Down: scroll
  je .pageup
  cmp esi, 0x22
  je .pagedown
  lea rcx, [arrows]
.arrow:
  movzx edx, byte [rcx]
  test edx, edx
  jz .out
  cmp edx, esi
  je .this
  add rcx, 2
  jmp .arrow
.this:
  movzx esi, byte [rcx + 1]
  cmp esi, 0x7f
  je .one
  and dword [rax + con_t.up], 0
  mov edi, '['
  mov ecx, 'O'
  cmp dword [rax + con_t.keys], 0
  cmovne edi, ecx
  mov rbx, [rbx + mach_t.page]
  mov rcx, rbx
  mov edx, 27
  call type
  mov rcx, rbx
  mov edx, edi
  call type
  mov rcx, rbx
  mov edx, esi
  call type
  jmp .out
.one:
  mov ecx, edi
  mov edx, esi
  call con_char
  jmp .out
.pageup:
  mov rax, [fr_now]
  mov ecx, [rax + frame_t.seen + PART * 16 + box_t.t]
  sub ecx, [rax + frame_t.seen + PART * 16 + box_t.b]
  jmp .scroll
.pagedown:
  mov rax, [fr_now]
  mov ecx, [rax + frame_t.seen + PART * 16 + box_t.b]
  sub ecx, [rax + frame_t.seen + PART * 16 + box_t.t]
.scroll:
  add ecx, [rax + frame_t.scroll + PART * 4]
  mov edx, 0
  cmovs ecx, edx
  mov edx, [rax + frame_t.ends + PART * 4]
  cmp ecx, edx
  cmovg ecx, edx
  mov [rax + frame_t.scroll + PART * 4], ecx
  jmp .out
.paste:
  mov edx, edi
  call do_CONPASTE
  jmp .out
.copy:
  mov edx, edi
  call do_CONCOPY
.out:
  mov eax, 1
FNEND
section .rdata
arrows: db VK_UP, 'A', VK_DOWN, 'B', VK_RIGHT, 'C', VK_LEFT, 'D', VK_HOME, 'H', VK_END, 'F', VK_DELETE, 0x7f, 0
section .text

; con_more(ecx = a machine): of what was pasted, as much as the machine has room for (mach_clock)
FN con_more, 32, rbx, rsi, rdi
  MACH rbx, ecx
  mov rsi, [rbx + mach_t.con]
  test rsi, rsi
  jz .out
  mov rdi, [rsi + con_t.paste_at]
  test rdi, rdi
  jz .out
.letter:
  movzx edx, word [rdi]
  test edx, edx
  jz .done
  cmp edx, 10                                     ; (Windows' line ends: the Enter key alone)
  je .next
  cmp edx, 0xff
  ja .next
  mov rcx, [rbx + mach_t.page]
  call type
  test eax, eax
  jz .later
.next:
  add rdi, 2
  jmp .letter
.later:
  mov [rsi + con_t.paste_at], rdi
  OUT
.done:
  mov rcx, [rsi + con_t.paste]
  and qword [rsi + con_t.paste], 0
  and qword [rsi + con_t.paste_at], 0
  call os_vfree
.out:
FNEND

; do_CONPASTE(edx = a machine): Windows' clipboard, typed
FN do_CONPASTE, 32, rbx, rsi
  mov ebx, edx
  mov ecx, edx
  call con_of
  mov rsi, rax
  test rax, rax
  jz .out
  cmp qword [rsi + con_t.paste], 0                ; (one after the other)
  jne .out
  call clip_get                                   ; -> rax = its text, for os_vfree, or 0
  test rax, rax
  jz .out
  mov [rsi + con_t.paste], rax
  mov [rsi + con_t.paste_at], rax
  and dword [rsi + con_t.up], 0
  mov ecx, ebx
  call con_more
.out:
FNEND

; do_CONCOPY(edx = a machine): what is chosen, or all there is, into Windows' clipboard
FN do_CONCOPY, 32, rbx, rsi, rdi, r12, r13
  mov ecx, edx
  call con_of
  mov rbx, rax
  test rax, rax
  jz .out
  call chosen                                     ; -> esi = the first letter, edi = behind the last
  cmp esi, edi
  jne .some
  call first_line
  mov esi, eax
  shl esi, 7
  mov edi, [rbx + con_t.last]
  inc edi
  shl edi, 7
.some:
  mov r12d, esi
  mov r13d, edi
  mov eax, r13d
  shr eax, 7
  mov ecx, r12d
  shr ecx, 7
  sub eax, ecx
  inc eax
  imul ecx, eax, (COLS + 2) * 2
  add ecx, 16
  call os_valloc
  test rax, rax
  jz .out
  mov rsi, rax                                    ; the text, and where it goes on
  mov r9, rax
.line:
  mov eax, r12d
  shr eax, 7
  call line_no
  mov edx, r12d
  and edx, 127                                    ; from this column
  mov ecx, COLS                                   ;   to before this one
  mov eax, r12d
  or eax, 127
  cmp r13d, eax
  ja .whole
  mov ecx, r13d
  and ecx, 127
  mov eax, COLS
  cmp ecx, eax
  cmova ecx, eax
.whole:
  call line_text                                  ; (blanks at the end of a line are none)
  mov eax, r12d
  or eax, 127
  inc eax
  mov r12d, eax
  cmp r13d, eax
  jbe .end
  mov dword [r9], 13 | 10 << 16
  add r9, 4
  jmp .line
.end:
  and dword [r9], 0
  mov rcx, rsi
  call clip_put
  mov rcx, rsi
  call os_vfree
.out:
FNEND

; line_text(rdi = a line's letters, edx = from, ecx = to before this column, r9 = where to) -> r9 = its end: without the blanks at
; its end (keeps rbx, rsi, r12 on)
line_text:
  mov r10, r9
.letter:
  cmp edx, ecx
  jae .out
  movzx eax, byte [rdi + rdx * 2]
  inc edx
  call uni
  mov [r9], ax
  add r9, 2
  cmp eax, ' '
  je .letter
  mov r10, r9
  jmp .letter
.out:
  mov r9, r10
  ret

; uni(eax = a letter as it is kept) -> eax = as Windows has it (keeps the rest)
uni:
  test eax, eax
  jz .blank
  cmp eax, 31
  ja .out
  push rcx
  lea rcx, [lines]
  movzx eax, word [rcx + rax * 2 - 2]
  pop rcx
.out:
  ret
.blank:
  mov eax, ' '
  ret

; first_line(rbx = con_t) -> eax = the first line that is still there
first_line:
  mov eax, [rbx + con_t.top]
  sub eax, LINES - ROWS
  mov ecx, 0
  cmovs eax, ecx
  ret

; chosen(rbx = con_t) -> esi, edi = the first letter that is chosen, and the one behind the last
chosen:
  mov esi, [rbx + con_t.from]
  mov edi, [rbx + con_t.to]
  cmp esi, edi
  jbe .out
  xchg esi, edi
.out:
  ret

; ── the tab ───────────────────────────────────────────────────────────────────────────────────
; do_CON(edx = a machine): its console's tab, right behind its screen's
FN do_CON, 32, rbx
  mov ebx, edx
  lea ecx, [rdx + TAB_CON]
  call tab_find
  test rax, rax
  jnz .show
  lea ecx, [rbx + TAB_SCREEN]
  call tab_find
  test rax, rax
  jz .show
  mov rcx, rax
  inc edx
  lea r8d, [rbx + TAB_CON]
  call tab_put
.show:
  lea ecx, [rbx + TAB_CON]
  call tab_show
FNEND

; con_paint(rcx = box_t, edx = a machine)
FN con_paint, 32 + 16, rbx, rsi, rdi, r12, r13, r14
  BOXCOPY view, rcx
  mov esi, edx
  CUT t, row, view, 44
  PAD row, row, 10, 6
  mov ecx, esi
  call con_of
  mov rbx, rax
  ; its tools
  xor edi, edi
  test rbx, rbx
  jz .tools
  mov edi, [rbx + con_t.from]
  sub edi, [rbx + con_t.to]
.tools:
  LEAW rdx, "Copy all"
  LEAW rax, "Copy"
  test edi, edi
  cmovnz rdx, rax
  mov r9d, esi
  shl r9d, 16
  or r9d, CMD_CONCOPY
  mov r8d, IC_COPY | K_BARE | K_TAB13
  lea rcx, [row]
  call k_button_l
  mov r9d, esi
  shl r9d, 16
  or r9d, CMD_CONPASTE
  LEAW rdx, "Paste"
  mov r8d, IC_NOTE | K_BARE | K_TAB13
  lea rcx, [row]
  call k_button_l
  SKIP l, row, 14
  SKIP r, row, 6
  lea rax, [w_says]
  TEXT row, T_SMALL | T_RIGHT, C_TX2, rax
  FILL view, CON_BACK
  test rbx, rbx
  jz .out
  ; a line's height and a letter's width
  PX eax, 19
  mov [line_h], eax
  mov edx, T_CON
  call tx_64
  shl eax, 16 - 6
  mov [cell_w], eax
  ; how high all is, and how far it is scrolled
  call first_line
  mov r12d, eax                                   ; the first line
  mov r13d, [rbx + con_t.last]
  mov ecx, [rbx + con_t.top]
  add ecx, [rbx + con_t.row]
  cmp r13d, ecx
  cmovb r13d, ecx                                 ; the last one
  mov eax, r13d
  sub eax, r12d
  inc eax
  imul eax, [line_h]
  PX ecx, 28
  add eax, ecx
  mov r14d, eax                                   ; all of it
  mov ecx, [view + box_t.b]
  sub ecx, [view + box_t.t]
  sub eax, ecx
  mov ecx, 0
  cmovs eax, ecx                                  ; where it is at its end
  mov rdi, [fr_now]
  lea ecx, [rsi + 1]
  cmp [rdi + frame_t.machine], ecx                ; (another one was in this window until now)
  je .same
  mov [rdi + frame_t.machine], ecx
  mov edx, [rbx + con_t.at]
  jmp .mine
.same:
  mov edx, [rdi + frame_t.scroll + PART * 4]
  cmp edx, [rbx + con_t.at]                       ; it was scrolled since the last paint: to the end, or not?
  je .mine
  mov ecx, [rdi + frame_t.ends + PART * 4]
  sub ecx, edx
  cmp ecx, 1
  setg cl
  movzx ecx, cl
  mov [rbx + con_t.up], ecx
.mine:
  cmp dword [rbx + con_t.up], 0
  cmove edx, eax                                  ; at the end: it stays there
  cmp edx, eax
  cmovg edx, eax
  mov [rbx + con_t.at], edx
  mov [rdi + frame_t.scroll + PART * 4], edx
  lea rcx, [view]
  mov edx, ID(CONTEXT, 0)
  mov eax, esi
  shl eax, 16
  or edx, eax
  ZONE rcx, edx, Z_DRAG | Z_NOKEYS
  BOXCOPY part, view
  lea rcx, [part]
  mov edx, PART
  call sc_begin
  mov [frame_of], rdi
  PX eax, 18
  add eax, [part + box_t.l]
  mov [text_x], eax
  PX eax, 14
  add eax, [part + box_t.t]
  mov [text_y], eax
  mov eax, r14d
  add [part + box_t.t], eax                       ; (sc_end's: this is where it ends)
  ; the lines that are seen
  mov eax, [view + box_t.t]
  sub eax, [text_y]
  cdq
  idiv dword [line_h]
  xor ecx, ecx
  test eax, eax
  cmovs eax, ecx
  add r12d, eax                                   ; from this one on
.line:
  cmp r12d, r13d
  ja .lined
  call first_line
  mov ecx, r12d
  sub ecx, eax
  imul ecx, [line_h]
  add ecx, [text_y]
  cmp ecx, [view + box_t.b]
  jge .lined
  mov [cell + box_t.t], ecx
  add ecx, [line_h]
  mov [cell + box_t.b], ecx
  mov ecx, r12d
  call line_paint
  inc r12d
  jmp .line
.lined:
  lea rcx, [part]
  call sc_end
.out:
FNEND

; col_x(eax = a column) -> eax = where it is, pixels
col_x:
  push rcx
  mov ecx, [cell_w]
  imul rcx, rax
  add rcx, 0x8000
  shr rcx, 16
  mov eax, ecx
  add eax, [text_x]
  pop rcx
  ret

; line_paint(ecx = a line; rbx = con_t): in cell's height
FN line_paint, 32 + 32, rsi, rdi, r12, r13, r14, r15
  mov r15d, ecx
  mov eax, ecx
  call line_no
  mov r14, rdi                                    ; its letters
  ; what is chosen in it
  call chosen
  mov eax, r15d
  shl eax, 7
  mov ecx, eax
  mov edx, eax
  cmp esi, eax
  cmova ecx, esi                                  ; from
  add edx, COLS
  cmp edi, edx
  cmovb edx, edi                                  ;   to
  cmp ecx, edx
  jae .notchosen
  sub ecx, eax
  sub edx, eax
  mov eax, ecx
  call col_x
  mov [cell + box_t.l], eax
  mov eax, edx
  call col_x
  mov [cell + box_t.r], eax
  FILL cell, CON_CHOSEN
.notchosen:
  xor r12d, r12d                                  ; a run of letters that look the same: from here
.run:
  cmp r12d, COLS
  jae .runs
  movzx r13d, byte [r14 + r12 * 2 + 1]
  lea rdi, [run_text]
  mov esi, r12d
  xor r8d, r8d                                    ; 1: it isn't all blank
.letter:
  movzx eax, byte [r14 + rsi * 2]
  call uni
  stosw
  cmp eax, ' '
  je .blank
  mov r8d, 1
.blank:
  inc esi
  cmp esi, COLS
  jae .ends
  movzx eax, byte [r14 + rsi * 2 + 1]
  cmp eax, r13d
  je .letter
.ends:
  mov word [rdi], 0
  mov [rsp + 40], r8d
  mov eax, r12d
  call col_x
  mov [cell + box_t.l], eax
  mov eax, esi
  call col_x
  mov [cell + box_t.r], eax
  mov edi, CON_TEXT
  mov eax, CON_BOLD
  test r13d, AT_BOLD
  cmovnz edi, eax
  test r13d, AT_TURNED
  jz .plain
  FILL cell, edi
  mov edi, CON_BACK
.plain:
  cmp dword [rsp + 40], 0
  je .drawn
  call trim
  add dword [cell + box_t.r], 1000                ; (never cut short)
  lea rax, [run_text]
  TEXT cell, T_CON, edi, rax
  test r13d, AT_LINE
  jz .drawn
  BOXCOPY mark, cell
  add eax, [mark + box_t.l]
  mov [mark + box_t.r], eax
  CUT b, mark, mark, 1
  FILL mark, edi
.drawn:
  mov r12d, esi
  jmp .run
.runs:                                            ; the cursor: a block, or a frame while the keys go elsewhere
  cmp dword [rbx + con_t.hides], 0
  jne .out
  mov eax, [rbx + con_t.top]
  add eax, [rbx + con_t.row]
  cmp eax, r15d
  jne .out
  mov esi, [rbx + con_t.col]
  mov eax, esi
  call col_x
  mov [cell + box_t.l], eax
  lea eax, [rsi + 1]
  call col_x
  mov [cell + box_t.r], eax
  mov rax, [fr_now]
  test dword [rax + frame_t.flags], FL_ACTIVE
  jnz .block
  RING cell, CON_TEXT
  OUT
.block:
  FILL cell, CON_TEXT
  movzx eax, byte [r14 + rsi * 2]
  call uni
  cmp eax, ' '
  je .out
  mov [run_text], eax
  add dword [cell + box_t.r], 1000
  lea rax, [run_text]
  TEXT cell, T_CON, CON_BACK, rax
.out:
FNEND

; trim: the blanks at run_text's end go
trim:
  lea rcx, [run_text]
  mov rdx, rcx
.letter:
  movzx eax, word [rcx]
  add rcx, 2
  test eax, eax
  jz .out
  cmp eax, ' '
  je .letter
  mov rdx, rcx
  jmp .letter
.out:
  mov word [rdx], 0
  ret

; do_CONTEXT(rcx = frame, edx = a machine, r8d = A_*): the mouse on the text: letters are chosen
FN do_CONTEXT, 32, rbx, rsi, rdi
  mov rdi, rcx
  mov esi, r8d
  MACH rax, edx
  mov rbx, [rax + mach_t.con]
  test rbx, rbx
  jz .out
  cmp esi, A_MOVE
  ja .out
  call first_line
  mov r8d, eax
  mov eax, [rdi + frame_t.my]                     ; the line
  sub eax, [text_y]
  jns .below
  xor eax, eax
.below:
  xor edx, edx
  div dword [line_h]
  add eax, r8d
  cmp eax, [rbx + con_t.last]
  jbe .line
  mov eax, [rbx + con_t.last]
.line:
  mov r8d, eax
  shl r8d, 7
  mov eax, [rdi + frame_t.mx]                     ; and between which letters
  sub eax, [text_x]
  jns .right
  xor eax, eax
.right:
  shl rax, 16
  mov ecx, [cell_w]
  mov edx, ecx
  shr edx, 1
  add rax, rdx
  xor edx, edx
  div rcx
  mov ecx, COLS
  cmp eax, ecx
  cmova eax, ecx
  add r8d, eax
  mov [rbx + con_t.to], r8d
  cmp esi, A_DOWN
  jne .out
  mov [rbx + con_t.from], r8d
.out:
FNEND
STEPS_OVER                                        ; (steps.inc)
