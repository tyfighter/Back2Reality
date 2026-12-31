;
; main.asm - the interface's beginning and end, its message loop, and the messages that aren't a single window's
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  b2r without options (host/b2r.asm) comes to ui_main.  All of the interface runs on this one
;  thread: messages first, then the windows that need painting, and ten times a second a look
;  at the machines (ui/process.asm).  The machines are processes of their own.  docs/interface.md
;  describes it all: the windows, the library's files, how a machine and the interface talk.
;
;  Nothing here works without Vulkan, and neither does a machine's screen: so a PC without it gets
;  Windows' message box, and that is all.
;
;  One interface a library: a second one started for the same folder brings the first to the front.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%include "app.inc"
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

global ui_asked, ui_main, main_message, last_used, ui_fault_log, ui_fault_said, docs_dir, lib_hash

extern fr_class, dr_start, dr_look, tx_start, s_start
extern mach_said                                  ; (process.asm)
extern mach_active                                ; (process.asm)
extern proms_drop, menu_away                      ; (proms.asm, menu.asm)
extern ask_look, tray_message, tray_again, tray_new     ; (ask.asm)
extern bar_look, tip_look                         ; (bar.asm)
extern ed_look                                    ; (edit.asm)
extern g_log_to                                   ; (sys/log.asm)
extern MsgWaitForMultipleObjectsEx, PeekMessageW, CreateMutexW, FindWindowExW, AllowSetForegroundWindow
extern GetConsoleProcessList, FreeConsole, GetEnvironmentVariableW, CreateThread, ShutdownBlockReasonCreate, ShutdownBlockReasonDestroy

WM_AGAIN   equ WM_APP + 5001                      ; another interface was started for a library: wParam = lib_hash
WM_QUERYENDSESSION equ 0x11
WM_ENDSESSION equ 0x16
PM_REMOVE  equ 1
QS_ALLINPUT equ 0x04ff

section .rdata
WSTR w_title,    "Back2Reality"
WSTR w_opt_lib,  "--library"
WSTR w_mutex,    "Local\b2r-library-0000000000000000"
WSTR w_class,    "b2r_frame"
WSTR w_noletter, "B2R needs Windows 10 or later: this Windows has no DirectWrite that it can use."
WSTR w_home,     "USERPROFILE"
WSTR w_cloud1,   "OneDrive"
WSTR w_cloud2,   "OneDriveCommercial"
WSTR w_cloud3,   "OneDriveConsumer"
WSTR w_fault, "An error in B2R's window has ended it. Machines that were running go on, each in a window of ", \
              "its own; start B2R again, and it has them back.", 13, 10, 13, 10, \
              "What is known of the error is in crash.txt, in the folder of your machines."
align 8, db 0
clouds:    ADDRS w_cloud1, w_cloud2, w_cloud3, 0     ; where Windows says which folder is OneDrive's
s_shell32: db "shell32.dll", 0
s_folder:  db "SHGetKnownFolderPath", 0
align 4, db 0
docs_id:   dd 0xfdd39ad0                          ; FOLDERID_Documents
           dw 0x238f, 0x46af
           db 0xad, 0xb4, 0x6c, 0x85, 0x48, 0x03, 0x69, 0xc7

section .bss
BOXES                                             ; (its steps: steps.inc)
alignb 8
lib_hash:  resq 1                                 ; of lib_dir's letters
mutex_at:  resw 64
word_at:   resw PATHS
fault_at:  resw PATHS

section .text

; ui_asked() -> eax = 1: the command line asks for the interface: it has no options, or --library
FN ui_asked, 32, rsi, rdi, rbx
  call GetCommandLineW
  mov rsi, rax
  call next_word                                  ; (the program's own name)
  call next_word
  mov ebx, 1
  cmp word [word_at], 0
  je .out
  lea rcx, [word_at]
  lea rdx, [w_opt_lib]
  call w_same
  je .out
  xor ebx, ebx
.out:
  mov eax, ebx
FNEND

; ui_main() -> eax = the exit code
FN ui_main, 32 + 64, rbx, rsi, rdi
  lea rcx, [rsp + 48]                             ; Windows before 11 24H2 makes a console for a program like this one
  mov edx, 2                                      ; that a double click starts (host/b2r.manifest): away with one
  call GetConsoleProcessList                      ; that is only ours
  cmp eax, 1
  jne .console
  call FreeConsole
.console:
  MEM_ARRAYS ui, 0, "the interface's arrays"
  mov rcx, -4                                     ; DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
  call SetProcessDpiAwarenessContext
  call s_start
  ; --library FOLDER, or Documents\Back2Reality
  call GetCommandLineW
  mov rsi, rax
  call next_word                                  ; (the program's own name)
.arg:
  call next_word
  cmp word [word_at], 0
  je .args
  lea rcx, [word_at]
  lea rdx, [w_opt_lib]
  call w_same
  jne .arg
  call next_word
  lea rcx, [word_at]
  mov edx, PATHS
  lea r8, [lib_dir]
  xor r9d, r9d
  call GetFullPathNameW
.args:
  cmp word [lib_dir], 0
  jne .have
  call docs_dir
.have:
  call only_one
  test eax, eax
  jz .other
  call dr_start
  test eax, eax
  jnz .vulkan
  mov rdx, [dr_why]
.box:                                             ; rdx = what is missing
  xor ecx, ecx
  lea r8, [w_title]
  mov r9d, 0x10                                   ; MB_ICONERROR
  call MessageBoxW
  mov eax, 3
  OUT
.vulkan:
  call tx_start
  test eax, eax
  lea rdx, [w_noletter]
  jz .box
  call fr_class
  or dword [lib_sel], -1
  call lib_load
  mov eax, [lib_theme]
  mov [g_theme], eax
  call fr_theme
  call mach_find
  ; the machine that was used last is chosen
  call last_used
  mov [lib_sel], eax
  call main_open
  call mach_tabs
  xor ecx, ecx
  xor edx, edx
  mov r8d, 100
  lea r9, [clock]
  call SetTimer
.loop:
  lea rcx, [rsp + 48]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], PM_REMOVE
  call PeekMessageW
  test eax, eax
  jz .idle
  cmp dword [rsp + 56], 0x12                      ; WM_QUIT
  je .quit
  lea rcx, [rsp + 48]
  call TranslateMessage
  lea rcx, [rsp + 48]
  call DispatchMessageW
  jmp .loop
.idle:                                            ; what moves is painted at each refresh (dr_begin waits for it)
  xor edi, edi
  mov rbx, [frames_ptr]
.frame:
  cmp qword [rbx + frame_t.hwnd], 0
  je .next
  test dword [rbx + frame_t.flags], FL_MOVES
  jz .next
  mov edi, 1
  mov rcx, rbx
  call fr_paint
.next:
  add rbx, frame_t_size
  mov rax, [frames_ptr]
  lea rax, [rax + FRAMES * frame_t_size]
  cmp rbx, rax
  jb .frame
  call mach_hosts
  test edi, edi
  jnz .loop
  xor ecx, ecx
  xor edx, edx
  mov r8d, -1
  mov r9d, QS_ALLINPUT
  mov dword [rsp + 32], 4                         ; MWMO_INPUTAVAILABLE
  call MsgWaitForMultipleObjectsEx
  jmp .loop
.quit:
  mov eax, [rsp + 64]                             ; its wParam
  OUT
.other:
  xor eax, eax
FNEND
extern dr_why

; next_word: the next word of the command line, from rsi on, into word_at: up to a blank outside of double quotes, and without those
next_word:
  lea rdi, [word_at]
  xor ecx, ecx                                    ; 1: inside quotes
.blank:
  movzx eax, word [rsi]
  cmp eax, ' '
  je .skip
  cmp eax, 9
  jne .letter
.skip:
  add rsi, 2
  jmp .blank
.letter:
  movzx eax, word [rsi]
  test eax, eax
  jz .end
  add rsi, 2
  cmp eax, '"'
  je .quote
  test ecx, ecx
  jnz .put
  cmp eax, ' '
  je .end
  cmp eax, 9
  je .end
.put:
  lea rdx, [word_at + 2 * PATHS - 2]
  cmp rdi, rdx
  jae .letter
  stosw
  jmp .letter
.quote:
  xor ecx, 1
  jmp .letter
.end:
  mov word [rdi], 0
  ret

; clock(hwnd, message, id, time): ten times a second, also while Windows moves a window
clock:
  sub rsp, 40
  call mach_clock
  call mach_hosts
  call ask_look
  call bar_look
  call tip_look
  call ed_look
  call dr_look
  add rsp, 40
  ret

; ui_fault_log(): a fault ends the interface (host/b2r.asm crash_handler): what is known of it goes to crash.txt in the
; library's folder, for that is where the log goes from here on
FN ui_fault_log, 32 + 32
  lea rcx, [fault_at]
  lea rdx, [lib_dir]
  LEAW r8, "crash.txt"
  call path_join
  lea rcx, [fault_at]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  mov r8d, 1                                      ; FILE_SHARE_READ
  xor r9d, r9d
  mov qword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov qword [rsp + 40], 0x80                      ; FILE_ATTRIBUTE_NORMAL
  mov qword [rsp + 48], 0
  call CreateFileW
  cmp rax, -1
  je .out
  mov [g_log_to], rax
.out:
FNEND

; ui_fault_said(): ... and it is written: a person is told, from another thread, for this one's windows would paint meanwhile
FN ui_fault_said, 32 + 16
  cmp byte [shots], 0                             ; (a test's desktop: nobody would press OK)
  jne .out
  xor ecx, ecx
  xor edx, edx
  lea r8, [fault_box]
  xor r9d, r9d
  mov qword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateThread
  mov rcx, rax
  mov edx, -1
  call WaitForSingleObject
.out:
FNEND
fault_box:
  sub rsp, 40
  xor ecx, ecx
  lea rdx, [w_fault]
  lea r8, [w_title]
  mov r9d, 0x10                                   ; MB_ICONERROR
  call MessageBoxW
  add rsp, 40
  ret

; docs_dir: lib_dir = Documents\Back2Reality; but where OneDrive has the documents, Back2Reality in the person's own folder: disks are large,
; and OneDrive would send them away at every change
FN docs_dir, 32 + 32, rbx, rsi
  lea rcx, [s_shell32]
  call LoadLibraryA
  mov rcx, rax
  lea rdx, [s_folder]
  call GetProcAddress
  test rax, rax
  jz .out
  lea rcx, [docs_id]
  xor edx, edx
  xor r8d, r8d
  lea r9, [rsp + 40]
  and qword [r9], 0
  call rax
  test eax, eax
  jnz .out
  mov rbx, [rsp + 40]                             ; (Windows' memory: kept, it is once)
  lea rsi, [clouds]
.cloud:
  mov rcx, [rsi]
  test rcx, rcx
  jz .here
  add rsi, 8
  lea rdx, [word_at]
  mov r8d, PATHS
  call GetEnvironmentVariableW
  dec eax
  cmp eax, PATHS - 1                              ; (there is none: 0; or it is too long)
  jae .cloud
  mov rcx, rbx
  lea rdx, [word_at]
  call w_begins
  test rax, rax
  jz .cloud
  lea rcx, [w_home]
  lea rdx, [word_at]
  mov r8d, PATHS
  call GetEnvironmentVariableW
  dec eax
  cmp eax, PATHS - 1
  jae .here
  lea rbx, [word_at]
.here:
  lea rcx, [lib_dir]
  mov rdx, rbx
  lea r8, [w_title]
  call path_join
.out:
FNEND

; only_one() -> eax = 1: no other interface runs for this library; 0: one does, and comes to the front
FN only_one, 32 + 32, rbx, rsi
  mov rax, 0xcbf29ce484222325                     ; (FNV-1a, over capitals)
  mov r8, 0x100000001b3
  lea rcx, [lib_dir]
.letter:
  movzx edx, word [rcx]
  add rcx, 2
  test edx, edx
  jz .hashed
  lea r9d, [rdx - 'a']
  cmp r9d, 25
  ja .capital
  sub edx, 32
.capital:
  xor rax, rdx
  imul rax, r8
  jmp .letter
.hashed:
  mov [lib_hash], rax
  lea rcx, [mutex_at]
  lea rdx, [w_mutex]
  mov r8d, 64
  call w_copy
  mov rcx, rax                                    ; its last 16 letters: the number
  mov rax, [lib_hash]
  mov r8d, 16
.digit:
  mov edx, eax
  and edx, 15
  cmp edx, 10
  jb .low
  add edx, 'a' - '0' - 10
.low:
  add edx, '0'
  sub rcx, 2
  mov [rcx], dx
  shr rax, 4
  dec r8d
  jnz .digit
  xor ecx, ecx
  mov edx, 1
  lea r8, [mutex_at]
  call CreateMutexW
  call GetLastError
  cmp eax, 183                                    ; ERROR_ALREADY_EXISTS
  mov eax, 1
  jne .out
  mov ecx, -1                                     ; ASFW_ANY
  call AllowSetForegroundWindow
  xor ebx, ebx
.window:
  xor ecx, ecx
  mov rdx, rbx
  lea r8, [w_class]
  xor r9d, r9d
  call FindWindowExW
  mov rbx, rax
  test rax, rax
  jz .out
  mov rcx, rbx
  mov edx, WM_AGAIN
  mov r8, [lib_hash]
  xor r9d, r9d
  call PostMessageW
  jmp .window
.out:
FNEND

; last_used() -> eax = the machine that was used last, or the first; -1: there is none
last_used:
  or eax, -1
  xor r8, r8                                      ; the latest so far
  xor edx, edx
.machine:
  cmp edx, [machs_n]
  jae .out
  MACH rcx, edx
  cmp word [rcx + mach_t.folder], 0
  je .next
  test r8, r8
  jz .this
  xor r9d, r9d                                    ; (dates as YYYY-MM-DD hh:mm: as texts)
.letter:
  movzx r10d, word [rcx + set_t.last + r9 * 2]
  cmp r10w, [r8 + set_t.last + r9 * 2]
  ja .this
  jb .next
  test r10d, r10d
  jz .next
  inc r9d
  jmp .letter
.this:
  mov r8, rcx
  mov eax, edx
.next:
  inc edx
  jmp .machine
.out:
  ret

; ── messages ──────────────────────────────────────────────────────────────────────────────────
; main_message(rcx = frame, edx = message, r8 = wParam, r9 = lParam) -> eax = 1: taken, rdx = the answer
FN main_message, 32 + 16, rbx, rsi, rdi
  mov rbx, rcx
  mov rsi, r8
  mov rdi, r9
  cmp edx, WM_ACTIVATE
  je .activate
  cmp edx, WM_CHAR
  je .char
  cmp edx, WM_DROPFILES
  je .drop
  cmp edx, WM_HOSTED
  je .hosted
  cmp edx, WM_AGAIN
  je .again
  cmp edx, WM_TRAY
  je .tray
  cmp edx, WM_QUERYENDSESSION
  je .ends
  cmp edx, WM_ENDSESSION
  je .ended
  test edx, edx
  jz .no
  cmp edx, [tray_new]
  je .traynew
.no:
  xor eax, eax
  OUT
.activate:                                        ; a menu goes as soon as something else is in front
  mov rcx, rbx
  mov edx, esi
  mov r8, rdi
  call menu_away
  mov rcx, rbx
  mov edx, esi
  call mach_active
  jmp .no
.char:                                            ; no field has the keyboard: a console may
  cmp dword [rbx + frame_t.kind], F_OWN
  ja .no
  mov eax, [rbx + frame_t.front]
  mov ecx, [rbx + frame_t.tabs + rax * 4]
  test ecx, TAB_CON
  jz .no
  movzx ecx, cl
  mov edx, esi
  call con_char
  jmp .taken
.drop:
  mov rcx, rbx
  mov rdx, rsi
  call proms_drop
  jmp .taken
.hosted:                                          ; a machine: the mouse and the keyboard are Windows' again
  mov rcx, rbx
  mov edx, esi
  mov r8d, edi
  call mach_said
  jmp .taken
.again:
  cmp rsi, [lib_hash]
  jne .no
  cmp dword [rbx + frame_t.kind], F_MAIN
  jne .taken
  call app_back
  jmp .taken
.ends:                                            ; Windows shuts down, or the person logs off: not while IRIX is up
  xor edx, edx                                    ; somewhere.  Windows shows the reason, and the person may go on all the same
.up:
  cmp edx, [machs_n]
  jae .noneup
  MACH rsi, edx
  inc edx
  cmp dword [rsi + mach_t.state], M_OFF
  je .up
  cmp dword [rsi + mach_t.up], 0
  je .up
  S_NEW
  S_ADD "IRIX is still running on "
  lea rax, [rsi + set_t.name]
  S_ADD rax
  S_ADD ". Shut it down first, so that its disk stays clean."
  S_END
  mov rcx, [rbx + frame_t.hwnd]
  mov rdx, rax
  call ShutdownBlockReasonCreate
  jmp .taken                                      ; (FALSE)
.noneup:
  mov eax, 1
  mov edx, eax
  OUT
.ended:                                           ; (TRUE: it is the end; FALSE: it was called off)
  test esi, esi
  jnz .taken
  mov rcx, [rbx + frame_t.hwnd]
  call ShutdownBlockReasonDestroy
  jmp .taken
.traynew:
  cmp dword [rbx + frame_t.kind], F_MAIN
  jne .no
  call tray_again
  jmp .no
.tray:
  mov ecx, edi
  call tray_message
.taken:
  mov eax, 1
  xor edx, edx
FNEND
STEPS_OVER                                        ; (steps.inc)
