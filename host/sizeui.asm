;
; sizeui.asm - how large IRIX's desktop is, as a person or another program says it while B2R runs:
; the window's menu "Desktop size", and tools/drive.py's size
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  IRIX learns how large its screen is from the video format in the display board's EEPROM, when its
;  X server starts.  So a size chosen here goes into the EEPROM (sys/mpg.asm mpg_size), IRIX's
;  desktop has it when its X server next starts, and the display goes with it (mpg.asm vof_loaded).
;  That lasts for as long as B2R runs; --size (host/b2r.asm) says it from the start.
;
;  A logout doesn't start the X server again, whatever setmon(1G) says: in 5.3, 6.2 and 6.5.22 xdm
;  only resets it (terminateServer is False in its xdm-config; CONFIRMED on all three 2026-12-27).
;  Keys of SGI's do (gfx/screen.asm WM_SCR_AGAIN), and end the session, so the person is asked first.
;  With no, the size waits for whenever the X server next starts.
;
;  Meanwhile the picture is scaled to the window (gfx/screen.asm).  So a person makes the window as
;  large as they like and chooses "This window's": and a pixel of IRIX's is one of the monitor's.
;
;  The menu's lines have the sizes in them, so they are written anew whenever it opens (sizeui_popup,
;  on the window's thread).  They are for the displays in that window: every pipe's with --layout one,
;  else one pipe's.  The control thread does what is chosen (host/control.asm); the EEPROM itself is
;  the main thread's (ctl_ask).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "screen.inc"
%include "control.inc"
%include "dialog.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "wtext.inc"                              ; (sys/: WSTR)

default rel
bits 64

global sizeui_menu, sizeui_popup, sizeui_chosen, sizeui_request

extern scr_want                                   ; (gfx/screen.asm)
extern vof_rms, vof_room                          ; (gfx/vof.asm)
extern mpg_size, mpg_size_is                      ; (sys/mpg.asm)
extern ctl_ask                                    ; (host/control.asm)
extern g_home                                     ; (host/page.asm)
extern dlg_tell                                   ; (host/dialog.asm)
extern log_str, log_dec, log_nl                   ; (sys/log.asm)
extern CreatePopupMenu, AppendMenuW, ModifyMenuW, PostMessageW, wsprintfW
PIPE_EXTERN g_vof_w, g_vof_h                      ; (gfx/vof.asm)

%if WINS_MAX != PIPES_MAX
  %error "control.inc: WINS_MAX: a window for each pipe"
%endif

; the menu's items: MENU_SIZE + these * 16
SI_NOW        equ 0                               ; what it is, for reading
SI_WINDOW     equ 1                               ; the size at which it fills its window
SI_SCREEN     equ 2                               ; ... the whole screen that the window is on
SI_FIXED      equ 3                               ; + a place in fixed

; what came of another program's request (MC_SIZE)
SZ_DONE       equ 1
SZ_ROOM       equ 2                               ; there aren't enough raster managers for that
SZ_NONE       equ 3                               ; there is no such pipe, or no display (-G)
SZ_SILENT     equ 4                               ; the machine stands still
SZ_BAD        equ 5

REQUEST_MAX   equ 64                              ; a request's longest, UTF-16 units
SIZES         equ 4                               ; the room for PIPES_MAX sizes, w | h << 16 each
WORDS_MAX     equ PIPES_MAX * 24                  ;   (whole 16 bytes), and for those in words
%if PIPES_MAX > SIZES
  %error "sizeui.asm: SIZES"
%endif

MF_GRAYED     equ 0x0001
MF_CHECKED    equ 0x0008
MF_POPUP      equ 0x0010
MF_SEPARATOR  equ 0x0800

section .rdata
align 4, db 0
SGI_SIZE      equ 1280 | 1024 << 16               ; (what every RealityEngine came with)
fixed:        dd 1024 | 768 << 16, SGI_SIZE, 1440 | 900 << 16, 1600 | 1200 << 16
              dd 1920 | 1080 << 16, 1920 | 1200 << 16, 2560 | 1440 << 16
FIXED_N       equ ($ - fixed) / 4

WSTR w_menu,    "Desktop size"
WSTR w_now,     "Now %s"
WSTR w_later,   "Now %s, and %s once IRIX's X server starts again"
WSTR w_window,  "This window's: %s"
WSTR w_screen,  "The whole screen's: %s"
WSTR w_times,   " (each pixel %u x %u)"
WSTR w_scaled,  " (scaled)"
WSTR w_sgi,     " (SGI's own)"
WSTR w_rms,     " (takes %u raster managers)"
WSTR w_one,     "%s%u x %u"
WSTR w_and,     " and "
WSTR w_opt,     "%s%ux%u"
WSTR w_comma,   ","
w_nothing:      dw 0
WSTR w_again,   `For a desktop of %s, IRIX's X server has to start again.\n\nStart it again now? Whoever is logged in on IRIX's screen is logged out: the programs there end at once, and what isn't saved is lost.\n\nWith No, the size comes when IRIX or its X server next starts. A logout alone doesn't do that.`
WSTR w_kept,    `\n\nThe size is kept until B2R ends. To start B2R with it: --size %s`
WSTR w_stays,   "IRIX's desktop stays %s."
WSTR w_room,    "This machine has too few raster managers for a desktop of %s."
WSTR w_none,    "The display board's memory holds no video format, so the desktop's size can't be changed."
WSTR w_silent,  "The emulated machine doesn't answer."

s_pipe:       db "b2r: pipe ", 0
s_from:       db ": from the X server's next start on the desktop is ", 0
s_by:         db " x ", 0

section .bss
alignb 16
; sizeui_popup's (the window's thread): the sizes of the displays in the window: as they are,
p_now:        resd SIZES
p_next:       resd SIZES                          ;   as they will be from the X server's next start on,
p_fills:      resd SIZES                          ;   as they would fill the window,
p_size:       resd SIZES                          ;   and those of the line in hand
line:         resw 1100                           ; that line (wsprintfW writes 1024 at most),
part:         resw WORDS_MAX                      ;   and sizes for it
part2:        resw WORDS_MAX
alignb 8
menus:        resq WINS_MAX                       ; "Desktop size" in each window
wmsg:         resw 1100                           ; a message (the control thread), and its sizes
wsizes:       resw WORDS_MAX
wopt:         resw WORDS_MAX

section .text

; in_words(rcx = room for WORDS_MAX, rdx = u32 size[SIZES]): "1280 x 1024 and 1024 x 768"
in_words:
  lea r8, [w_one]
  lea r9, [w_and]
; rax = sizes(rcx, rdx, r8 = w_one or w_opt, r9 = what is between two): the pipes' sizes but those that
; are 0 (another window's) there, in UTF-16, NUL-terminated; its end
sizes:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 56
  mov rbx, rcx
  mov rsi, rdx
  mov r12, r8
  mov r13, r9
  lea r14, [w_nothing]
  xor edi, edi
.pipe:
  mov eax, [rsi + rdi*4]
  test eax, eax
  jz .next
  mov rcx, rbx
  mov rdx, r12
  mov r8, r14
  movzx r9d, ax
  shr eax, 16
  mov [rsp + 32], rax
  call wsprintfW
  lea rbx, [rbx + rax*2]
  mov r14, r13
.next:
  inc edi
  cmp edi, PIPES_MAX
  jb .pipe
  mov rax, rbx
  BACK 56, rbx, rsi, rdi, r12, r13, r14

; sizes_are(rcx = u32 now[SIZES], rdx = u32 next[SIZES], r8 = u32 want[SIZES]): the pipes' desktops
; now, and those of their X servers' next start; 0 where want is.  Any thread
sizes_are:
  push rbx
  push rsi
  push rdi
  push r12
  push rbp
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov r12, r8
  xor edi, edi
.pipe:
  xor eax, eax
  xor edx, edx
  cmp [r12 + rdi*4], eax
  je .is
  lea rbp, [g_pipes]
  mov rbp, [rbp + rdi*8]
  call mpg_size_is
  mov edx, [g_vof_h]
  shl edx, 16
  or edx, [g_vof_w]
.is:
  mov [rsi + rdi*4], eax
  mov [rbx + rdi*4], edx
  inc edi
  cmp edi, PIPES_MAX
  jb .pipe
  add rsp, 32
  pop rbp
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; all_to(rcx = u32 want[SIZES], rdx = u32 size[SIZES], eax = a size): size: that one where want isn't
; 0, else 0.  Clobbers r8d, r9d
all_to:
  mov r8d, PIPES_MAX
.pipe:
  xor r9d, r9d
  cmp [rcx + r8*4 - 4], r9d
  cmovne r9d, eax
  mov [rdx + r8*4 - 4], r9d
  dec r8d
  jnz .pipe
  ret

; ZF = same(rcx, rdx: u32 size[SIZES] each): they are the same.  Clobbers eax, r8d
same:
  mov r8d, PIPES_MAX
.pipe:
  mov eax, [rcx + r8*4 - 4]
  cmp eax, [rdx + r8*4 - 4]
  jne .ret
  dec r8d
  jnz .pipe
.ret:
  ret

; ── the menu (the window's thread) ──────────────────────────────────────────────────────────────

; sizeui_menu(rcx = the menu of a window just made, edx = its number): ours in it, its lines still empty
sizeui_menu:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov edi, edx
  call CreatePopupMenu
  mov rbx, rax
  lea rcx, [menus]
  mov [rcx + rdi*8], rax
  mov edi, MENU_SIZE
.line:
  mov rcx, rbx
  xor edx, edx
  mov r8d, edi
  lea r9, [w_nothing]
  call AppendMenuW
  cmp edi, MENU_SIZE + SI_NOW * 16                ; (a line under what it is, and under the
  je .rule                                        ; window's and the screen's)
  cmp edi, MENU_SIZE + SI_SCREEN * 16
  jne .next
.rule:
  mov rcx, rbx
  mov edx, MF_SEPARATOR
  xor r8d, r8d
  xor r9d, r9d
  call AppendMenuW
.next:
  add edi, 16
  cmp edi, MENU_SIZE + (SI_FIXED + FIXED_N) * 16
  jb .line
  mov rcx, rsi
  mov edx, MF_POPUP
  mov r8, rbx
  lea r9, [w_menu]
  call AppendMenuW
  BACK 32, rbx, rsi, rdi

; sizeui_popup(rcx = a window, rdx = the menu of it that is about to open): ours: its lines as they
; are now
sizeui_popup:
  lea r8, [menus]
  mov eax, WINS_MAX
.ours:
  cmp [r8], rdx
  je .go
  add r8, 8
  dec eax
  jnz .ours
  ret
.go:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov rbx, rcx                                    ; the window
  mov rdi, rdx                                    ; the menu
  lea rdx, [p_fills]
  xor r8d, r8d
  call scr_want
  mov r12d, eax                                   ; how good the window's is
  movaps xmm0, [p_fills]
  movaps [p_size], xmm0
  lea rcx, [p_now]
  lea rdx, [p_next]
  lea r8, [p_fills]
  call sizes_are

  lea rcx, [part]                                 ; what it is, and will be
  lea rdx, [p_now]
  call in_words
  lea rcx, [part2]
  lea rdx, [p_next]
  call in_words
  lea rcx, [p_now]
  lea rdx, [p_next]
  call same
  lea rdx, [w_now]
  lea rax, [w_later]
  cmovne rdx, rax
  lea rcx, [line]
  lea r8, [part]
  lea r9, [part2]
  call wsprintfW
  mov esi, MENU_SIZE + SI_NOW * 16
  mov r8d, MF_GRAYED
  call .put

  lea r13, [w_window]                             ; the window's,
  mov esi, MENU_SIZE + SI_WINDOW * 16
  call .fills
  mov rcx, rbx                                    ; the screen's,
  lea rdx, [p_size]
  mov r8d, 1
  call scr_want
  mov r12d, eax
  lea r13, [w_screen]
  mov esi, MENU_SIZE + SI_SCREEN * 16
  call .fills

  mov esi, MENU_SIZE + SI_FIXED * 16              ; and the others
  lea r13, [fixed]
.fixed:
  mov r12d, [r13]
  lea rcx, [p_fills]                              ; (each display in the window)
  lea rdx, [p_size]
  mov eax, r12d
  call all_to
  lea rcx, [line]
  lea rdx, [w_one]
  lea r8, [w_nothing]
  movzx r9d, r12w
  mov eax, r12d
  shr eax, 16
  mov [rsp + 32], rax
  call wsprintfW
  lea rcx, [line]
  lea rcx, [rcx + rax*2]
  lea rdx, [p_size]
  call too_large
  test eax, eax
  jnz .large
  cmp r12d, SGI_SIZE
  jne .plain
  lea rdx, [w_sgi]
  call wsprintfW
.plain:
  call .mark
  jmp .show
.large:                                           ; not on this machine: why
  lea rdx, [w_rms]
  mov r8d, eax
  call wsprintfW
  mov r8d, MF_GRAYED
.show:
  call .put
  add r13, 4
  add esi, 16
  cmp esi, MENU_SIZE + (SI_FIXED + FIXED_N) * 16
  jb .fixed
  BACK 48, rbx, rsi, rdi, r12, r13

.fills:                                           ; a line of a size that fills something, p_size:
  sub rsp, 40                                     ; r13 its words, r12d how well, esi the item
  lea rcx, [part]
  lea rdx, [p_size]
  call in_words
  lea rcx, [line]
  mov rdx, r13
  lea r8, [part]
  call wsprintfW
  lea rcx, [line]
  lea rcx, [rcx + rax*2]
  lea rdx, [w_scaled]
  mov r8d, r12d
  mov r9d, r12d
  cmp r12d, 1
  je .said
  jb .say
  lea rdx, [w_times]
.say:
  call wsprintfW
.said:
  add rsp, 40
  call .mark
.put:                                             ; the line in the menu: esi the item, r8d MF_*
  sub rsp, 56
  mov rcx, rdi
  mov edx, esi
  mov r9d, esi
  lea rax, [line]
  mov [rsp + 32], rax
  call ModifyMenuW
  add rsp, 56
  ret
.mark:                                            ; r8d: the check mark, if p_size is what the
  lea rcx, [p_size]                               ; displays will have
  lea rdx, [p_next]
  call same
  mov ecx, MF_CHECKED
  mov r8d, 0
  cmove r8d, ecx
  ret

; eax = too_large(rdx = u32 size[SIZES], each one that some pipe can show): 0: these can; else how
; many raster managers the first that can't would take.  Keeps rcx
too_large:
  push rbx
  push rsi
  push rdi
  push rbp
  sub rsp, 40
  mov rbx, rcx
  mov rsi, rdx
  xor edi, edi
.pipe:
  mov edx, [rsi + rdi*4]
  test edx, edx
  jz .next
  lea rbp, [g_pipes]
  mov rbp, [rbp + rdi*8]
  movzx ecx, dx
  shr edx, 16
  call vof_room
  test eax, eax
  jnz .next
  mov ecx, [rsi + rdi*4]
  mov edx, ecx
  movzx ecx, cx
  shr edx, 16
  call vof_rms
  jmp .out
.next:
  inc edi
  cmp edi, PIPES_MAX
  jb .pipe
  xor eax, eax
.out:
  mov rcx, rbx
  add rsp, 40
  pop rbp
  pop rdi
  pop rsi
  pop rbx
  ret

; ── what is chosen or asked (the control thread) ────────────────────────────────────────────────

; sizeui_chosen(ecx = an item of the menu, rdx = the window): done, and IRIX's X server starts again if
; the person says so; or they are told why it can't be
sizeui_chosen:
  push rbx
  push rsi
  push rdi
  sub rsp, 80                                     ; (32: now, 48: next, 64: want)
  mov rbx, rdx
  mov esi, ecx
  shr esi, 4
  sub esi, MENU_SIZE / 16
  jz .out                                         ; (SI_NOW)
  cmp esi, SI_FIXED + FIXED_N
  jae .out
  mov rcx, rbx
  lea rdx, [rsp + 64]
  xor r8d, r8d
  cmp esi, SI_SCREEN
  sete r8b
  call scr_want
  sub esi, SI_FIXED
  jb .want
  lea rcx, [rsp + 64]
  mov rdx, rcx
  lea rax, [fixed]
  mov eax, [rax + rsi*4]
  call all_to
.want:
  lea rcx, [rsp + 64]
  call change
  mov edi, eax
  lea rcx, [wsizes]
  lea rdx, [rsp + 64]
  call in_words
  cmp edi, SZ_DONE
  jne .cant
  lea rcx, [rsp + 32]                             ; is it that already?
  lea rdx, [rsp + 48]
  lea r8, [rsp + 64]
  call sizes_are
  lea rcx, [rsp + 32]
  lea rdx, [rsp + 64]
  call same
  lea rdx, [w_stays]
  je .tell
  or eax, -1                                      ; the option: every pipe's
  movd xmm0, eax
  pshufd xmm0, xmm0, 0
  movups [rsp + 64], xmm0
  mov eax, [g_npipes]
.none:
  cmp eax, PIPES_MAX
  jae .all
  and dword [rsp + 64 + rax*4], 0
  inc eax
  jmp .none
.all:
  lea rcx, [rsp + 32]
  lea rdx, [rsp + 48]
  lea r8, [rsp + 64]
  call sizes_are
  lea rcx, [wopt]
  lea rdx, [rsp + 48]
  lea r8, [w_opt]
  lea r9, [w_comma]
  call sizes
  mov edi, MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2
  lea rdx, [w_again]
  jmp .say
.tell:
  mov edi, MB_ICONINFO
  jmp .say
.cant:
  mov ecx, edi
  mov edi, MB_ICONERROR
  lea rdx, [w_room]
  cmp ecx, SZ_ROOM
  je .say
  lea rdx, [w_none]
  cmp ecx, SZ_NONE
  je .say
  lea rdx, [w_silent]
.say:
  lea rcx, [wmsg]
  lea r8, [wsizes]
  call wsprintfW
  test edi, MB_YESNO
  jz .said
  cmp qword [g_home], 0                           ; (B2R's interface keeps it in the machine's settings)
  jne .said
  mov eax, eax
  lea rcx, [wmsg]
  lea rcx, [rcx + rax*2]
  lea rdx, [w_kept]
  lea r8, [wopt]
  call wsprintfW
.said:
  mov rcx, rbx
  lea rdx, [wmsg]
  mov r8d, edi
  call dlg_tell
  cmp eax, IDYES                                  ; (only w_again's)
  jne .out
  mov rcx, rbx
  mov edx, WM_SCR_AGAIN
  xor r8d, r8d
  xor r9d, r9d
  call PostMessageW
.out:
  BACK 80, rbx, rsi, rdi

; eax = sizeui_request(rcx = a COPYDATASTRUCT): another program's, "WxH[,WxH[,WxH]]" in UTF-16: the pipes'
; sizes, or one for all of them.  SZ_*
sizeui_request:
  sub rsp, 56                                     ; (32: the sizes)
  mov rdx, [rcx + 16]                             ; lpData
  mov r9d, [rcx + 8]                              ; cbData
  shr r9d, 1                                      ; its units
  cmp r9d, REQUEST_MAX
  ja .bad
  xor eax, eax
  mov [rsp + 32], rax
  mov [rsp + 40], rax
  xor r10d, r10d                                  ; the pipe
.size:
  call .number
  jz .bad
  mov r11d, ecx
  call .unit
  or eax, 0x20
  cmp eax, 'x'
  jne .bad
  call .number
  jz .bad
  shl ecx, 16
  or ecx, r11d
  mov [rsp + 32 + r10*4], ecx
  inc r10d
  call .unit
  jz .end
  cmp eax, ','
  jne .bad
  cmp r10d, PIPES_MAX
  jb .size
.bad:
  mov eax, SZ_BAD
  jmp .out
.end:
  cmp r10d, 1                                     ; one: every pipe's
  jne .ask
.all:
  cmp r10d, [g_npipes]
  jae .ask
  mov [rsp + 32 + r10*4], ecx
  inc r10d
  jmp .all
.ask:
  lea rcx, [rsp + 32]
  call change
.out:
  add rsp, 56
  ret
.unit:                                            ; eax = the text's next unit; ZF, 0: its end
  xor eax, eax
  test r9d, r9d
  jz .unit_is
  mov ax, [rdx]
  add rdx, 2
  dec r9d
.unit_is:
  test eax, eax
  ret
.number:                                          ; ecx = the number there; ZF: none, 0, or more than
  xor ecx, ecx                                    ; fits.  Clobbers eax, r8d
.digit:
  test r9d, r9d
  jz .number_is
  movzx eax, word [rdx]
  sub eax, '0'
  cmp eax, 9
  ja .number_is
  imul ecx, ecx, 10
  add ecx, eax
  add rdx, 2
  dec r9d
  cmp ecx, 0xffff
  jbe .digit
  xor ecx, ecx
.number_is:
  test ecx, ecx
  ret

; eax = change(rcx = u32 want[SIZES], 0: as it is): the pipes' desktops have these sizes from their X
; servers' next start on: all of them, or else none.  SZ_*
change:
  push rbx
  push rdi
  push rbp
  sub rsp, 32
  mov rbx, rcx
  xor edi, edi
.pipe:
  mov edx, [rbx + rdi*4]
  test edx, edx
  jz .next
  lea rax, [g_pipes]
  mov rbp, [rax + rdi*8]
  mov eax, SZ_NONE
  test rbp, rbp
  jz .out
  movzx ecx, dx
  shr edx, 16
  cmp ecx, DESK_MINW
  jb .room
  cmp edx, DESK_MINH
  jb .room
  call vof_room
  test eax, eax
  jz .room
  call mpg_size_is
  mov ecx, eax
  mov eax, SZ_NONE
  test ecx, ecx
  jz .out
.next:
  inc edi
  cmp edi, PIPES_MAX
  jb .pipe
  lea rcx, [host_do]
  mov rdx, rbx
  call ctl_ask
  cmp eax, ASK_SILENT
  mov ecx, SZ_SILENT
  cmove eax, ecx
.out:
  add rsp, 32
  pop rbp
  pop rdi
  pop rbx
  ret
.room:
  mov eax, SZ_ROOM
  jmp .out

; eax = host_do(rcx = change's): in the EEPROMs, and in the log (the main thread).  SZ_*
host_do:
  push rbx
  push rdi
  push rbp
  sub rsp, 32
  mov rbx, rcx
  xor edi, edi
.pipe:
  mov edx, [rbx + rdi*4]
  test edx, edx
  jz .next
  lea rax, [g_pipes]
  mov rbp, [rax + rdi*8]
  movzx ecx, dx
  shr edx, 16
  call mpg_size
  lea rcx, [s_pipe]
  call log_str
  mov ecx, edi
  call log_dec
  lea rcx, [s_from]
  call log_str
  movzx ecx, word [rbx + rdi*4]
  call log_dec
  lea rcx, [s_by]
  call log_str
  movzx ecx, word [rbx + rdi*4 + 2]
  call log_dec
  call log_nl
.next:
  inc edi
  cmp edi, PIPES_MAX
  jb .pipe
  mov eax, SZ_DONE
  add rsp, 32
  pop rbp
  pop rdi
  pop rbx
  ret
