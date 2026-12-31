;
; kit.asm - the interface's parts: cutting up a page, buttons and the other controls, parts that scroll
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  Nothing here is kept between two paints.  A page's routine cuts its box into smaller ones, and
;  draws a control into one by calling it; the control draws itself as its state is, and says
;  where it is and which command a click on it is (zone).  What the pointer is on, what is held
;  down, and where the keyboard is, is the frame's (frame.asm).
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%define KIT_HERE 1
%include "ui.inc"
%include "icons.inc"

global s_letters
global cut_l, cut_t, cut_r, cut_b, cut_lp, cut_tp, cut_rp, cut_bp, box_pad, box_middle, k_away
global s_start, s_new, s_add, s_num, s_end, s_gb
global zone, k_button, k_button_l, k_button_r, k_button_w, k_card, k_toggle, k_slider, k_segs, k_combo, k_bars, k_dot
global k_row, k_ctl, k_over, k_off_begin, k_off_end, sc_begin, sc_end, sc_drag, k_slid

extern fr_now, fr_down_zone

S_BYTES   equ 256 << 10

section .bss
alignb 16
s_at:     resq 1                                  ; where the text being put together goes on,
s_from:   resq 1                                  ;   and where it began
k_away:   resd 4                                  ; what SKIP cuts off
k_ctl:    resd 4                                  ; k_row's: where its control goes
k_off:    resd 1                                  ; 1: what is drawn can't be used now
k_grip:   resd 1                                  ; where in a scroll bar's handle the pointer holds it
sc_clip:  resq SCROLLS                            ; the clip around each scrolled part
sc_top:   resd SCROLLS
sc_now:   resd 1
sc_in:    resd 1                                  ; 1: between sc_begin and sc_end
BOXES b, c, t
btn_pad:  resd 1                                  ; btn_sizes'
btn_gap:  resd 1
btn_arrow: resd 1
s_buf_ptr: array S_BYTES

section .text

; ── cutting ───────────────────────────────────────────────────────────────────────────────────
; cut_l, cut_t, cut_r, cut_b(rcx = a box, rdx = from which, r8d = how much, units): the box gets the left, upper,
; right or lower part, the other keeps the rest; both the same box: it is that part.  With a p: r8d in pixels
%macro CUTTER 5                                   ; name, the side it is cut from, the opposite one, add or sub, g or l
%1:
  PX r8d, r8d
%{1}p:
  movups xmm0, [rdx]
  mov eax, [rdx + box_t.%2]
  %4 eax, r8d
  cmp eax, [rdx + box_t.%3]                       ; (not past its other end)
  cmov%5 eax, [rdx + box_t.%3]
  mov [rdx + box_t.%2], eax
  movups [rcx], xmm0
  mov [rcx + box_t.%3], eax
  ret
%endmacro
CUTTER cut_l, l, r, add, g
CUTTER cut_t, t, b, add, g
CUTTER cut_r, r, l, sub, l
CUTTER cut_b, b, t, sub, l

; box_pad(rcx = a box, rdx = from which, r8d = across, r9d = down, units): smaller by that on each side
box_pad:
  PX r8d, r8d
  PX r9d, r9d
  mov eax, [rdx + box_t.l]
  add eax, r8d
  mov r10d, [rdx + box_t.r]
  sub r10d, r8d
  mov [rcx + box_t.l], eax
  mov [rcx + box_t.r], r10d
  mov eax, [rdx + box_t.t]
  add eax, r9d
  mov r10d, [rdx + box_t.b]
  sub r10d, r9d
  mov [rcx + box_t.t], eax
  mov [rcx + box_t.b], r10d
  ret

; box_middle(rcx = a box, rdx = in which, r8d = how wide, r9d = how high, units; 0: as wide or high as that): in its middle
box_middle:
  movups xmm0, [rdx]
  movups [rcx], xmm0
  test r8d, r8d
  jz .high
  PX r8d, r8d
  mov eax, [rcx + box_t.l]
  add eax, [rcx + box_t.r]
  sub eax, r8d
  sar eax, 1
  mov [rcx + box_t.l], eax
  add eax, r8d
  mov [rcx + box_t.r], eax
.high:
  test r9d, r9d
  jz .out
  PX r9d, r9d
  mov eax, [rcx + box_t.t]
  add eax, [rcx + box_t.b]
  sub eax, r9d
  sar eax, 1
  mov [rcx + box_t.t], eax
  add eax, r9d
  mov [rcx + box_t.b], eax
.out:
  ret

; ── texts put together ────────────────────────────────────────────────────────────────────────
s_start:                                          ; (a paint begins: the last one's are gone)
  mov rax, [s_buf_ptr]
  mov [s_at], rax
  mov [s_from], rax
  ret
s_new:
  mov rax, [s_at]
  mov rcx, [s_buf_ptr]
  lea rcx, [rcx + S_BYTES - 8192]
  cmp rax, rcx
  jb .room
  mov rax, [s_buf_ptr]
  mov [s_at], rax
.room:
  mov [s_from], rax
  ret
; s_add(rcx = text): behind what is there, at most to the buffer's end
s_add:
  mov rdx, [s_at]
  mov r8, [s_buf_ptr]
  lea r8, [r8 + S_BYTES - 8]
.letter:
  movzx eax, word [rcx]
  test eax, eax
  jz .out
  cmp rdx, r8
  jae .out
  mov [rdx], ax
  add rcx, 2
  add rdx, 2
  jmp .letter
.out:
  mov [s_at], rdx
  ret
; s_letters(rsi = a text in UTF-8, NUL-terminated) -> rsi behind it: S_ADD "text"
s_letters:
  mov rdx, [s_at]
  mov r8, [s_buf_ptr]
  lea r8, [r8 + S_BYTES - 8]
  jmp .letter
.put:
  cmp rdx, r8
  jae .letter
  mov [rdx], ax
  add rdx, 2
.letter:
  movzx eax, byte [rsi]
  inc rsi
  test al, al
  jz s_add.out
  jns .put
  mov ecx, eax                                    ; 110xxxxx, 1110xxxx: one or two bytes with six
                                                  ; bits more follow
  and eax, 31
.more:
  shl eax, 6
  movzx r9d, byte [rsi]
  inc rsi
  and r9d, 63
  or eax, r9d
  add ecx, ecx
  test cl, 0x40
  jnz .more
  jmp .put
; s_num(ecx = a number, signed)
s_num:
  sub rsp, 40
  mov eax, ecx
  lea r8, [rsp + 38]
  mov word [r8], 0
  mov r9d, ecx
  test eax, eax
  jns .digit
  neg eax
.digit:
  xor edx, edx
  mov ecx, 10
  div ecx
  add edx, '0'
  sub r8, 2
  mov [r8], dx
  test eax, eax
  jnz .digit
  test r9d, r9d
  jns .put
  sub r8, 2
  mov word [r8], 0x2212                           ; (a true minus)
.put:
  mov rcx, r8
  call s_add
  add rsp, 40
  ret
; s_gb(rcx = bytes): as 8.6 GB, 34 MB or 12 KB (GB: 2^30, as Windows counts)
s_gb:
  sub rsp, 40
  mov rax, rcx
  shr rcx, 20
  cmp ecx, 1000
  jb .small
  imul rax, rcx, 10
  shr rax, 10
  xor edx, edx
  mov ecx, 10
  div ecx
  mov [rsp + 32], edx
  mov ecx, eax
  call s_num
  cmp dword [rsp + 32], 0
  je .gb
  S_ADD "."
  mov ecx, [rsp + 32]
  call s_num
.gb:
  S_ADD " GB"
  add rsp, 40
  ret
.small:
  test ecx, ecx
  jz .kb
  call s_num
  S_ADD " MB"
  add rsp, 40
  ret
.kb:
  add rax, 1023
  shr rax, 10
  mov ecx, eax
  call s_num
  S_ADD " KB"
  add rsp, 40
  ret
; s_end() -> rax = the text
s_end:
  mov rdx, [s_at]
  mov word [rdx], 0
  add rdx, 2
  mov [s_at], rdx
  mov rax, [s_from]
  ret

; ── zones ─────────────────────────────────────────────────────────────────────────────────────
; zone(rcx = box_t, edx = id, r8d = Z_*) -> eax = IS_*, r11 = its zone_t, for what else belongs to it, or 0: a click in the
; box, as far as it is seen, is that command
zone:
  xor eax, eax
  xor r11d, r11d
  cmp [k_off], eax
  jne .none
  mov r10, [fr_now]
  mov eax, [r10 + frame_t.zones_n]
  cmp eax, ZONES
  jae .full
  inc dword [r10 + frame_t.zones_n]
  imul r11d, eax, zone_t_size
  add r11, [r10 + frame_t.zones]
  movups xmm0, [rcx]
  pmovsxwd xmm1, [clip_now]
  movaps xmm2, xmm0
  pmaxsd xmm0, xmm1
  pminsd xmm2, xmm1
  pblendw xmm0, xmm2, 0xf0
  movups [r11 + zone_t.box], xmm0
  mov [r11 + zone_t.id], edx
  mov [r11 + zone_t.flags], r8d
  and qword [r11 + zone_t.data], 0
.full:
  xor eax, eax
  cmp [r10 + frame_t.hot], edx
  jne .cold
  or eax, IS_HOT
.cold:
  cmp [r10 + frame_t.down], edx
  jne .up
  or eax, IS_DOWN
.up:
  cmp [r10 + frame_t.focus], edx
  jne .none
  test dword [r10 + frame_t.flags], FL_KEYS
  jz .none
  or eax, IS_FOCUS
  test dword [r10 + frame_t.flags], FL_SEEK
  jnz .seek
.none:
  ret
.seek:                                            ; the keyboard has just come here: if this is in a part that
  and dword [r10 + frame_t.flags], ~FL_SEEK       ; scrolls, and not in sight there, that part scrolls to it, and
  cmp dword [sc_in], 0                            ; all is painted once more
  je .none
  push rax
  push rbx
  push rdx
  mov ebx, [sc_now]
  shl ebx, 4
  mov edx, [rcx + box_t.t]
  sub edx, [r10 + rbx + frame_t.seen + box_t.t]
  js .scroll
  mov edx, [rcx + box_t.b]
  sub edx, [r10 + rbx + frame_t.seen + box_t.b]
  jle .insight
.scroll:
  shr ebx, 2
  xor eax, eax
  add edx, [r10 + rbx + frame_t.scroll]
  cmovs edx, eax
  mov [r10 + rbx + frame_t.scroll], edx
  or dword [r10 + frame_t.flags], FL_AGAIN
.insight:
  pop rdx
  pop rbx
  pop rax
  ret

k_off_begin:                                      ; from here to k_off_end: faint, and not to be clicked
  mov dword [k_off], 1
  mov dword [v_fade], 115
  ret
k_off_end:
  mov dword [k_off], 0
  mov dword [v_fade], 256
  ret

; k_over(rcx = box_t, edx = IS_*, r8d = its corners' radius): what a control has over it while the pointer is on it or it is
; held down, and the ring around it when the keyboard is on it
FN k_over, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  test esi, IS_HOT
  jz .focus
  mov edx, C_SUB
  xor r9d, r9d
  call d_box
  test esi, IS_DOWN
  jz .focus
  FILL rbx, C_SUB, edi
.focus:
  test esi, IS_FOCUS
  jz .out
  PAD t, rbx, -2, -2
  add edi, 2
  RING t, C_TX, edi, 2
.out:
FNEND

; ── buttons ───────────────────────────────────────────────────────────────────────────────────
; its parts' measures, by its kind (ebx = style): esi = the icon's size, edi = the text's style; btn = the room at its ends,
; between two parts, and the arrow's size (uses rax)
btn_sizes:
  mov esi, 18
  mov edi, T_BODY
  mov eax, T_BOLD
  test ebx, K_ACC
  cmovnz edi, eax
  mov dword [btn_pad], 12
  mov dword [btn_gap], 8
  mov dword [btn_arrow], 14
  test ebx, K_TAB13 | K_SMALL
  jz .out
  mov dword [btn_pad], 7
  mov dword [btn_gap], 7
  mov dword [btn_arrow], 11
  mov edi, T_TAB
  test ebx, K_SMALL
  jz .out
  mov dword [btn_pad], 10
  mov esi, 15
  mov edi, T_SMALL
.out:
  ret

; k_button_w(rdx = text or 0, r8d = IC_* | K_*) -> eax = how wide the button is, pixels
FN k_button_w, 32, rbx, rsi, rdi, r12
  mov ebx, r8d
  mov r12, rdx
  test ebx, K_ICON
  jz .own
  xor r12d, r12d
.own:
  call btn_sizes
  mov ecx, [btn_pad]                              ; units
  add ecx, ecx
  test r12, r12
  jnz .words
  mov ecx, 16                                     ; an icon alone: 34 wide
  test ebx, K_DROP
  jz .icon
  add ecx, [btn_arrow]
  add ecx, 3
  jmp .icon
.words:
  test bl, bl
  jz .drop
  add ecx, [btn_gap]
.drop:
  test ebx, K_DROP
  jz .icon
  add ecx, [btn_arrow]
  add ecx, [btn_gap]
.icon:
  test bl, bl
  jz .sum
  add ecx, esi
.sum:
  PX ecx, ecx
  mov esi, ecx
  test r12, r12
  jz .out
  mov rcx, r12
  mov edx, edi
  call tx_width
  add esi, eax
.out:
  mov eax, esi
FNEND

; k_button_l, k_button_r(rcx = a row, rdx = text or 0, r8d = IC_* | K_*, r9d = id): a button at its left or right end, and 8
; units of room next to it (none in a row of tools)
%macro BUTTON_AT 1
FN k_button_%1, 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12d, r9d
  call k_button_w
  CUTP %1, b, rbx, eax
  test edi, K_TAB13
  jnz %%near
  SKIP %1, rbx, 8
%%near:
  lea rcx, [b]
  mov rdx, rsi
  mov r8d, edi
  mov r9d, r12d
  call k_button
FNEND
%endmacro
BUTTON_AT l
BUTTON_AT r

; k_button(rcx = box_t, rdx = text or 0, r8d = IC_* | K_*, r9d = id)
FN k_button, 32 + 32, rbx, rsi, rdi, r12, r13, r14
  mov r12, rcx
  mov r13, rdx
  mov ebx, r8d
  mov edx, r9d
  xor r8d, r8d
  mov eax, Z_TIP
  test ebx, K_ICON
  cmovnz r8d, eax
  call zone
  mov r14d, eax                                   ; its state
  test ebx, K_ICON
  jz .shape
  test r11, r11
  jz .notip
  mov [r11 + zone_t.data], r13
.notip:
  xor r13d, r13d
.shape:
  test ebx, K_BARE
  jnz .over
  test ebx, K_ACC
  jnz .accent
  FILL r12, C_CTL, 5
  RING r12, C_CTLEDGE, 5
  jmp .over
.accent:
  FILL r12, C_ACC, 5
.over:
  OVER r12, r14d, 5
  call btn_sizes
  mov r14d, C_TX
  mov eax, C_ACCTX
  test ebx, K_ACC
  cmovnz r14d, eax
  ; its parts, next to each other in its middle
  BOXCOPY c, r12
  test ebx, K_LEFT
  jz .middle
  SKIP l, c, 11
  jmp .icon
.middle:
  mov rdx, r13
  mov r8d, ebx
  call k_button_w
  mov ecx, [c + box_t.r]
  sub ecx, [c + box_t.l]
  sub ecx, eax
  sar ecx, 1
  add [c + box_t.l], ecx                          ; (a button that is wider than it needs to be)
  mov eax, [btn_pad]
  mov ecx, 8
  test r13, r13
  cmovz eax, ecx
  PX eax, eax
  add [c + box_t.l], eax
.icon:
  test bl, bl
  jz .text
  CUT l, t, c, esi
  movzx edx, bl
  ICON_IN t, edx, esi, r14d
  test r13, r13
  jz .drop3
  SKIP l, c, [btn_gap]
.text:
  test r13, r13
  jz .drop
  mov eax, [r12 + box_t.r]                        ; (not over its border)
  mov [c + box_t.r], eax
  TEXT c, edi, r14d, r13
  add eax, [c + box_t.l]
  mov [c + box_t.l], eax
  SKIP l, c, [btn_gap]
  jmp .drop
.drop3:
  SKIP l, c, 3
.drop:
  test ebx, K_DROP
  jz .out
  CUT l, t, c, [btn_arrow]
  mov r8d, [btn_arrow]
  ICON_IN t, IC_DOWN, r8d, C_TX2
.out:
FNEND

; k_card(rcx = box_t): what a group of things lies on
FN k_card, 32, rbx
  mov rbx, rcx
  FILL rbx, C_CARD2, 7
  RING rbx, C_EDGE, 7
FNEND

; k_dot(rcx = a row, edx = colour): a dot of 7 units at its left, and 6 units of room
FN k_dot, 32, rbx, rsi
  mov rbx, rcx
  mov esi, edx
  CUT l, t, rbx, 7
  MIDDLE t, t, 0, 7
  FILL t, esi, 4
  SKIP l, rbx, 6
FNEND

; ── settings' controls: each at the right of the box it is given ──────────────────────────────
; k_toggle(rcx = box_t, edx = 1: on, r8d = id)
FN k_toggle, 32, rbx, rsi, rdi
  BOXCOPY c, rcx
  mov esi, edx
  mov ebx, r8d
  CUT r, b, c, 40
  MIDDLE b, b, 0, 20
  ZONE b, ebx, 0
  mov edi, eax
  test esi, esi
  jz .off
  FILL b, C_ACC, 10
  OVER b, edi, 10
  SKIP l, b, 24
  CUT l, t, b, 12
  MIDDLE t, t, 0, 12
  FILL t, C_ACCTX, 6
  jmp .word
.off:
  RING b, C_TRACK, 10
  OVER b, edi, 10
  SKIP l, b, 4
  CUT l, t, b, 12
  MIDDLE t, t, 0, 12
  FILL t, C_TX2, 6
.word:
  SKIP r, c, 12
  test esi, esi
  jz .wordoff
  TEXT c, T_BODY | T_RIGHT, C_TX, "On"
  jmp .out
.wordoff:
  TEXT c, T_BODY | T_RIGHT, C_TX, "Off"
.out:
FNEND

; k_slider(rcx = box_t, rdx = its value as a text, r8d = its place, 0 on, r9d = the last place, argument 5 = id): the command
; gets A_DOWN and A_MOVE, and its place from k_slid
FN k_slider, 32 + 16, rbx, rsi, rdi, r12
  BOXCOPY c, rcx
  mov rsi, rdx
  mov edi, r8d
  mov ebx, r9d
  CUT r, b, c, 230
  MIDDLE b, b, 0, 20
  mov r12d, [rsp + %$args + 5 * 8]
  ZONE b, r12d, Z_DRAG
  mov r12d, eax
  MIDDLE t, b, 0, 4
  FILL t, C_TRACK, 2
  PX eax, 20                                      ; the knob's way: its width less than the track's
  mov ecx, [b + box_t.r]
  sub ecx, [b + box_t.l]
  sub ecx, eax
  imul ecx, edi
  test ebx, ebx
  jz .place
  mov eax, ecx
  cdq
  idiv ebx
  mov ecx, eax
.place:
  mov eax, [t + box_t.l]
  add eax, ecx
  mov [t + box_t.r], eax
  FILL t, C_ACC, 2
  mov eax, [t + box_t.r]
  mov [b + box_t.l], eax
  CUT l, t, b, 20
  FILL t, C_CTLEDGE, 10
  mov edi, 5
  mov eax, 4
  test r12d, IS_HOT
  cmovnz edi, eax
  PAD b, t, edi, edi
  FILL b, C_ACC, 6
  and r12d, IS_FOCUS
  OVER t, r12d, 10
  SKIP r, c, 14
  TEXT c, T_BOLD | T_RIGHT, C_TX, rsi
FNEND

; k_slid(rcx = frame, edx = the last place) -> eax = the place where the pointer is, on the slider that is held
k_slid:
  imul r8d, [rcx + frame_t.view + view_t.scale], 20 ; the knob's width, in this window (k_slider)
  add r8d, 0x8000
  sar r8d, 16
  lea r10, [fr_down_zone]
  mov r11d, [r10 + zone_t.box + box_t.r]
  sub r11d, [r10 + zone_t.box + box_t.l]
  sub r11d, r8d                                   ; the knob's way
  jle .first
  sar r8d, 1
  mov eax, [rcx + frame_t.mx]
  sub eax, [r10 + zone_t.box + box_t.l]
  sub eax, r8d
  mov r9d, edx
  imul eax, r9d                                   ; (to the nearest place)
  mov ecx, r11d
  sar ecx, 1
  add eax, ecx
  js .first
  xor edx, edx
  div r11d
  cmp eax, r9d
  cmova eax, r9d
  ret
.first:
  xor eax, eax
  ret

; k_segs(rcx = box_t, rdx = its choices' texts, 0 after the last, r8d = the chosen one, r9d = id: a choice's number is
; added to its argument)
FN k_segs, 32, rbx, rsi, rdi, r12, r13, r14
  BOXCOPY c, rcx
  mov rsi, rdx
  mov edi, r8d
  mov ebx, r9d
  MIDDLE c, c, 0, 32
  ; how wide it is
  PX r12d, 4
  xor r13d, r13d
.wide:
  mov rcx, [rsi + r13 * 8]
  test rcx, rcx
  jz .frame
  call .width
  add r12d, eax
  inc r13d
  jmp .wide
.width:                                           ; (rcx = a choice's text -> eax: as wide as its bold text, at least 38)
  sub rsp, 40
  mov edx, T_BOLD
  call tx_width
  PX ecx, 26
  add eax, ecx
  PX ecx, 38
  cmp eax, ecx
  cmovl eax, ecx
  add rsp, 40
  ret
.frame:
  mov eax, [c + box_t.r]
  sub eax, r12d
  mov [c + box_t.l], eax
  FILL c, C_SUB, 6
  RING c, C_LINE, 6
  PAD c, c, 2, 2
  xor r13d, r13d
.choice:
  mov rcx, [rsi + r13 * 8]
  test rcx, rcx
  jz .out
  call .width
  CUTP l, b, c, eax
  mov edx, r13d
  shl edx, 16
  add edx, ebx
  ZONE b, edx, 0
  mov r14d, eax
  cmp r13d, edi
  jne .other
  FILL b, C_CARD, 4
  RING b, C_CTLEDGE, 4
  mov rax, [rsi + r13 * 8]
  TEXT b, T_BOLD | T_CENTRE, C_TX, rax
  jmp .state
.other:
  mov rax, [rsi + r13 * 8]
  TEXT b, T_BODY | T_CENTRE, C_TX2, rax
.state:
  OVER b, r14d, 4
  inc r13d
  jmp .choice
.out:
FNEND

; k_combo(rcx = box_t, rdx = what is chosen, r8d = id, r9d = how wide, units): opens a menu
FN k_combo, 32, rbx, rsi, rdi
  BOXCOPY c, rcx
  mov rsi, rdx
  mov ebx, r8d
  CUT r, b, c, r9d
  MIDDLE b, b, 0, 34
  ZONE b, ebx, 0
  mov edi, eax
  FILL b, C_CTL, 5
  RING b, C_CTLEDGE, 5
  OVER b, edi, 5
  SKIP l, b, 12
  SKIP r, b, 9
  CUT r, t, b, 14
  ICON_IN t, IC_DOWN, 14, C_TX2
  SKIP r, b, 6
  TEXT b, T_BODY, C_TX, rsi
FNEND

; k_row(rcx = a column, edx = IC_*, r8 = its title, r9 = what it means, or 0): a setting's row from the column's top, and 4 units of
; room; k_ctl = where its control goes
FN k_row, 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  mov esi, edx
  mov rdi, r8
  mov r12, r9
  mov r8d, 67
  mov eax, 62
  test r12, r12
  cmovz r8d, eax
  lea rcx, [b]
  mov rdx, rbx
  call cut_t
  SKIP t, rbx, 4
  FILL b, C_CARD2, 6
  RING b, C_EDGE, 6
  PAD b, b, 16, 0
  test esi, esi
  jz .words
  CUT l, t, b, 20
  ICON_IN t, esi, 20, C_TX
  SKIP l, b, 16
.words:
  BOXCOPY k_ctl, b
  test r12, r12
  jnz .two
  TEXT b, T_BODY, C_TX, rdi
  OUT
.two:
  MIDDLE b, b, 0, 37
  CUT t, t, b, 20
  TEXT t, T_BODY, C_TX, rdi
  SKIP t, b, 1
  TEXT b, T_SMALL, C_TX2, r12
FNEND

; k_bars(rcx = box_t, rdx = a byte each, 0 to 100, r8d = how many, r9d = the room between two, units): how busy the
; processors are, as the Onyx's front panel shows it
FN k_bars, 32, rbx, rsi, rdi, r12, r13, r14
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  PX r12d, r9d
  xor r13d, r13d
.bar:
  cmp r13d, edi
  jae .out
  mov ecx, [rbx + box_t.r]                        ; from n * (width + gap) / many on
  sub ecx, [rbx + box_t.l]
  add ecx, r12d
  mov eax, ecx
  imul eax, r13d
  xor edx, edx
  div edi
  mov r14d, eax
  lea eax, [r13 + 1]
  imul eax, ecx
  xor edx, edx
  div edi
  sub eax, r12d
  BOXCOPY t, rbx
  mov ecx, [rbx + box_t.l]
  add eax, ecx
  add ecx, r14d
  mov [t + box_t.l], ecx
  mov [t + box_t.r], eax
  FILL t, C_SUB, 1
  movzx eax, byte [rsi + r13]
  mov ecx, 4
  cmp eax, ecx
  cmovl eax, ecx
  mov ecx, [t + box_t.b]
  sub ecx, [t + box_t.t]
  imul eax, ecx
  add eax, 50
  xor edx, edx
  mov ecx, 100
  div ecx
  mov ecx, [t + box_t.b]
  sub ecx, eax
  mov [t + box_t.t], ecx
  FILL t, C_HUE, 1
  inc r13d
  jmp .bar
.out:
FNEND

; ── parts that scroll ─────────────────────────────────────────────────────────────────────────
; sc_begin(rcx = box_t, edx = which of the frame's scrolled parts it is): only what is in the box is seen from here on; the box
; becomes as high as it needs, and begins as far up as it is scrolled
FN sc_begin, 32, rbx, rsi
  mov rbx, rcx
  mov esi, edx
  mov [sc_now], edx
  mov dword [sc_in], 1
  mov rax, [fr_now]
  shl edx, 4
  movups xmm0, [rcx]
  movups [rax + rdx + frame_t.seen], xmm0
  call d_clip
  lea rdx, [sc_clip]
  mov [rdx + rsi * 8], rax
  mov rax, [fr_now]
  mov eax, [rax + frame_t.scroll + rsi * 4]
  sub [rbx + box_t.t], eax
  mov eax, [rbx + box_t.t]
  lea rdx, [sc_top]
  mov [rdx + rsi * 4], eax
  add eax, 20000                                  ; (what a box in the list can say)
  mov [rbx + box_t.b], eax
FNEND

; sc_end(rcx = the box as it is after all was cut from its top): the part ends there; its scroll bar, if it needs one
FN sc_end, 32, rbx, rsi, rdi, r12, r13
  and dword [sc_in], 0
  mov esi, [sc_now]
  mov eax, esi
  shl eax, 4
  mov rdi, [fr_now]
  lea rdi, [rdi + rax + frame_t.seen]
  lea rdx, [sc_clip]
  mov rax, [rdx + rsi * 8]
  mov [clip_now], rax
  mov r12d, [rcx + box_t.t]
  lea rdx, [sc_top]
  sub r12d, [rdx + rsi * 4]                       ; how high it all is
  mov r13d, [rdi + box_t.b]
  sub r13d, [rdi + box_t.t]                       ; how much is seen
  mov eax, r12d
  sub eax, r13d
  mov ecx, 0
  cmovs eax, ecx
  mov rbx, [fr_now]
  mov [rbx + frame_t.ends + rsi * 4], eax
  mov ecx, [rbx + frame_t.scroll + rsi * 4]
  cmp ecx, eax
  jle .bar
  mov [rbx + frame_t.scroll + rsi * 4], eax       ; (it became shorter: once more)
  or dword [rbx + frame_t.flags], FL_AGAIN
.bar:
  test eax, eax
  jz .out
  mov ecx, [rdi + box_t.r]                        ; the bar: 8 units at the right
  mov [b + box_t.r], ecx
  PX eax, 10
  sub ecx, eax
  mov [b + box_t.l], ecx
  mov eax, [rdi + box_t.t]
  mov [b + box_t.t], eax
  mov eax, [rdi + box_t.b]
  mov [b + box_t.b], eax
  ZONE b, ID(SCROLL, esi), Z_DRAG | Z_NOKEYS
  mov edi, eax
  call sc_handle
  PAD b, b, 3, 2
  test edi, IS_HOT | IS_DOWN
  jz .thin
  PAD b, b, -1, 0
.thin:
  FILL b, C_TRACK, 4
.out:
FNEND

; sc_handle: b = a scroll bar's box, rbx = frame, esi = which: b becomes its handle's; eax = the handle's way, pixels.  (r12d = how
; high it all is, r13d = how much is seen)
sc_handle:
  mov eax, r13d
  imul eax, r13d
  xor edx, edx
  div r12d
  PX ecx, 36
  cmp eax, ecx
  cmovl eax, ecx                                  ; how long the handle is
  mov r8d, r13d
  sub r8d, eax                                    ; its way
  mov r9d, eax
  mov eax, [rbx + frame_t.scroll + rsi * 4]
  imul eax, r8d
  xor edx, edx
  mov ecx, [rbx + frame_t.ends + rsi * 4]
  test ecx, ecx
  jz .top
  div ecx
.top:
  add eax, [b + box_t.t]
  mov [b + box_t.t], eax
  add eax, r9d
  mov [b + box_t.b], eax
  mov eax, r8d
  ret

; sc_drag(rcx = frame, edx = which, r8d = A_*, r9 = the bar's zone_t): the mouse on a scroll bar
FN sc_drag, 32 + 16, rbx, rsi, r12, r13
  mov rbx, rcx
  mov esi, edx
  cmp r8d, A_MOVE
  ja .out
  movups xmm0, [r9 + zone_t.box]
  movups [b], xmm0
  mov r13d, [b + box_t.b]
  sub r13d, [b + box_t.t]
  mov r12d, r13d
  add r12d, [rbx + frame_t.ends + rsi * 4]
  mov [rsp + 40], r8d
  mov eax, [b + box_t.t]
  mov [rsp + 44], eax                             ; the bar's upper end
  call sc_handle
  mov r9d, eax
  mov ecx, [rbx + frame_t.my]
  cmp dword [rsp + 40], A_DOWN
  jne .move
  mov eax, ecx                                    ; where it is held; next to it: in its middle
  sub eax, [b + box_t.t]
  js .middle
  mov edx, [b + box_t.b]
  sub edx, [b + box_t.t]
  cmp eax, edx
  jb .held
.middle:
  mov eax, [b + box_t.b]
  sub eax, [b + box_t.t]
  sar eax, 1
.held:
  mov [k_grip], eax
.move:
  mov eax, ecx
  sub eax, [k_grip]
  sub eax, [rsp + 44]
  mov ecx, 0
  cmovs eax, ecx
  cmp eax, r9d
  cmovg eax, r9d
  test r9d, r9d
  jz .out
  imul eax, [rbx + frame_t.ends + rsi * 4]
  xor edx, edx
  div r9d
  mov [rbx + frame_t.scroll + rsi * 4], eax
.out:
FNEND
STEPS_OVER                                        ; (steps.inc)
