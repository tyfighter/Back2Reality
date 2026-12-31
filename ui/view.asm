;
; view.asm - a running machine's tab: the row of tools, its screen, the status line, and what the tools do
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The screen itself isn't ours to draw: it is the machine's own window, which lies in ours
;  (host/page.inc WM_SCR_HOST).  A paint leaves room for it and says where that is (frame_t.host); mach_hosts
;  passes it on.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"

global view_paint, view_pictures
global do_FULL, do_PICTURE

extern png_write, clip_picture                    ; (picture.asm)

WORDS_W    equ 960                                ; from this width on the tools have their names, units,
FEW_W      equ 560                                ;   and below this one even those that always have them don't

section .rdata
WSTR w_pictures, "Pictures"
WSTR w_grab,     "Ctrl+Alt frees the mouse"
WSTR w_click,    "A click into the picture gives IRIX the mouse and the keyboard"
WSTR w_promgrab, "A click into the picture gives the machine the mouse and the keyboard"
WSTR w_downing,  "IRIX is shutting down"
align 4, db 0
act_icons: db IC_HDD, IC_DISC, IC_NET, IC_SOUND, IC_SHARED   ; by PA_*
ACTS       equ $ - act_icons
%if PA_DISK != 0 || PA_CD != 1 || PA_NET != 2 || PA_SOUND != 3 || PA_SHARE != 4
  %error "view.asm: act_icons"
%endif

section .bss
alignb 16
BOXES view, row, low, part, mark
pic_path:  resw PATHS + 16

section .text

; view_paint(rcx = box_t, edx = a machine)
FN view_paint, 32 + 16, rbx, rsi, rdi, r12
  BOXCOPY view, rcx
  mov esi, edx
  MACH rbx, edx
  mov rdi, [rbx + mach_t.page]                    ; (0: it has just been started)
  mov rcx, rbx
  call pic_of
  mov ecx, eax
  mov [rsp + 40], ecx
  call dr_hue
  CUT t, row, view, 44
  CUT b, low, view, 30
  mov ecx, esi
  call view_tools
  mov ecx, esi
  call status
  FILL view, 0xff000000
  test rdi, rdi
  jz .starts
  cmp qword [rdi + page_t.hwnd], 0
  je .starts
  cmp dword [rdi + page_t.full], 0
  jne .full
  mov rax, [fr_now]                               ; its window lies here
  movups xmm0, [view]
  movups [rax + frame_t.host], xmm0
  jmp .out
.starts:
  MIDDLE part, view, 400, 96 + 14 + 20
  CUT t, mark, part, 96
  MIDDLE mark, mark, 96, 0
  mov dword [v_fade], 150
  PICTURE_IN mark, [rsp + 40], 96
  mov dword [v_fade], 256
  SKIP t, part, 14
  S_NEW
  lea rax, [rbx + set_t.name]
  S_ADD rax
  S_ADD " is being switched on"
  S_END
  TEXT part, T_BODY | T_CENTRE, 0xffa0a0a0, rax
  jmp .out
.full:
  TEXT view, T_BODY | T_CENTRE, 0xffa0a0a0, "Its screen fills the monitor. Ctrl+Alt+Enter brings it back here."
.out:
FNEND

; ── the row of tools ──────────────────────────────────────────────────────────────────────────
%macro TOOL 4                                     ; TOOL "its name", IC_* | K_*, command, what is above the machine's number
  mov r8d, (%2) | K_BARE | K_TAB13
  or r8d, r12d
  mov r9d, esi
  shl r9d, 16
  or r9d, CMD_%3 | ((%4) << 24)
  LEAW rdx, %1
  lea rcx, [row]
  call k_button_l
%endmacro
%macro LINE_BETWEEN 0
  STEPS_ONE 1
  SKIP l, row, 5
  CUT l, part, row, 1
  MIDDLE part, part, 0, 18
  FILL part, C_LINE
  SKIP l, row, 5
  STEPS_ONE 0
%endmacro

; view_tools(ecx = a machine): in row
FN view_tools, 32, rbx, rsi, rdi, r12
  mov esi, ecx
  PAD row, row, 10, 6
  mov edi, [row + box_t.r]
  sub edi, [row + box_t.l]
  xor r12d, r12d                                  ; K_ICON: those that always have their names go without
  mov ebx, K_ICON
  PX eax, FEW_W
  cmp edi, eax
  cmovl r12d, ebx
  mov rax, [fr_now]                               ; at the right: a window of its own, or back
  cmp dword [rax + frame_t.kind], F_OWN
  mov r9d, esi
  mov r8d, IC_OUT | K_BARE | K_TAB13
  LEAW rdx, "Own window"
  mov ecx, CMD_OUT
  jne .move
  mov r8d, IC_IN | K_BARE | K_TAB13
  LEAW rdx, "Back to a tab"
  mov ecx, CMD_DOCK
.move:
  shl r9d, 16
  or r9d, ecx
  or r8d, r12d
  lea rcx, [row]
  call k_button_r
  TOOL "Shut down", IC_POWER | K_DROP, TOOL, TOOL_POWER
  PX eax, WORDS_W
  cmp edi, eax
  cmovl r12d, ebx                                 ; and from here on
  LINE_BETWEEN
  TOOL "Full screen", IC_FULL, FULL, 0
  TOOL "Desktop size", IC_SIZE | K_DROP, TOOL, TOOL_SIZE
  LINE_BETWEEN
  MACH rax, esi                                   ; (a machine without a CD-ROM drive has no such tool)
  mov rax, [rax + mach_t.page]
  test rax, rax
  jz .files
  cmp dword [rax + page_t.cds], 0
  je .files
  TOOL "CD-ROM", IC_DISC | K_DROP, TOOL, TOOL_CD
.files:
  TOOL "Files", IC_FOLDER | K_DROP, TOOL, TOOL_FILES
  LINE_BETWEEN
  TOOL "Picture", IC_CAMERA, PICTURE, 0
  TOOL "Console", IC_TERM, CON, 0
FNEND

; ── the status line ───────────────────────────────────────────────────────────────────────────
; status(ecx = a machine): in low
FN status, 32, rbx, rsi, rdi, r12, r13
  mov esi, ecx
  MACH rbx, ecx
  mov rdi, [rbx + mach_t.page]
  PAD low, low, 14, 0
  test rdi, rdi
  jz .out
  ; at the right, from its end: what its devices do, how busy its processors are
  mov r12d, ACTS - 1
.act:
  cmp r12d, PA_SOUND
  jne .has
  cmp dword [rbx + set_t.sound], SOUND_NONE
  je .nextact
  cmp dword [rbx + set_t.model], MODEL_ONYX4
  jb .nextact
.has:
  CUT r, part, low, 17
  SKIP r, low, 15
  mov r13d, C_TX3
  bt dword [rbx + mach_t.acts], r12d
  jnc .idle
  mov r13d, C_TX2
.idle:
  lea rcx, [act_icons]
  movzx edx, byte [rcx + r12]
  ICON_IN part, edx, 17, r13d
  cmp r13d, C_TX2
  jne .nextact
  MIDDLE part, part, 0, 17                        ; a green dot at its lower right
  PX eax, 3
  add eax, [part + box_t.r]
  mov [mark + box_t.r], eax
  PX ecx, 6
  sub eax, ecx
  mov [mark + box_t.l], eax
  PX eax, 1
  add eax, [part + box_t.b]
  mov [mark + box_t.b], eax
  sub eax, ecx
  mov [mark + box_t.t], eax
  FILL mark, C_OK, 3
.nextact:
  dec r12d
  jns .act
  mov r12d, [rdi + page_t.cpus]
  cmp r12d, 64
  ja .left
  lea r8d, [r12 * 4 - 1]
  CUT r, part, low, r8d
  MIDDLE part, part, 0, 14
  lea rcx, [part]
  lea rdx, [rbx + mach_t.load]
  mov r8d, r12d
  mov r9d, 1
  call k_bars
  SKIP r, low, 18
.left:                                            ; at the left: what the mouse does, or what there is to say now
  mov r13d, C_TX2
  cmp qword [rbx + mach_t.noted], 0
  je .usual
  lea rax, [rbx + mach_t.note]
  jmp .say
.usual:
  cmp dword [rdi + page_t.stopping], PS_ASKED
  jne .mouse
  lea rax, [w_downing]
  mov r13d, C_TX
  jmp .say
.mouse:
  cmp qword [rdi + page_t.hwnd], 0
  je .sizes
  lea rax, [w_grab]
  cmp dword [rdi + page_t.taken], 0
  jne .say
  lea rax, [w_click]
  lea rcx, [w_promgrab]
  cmp dword [rdi + page_t.up], 0
  cmove rax, rcx
.say:
  TEXT low, T_SMALL, r13d, rax
  add [low + box_t.l], eax
  SKIP l, low, 18
.sizes:
  cmp qword [rdi + page_t.hwnd], 0
  je .out
  mov ecx, esi
  call mach_size_text
  TEXT low, T_SMALL, C_TX2, rax
  add [low + box_t.l], eax
  SKIP l, low, 18
  mov ecx, esi
  call mach_fps_text
  TEXT low, T_SMALL, C_TX2, rax
.out:
FNEND

; ── what the tools do ─────────────────────────────────────────────────────────────────────────
do_FULL:                                          ; (edx = a machine) over all of the monitor, or not any more
  MACH rax, edx
  mov rax, [rax + mach_t.page]
  test rax, rax
  jz .out
  mov ecx, edx
  mov edx, [rax + page_t.full]
  xor edx, 1
  jmp mach_full
.out:
  ret

; do_PICTURE(edx = a machine): what its screen shows now, into its folder Pictures, and into Windows' clipboard.  The machine
; is asked for it, and view_pictures goes on when it is there
do_PICTURE:
  MACH rcx, edx
  mov rax, [rcx + mach_t.page]
  test rax, rax
  jz .out
  mov edx, [rax + page_t.shot]
  cmp edx, [rax + page_t.shot_n]                  ; (one for the library may be on its way: the next one)
  jne .next
  inc edx
  mov [rax + page_t.shot], edx
.next:
  mov [rcx + mach_t.wanted], edx
.out:
  ret

; view_pictures(ecx = a machine that runs): the picture that was wanted, once it is there (mach_clock)
FN view_pictures, 32 + 24, rbx, rsi, rdi
  mov esi, ecx
  MACH rbx, ecx
  mov rdi, [rbx + mach_t.page]
  mov eax, [rbx + mach_t.wanted]
  test eax, eax
  jz .out
  cmp eax, [rdi + page_t.shot_n]
  jne .out
  and dword [rbx + mach_t.wanted], 0
  mov ecx, esi
  call mach_shots                                 ; -> rax = its pixels, or 0
  test rax, rax
  jz .none
  mov rcx, rax
  mov edx, [rdi + page_t.shot_w]
  mov r8d, [rdi + page_t.shot_h]
  mov eax, edx
  imul eax, r8d
  dec eax
  cmp eax, PAGE_SCREEN / 4
  jae .none
  call clip_picture
  lea rcx, [pic_path]                             ; FOLDER\Pictures\2026-12-27 23.58.31.png
  lea rdx, [rbx + mach_t.folder]
  lea r8, [w_pictures]
  call path_join
  lea rcx, [pic_path]
  xor edx, edx
  call CreateDirectoryW
  lea rcx, [rsp + 40]
  call GetLocalTime
  S_NEW
  movzx ecx, word [rsp + 40]
  call s_num
  S_ADD "-"
  movzx ecx, word [rsp + 42]
  call .two
  S_ADD "-"
  movzx ecx, word [rsp + 46]
  call .two
  S_ADD " "
  movzx ecx, word [rsp + 48]
  call .two
  S_ADD "."
  movzx ecx, word [rsp + 50]
  call .two
  S_ADD "."
  movzx ecx, word [rsp + 52]
  call .two
  S_ADD ".png"
  S_END
  lea rcx, [pic_path]
  lea rdx, [pic_path]
  mov r8, rax
  call path_join
  lea rcx, [pic_path]
  mov rdx, [rbx + mach_t.shots]
  mov r8d, [rdi + page_t.shot_w]
  mov r9d, [rdi + page_t.shot_h]
  call png_write
  test eax, eax
  jz .none
  LEAW rdx, "The picture is in the clipboard, and in the machine's folder Pictures"
  jmp .note
.none:
  LEAW rdx, "The picture couldn't be written"
.note:
  mov ecx, esi
  call mach_note
  OUT
.two:                                             ; (ecx below 100: two digits)
  sub rsp, 40
  mov [rsp + 32], ecx
  cmp ecx, 10
  jae .digits
  S_ADD "0"
.digits:
  mov ecx, [rsp + 32]
  call s_num
  add rsp, 40
  ret
.out:
FNEND
STEPS_OVER                                        ; (steps.inc)
