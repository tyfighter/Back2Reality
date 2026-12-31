;
; menu.asm - the menus: what is in them, how they look, the mouse and the keyboard in them
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  A menu is put together line by line (menu_new, menu_add ...) and opened under a control or at the
;  pointer (menu_open); there is one at a time.  It is a frame of its own, F_MENU, that belongs to the
;  frame it was opened in, has the keyboard while it is there, and goes as soon as another window
;  comes to the front.  A line is a command for the frame the menu belongs to.
;
;  What a machine's desktop can be, its CD-ROM drives, copying and shared folders are in the hands of the
;  machine, which has menus of its own for them (host/control.asm).  Here those are read, shown in the
;  interface's look, and a choice is sent back as if it had been made there.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global menu_new, menu_add, menu_line, menu_head, menu_open, menu_shut, menu_pressed, menu_fr
global menu_paint, menu_key, menu_closing, menu_away
global tab_menu, do_TOOL, do_MORE, do_ITEM, do_DISC, do_SHARING, do_ACTUAL

extern work_area                                  ; (tabs.asm)
extern lib_cds_ptr                                ; (machine.asm)
extern fr_round                                   ; (frame.asm)
extern dlg_pick                                   ; (host/dialog.asm)
extern os_vfree                                   ; (sys/osutil.asm)
extern GetMenuItemCount, GetMenuItemInfoW, SendMessageTimeoutW, AllowSetForegroundWindow

ITEMS      equ 64
ITEM_TEXT  equ 124
struc item_t
  .act:    resd 1                                 ; what it does: an ID, THEIRS | a number of the machine's own menus, 0: nothing
  .look:   resd 1                                 ; IC_* | IT_*
  .text:   resw ITEM_TEXT
  .right:  resw 64                                ; what stands at its right end
endstruc
IT_HEAD    equ 0x10000                            ; a heading
IT_LINE    equ 0x20000                            ; a line between two groups
IT_GREY    equ 0x40000                            ; it can't be chosen now
THEIRS     equ 0x80000000

; the machine's own menus (host/control.inc)
MENU_DRIVES equ 0x1000                            ; + a drive's number * 64 + 16 * (0: its name, 1: a folder, 2: an image, 3: eject)
MENU_COPY  equ 0x1400                             ; + 16 * (0: files in, 1: a folder in, 2: out, 3: stop, 4: set up)
MENU_SHARE equ 0x1800                             ; + 16 * (0: a folder, 1: read only, 2 and on: stop one)
MENU_SIZE  equ 0x1c00                             ; + 16 * (0: what is so, 1: the window's, 2: the screen's, 3 and on: a size)
WM_INITMENUPOPUP equ 0x117
WM_COPYDATA equ 0x4a
WM_CHOSEN  equ 0x8002                             ; (host/control.inc) wParam: the item, lParam: the window it was chosen in
MC_SHARE   equ 8
SR_DONE    equ 1
SR_FULL    equ 3
SR_TWICE   equ 4

; units
LINE_H     equ 34
HEAD_H     equ 28
EDGE       equ 5                                  ; the border's and 4 of room
PADX       equ 12
ICON_W     equ 17
ICON_GAP   equ 11
RIGHT_GAP  equ 24

%macro FOR_IT 1-2 0                               ; FOR_IT COMMAND, what: r8d = that command for the machine esi
  mov r8d, esi
  shl r8d, 16
  or r8d, CMD_%1 | ((%2) << 24)
%endmacro

section .rdata
align 8, db 0
tools:     ADDRS power_items, size_items, cd_items, files_items            ; TOOL_*

section .bss
items_ptr: array ITEMS * item_t_size
items_n:   resd 1
menu_id:   resd 1                                 ; the control it hangs from, 0: none
menu_mach: resd 1                                 ; the machine whose own items it has
menu_at:   resd 1                                 ; the line that is marked, by the pointer or the keyboard; -1: none
hot_was:   resd 1                                 ; what the pointer was on at the last paint
gone_id:   resd 1                                 ; what the last one hung from, if a click has just closed it: a second click on a
menu_fr:   resq 1                                 ;   control closes its menu, and that is all
gone_at:   resq 1
copy_grey: resd 5                                 ; the machine's own menus for copying: which can't be chosen
eject_grey: resd 1
req:       resb 2 * (PATHS + 8)
BOXES all, list, row, part, from, place, work, own
their_text: resw 260

section .text

; ── putting one together ──────────────────────────────────────────────────────────────────────
menu_new:
  sub rsp, 40
  call menu_shut
  and dword [items_n], 0
  or dword [menu_mach], -1
  add rsp, 40
  ret

; menu_add(rcx = its text, or 0, edx = IC_* | IT_*, r8d = what it does, r9 = what stands at its right, or 0)
FN menu_add, 32, rbx, rsi
  mov eax, [items_n]
  cmp eax, ITEMS
  jae .out
  inc dword [items_n]
  imul eax, eax, item_t_size
  mov rbx, [items_ptr]
  add rbx, rax
  mov [rbx + item_t.look], edx
  mov [rbx + item_t.act], r8d
  mov word [rbx + item_t.text], 0
  mov word [rbx + item_t.right], 0
  mov rsi, r9
  test rcx, rcx
  jz .right
  mov rdx, rcx
  lea rcx, [rbx + item_t.text]
  mov r8d, ITEM_TEXT
  call w_copy
.right:
  test rsi, rsi
  jz .out
  lea rcx, [rbx + item_t.right]
  mov rdx, rsi
  mov r8d, 64
  call w_copy
.out:
FNEND

; menu_line: a line between two groups (never the first, nor two in a row)
menu_line:
  mov eax, [items_n]
  dec eax
  js .out
  imul eax, eax, item_t_size
  mov rcx, [items_ptr]
  test dword [rcx + rax + item_t.look], IT_LINE
  jnz .out
  xor ecx, ecx
  mov edx, IT_LINE
  xor r8d, r8d
  xor r9d, r9d
  jmp menu_add
.out:
  ret

; menu_head(rcx = a heading)
menu_head:
  mov edx, IT_HEAD
  xor r8d, r8d
  xor r9d, r9d
  jmp menu_add

; ── opening and closing it ────────────────────────────────────────────────────────────────────
; menu_open(rcx = the frame it belongs to, edx = the id of the control it hangs from, 0: it opens at the pointer, r8d = how wide it
; is at least, units; 0: as wide as the control)
FN menu_open, 32 + 40, rbx, rsi, rdi, r12, r13, r14
  mov rbx, rcx
  mov esi, edx
  xor eax, eax
  xchg eax, [gone_id]
  test esi, esi
  jz .open
  cmp eax, esi
  je .out
.open:
  mov eax, [items_n]
  test eax, eax
  jz .out
  dec eax                                         ; (no line at its end)
  imul ecx, eax, item_t_size
  mov rdx, [items_ptr]
  test dword [rdx + rcx + item_t.look], IT_LINE
  jz .whole
  mov [items_n], eax
.whole:
  mov [menu_id], esi
  mov eax, [rbx + frame_t.view + view_t.scale]
  mov [v_scale], eax
  PX edi, r8d
  ; where it opens, in the window
  mov eax, [rbx + frame_t.mx]
  mov ecx, [rbx + frame_t.my]
  mov [from + box_t.l], eax
  mov [from + box_t.r], eax
  mov [from + box_t.t], ecx
  mov [from + box_t.b], ecx
  xor r14d, r14d                                  ; the room between them
  test esi, esi
  jz .from
  mov rdx, [rbx + frame_t.zones]
  mov ecx, [rbx + frame_t.zones_n]
.zone:
  dec ecx
  js .from
  cmp [rdx + zone_t.id], esi
  je .control
  add rdx, zone_t_size
  jmp .zone
.control:
  movups xmm0, [rdx + zone_t.box]
  movups [from], xmm0
  PX r14d, 4
  test edi, edi
  jnz .from
  mov edi, [from + box_t.r]
  sub edi, [from + box_t.l]
.from:
  ; how large it is: edi, r12d
  PX r12d, EDGE                                   ; (twice what menu_paint takes off: rounded as there)
  add r12d, r12d
  xor r13d, r13d
.item:
  cmp r13d, [items_n]
  jae .size
  imul eax, r13d, item_t_size
  mov rsi, [items_ptr]
  add rsi, rax
  inc r13d
  mov ecx, 9
  mov eax, [rsi + item_t.look]
  test eax, IT_LINE
  jnz .high
  mov ecx, HEAD_H
  test eax, IT_HEAD
  jnz .high
  mov ecx, LINE_H
.high:
  PX ecx, ecx
  add r12d, ecx
  test eax, IT_LINE
  jnz .item
  mov edx, T_BODY
  mov ecx, T_SMALLB
  test eax, IT_HEAD
  cmovnz edx, ecx
  lea rcx, [rsi + item_t.text]
  call tx_width
  PX ecx, 2 * EDGE + 2 * PADX + ICON_W + ICON_GAP + 1
  add eax, ecx
  mov [rsp + 32], eax
  cmp word [rsi + item_t.right], 0
  je .wide
  lea rcx, [rsi + item_t.right]
  mov edx, T_SMALL
  call tx_width
  add [rsp + 32], eax
  PX eax, RIGHT_GAP
  add [rsp + 32], eax
.wide:
  cmp edi, [rsp + 32]
  cmovl edi, [rsp + 32]
  jmp .item
.size:
  ; and where on the screen: below the control, above it if there is no room, within the monitor
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [from]
  call ClientToScreen
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [from + box_t.r]
  call ClientToScreen
  lea rcx, [from]
  lea rdx, [work]
  call work_area
  mov eax, [work + box_t.b]                       ; (higher than the monitor: it scrolls)
  sub eax, [work + box_t.t]
  cmp r12d, eax
  cmovg r12d, eax
  mov ecx, [from + box_t.b]
  add ecx, r14d
  lea eax, [rcx + r12]
  cmp eax, [work + box_t.b]
  jle .y
  mov ecx, [from + box_t.t]
  sub ecx, r14d
  sub ecx, r12d
  cmp ecx, [work + box_t.t]
  jge .y
  mov ecx, [work + box_t.b]
  sub ecx, r12d
.y:
  mov [place + box_t.t], ecx
  add ecx, r12d
  mov [place + box_t.b], ecx
  mov eax, [work + box_t.r]                       ; its right end: the monitor's, for a control's menu also its window's
  mov [place + box_t.r], eax
  test esi, esi
  jz .right
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [own]
  call GetWindowRect
  mov eax, [own + box_t.r]
  cmp eax, [place + box_t.r]
  cmovg eax, [place + box_t.r]
  mov [place + box_t.r], eax
.right:
  mov ecx, [from + box_t.l]
  lea eax, [rcx + rdi]
  cmp eax, [place + box_t.r]
  jle .x
  mov ecx, [from + box_t.r]                       ; (at the right: along the control's right side)
  cmp ecx, [work + box_t.r]
  cmovg ecx, [work + box_t.r]
  sub ecx, edi
.x:
  cmp ecx, [work + box_t.l]
  cmovl ecx, [work + box_t.l]
  mov [place + box_t.l], ecx
  add ecx, edi
  mov [place + box_t.r], ecx
  mov ecx, F_MENU
  mov rdx, rbx
  lea r8, [place]
  xor r9d, r9d
  call fr_open
  mov [menu_fr], rax
  test rax, rax
  jz .out
  and dword [hot_was], 0
  or dword [menu_at], -1
  test dword [rbx + frame_t.flags], FL_KEYS       ; opened with the keyboard: that is on its first line
  jz .shown
  mov ecx, 1
  call .first
.shown:
  mov rcx, [menu_fr]
  call fr_front
.out:
  OUT
.first:
  sub rsp, 40
  call mark
  add rsp, 40
  ret
FNEND

; menu_shut: the menu goes, if there is one
menu_shut:
  xor ecx, ecx
  xchg rcx, [menu_fr]
  test rcx, rcx
  jz .out
  cmp dword [rcx + frame_t.kind], F_MENU
  je fr_close
.out:
  ret

; menu_pressed(rcx = a frame): the mouse goes down in it: a menu that is open goes, and the control it hung from closes it only
FN menu_pressed, 32, rbx
  cmp dword [rcx + frame_t.kind], F_MENU
  je .out
  call GetTickCount64
  mov rcx, [menu_fr]
  test rcx, rcx
  jz .none
  cmp qword [rcx + frame_t.hwnd], 0
  je .none
  mov ecx, [menu_id]
  mov [gone_id], ecx
  mov [gone_at], rax
  call menu_shut
  OUT
.none:
  sub rax, [gone_at]
  cmp rax, 150                                    ; (it went a moment ago, by this same click: Windows brought our window to the front)
  jb .out
  and dword [gone_id], 0
.out:
FNEND

; menu_away(rcx = a frame, edx = WM_ACTIVATE's wParam, r8 = its lParam): a menu goes when something else comes to the front
FN menu_away, 32, rbx
  mov rbx, rcx
  cmp dword [rcx + frame_t.kind], F_MENU
  jne .out
  test dx, dx
  jnz .out
  mov eax, [menu_id]
  mov [gone_id], eax
  call GetTickCount64
  mov [gone_at], rax
  mov rcx, [rbx + frame_t.hwnd]                   ; (not within this message: Windows is still at it)
  mov edx, WM_CLOSE
  xor r8d, r8d
  xor r9d, r9d
  call PostMessageW
.out:
FNEND
menu_closing:                                     ; (rcx = the frame)
  cmp dword [rcx + frame_t.kind], F_MENU
  je menu_shut
  ret

; ── how it looks ──────────────────────────────────────────────────────────────────────────────
FN menu_paint, 32, rbx, rsi, rdi, r12, r13
  mov rbx, rcx
  mov eax, [rbx + frame_t.hot]                    ; the pointer came to another line, or left it
  cmp eax, [hot_was]
  je .marked
  mov [hot_was], eax
  or ecx, -1
  cmp ax, CMD_ITEM
  jne .mark
  mov ecx, eax
  shr ecx, 16
.mark:
  mov [menu_at], ecx
.marked:
  lea rcx, [all]
  call fr_client
  FILL all, C_FLY
  cmp dword [fr_round], 0                         ; (Windows 11 draws the border of a window with round corners itself)
  jne .inside
  RING all, C_RIM
.inside:
  PAD list, all, EDGE, EDGE
  lea rcx, [list]
  xor edx, edx
  call sc_begin
  xor esi, esi
.item:
  cmp esi, [items_n]
  jae .end
  imul eax, esi, item_t_size
  mov rdi, [items_ptr]
  add rdi, rax
  mov eax, [rdi + item_t.look]
  test eax, IT_LINE
  jnz .line
  test eax, IT_HEAD
  jnz .head
  CUT t, row, list, LINE_H
  mov r12d, C_TX
  mov r13d, C_TX2
  test dword [rdi + item_t.look], IT_GREY
  jz .choice
  mov r12d, C_TX3
  mov r13d, C_TX3
  jmp .look
.choice:
  ZONE row, ID(ITEM, esi), Z_NOKEYS
  cmp esi, [menu_at]
  jne .look
  FILL row, C_SUB, 4
.look:
  SKIP l, row, PADX
  SKIP r, row, PADX
  CUT l, part, row, ICON_W
  SKIP l, row, ICON_GAP
  movzx edx, word [rdi + item_t.look]
  test edx, edx
  jz .text
  ICON_IN part, edx, ICON_W, r12d
.text:
  cmp word [rdi + item_t.right], 0
  je .left
  lea rax, [rdi + item_t.right]
  TEXT row, T_SMALL | T_RIGHT, r13d, rax
  sub [row + box_t.r], eax
  SKIP r, row, PADX
.left:
  lea rax, [rdi + item_t.text]
  TEXT row, T_BODY, r12d, rax
  jmp .next
.head:
  CUT t, row, list, HEAD_H
  SKIP l, row, PADX + ICON_W + ICON_GAP
  lea rax, [rdi + item_t.text]
  TEXT row, T_SMALLB, C_TX2, rax
  jmp .next
.line:
  SKIP t, list, 4
  CUT t, row, list, 1
  FILL row, C_LINE
  SKIP t, list, 4
.next:
  inc esi
  jmp .item
.end:
  lea rcx, [list]
  call sc_end
FNEND

; ── the keyboard ──────────────────────────────────────────────────────────────────────────────
; mark(ecx = 1: the next line down that can be chosen, -1: up): from menu_at on, round and round
mark:
  mov r8d, [items_n]
  mov eax, [menu_at]
  mov r9d, r8d
  test eax, eax
  jns .next
  cmp ecx, 0
  jg .next
  mov eax, r8d                                    ; (none yet, and up: from the end)
.next:
  add eax, ecx
  jns .notlow
  lea eax, [r8 - 1]
.notlow:
  cmp eax, r8d
  jb .this
  xor eax, eax
.this:
  imul edx, eax, item_t_size
  mov r10, [items_ptr]
  test dword [r10 + rdx + item_t.look], IT_LINE | IT_HEAD | IT_GREY
  jz .found
  dec r9d
  jns .next
  mov eax, -1
.found:
  mov [menu_at], eax
  ret

; menu_key(rcx = frame, edx = a key) -> eax = 1: taken.  (All are: nothing else has the keyboard now)
FN menu_key, 32, rbx
  mov rbx, rcx
  mov ecx, 1
  cmp edx, VK_DOWN
  je .move
  cmp edx, VK_UP
  je .up
  cmp edx, VK_HOME
  je .home
  cmp edx, VK_END
  je .end
  cmp edx, VK_ESCAPE
  je .away
  cmp edx, VK_RETURN
  je .choose
  cmp edx, VK_SPACE
  jne .out
.choose:
  mov edx, [menu_at]
  test edx, edx
  js .out
  mov rcx, rbx
  call do_ITEM
  jmp .out
.away:
  call menu_shut
  and dword [gone_id], 0
  jmp .out
.home:
  or dword [menu_at], -1
  jmp .move
.end:
  or dword [menu_at], -1
.up:
  or ecx, -1
.move:
  call mark
.out:
  mov eax, 1
FNEND

; do_ITEM(rcx = the menu's frame, edx = a line's number): it is done, for the frame that the menu belongs to
FN do_ITEM, 32 + 16, rbx, rsi, rdi, r12
  cmp edx, [items_n]
  jae .out
  imul eax, edx, item_t_size
  mov rdi, [items_ptr]
  add rdi, rax
  test dword [rdi + item_t.look], IT_LINE | IT_HEAD | IT_GREY
  jnz .out
  mov esi, [rdi + item_t.act]
  mov rbx, [rcx + frame_t.owner]
  call menu_shut
  and dword [gone_id], 0
  test esi, esi
  js .theirs
  jz .out
  test rbx, rbx
  jz .out
  mov rcx, rbx
  mov edx, esi
  xor r8d, r8d                                    ; A_CLICK
  call fr_command
  OUT
.theirs:                                          ; one of the machine's own
  btr esi, 31
  MACH rbx, [menu_mach]
  mov r12, [rbx + mach_t.page]
  test r12, r12
  jz .out
  cmp esi, MENU_SIZE
  jb .send
  call .chosen                                    ; another desktop: the machine has that from now on
.send:
  mov ecx, [r12 + page_t.pid]                     ; (it may want to ask something: its window can come to the front)
  call AllowSetForegroundWindow
  mov rcx, [r12 + page_t.ctl]
  mov edx, WM_CHOSEN
  mov r8d, esi
  mov r9, [r12 + page_t.hwnd]
  call PostMessageW
.out:
  OUT
.chosen:                                          ; rdi = the line: "1280 × 1024", or it stands at its right
  sub rsp, 40
  lea rcx, [rdi + item_t.text]
  call w_num
  jnc .width
  lea rcx, [rdi + item_t.right]
  call w_num
  jc .notsize
.width:
  mov [rsp + 32], eax
.sign:
  movzx eax, word [rcx]
  test eax, eax
  jz .notsize
  sub eax, '0'
  cmp eax, 10
  jb .second
  add rcx, 2
  jmp .sign
.second:
  call w_num
  jc .notsize
  mov ecx, [rsp + 32]
  mov [rbx + set_t.w], ecx
  mov [rbx + set_t.h], eax
  mov ecx, [menu_mach]
  call mach_save
.notsize:
  add rsp, 40
  ret
FNEND
extern fr_command

; ── the machine's own menus ───────────────────────────────────────────────────────────────────
; theirs(rcx = one of the machine's menus, rdx = a routine): that is called for each line: edi = its number (0: a line between groups),
; r14d = its state (3: it can't be chosen, 8: it is checked), their_text; esi stays the caller's
MENUITEMINFO equ 32
FN theirs, 32 + 96, rbx, rdi, r12, r13, r14
  mov rbx, rcx
  mov r13, rdx
  xor r12d, r12d
  test rcx, rcx
  jz .out
  call GetMenuItemCount
  mov [rsp + MENUITEMINFO + 80], eax
.item:
  cmp r12d, [rsp + MENUITEMINFO + 80]
  jge .out
  mov dword [rsp + MENUITEMINFO], 80
  mov dword [rsp + MENUITEMINFO + 4], 0x143       ; MIIM_STATE | MIIM_ID | MIIM_STRING | MIIM_FTYPE
  lea rax, [their_text]
  mov word [rax], 0
  mov [rsp + MENUITEMINFO + 56], rax
  mov dword [rsp + MENUITEMINFO + 64], 255
  mov rcx, rbx
  mov edx, r12d
  mov r8d, 1                                      ; (by its place)
  lea r9, [rsp + MENUITEMINFO]
  call GetMenuItemInfoW
  test eax, eax
  jz .next
  mov r14d, [rsp + MENUITEMINFO + 12]
  mov edi, [rsp + MENUITEMINFO + 16]
  xor eax, eax
  test dword [rsp + MENUITEMINFO + 8], 0x800      ; MFT_SEPARATOR
  cmovnz edi, eax
  call r13
.next:
  inc r12d
  jmp .item
.out:
FNEND

; crosses(rcx = text): "1280 x 1024" becomes "1280 × 1024"
crosses:
  movzx eax, word [rcx]
  test eax, eax
  jz .out
  add rcx, 2
  cmp eax, ' '
  jne crosses
  cmp dword [rcx], 0x00200078                     ; "x "
  jne crosses
  mov word [rcx], 0xd7
  jmp crosses
.out:
  ret

; cut_at(rcx = text, edx = two letters): cut there: rax = what followed them, 0: they aren't in it
cut_at:
  mov eax, [rcx]
  cmp eax, edx
  je .here
  test ax, ax
  jz .none
  add rcx, 2
  jmp cut_at
.here:
  mov word [rcx], 0
  lea rax, [rcx + 4]
  ret
.none:
  xor eax, eax
  ret

; ── a machine's tools ─────────────────────────────────────────────────────────────────────────
; do_TOOL(rcx = frame, edx = a machine, TOOL_* above its number): one of the menus of its row of tools
FN do_TOOL, 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  mov r12d, edx
  shl r12d, 16
  or r12d, CMD_TOOL
  movzx esi, dl
  mov edi, edx
  shr edi, 8
  and edi, 3
  MACH rax, esi
  cmp dword [rax + mach_t.state], M_OFF
  je .out
  call menu_new
  mov [menu_mach], esi
  lea rax, [tools]
  call [rax + rdi * 8]                            ; (esi = the machine) -> eax = how wide it is
  mov rcx, rbx
  mov edx, r12d
  mov r8d, eax
  call menu_open
.out:
FNEND

up_grey:                                          ; esi = a machine -> eax = IT_GREY when no IRIX runs in it that could be told anything
  MACH rcx, esi
  mov eax, IT_GREY
  mov rcx, [rcx + mach_t.page]
  test rcx, rcx
  jz .out
  cmp dword [rcx + page_t.up], 0
  je .out
  cmp dword [rcx + page_t.stopping], PS_ASKED
  je .out
  xor eax, eax
.out:
  ret

FN power_items, 32, rdi
  call up_grey
  mov edi, eax
  or eax, IC_POWER
  FOR_IT POWER, STOP_DOWN
  ENTRY "Shut IRIX down", eax, r8d
  mov eax, edi
  or eax, IC_RESTART
  FOR_IT POWER, STOP_AGAIN
  ENTRY "Restart IRIX", eax, r8d
  call menu_line
  FOR_IT POWER, STOP_RESET
  ENTRY "Reset", IC_RESTART, r8d, "like the button"
  FOR_IT POWER, STOP_NOW
  ENTRY "Switch off", IC_WARN, r8d, "like the plug"
  mov eax, 250
FNEND

; the desktop: first the machine writes its menu anew, as it does when somebody opens it
FN size_items, 32 + 32, rbx
  MACH rbx, esi
  mov rbx, [rbx + mach_t.page]
  test rbx, rbx
  jz .actual
  mov rcx, [rbx + page_t.hwnd]
  mov edx, WM_INITMENUPOPUP
  mov r8, [rbx + page_t.m_size]
  xor r9d, r9d
  mov dword [rsp + 32], 2                         ; SMTO_ABORTIFHUNG
  mov dword [rsp + 40], 500
  lea rax, [rsp + 56]
  mov [rsp + 48], rax
  call SendMessageTimeoutW
  mov rcx, [rbx + page_t.m_size]
  lea rdx, [size_item]
  call theirs
.actual:
  call menu_line
  ENTRY "Actual size of the window", IC_FULL, ID(ACTUAL, esi), "1:1"
  mov eax, 290
FNEND
; (edi = its number, r14d = its state, their_text)
FN size_item, 32, rbx, r12
  test edi, edi
  jnz .item
  call menu_line
  OUT
.item:
  lea rcx, [their_text]
  call crosses
  cmp edi, MENU_SIZE
  jne .choice
  lea rcx, [their_text]                           ; "Now 1280 × 1024", or "Now 1280 × 1024, and 1512 × 1056 once ..."
  mov edx, ',' | (' ' << 16)
  call cut_at
  mov rbx, rax
  S_NEW
  S_ADD "IRIX's desktop, now "
  lea rax, [their_text + 2 * 4]
  S_ADD rax
  S_END
  mov rcx, rax
  call menu_head
  test rbx, rbx
  jz .out
  lea rcx, [rbx + 2 * 4]                          ; (behind "and ")
  mov rbx, rcx
  mov edx, ' ' | ('o' << 16)
  call cut_at
  S_NEW
  S_ADD rbx
  S_ADD " when its X server starts again"
  S_END
  mov rcx, rax
  call menu_head
  OUT
.choice:
  lea rcx, [their_text]
  xor eax, eax                                    ; "This window's: 1512 × 1056", "The whole screen's: ..."
  cmp edi, MENU_SIZE + 3 * 16
  jae .fixed
  mov edx, ':' | (' ' << 16)
  call cut_at
  mov ebx, IC_SIZE
  mov ecx, IC_MONITOR
  cmp edi, MENU_SIZE + 2 * 16
  cmove ebx, ecx
  jmp .look
.fixed:                                           ; "1280 × 1024 (SGI's own)"
  mov edx, ' ' | ('(' << 16)
  call cut_at
  xor ebx, ebx
  test rax, rax
  jz .look
  mov rcx, rax
.bracket:
  cmp word [rcx], 0
  je .look
  add rcx, 2
  cmp word [rcx - 2], ')'
  jne .bracket
  mov word [rcx - 2], 0
.look:
  mov r9, rax
  mov eax, IC_CHECK
  test r14d, 8
  cmovnz ebx, eax
  test r14d, 3
  jz .add
  or ebx, IT_GREY
.add:
  mov r8d, edi
  bts r8d, 31                                     ; THEIRS
  mov edx, ebx
  lea rcx, [their_text]
  call menu_add
.out:
FNEND

; the CD-ROM drives
FN cd_items, 32 + 16, rbx, rdi, r12, r13
  MACH rbx, esi
  mov rbx, [rbx + mach_t.page]
  test rbx, rbx
  jz .out
  xor r12d, r12d
.drive:
  cmp r12d, [rbx + page_t.cds]
  jae .out
  cmp r12d, PAGE_CDS
  jae .out
  call menu_line
  mov rcx, [rbx + page_t.m_cd + r12 * 8]
  lea rdx, [cd_item]
  call theirs
  mov r13d, r12d
  shl r13d, 6
  lea r8d, [r13 + MENU_DRIVES + 2 * 16]
  bts r8d, 31                                     ; THEIRS
  ENTRY "Insert a CD image", IC_DISC, r8d
  lea r8d, [r13 + MENU_DRIVES + 1 * 16]
  bts r8d, 31
  ENTRY "Insert a folder as a CD", IC_FOLDER, r8d
  test r12d, r12d
  jnz .eject
  ; those that were in it before
  xor edi, edi
  and dword [rsp + 32], 0
.before:
  imul eax, edi, 2 * PATHS
  mov rcx, [lib_cds_ptr]
  add rcx, rax
  cmp word [rcx], 0
  je .nextbefore
  mov [rsp + 40], rcx
  lea rdx, [rbx + page_t.discs]                   ; (not the one that is in it now)
  call w_same
  je .nextbefore
  cmp dword [rsp + 32], 0
  jne .headed
  mov dword [rsp + 32], 1
  call menu_line
  LEAW rcx, "Used before"
  call menu_head
.headed:
  mov rcx, [rsp + 40]
  call w_file
  mov r8d, edi
  shl r8d, 26
  mov ecx, esi
  shl ecx, 16
  lea r8d, [r8 + rcx + CMD_DISC]
  ENTRY rax, IC_NONE, r8d
.nextbefore:
  inc edi
  cmp edi, 5
  jb .before
.eject:
  call menu_line
  lea r8d, [r13 + MENU_DRIVES + 3 * 16]
  bts r8d, 31
  mov edx, [eject_grey]
  or edx, IC_EJECT
  ENTRY "Eject", edx, r8d
  inc r12d
  jmp .drive
.out:
  mov eax, 266
FNEND
cd_item:                                          ; (a line of the machine's: what is in the drive, and whether that can come out)
  mov eax, edi
  and eax, 0x30
  test edi, edi
  jz .out
  cmp eax, 3 * 16
  je .eject
  test eax, eax
  jnz .out
  lea rcx, [their_text]                           ; "C:\...\tools.img": the file's name is enough here
  call w_file
  cmp word [rax], 0                               ; (a drive of the PC's, "D:\", has none)
  lea rcx, [their_text]
  cmovne rcx, rax
  jmp menu_head
.eject:
  xor eax, eax
  test r14d, 3
  setnz al
  imul eax, eax, IT_GREY
  mov [eject_grey], eax
.out:
  ret

; copying, and the folders that are shared
FN files_items, 32, rbx
  MACH rbx, esi
  mov rbx, [rbx + mach_t.page]
  test rbx, rbx
  jz .out
  mov rcx, [rbx + page_t.m_copy]
  lea rdx, [copy_item]
  call theirs
  mov edx, [copy_grey]
  or edx, IC_FOLDER
  ENTRY "Copy files to IRIX", edx, THEIRS | MENU_COPY
  mov edx, [copy_grey + 4]
  or edx, IC_FOLDER
  ENTRY "Copy a folder to IRIX", edx, THEIRS | (MENU_COPY + 16)
  mov edx, [copy_grey + 8]
  or edx, IC_FOLDER
  ENTRY "Copy from IRIX", edx, THEIRS | (MENU_COPY + 32) ; (a copy that takes long has a window, and a button to stop it)
  call menu_line
  mov ebx, [items_n]
  LEAW rcx, "Shared with IRIX"
  call menu_head
  MACH rcx, esi
  mov rcx, [rcx + mach_t.page]
  mov rcx, [rcx + page_t.m_share]
  lea rdx, [share_item]
  call theirs
  lea eax, [rbx + 1]                              ; (none: no heading for them)
  cmp eax, [items_n]
  jne .more
  mov [items_n], ebx
.more:
  FOR_IT SHARING, 0x40
  ENTRY "Share a folder", IC_PLUS, r8d
  FOR_IT SHARING, 0x41
  ENTRY "Share a folder, read only", IC_PLUS, r8d
  call menu_line
  mov edx, [copy_grey + 16]
  or edx, IC_DISC
  ENTRY "Set up copying on this disk", edx, THEIRS | (MENU_COPY + 64)
.out:
  mov eax, 290
FNEND
copy_item:
  mov ecx, edi
  sub ecx, MENU_COPY
  js .out
  shr ecx, 4
  cmp ecx, 5
  jae .out
  xor eax, eax
  test r14d, 3
  setnz al
  imul eax, eax, IT_GREY
  lea rdx, [copy_grey]
  mov [rdx + rcx * 4], eax
.out:
  ret
; "Stop sharing C:\music  (/host/music, read only)": a line "/host/music" with a check, and at its right what IRIX may do
FN share_item, 32, rbx
  mov eax, edi
  sub eax, MENU_SHARE + 2 * 16
  js .out
  lea rcx, [their_text]
  mov edx, '('
  call w_find
  test rax, rax
  jz .out
  lea rbx, [rax + 2]
  mov rcx, rbx
  mov edx, ',' | (' ' << 16)
  call cut_at
  mov r9, rax
  test rax, rax
  jnz .readonly
  mov rcx, rbx
  mov edx, ')'                                    ; (and the text's end)
  call cut_at
  LEAW r9, "read and write"
  jmp .add
.readonly:
  LEAW r9, "read only"
.add:
  mov r8d, edi
  sub r8d, MENU_SHARE + 2 * 16
  shl r8d, 20
  mov ecx, esi
  shl ecx, 16
  lea r8d, [r8 + rcx + CMD_SHARING]
  mov edx, IC_CHECK
  mov rcx, rbx
  call menu_add
.out:
FNEND

; ── what the machine's own menus don't do by themselves ───────────────────────────────────────
; do_DISC(edx = a machine, above its number the drive * 256, and which of lib_cds * 1024): that CD into the drive
FN do_DISC, 32 + 16, rbx, rsi, rdi
  movzx eax, dl
  mov esi, edx
  shr esi, 8
  mov edi, esi
  and esi, 3
  shr edi, 2
  MACH rbx, eax
  mov rbx, [rbx + mach_t.page]
  test rbx, rbx
  jz .out
  cmp edi, 8
  jae .out
  imul eax, edi, 2 * PATHS
  mov rdx, [lib_cds_ptr]
  add rdx, rax
  lea rcx, [rbx + page_t.insert]
  mov r8d, PATHS
  call w_copy
  mov ecx, [rbx + page_t.pid]
  call AllowSetForegroundWindow
  mov rcx, [rbx + page_t.ctl]
  mov edx, WM_INSERT
  mov r8d, esi
  xor r9d, r9d
  call PostMessageW
.out:
FNEND

; do_SHARING(rcx = frame, edx = a machine, above its number: 0x40: a folder is chosen and shared, 0x41: IRIX can only read it; else the
; number of a shared folder, which isn't shared any longer).  The machine's settings have it so from then on
FN do_SHARING, 32 + 56, rbx, rsi, rdi, r12, r13
  mov r13, rcx
  movzx esi, dl
  mov edi, edx
  shr edi, 8
  MACH rbx, esi
  mov r12, [rbx + mach_t.page]
  test r12, r12
  jz .out
  cmp edi, 0x40
  jb .stop
  mov rcx, [r13 + frame_t.hwnd]
  mov edx, 1                                      ; DP_FOLDER
  LEAW r8, "A folder for IRIX"
  call dlg_pick
  mov r13, rax
  test rax, rax
  jz .out
  mov r12, [rbx + mach_t.page]                    ; (it may have ended meanwhile)
  test r12, r12
  jz .free
  and dword [req], 0                              ; "ro", or nothing, and the path
  lea rcx, [req + 2]
  test edi, 1
  jz .path
  mov dword [req], 'r' | ('o' << 16)
  mov word [req + 4], 0
  lea rcx, [req + 6]
.path:
  mov rdx, r13
  mov r8d, PATHS
  call w_copy
  add rax, 2                                      ; COPYDATASTRUCT
  lea rcx, [req]
  sub rax, rcx
  mov [rsp + 64], eax
  and dword [rsp + 68], 0
  mov [rsp + 72], rcx
  mov qword [rsp + 56], MC_SHARE
  mov rcx, [r12 + page_t.ctl]
  mov edx, WM_COPYDATA
  xor r8d, r8d
  lea r9, [rsp + 56]
  mov dword [rsp + 32], 2                         ; SMTO_ABORTIFHUNG
  mov dword [rsp + 40], 3000
  lea rax, [rsp + 80]
  mov qword [rax], 0
  mov [rsp + 48], rax
  call SendMessageTimeoutW
  cmp dword [rsp + 80], SR_DONE
  jne .cant
  mov ecx, [rbx + set_t.shares_n]
  cmp ecx, SHARES
  jae .free
  inc dword [rbx + set_t.shares_n]
  imul ecx, ecx, share_t_size
  lea rcx, [rbx + rcx + set_t.shares]
  and edi, 1
  mov [rcx + share_t.ro], edi
  add rcx, share_t.path
  mov rdx, r13
  mov r8d, PATHS
  call w_copy
  mov ecx, esi
  call mach_save
  jmp .free
.cant:
  S_NEW
  LEAW rcx, "Windows can't open it for IRIX: "
  LEAW rax, "It is shared already: "
  cmp dword [rsp + 80], SR_TWICE
  cmove rcx, rax
  LEAW rax, "No more folders can be shared. This one was to be: "
  cmp dword [rsp + 80], SR_FULL
  cmove rcx, rax
  call s_add
  S_ADD r13
  S_END
  mov rdx, rax
  LEAW rcx, "This folder can't be shared"
  call ask_tell
.free:
  mov rcx, r13
  call os_vfree
  OUT
.stop:                                            ; its path is in the machine's own menu: "Stop sharing C:\music  (/host/music)"
  shl edi, 4
  add edi, MENU_SHARE + 2 * 16
  mov rcx, [r12 + page_t.m_share]
  lea rdx, [path_item]
  mov [rsp + 32], edi
  mov [share_id], edi
  mov word [req], 0
  call theirs
  mov rcx, [r12 + page_t.ctl]
  mov edx, WM_CHOSEN
  mov r8d, edi
  mov r9, [r12 + page_t.hwnd]
  call PostMessageW
  xor edi, edi
  lea r12, [rbx + set_t.shares]
.share:
  cmp edi, [rbx + set_t.shares_n]
  jae .out
  lea rcx, [r12 + share_t.path]
  lea rdx, [req]
  call w_same
  je .drop
  add r12, share_t_size
  inc edi
  jmp .share
.drop:                                            ; the others move up
  dec dword [rbx + set_t.shares_n]
  mov eax, [rbx + set_t.shares_n]
  sub eax, edi
  imul ecx, eax, share_t_size
  mov rdi, r12
  lea r8, [r12 + share_t_size]
  xchg rsi, r8
  rep movsb
  mov ecx, r8d
  call mach_save
.out:
FNEND
section .bss
share_id:  resd 1
section .text
FN path_item, 32
  cmp edi, [share_id]
  jne .out
  lea rcx, [their_text]
  mov edx, ' ' | (' ' << 16)
  call cut_at
  lea rcx, [their_text]
  LEAW rdx, "Stop sharing "
  call w_begins
  test rax, rax
  jz .out
  lea rcx, [req]
  mov rdx, rax
  mov r8d, PATHS
  call w_copy
.out:
FNEND

; do_ACTUAL(edx = a machine): its window becomes as large as its desktop, a pixel of IRIX's for one of the monitor's
FN do_ACTUAL, 32 + 56, rbx, rsi, rdi, r12
  mov esi, edx
  lea ecx, [rdx + TAB_SCREEN]
  call tab_find
  test rax, rax
  jz .out
  mov rbx, rax
  MACH rdi, esi
  mov rdi, [rdi + mach_t.page]
  test rdi, rdi
  jz .out
  test dword [rbx + frame_t.flags], FL_MAX
  jz .size
  mov rcx, [rbx + frame_t.hwnd]
  mov edx, SW_RESTORE
  call ShowWindow
.size:
  mov rcx, [rbx + frame_t.hwnd]
  lea rdx, [place]
  call GetWindowRect
  lea rcx, [place]
  lea rdx, [work]
  call work_area
  mov eax, [rdi + page_t.w]                       ; what there is besides the picture stays
  sub eax, [rbx + frame_t.host + box_t.r]
  add eax, [rbx + frame_t.host + box_t.l]
  add eax, [place + box_t.r]
  sub eax, [place + box_t.l]
  mov ecx, [work + box_t.r]
  sub ecx, [work + box_t.l]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsp + 32], eax
  mov eax, [rdi + page_t.h]
  sub eax, [rbx + frame_t.host + box_t.b]
  add eax, [rbx + frame_t.host + box_t.t]
  add eax, [place + box_t.b]
  sub eax, [place + box_t.t]
  mov ecx, [work + box_t.b]
  sub ecx, [work + box_t.t]
  cmp eax, ecx
  cmovg eax, ecx
  mov [rsp + 40], eax
  mov r8d, [work + box_t.r]                       ; and it stays on the monitor
  sub r8d, [rsp + 32]
  cmp r8d, [place + box_t.l]
  cmovg r8d, [place + box_t.l]
  cmp r8d, [work + box_t.l]
  cmovl r8d, [work + box_t.l]
  mov r9d, [work + box_t.b]
  sub r9d, [rsp + 40]
  cmp r9d, [place + box_t.t]
  cmovg r9d, [place + box_t.t]
  cmp r9d, [work + box_t.t]
  cmovl r9d, [work + box_t.t]
  mov rcx, [rbx + frame_t.hwnd]
  xor edx, edx
  mov dword [rsp + 48], SWP_NOZORDER | SWP_NOACTIVATE
  call SetWindowPos
.out:
FNEND

; ── a tab's menu, and the library's ───────────────────────────────────────────────────────────
; tab_menu(rcx = frame, edx = a machine): the right button on its tab, or on it in the list
FN tab_menu, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  call menu_new
  MACH rdi, esi
  cmp dword [rdi + mach_t.state], M_OFF
  je .off
  mov ecx, esi
  call tab_place
  mov edi, eax
  cmp eax, IN_OWN
  je .own
  cmp eax, IN_MAIN
  je .main
  ENTRY "Show its screen", IC_MONITOR, ID(SHOW, esi)
  jmp .shown
.own:
  ENTRY "Back to the main window", IC_IN, ID(DOCK, esi)
  jmp .shown
.main:
  ENTRY "Move to a window of its own", IC_OUT, ID(OUT, esi)
.shown:
  ENTRY "Full screen", IC_FULL, ID(FULL, esi), "Ctrl+Alt+Enter"
  ENTRY "Console", IC_TERM, ID(CON, esi)
  call menu_line
  call up_grey
  or eax, IC_POWER
  FOR_IT POWER, STOP_DOWN
  ENTRY "Shut IRIX down", eax, r8d
  FOR_IT POWER, STOP_NOW
  ENTRY "Switch off", IC_WARN, r8d, "like the plug"
  cmp edi, IN_NONE
  je .open
  call menu_line
  FOR_IT SHUT
  cmp edi, IN_OWN
  je .window
  ENTRY "Close the tab", IC_CLOSE, r8d
  jmp .open
.window:
  ENTRY "Close the window", IC_CLOSE, r8d
  jmp .open
.off:
  ENTRY "Start", IC_PLAY, ID(START, esi)
  ENTRY "Settings", IC_GEAR, ID(SETTINGS, esi)
  call rest_items
.open:
  mov rcx, rbx
  xor edx, edx
  mov r8d, 290
  call menu_open
FNEND

; do_MORE(rcx = frame, edx = a machine): what its page in the library has no button for
FN do_MORE, 32, rbx, rsi, rdi
  mov rbx, rcx
  mov esi, edx
  call menu_new
  MACH rdi, esi
  cmp dword [rdi + mach_t.state], M_OFF
  je .off
  ENTRY "Console", IC_TERM, ID(CON, esi)
  ENTRY "Picture of its screen", IC_CAMERA, ID(PICTURE, esi)
  call menu_line
  call up_grey
  or eax, IC_RESTART
  FOR_IT POWER, STOP_AGAIN
  ENTRY "Restart IRIX", eax, r8d
  FOR_IT POWER, STOP_NOW
  ENTRY "Switch off", IC_WARN, r8d, "like the plug"
.off:
  call rest_items
  mov rcx, rbx
  mov edx, esi
  shl edx, 16
  or edx, CMD_MORE
  mov r8d, 230
  call menu_open
FNEND
FN rest_items, 32                                 ; (esi = the machine)
  call menu_line
  ENTRY "Open its folder", IC_FOLDER, ID(OPENDIR, esi)
  MACH rcx, esi
  cmp dword [rcx + mach_t.state], M_OFF
  jne .out
  call menu_line
  ENTRY "Remove", IC_TRASH, ID(REMOVE, esi)
.out:
FNEND
STEPS_OVER                                        ; (steps.inc)
