;
; bar.asm - the bar over a full screen, and the small windows that say what an icon is
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  A machine that fills a monitor shows nothing of B2R.  When the pointer comes to the monitor's upper edge a bar
;  comes down there (F_BAR): the machines that run, their most important tools, and the way
;  out.  While IRIX has the mouse there is no pointer: Ctrl+Alt gives it back first.
;
;  Both kinds of windows here never take the keyboard, and both are looked after ten times a second (bar_look,
;  tip_look), as Windows tells us nothing of a pointer over other windows.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"

global bar_look, bar_paint, do_BARTAB, tip_look, tip_paint, test_pointer

extern menu_fr                                    ; (menu.asm)
extern fr_round                                   ; (frame.asm)
extern work_area                                  ; (tabs.asm)
extern GetForegroundWindow

BAR_H      equ 46                                 ; units; it begins 8 above the monitor's edge, so that only its lower corners
BAR_UP     equ 8                                  ;   are round
BAR_NEAR   equ 8                                  ; the pointer so close to the edge: it comes,
BAR_FAR    equ 80                                 ;   so far from it: it goes
FIRST_MS   equ 2600                               ; so long it is there when the screen has just become full
TIP_TICKS  equ 6                                  ; so many tenths of a second the pointer rests before a tip comes

section .bss
alignb 16
bar_fr:    resq 1                                 ; its frame,
bar_until: resq 1                                 ;   until when it stays, wherever the pointer is,
bar_mach:  resd 1                                 ;   and the machine that fills the monitor and 1
test_pointer: resd 3                              ; tests on a desktop without a pointer: 1, and where it would be
tip_fr:    resq 1
tip_of:    resq 1                                 ; whose control the pointer rests on, which one, and for how long
tip_id:    resd 1
tip_ticks: resd 1
tip_text:  resw 128
BOXES mon, place, work, all, row, cell, part

section .text

; ── the bar ───────────────────────────────────────────────────────────────────────────────────
FN bar_look, 32 + 64, rbx, rsi, rdi, r12
  call GetForegroundWindow
  mov r12, rax
  xor esi, esi
.machine:
  cmp esi, [machs_n]
  jae .none
  MACH rbx, esi
  mov rdi, [rbx + mach_t.page]
  test rdi, rdi
  jz .next
  cmp dword [rdi + page_t.full], 0
  je .next
  cmp r12, [rdi + page_t.hwnd]
  je .this
  test r12, r12                                   ; (none just now)
  jz .this
  call .menu
  jnz .this
.next:
  inc esi
  jmp .machine
.none:
  and dword [bar_mach], 0
  call bar_shut
  OUT
.menu:                                            ; -> ZF clear: a menu of the bar's is open
  mov rax, [menu_fr]
  test rax, rax
  jz .menuout
  mov rcx, [rax + frame_t.hwnd]
  mov rax, [rax + frame_t.owner]
  xor edx, edx
  cmp rax, [bar_fr]
  cmovne rcx, rdx
  test rcx, rcx
.menuout:
  ret
.this:
  mov rcx, [rdi + page_t.hwnd]                    ; its monitor
  mov edx, 2                                      ; MONITOR_DEFAULTTONEAREST
  call MonitorFromWindow
  mov dword [rsp + 32], 40
  mov rcx, rax
  lea rdx, [rsp + 32]
  call GetMonitorInfoW
  movups xmm0, [rsp + 32 + 4]                     ; rcMonitor
  movups [mon], xmm0
  mov rax, [main_frame]
  mov eax, [rax + frame_t.view + view_t.scale]
  mov [v_scale], eax
  lea eax, [rsi + 1]
  cmp eax, [bar_mach]
  je .pointer
  mov [bar_mach], eax                             ; its screen is full since just now: the bar shows itself once
  call bar_shut
  call GetTickCount64
  add rax, FIRST_MS
  mov [bar_until], rax
  call bar_open
  OUT
.pointer:
  lea rcx, [rsp + 40]
  call GetCursorPos
  test eax, eax
  jnz .there
  mov rax, [test_pointer + 4]
  mov [rsp + 40], rax
  cmp dword [test_pointer], 0
  jne .there
  mov dword [rsp + 44], 0x7fff                    ; (Windows doesn't say: far away)
.there:
  mov ecx, 0x7fff                                 ; how far it is from the edge, pixels
  cmp dword [rdi + page_t.taken], 0
  jne .far
  mov eax, [rsp + 40]
  cmp eax, [mon + box_t.l]
  jl .far
  cmp eax, [mon + box_t.r]
  jge .far
  mov ecx, [rsp + 44]
  sub ecx, [mon + box_t.t]
.far:
  cmp qword [bar_fr], 0
  jne .shown
  PX eax, BAR_NEAR
  cmp ecx, eax
  jge .out
  and qword [bar_until], 0
  call bar_open
  OUT
.shown:
  PX eax, BAR_FAR
  cmp ecx, eax
  jl .stays
  call .menu
  jnz .stays
  call GetTickCount64
  cmp rax, [bar_until]
  jb .out
  call bar_shut
  OUT
.stays:
  and qword [bar_until], 0
  mov rcx, [bar_fr]
  test rcx, rcx
  jz .out
  call fr_dirty                                   ; (what runs may have changed)
.out:
FNEND

bar_shut:
  xor ecx, ecx
  xchg rcx, [bar_fr]
  test rcx, rcx
  jnz fr_close
  ret

; bar_open: in the middle of the monitor's upper edge, as wide as what is on it
FN bar_open, 32, rbx, rsi, rdi
  PX edi, 2 * 8 + 2 * 11 + 3 * 36
  LEAW rdx, "Leave full screen"
  mov r8d, IC_IN | K_BARE | K_TAB13
  call k_button_w
  add edi, eax
  xor esi, esi
.machine:
  cmp esi, [machs_n]
  jae .open
  MACH rbx, esi
  cmp dword [rbx + mach_t.state], M_OFF
  je .next
  call tab_wide
  add edi, eax
  PX eax, 2
  add edi, eax
.next:
  inc esi
  jmp .machine
.open:
  mov eax, [mon + box_t.l]
  add eax, [mon + box_t.r]
  sub eax, edi
  sar eax, 1
  mov [place + box_t.l], eax
  add eax, edi
  mov [place + box_t.r], eax
  mov eax, [mon + box_t.t]
  PX ecx, BAR_UP
  sub eax, ecx
  mov [place + box_t.t], eax
  PX ecx, BAR_UP + BAR_H
  add eax, ecx
  mov [place + box_t.b], eax
  mov ecx, F_BAR
  xor edx, edx
  lea r8, [place]
  xor r9d, r9d
  call fr_open
  mov [bar_fr], rax
  mov rcx, rax
  test rax, rax
  jz .out
  call fr_front
.out:
FNEND
FN tab_wide, 32                                   ; (rbx = a machine -> eax = how wide its name on the bar is, pixels)
  lea rcx, [rbx + set_t.name]
  mov edx, T_TABF
  call tx_width
  PX ecx, 9 + 20 + 8 + 12
  add eax, ecx
FNEND

%macro GAP 0                                      ; a line between two groups
  STEPS_ONE 1
  SKIP l, row, 5
  CUT l, part, row, 1
  MIDDLE part, part, 0, 18
  FILL part, C_LINE
  SKIP l, row, 5
  STEPS_ONE 0
%endmacro
%macro BARTOOL 4                                  ; BARTOOL "name", icon and look, command, what: for the machine on the monitor
  mov r9d, [bar_mach]
  dec r9d
  shl r9d, 16
  or r9d, CMD_%3 | ((%4) << 24)
  mov r8d, %2 | K_BARE | K_TAB13
  LEAW rdx, %1
  lea rcx, [row]
  call k_button_l
%endmacro
FN bar_paint, 32, rbx, rsi, rdi
  lea rcx, [all]
  call fr_client
  FILL all, C_FLY
  cmp dword [fr_round], 0
  jne .inside
  RING all, C_RIM
.inside:
  SKIP t, all, BAR_UP
  PAD row, all, 8, 7
  xor esi, esi
.machine:
  cmp esi, [machs_n]
  jae .tools
  MACH rbx, esi
  cmp dword [rbx + mach_t.state], M_OFF
  je .next
  call tab_wide
  CUTP l, cell, row, eax
  ZONE cell, ID(BARTAB, esi), Z_NOKEYS
  OVER cell, eax, 5
  mov edi, [bar_mach]
  dec edi
  sub edi, esi                                    ; edi = 0: this one is on the monitor
  jnz .other
  FILL cell, C_SUB, 5
.other:
  SKIP l, cell, 9
  CUT l, part, cell, 20
  SKIP l, cell, 8
  mov rcx, rbx
  call pic_of
  PICTURE_IN part, eax, 20
  mov r8d, T_TABF
  mov r9d, C_TX
  test edi, edi
  jz .name
  mov r8d, T_TAB
  mov r9d, C_TX2
.name:
  lea rcx, [cell]
  lea rdx, [rbx + set_t.name]
  call d_text
  SKIP l, row, 2
.next:
  inc esi
  jmp .machine
.tools:
  GAP
  BARTOOL "Shut down", IC_POWER | K_ICON, TOOL, TOOL_POWER
  mov ecx, [bar_mach]
  dec ecx
  js .out
  MACH rax, ecx
  mov rax, [rax + mach_t.page]
  test rax, rax
  jz .out
  cmp dword [rax + page_t.cds], 0
  je .files
  BARTOOL "CD-ROM", IC_DISC | K_ICON, TOOL, TOOL_CD
.files:
  BARTOOL "Files", IC_FOLDER | K_ICON, TOOL, TOOL_FILES
  GAP
  BARTOOL "Leave full screen", IC_IN, FULL, 0
.out:
FNEND

; do_BARTAB(edx = a machine): it fills the monitor from now on
FN do_BARTAB, 32, rbx, rsi
  mov esi, edx
  mov ebx, [bar_mach]
  dec ebx
  js .out
  cmp ebx, esi
  je .out
  call bar_shut
  lea ecx, [rsi + TAB_SCREEN]
  call tab_find
  test rax, rax
  jz .nowhere
  mov [rax + frame_t.front], edx                  ; (its window without coming to the front: nothing is seen of that)
  mov rcx, rax
  call fr_paint
  jmp .change
.nowhere:
  lea ecx, [rsi + TAB_SCREEN]
  call tab_show
.change:
  call mach_hosts
  mov ecx, esi
  mov edx, 1
  call mach_full
  mov ecx, ebx
  xor edx, edx
  call mach_full
.out:
FNEND

; ── tips ──────────────────────────────────────────────────────────────────────────────────────
; tip_look: an icon alone says what it is once the pointer has rested on it for a while
FN tip_look, 32, rbx, rsi, rdi
  mov rbx, [frames_ptr]
.frame:
  cmp qword [rbx + frame_t.hwnd], 0
  je .next
  mov esi, [rbx + frame_t.hot]
  test esi, esi
  jnz .hot
.next:
  add rbx, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rbx, rax
  jb .frame
  xor ebx, ebx
  xor esi, esi
.hot:
  cmp rbx, [tip_of]
  jne .other
  cmp esi, [tip_id]
  jne .other
  test rbx, rbx
  jz .out
  cmp dword [rbx + frame_t.down], 0               ; (pressed: it is known)
  jne .pressed
  inc dword [tip_ticks]
  cmp dword [tip_ticks], TIP_TICKS
  jne .out
  mov rcx, [menu_fr]                              ; (a menu is open: its control needs no name)
  test rcx, rcx
  jz .open
  cmp qword [rcx + frame_t.hwnd], 0
  jne .out
.open:
  call tip_open
  OUT
.pressed:
  mov dword [tip_ticks], TIP_TICKS                ; and not again
  call tip_shut
  OUT
.other:
  mov [tip_of], rbx
  mov [tip_id], esi
  and dword [tip_ticks], 0
  call tip_shut
.out:
FNEND
tip_shut:
  xor ecx, ecx
  xchg rcx, [tip_fr]
  test rcx, rcx
  jnz fr_close
  ret

; tip_open: (rbx = the frame, esi = the control's id) below the control, or above it
FN tip_open, 32, rdi, r12
  mov rdi, [rbx + frame_t.zones]
  mov ecx, [rbx + frame_t.zones_n]
.zone:
  dec ecx
  js .out
  cmp [rdi + zone_t.id], esi
  je .this
  add rdi, zone_t_size
  jmp .zone
.this:
  test dword [rdi + zone_t.flags], Z_TIP
  jz .out
  mov rdx, [rdi + zone_t.data]
  test rdx, rdx
  jz .out
  lea rcx, [tip_text]
  mov r8d, 128
  call w_copy
  mov eax, [rbx + frame_t.view + view_t.scale]
  mov [v_scale], eax
  lea rcx, [tip_text]
  mov edx, T_SMALL
  call tx_width
  PX r12d, 2 * 9
  add r12d, eax
  movups xmm0, [rdi + zone_t.box]
  movups [cell], xmm0
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [cell]
  call ClientToScreen
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [cell + box_t.r]
  call ClientToScreen
  lea rcx, [cell]
  lea rdx, [work]
  call work_area
  mov eax, [cell + box_t.l]
  add eax, [cell + box_t.r]
  sub eax, r12d
  sar eax, 1
  mov ecx, [work + box_t.r]
  sub ecx, r12d
  cmp eax, ecx
  cmovg eax, ecx
  cmp eax, [work + box_t.l]
  cmovl eax, [work + box_t.l]
  mov [place + box_t.l], eax
  add eax, r12d
  mov [place + box_t.r], eax
  PX ecx, 6
  PX edx, 30
  mov eax, [cell + box_t.b]
  add eax, ecx
  lea r8d, [rax + rdx]
  cmp r8d, [work + box_t.b]
  jle .y
  mov eax, [cell + box_t.t]
  sub eax, ecx
  sub eax, edx
.y:
  mov [place + box_t.t], eax
  add eax, edx
  mov [place + box_t.b], eax
  mov ecx, F_TIP
  mov rdx, rbx
  lea r8, [place]
  xor r9d, r9d
  call fr_open
  mov [tip_fr], rax
  mov rcx, rax
  test rax, rax
  jz .out
  call fr_front
.out:
FNEND

FN tip_paint, 32
  lea rcx, [all]
  call fr_client
  FILL all, C_FLY
  cmp dword [fr_round], 0
  jne .text
  RING all, C_RIM
.text:
  lea rax, [tip_text]
  TEXT all, T_SMALL | T_CENTRE, C_TX, rax
FNEND
STEPS_OVER                                        ; (steps.inc)
