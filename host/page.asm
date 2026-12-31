;
; page.asm - a machine that B2R's interface runs: what it shares with that (host/page.inc)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The interface (ui/) runs every machine as a process of its own: b2r --home FOLDER --system ...
;  With --home the machine is the same as without, but
;    - it writes how it is into a piece of memory that both can see: its window and its menus, how
;      large IRIX's desktop is, how busy its processors are, what its disks and its network do
;      (page_tick);
;    - what its serial console says is kept there as well, and what is typed there reaches it
;      (page_con, page_key);
;    - its window isn't shown until the interface says where it is to lie (gfx/screen.asm, WM_SCR_HOST);
;    - it can be told to shut IRIX down, and ends once that is done (page_stop);
;    - what it has to say or to ask is shown by the interface, not in a message box of Windows' (page_ask);
;    - it makes pictures of its screen for the interface's library (page_picture): as often as that asks
;      for one, in a piece of memory of its own, and when its window goes out of sight or IRIX is to
;      shut down in its folder, screen.bmp, which is what is seen of a machine that is off.
;
;  The interface can end without a word, by a fault of its own or by the Task Manager, while somebody's
;  work is in IRIX.  So the machine looks after it once a second, and if it has gone, the machine has a
;  window of its own again.
;
;  Shutting down.  An Onyx has a key switch, which is told to IRIX by its system controller (sys/
;  sysctlr.asm sc_key_off).  The other machines have nothing of the kind, so IRIX is asked as an
;  administrator would from another machine: root's "init 0" by its remote shell (host/copy.asm), which
;  works where copying files as root does (docs/files.md "Copies").
;
;  Threads.  The page is the main thread's to write, but for what page.inc says is the interface's.
;  page_menus is the window's thread's, page_stop the control thread's, page_picture the pipe's; page_ask is
;  any thread's.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "gfx.inc"
%include "screen.inc"
%include "control.inc"
%include "copy.inc"
%include "page.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global page_start, page_tick, page_con, page_key, page_menus, page_disc, page_insert, page_stop, page_picture, page_last, page_ask
global g_home, g_home_pic

extern g_windows, g_nwindows, captured, scr_own   ; (gfx/screen.asm)
extern g_ctl_hwnd, ctl_ask                        ; (host/control.asm)
extern media_in                                   ; (host/media.asm)
extern PostMessageW
extern copy_new, copy_queue, copy_answer          ; (host/copy.asm)
extern g_con_tap                                  ; (sys/log.asm)
extern log_str, log_nl, log_flush
extern g_sdev_did                                 ; (sys/scsidev.asm)
extern g_nfs_calls                                ; (host/nfs.asm)
extern g_snd_playing                              ; (host/sound.asm)
extern g_net_taken, g_net_sent                    ; (host/net.asm)
extern sc_key_off                                 ; (sys/sysctlr.asm)
extern vk_dump_bmp, g_vk_pixels                   ; (gfx/vk.asm)
extern g_vk_none                                  ; (gfx/vkthread.asm)
extern g_quit, os_up                              ; (host/b2r.asm)
extern CreateFileMappingA, MapViewOfFile, GetCurrentProcessId, OpenProcess, OpenThread, CloseHandle, WaitForSingleObject
extern QueryThreadCycleTime, GetTickCount64, MultiByteToWideChar, MoveFileExA, ExitProcess
extern GetSystemMenu, GetMenuItemCount, GetSubMenu, GetMenuItemID
extern MsgWaitForMultipleObjects, PeekMessageW, TranslateMessage, DispatchMessageW, AllowSetForegroundWindow
PIPE_EXTERN g_vof_w, g_vof_h                      ; (gfx/vof.asm)
PIPE_EXTERN g_pipe_no                             ; (gfx/pipes.asm)

LOOK_MS       equ 100                             ; how often the page is looked after,
BEAT_MS       equ 500                             ;   and how often what is counted is counted anew
WATCH_MS      equ 1000                            ; ... and whether the interface is there
THREAD_ASK    equ 0x0800                          ; THREAD_QUERY_LIMITED_INFORMATION
THREAD_ME     equ -2                              ; (the thread that says so)
PROCESS_WAIT  equ 0x00100000                      ; SYNCHRONIZE
PATH_ROOM     equ 780                             ; a path's bytes: 260 letters
PIC_FILE      equ 1                               ; g_home_pic: a picture into the folder,
PIC_LIVE      equ 2                               ;   one for the interface as it is now

section .rdata
s_page:       db "Local\b2r-", 0
s_nopage:     db "b2r: --home: there is no memory to share with the interface", 0
s_down:       db "b2r: the interface has IRIX shut down", 0
s_again:      db "b2r: the interface has IRIX start again", 0
s_cant:       db "b2r: IRIX can't be told to shut down: its remote shell doesn't let B2R in as root", 0
s_isdown:     db "b2r: IRIX is down: the machine is switched off", 0
s_gone:       db "b2r: the interface has gone: the machine has a window of its own", 0
s_root:       db "root", 0
s_init0:      db "/etc/init 0", 0
s_init6:      db "/etc/init 6", 0
s_bmp:        db "\screen.bmp", 0
s_tmp:        db "\screen.tmp", 0
s_screen:     db "-screen", 0

section .bss
alignb 8
g_home:       resq 1                              ; --home: the machine's folder (0: none)
page:         resq 1                              ; its page_t; 0: none
menus:        resq 3 + PAGE_CDS                   ; .m_size, .m_copy, .m_share, .m_cd
menus_cds:    resd 1
g_home_pic:   resd 1                              ; which pictures of the screen are wanted: PIC_* (page_picture)
next_look:    resq 1                              ; when each is due (GetTickCount64)
next_beat:    resq 1
last_beat:    resq 1
next_watch:   resq 1
beat_tsc:     resq 1
presents_was: resd 1                              ; the window's presents at the last beat
hid_was:      resd 1                              ; 1: its window was out of sight at the last look
shot_seen:    resd 1                              ; page_t.shot so far,
pictures:     resd 1                              ; how many there have been
stop_was:     resd 1                              ; .stopping, as the log has it
again:        resd 1                              ; 1: IRIX is to start again, so the machine goes on
asked_num:    resd 1                              ; init's order to IRIX: copy_queue's number for it (0: none)
asking:       resd 1                              ; 1: a thread has something to say, and waits for the answer (page_ask)
asked_discs:  resd 1                              ; 1: the control thread has been asked what is in the drives
ui_pid:       resd 1                              ; the interface, as .ui said last
alone:        resd 1                              ; 1: that one has gone, and no other has come yet
alignb 8
ui_proc:      resq 1
screen:       resq 1                              ; the memory for .shot's pictures, once one was asked for
cpu_tid:      resd MAX_CPUS                       ; each processor's thread, as it was at the last beat (0: the main one),
cpu_h:        resq MAX_CPUS                       ;   our handle of it,
cpu_was:      resq MAX_CPUS                       ;   and its cycles then
path:         resb PATH_ROOM + 16
path2:        resb PATH_ROOM + 16
wpath:        resw 260
name:         resb 32

section .text

; page_start(): with --home, the page: the machine is there, and so is its control thread (the main thread)
page_start:
  cmp qword [g_home], 0
  je .ret
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  call GetCurrentProcessId
  mov esi, eax
  lea rdx, [s_page]                               ; its name
  lea rdi, [name]
.name:
  mov al, [rdx]
  inc rdx
  test al, al
  jz .number
  stosb
  jmp .name
.number:
  mov eax, esi                                    ; (the digits, the last one first, onto the stack)
  xor ecx, ecx
  mov r8d, 10
.digit:
  xor edx, edx
  div r8d
  add dl, '0'
  mov [rsp + 32 + rcx], dl
  inc ecx
  test eax, eax
  jnz .digit
.put:
  dec ecx
  mov al, [rsp + 32 + rcx]
  stosb
  jnz .put
  mov byte [rdi], 0
  mov ecx, page_t_size
  call shared
  test rax, rax
  jz .none
  mov rbx, rax
  mov dword [rbx + page_t.version], PAGE_VERSION
  mov [rbx + page_t.pid], esi
  mov eax, [g_ncpus]
  mov [rbx + page_t.cpus], eax
  mov eax, [g_npipes]
  mov [rbx + page_t.displays], eax
  xor ecx, ecx                                    ; (CP_ACP: as the command line came)
  xor edx, edx
  mov r8, [g_home]
  mov r9d, -1
  lea rax, [rbx + page_t.folder]
  mov [rsp + 32], rax
  mov dword [rsp + 40], 260
  call MultiByteToWideChar
  mov [page], rbx
  lea rax, [page_con]
  mov [g_con_tap], rax
  call page_tick                                  ; the rest of it, and then it counts
  mov dword [rbx + page_t.magic], PAGE_MAGIC
.out:
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret
.none:
  lea rcx, [s_nopage]
  call log_str
  call log_nl
  call log_flush
  mov ecx, 2
  call ExitProcess

; page_tick(): with every turn of the host side (the main thread): the page is as the machine is
page_tick:
  cmp qword [page], 0
  jne .page
  ret
.page:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov rbx, [page]
  inc dword [rbx + page_t.turns]
  call GetTickCount64
  cmp rax, [next_look]
  jb .out
  mov rdi, rax                                    ; rdi: now
  add rax, LOOK_MS
  mov [next_look], rax
  call os_up
  mov esi, eax                                    ; esi: 1: IRIX is up
  mov [rbx + page_t.up], eax
  mov rax, [g_ctl_hwnd]
  mov [rbx + page_t.ctl], rax
  test rax, rax
  jz .ctl
  cmp dword [asked_discs], 0                      ; (what was in the drives before there was a page)
  jne .ctl
  mov dword [asked_discs], 1
  mov rcx, rax
  mov edx, WM_MENUS
  xor r8d, r8d
  xor r9d, r9d
  call PostMessageW
.ctl:
  lea r12, [g_windows]                            ; r12: the window (without a RealityEngine: one that was never made)
  mov rax, [r12 + win_t.hwnd]
  mov [rbx + page_t.hwnd], rax
  mov eax, [r12 + win_t.full]
  mov [rbx + page_t.full], eax
  mov eax, [captured]
  mov [rbx + page_t.taken], eax
  mov rax, [g_pipes]
  mov ecx, [rax + PIPE_OFS(g_vof_w)]
  mov [rbx + page_t.w], ecx
  mov ecx, [rax + PIPE_OFS(g_vof_h)]
  mov [rbx + page_t.h], ecx
  xor ecx, ecx
.menu:
  lea rax, [menus]
  mov rax, [rax + rcx*8]
  mov [rbx + page_t.m_size + rcx*8], rax
  inc ecx
  cmp ecx, 3 + PAGE_CDS
  jb .menu
  mov eax, [menus_cds]
  mov [rbx + page_t.cds], eax

  ; to its end: has IRIX taken the order, and is it down?
  mov ecx, [asked_num]
  test ecx, ecx
  jz .stops
  call copy_answer
  movzx eax, ax
  cmp eax, CR_WAIT
  je .stops
  and dword [asked_num], 0
  cmp eax, CR_DONE
  je .stops
  mov dword [rbx + page_t.stopping], PS_CANT
.stops:
  mov eax, [rbx + page_t.stopping]
  cmp eax, [stop_was]
  je .said
  mov [stop_was], eax
  lea rcx, [s_cant]
  cmp eax, PS_CANT
  je .say
  lea rcx, [s_down]
  lea rdx, [s_again]
  cmp dword [again], 0
  cmovne rcx, rdx
  cmp eax, PS_ASKED
  jne .said
.say:
  call say
.said:
  cmp dword [rbx + page_t.stopping], PS_ASKED
  jne .goes_on
  test esi, esi
  jnz .goes_on
  mov dword [rbx + page_t.stopping], PS_NONE      ; it is
  mov dword [stop_was], PS_NONE
  xor eax, eax
  xchg eax, [again]
  test eax, eax
  jnz .goes_on
  lea rcx, [s_isdown]
  call say
  mov dword [g_quit], 1
.goes_on:

  ; a picture for the library
  mov eax, [r12 + win_t.hidden]
  mov ecx, [hid_was]
  mov [hid_was], eax
  test eax, eax
  jz .seen
  test ecx, ecx
  jnz .seen
  test esi, esi                                   ; (its window has just gone out of sight, with IRIX in it)
  jz .seen
  lock or dword [g_home_pic], PIC_FILE
.seen:
  mov eax, [rbx + page_t.shot]
  cmp eax, [shot_seen]
  je .shots
  mov [shot_seen], eax
  lock or dword [g_home_pic], PIC_LIVE
.shots:

  ; is the interface there?
  cmp rdi, [next_watch]
  jb .watched
  lea rax, [rdi + WATCH_MS]
  mov [next_watch], rax
  call watch
.watched:
  cmp rdi, [next_beat]
  jb .out
  call beat
.out:
  BACK 48, rbx, rsi, rdi, r12, r13

; say(rcx = a line for the log)
say:
  sub rsp, 40
  call log_str
  call log_nl
  add rsp, 40
  ret

; beat(rbx = page_t, rdi = now, r12 = the window): what is counted: pictures a second, how busy the processors are, what the devices
; did
beat:
  push rsi
  push r13
  push r14
  sub rsp, 48
  mov rsi, rdi
  sub rsi, [last_beat]                            ; so long is it since, ms
  mov [last_beat], rdi
  lea rax, [rdi + BEAT_MS]
  mov [next_beat], rax
  mov ecx, [r12 + win_t.presents]
  mov eax, ecx
  sub eax, [presents_was]
  mov [presents_was], ecx
  imul rax, rax, 1000
  mov rcx, rsi
  shr rcx, 1
  add rax, rcx
  xor edx, edx
  div rsi
  mov [rbx + page_t.fps], eax
  rdtsc
  shl rdx, 32
  or rax, rdx
  mov r13, rax
  sub r13, [beat_tsc]                             ; r13: ... in cycles
  mov [beat_tsc], rax
  xor r14d, r14d
.cpu:                                             ; a processor's thread: another than last time?
  lea rax, [g_node]
  mov rax, [rax + r14*8]
  mov esi, [rax + node_t.tid]
  lea rcx, [cpu_tid]
  cmp esi, [rcx + r14*4]
  je .same
  mov [rcx + r14*4], esi
  lea rcx, [cpu_h]
  mov rcx, [rcx + r14*8]
  test rcx, rcx
  jz .open
  call CloseHandle
.open:
  mov ecx, THREAD_ASK
  xor edx, edx
  mov r8d, esi
  call OpenThread
  lea rcx, [cpu_h]
  mov [rcx + r14*8], rax
.same:
  lea rcx, [cpu_h]
  mov rcx, [rcx + r14*8]
  test esi, esi                                   ; (none of its own: this one, which does the work of all)
  jnz .own
  mov rcx, THREAD_ME
.own:
  mov qword [rsp + 40], 0
  lea rdx, [rsp + 40]
  call QueryThreadCycleTime
  mov rax, [rsp + 40]
  lea rcx, [cpu_was]
  mov rdx, [rcx + r14*8]
  mov [rcx + r14*8], rax
  sub rax, rdx
  jae .worked
  xor eax, eax                                    ; (another thread than last time)
.worked:
  imul rax, rax, 100
  xor edx, edx
  div r13
  mov ecx, 100
  cmp rax, rcx
  cmova rax, rcx
  mov [rbx + page_t.load + r14], al
  inc r14d
  cmp r14d, [g_ncpus]
  jb .cpu
  mov eax, [g_sdev_did + 1 * 4]                   ; (sys/scsidev.asm DEV_DISK, DEV_CDROM)
  mov [rbx + page_t.acts + PA_DISK * 4], eax
  mov eax, [g_sdev_did + 2 * 4]
  mov [rbx + page_t.acts + PA_CD * 4], eax
  mov eax, [g_net_taken]
  add eax, [g_net_sent]
  mov [rbx + page_t.acts + PA_NET * 4], eax
  mov eax, [g_snd_playing]
  add [rbx + page_t.acts + PA_SOUND * 4], eax
  mov eax, [g_nfs_calls]
  mov [rbx + page_t.acts + PA_SHARE * 4], eax
  inc dword [rbx + page_t.beat]
  add rsp, 48
  pop r14
  pop r13
  pop rsi
  ret

; watch(rbx = page_t): the interface's process, if it has said which that is: when it has ended, the machine has a window of its own
watch:
  push rsi
  sub rsp, 32
  mov esi, [rbx + page_t.ui]
  cmp esi, [ui_pid]
  je .same
  mov [ui_pid], esi
  mov rcx, [ui_proc]
  and qword [ui_proc], 0
  test rcx, rcx
  jz .which
  call CloseHandle
.which:
  test esi, esi
  jz .lone
  and dword [alone], 0
  mov ecx, PROCESS_WAIT
  xor edx, edx
  mov r8d, esi
  call OpenProcess
  mov [ui_proc], rax
  test rax, rax
  jz .gone                                        ; (already)
.same:
  mov rcx, [ui_proc]
  test rcx, rcx
  jz .lone
  xor edx, edx
  call WaitForSingleObject
  test eax, eax
  jnz .out
.gone:
  and dword [rbx + page_t.ui], 0
  mov dword [alone], 1
  lea rcx, [s_gone]
  call say
.lone:                                            ; (asked for until it is there: the window's thread may be in a
  cmp dword [alone], 0                            ; menu of Windows', which throws such a message away)
  je .out
  cmp dword [r12 + win_t.hidden], 0
  je .out
  call scr_own
.out:
  add rsp, 32
  pop rsi
  ret

; page_con(rcx = bytes, rdx = how many): what the console says (sys/log.asm g_con_tap: the main thread)
page_con:
  push rsi
  push rdi
  mov rsi, rcx
  mov r8, [page]
  mov r9, [r8 + page_t.con_n]
.part:
  test rdx, rdx
  jz .end
  mov eax, r9d
  and eax, PAGE_CON - 1
  lea rdi, [r8 + page_t.con + rax]
  mov ecx, PAGE_CON
  sub ecx, eax
  cmp rcx, rdx
  cmova rcx, rdx
  sub rdx, rcx
  add r9, rcx
  rep movsb
  jmp .part
.end:
  mov [r8 + page_t.con_n], r9                     ; (after the bytes: the interface reads as far as this)
  pop rdi
  pop rsi
  ret

; eax = page_key(): the next byte that was typed on the console in the interface; -1: there is none (the main thread)
page_key:
  mov rdx, [page]
  test rdx, rdx
  jz .none
  mov ecx, [rdx + page_t.keys_out]
  cmp ecx, [rdx + page_t.keys_in]
  je .none
  mov eax, ecx
  and eax, PAGE_KEYS - 1
  movzx eax, byte [rdx + page_t.keys + rax]
  inc ecx
  mov [rdx + page_t.keys_out], ecx
  ret
.none:
  mov eax, -1
  ret

; page_menus(rcx = a window just made): its menus, which the interface shows as its own (the window's thread)
page_menus:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  xor edx, edx
  mov [menus_cds], edx
  call GetSystemMenu
  mov rbx, rax
  mov rcx, rax
  call GetMenuItemCount
  mov esi, eax
.item:
  dec esi
  js .out
  mov rcx, rbx
  mov edx, esi
  call GetSubMenu
  test rax, rax
  jz .item
  mov rdi, rax
  mov rcx, rax
  xor edx, edx
  call GetMenuItemID                              ; (its first line's number says whose it is)
  lea r8, [menus]
  mov ecx, eax
  and ecx, 0xfc00
  cmp ecx, MENU_SIZE
  je .put
  add r8, 8
  cmp ecx, MENU_COPY
  je .put
  add r8, 8
  cmp ecx, MENU_SHARE
  je .put
  cmp ecx, MENU_DRIVES
  jne .item
  sub eax, MENU_DRIVES                            ; a drive's: 64 numbers each
  shr eax, 6
  cmp eax, PAGE_CDS
  jae .item
  lea r8, [r8 + rax*8 + 8]
  inc eax
  cmp eax, [menus_cds]
  jb .put
  mov [menus_cds], eax
.put:
  mov [r8], rdi
  jmp .item
.out:
  BACK 32, rbx, rsi, rdi

; page_disc(ecx = a CD-ROM drive's number, rdx = the path of what is in it, UTF-16, or 0): for the interface (the control thread)
page_disc:
  mov r9, [page]
  test r9, r9
  jz .out
  cmp ecx, PAGE_CDS
  jae .out
  imul ecx, ecx, 260 * 2
  lea r8, [r9 + page_t.discs + rcx]
  xor ecx, ecx
  test rdx, rdx
  jz .end
.letter:
  movzx eax, word [rdx + rcx*2]
  test eax, eax
  jz .end
  mov [r8 + rcx*2], ax
  inc ecx
  cmp ecx, 259
  jb .letter
.end:
  mov word [r8 + rcx*2], 0
  inc dword [r9 + page_t.disc_n]
.out:
  ret

; page_insert(ecx = a CD-ROM drive's number): (WM_INSERT) the interface's page_t.insert into it (the control thread)
page_insert:
  mov r9, [page]
  test r9, r9
  jz .out
  lea r8, [wpath]
  xor eax, eax
.letter:
  mov dx, [r9 + page_t.insert + rax*2]
  mov [r8 + rax*2], dx
  inc eax
  cmp eax, 259
  jb .letter
  mov word [r8 + rax*2], 0
  mov rdx, [r9 + page_t.hwnd]
  jmp media_in
.out:
  ret

; eax = page_ask(rcx = something to say or to ask, UTF-16, edx = its answers and how grave it is, Windows' MB_*): the
; interface shows it, and which answer it was, Windows' ID*; or 0: there is no interface to show it.  On any thread,
; whose windows go on meanwhile; a second one waits until the first has its answer
page_ask:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, [page]
  test rbx, rbx
  jz .none
  mov rsi, rcx
  mov edi, edx
.turn:
  call .there
  je .none
  mov eax, 1
  xchg eax, [asking]
  test eax, eax
  jz .mine
  call turn
  jmp .turn
.mine:
  lea rdx, [rbx + page_t.ask]
  mov ecx, PAGE_ASK - 1
.letter:
  lodsw
  mov [rdx], ax
  add rdx, 2
  test ax, ax
  jz .whole
  dec ecx
  jnz .letter
  mov word [rdx], 0
.whole:
  mov ecx, [rbx + page_t.ui]                      ; (the question is to be the window in front, if ours is that now)
  call AllowSetForegroundWindow
  mov [rbx + page_t.ask_kind], edi
  inc dword [rbx + page_t.ask_n]
.wait:
  call turn
  mov edx, [rbx + page_t.ask_n]
  shl edx, 8
  mov eax, [rbx + page_t.ask_said]
  mov ecx, eax
  xor ecx, edx
  shr ecx, 8
  jz .said
  call .there
  jne .wait
  mov [rbx + page_t.ask_said], edx                ; (nobody there any more: Windows' own message asks for it)
  xor eax, eax
.said:
  movzx eax, al
  and dword [asking], 0
.out:
  BACK 32, rbx, rsi, rdi
.none:
  xor eax, eax
  jmp .out
.there:                                           ; ZF set: no interface looks after the machine now
  cmp dword [rbx + page_t.ui], 0
  je .is
  cmp dword [alone], 1
.is:
  ret

; turn(): what this thread's windows have to do, for as long as there is something, and 50 ms if there isn't
turn:
  sub rsp, 104
  xor ecx, ecx
  xor edx, edx
  xor r8d, r8d
  mov r9d, 50
  mov dword [rsp + 32], 0x4ff                     ; QS_ALLINPUT
  call MsgWaitForMultipleObjects
.next:
  lea rcx, [rsp + 48]                             ; a MSG
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 1                         ; PM_REMOVE
  call PeekMessageW
  test eax, eax
  jz .out
  lea rcx, [rsp + 48]
  call TranslateMessage
  lea rcx, [rsp + 48]
  call DispatchMessageW
  jmp .next
.out:
  add rsp, 104
  ret

; page_stop(ecx = STOP_*): the machine is to end, or IRIX to start again (the control thread)
page_stop:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov rsi, [page]
  test rsi, rsi
  jz .now                                         ; (no page: nobody of the interface's)
  cmp ecx, STOP_NOW
  je .now
  call os_up
  test eax, eax
  jz .now                                         ; (no IRIX that could be shut down)
  lock or dword [g_home_pic], PIC_FILE
  xor eax, eax
  cmp ebx, STOP_AGAIN
  sete al
  mov [again], eax
  jne .down
  lea rcx, [s_init6]
  jmp .init
.down:
  lea rcx, [s_init0]
  cmp dword [g_family], FAMILY_IP19
  jb .init
  lea rcx, [key_off]
  xor edx, edx
  call ctl_ask
  cmp eax, ASK_SILENT
  je .cant
  mov dword [rsi + page_t.stopping], PS_ASKED
  jmp .out
.init:                                            ; rcx = the order, for root's remote shell
  mov [rsp + 32], rcx
  xor ecx, ecx
  call copy_new
  test rax, rax
  jz .cant
  mov dword [rax + cj_t.kind], CJ_RUN
  mov ecx, [s_root]
  mov [rax + cj_t.user], ecx
  mov rdx, [rsp + 32]
  xor ecx, ecx
.order:
  mov r8b, [rdx + rcx]
  mov [rax + cj_t.dir + rcx], r8b
  inc ecx
  test r8b, r8b
  jnz .order
  mov dword [rsi + page_t.stopping], PS_ASKED
  mov rcx, rax
  call copy_queue
  mov [asked_num], eax
  test eax, eax
  jnz .out
.cant:
  mov dword [rsi + page_t.stopping], PS_CANT
  jmp .out
.now:
  mov dword [g_quit], 1
.out:
  BACK 40, rbx, rsi
key_off:                                          ; (ctl_ask's: the main thread)
  sub rsp, 40
  call sc_key_off
  xor eax, eax
  add rsp, 40
  ret

; page_picture(): the pictures that are wanted (g_home_pic) of the first pipe's screen (its thread, between
; the GEs' batches: host/b2r.asm gfx_frame)
page_picture:
  cmp dword [g_pipe_no], 0
  jne .ret
  push rbx
  push rsi
  sub rsp, 40
  xor esi, esi
  xchg esi, [g_home_pic]
  mov rbx, [page]
  test rbx, rbx
  jz .out
  cmp dword [g_vk_none], 0
  jne .out
  test esi, PIC_LIVE
  jz .file
  call live
.file:
  test esi, PIC_FILE
  jz .out
  ; written beside the last one, and then put into its place: so the interface never finds half of one
  lea rcx, [path]
  lea rdx, [s_tmp]
  call in_home
  lea rcx, [path2]
  lea rdx, [s_bmp]
  call in_home
  lea rcx, [path]
  call vk_dump_bmp
  test eax, eax
  jnz .out
  lea rcx, [path]
  lea rdx, [path2]
  mov r8d, 1                                      ; MOVEFILE_REPLACE_EXISTING
  call MoveFileExA
  inc dword [pictures]
.out:
  add rsp, 40
  pop rsi
  pop rbx
.ret:
  ret

; live(rbx = page_t): the screen as it is now, for the interface: .shot's
live:
  push rsi
  push rdi
  sub rsp, 40
  mov rax, [screen]
  test rax, rax
  jnz .there
  lea rdi, [name]                                 ; the page's name, and more
  xor eax, eax
.end:
  scasb
  jne .end
  dec rdi
  mov rax, [s_screen]
  mov [rdi], rax
  mov ecx, PAGE_SCREEN
  call shared
  test rax, rax
  jz .out
  mov [screen], rax
.there:
  mov [g_vk_pixels], rax
  mov esi, [rbx + page_t.shot]
  xor ecx, ecx
  call vk_dump_bmp
  test eax, eax
  jnz .out
  mov eax, [g_vof_w]
  mov [rbx + page_t.shot_w], eax
  mov eax, [g_vof_h]
  mov [rbx + page_t.shot_h], eax
  mov [rbx + page_t.shot_n], esi                  ; (after the pixels)
.out:
  add rsp, 40
  pop rdi
  pop rsi
  ret

; rax = shared(ecx = bytes): so much memory, for whoever knows its name (name); 0: there is none
shared:
  sub rsp, 56
  mov eax, ecx
  mov [rsp + 32], rax
  lea rax, [name]
  mov [rsp + 40], rax
  mov rcx, -1                                     ; (memory, no file)
  xor edx, edx
  mov r8d, 4                                      ; PAGE_READWRITE
  xor r9d, r9d
  call CreateFileMappingA
  test rax, rax
  jz .out
  mov rcx, rax
  mov edx, 0x000f001f                             ; FILE_MAP_ALL_ACCESS
  xor r8d, r8d
  xor r9d, r9d
  mov qword [rsp + 32], 0
  call MapViewOfFile
.out:
  add rsp, 56
  ret

; in_home(rcx = room, rdx = a name with its \): that in the machine's folder
in_home:
  mov r8, [g_home]
  lea r9, [rcx + PATH_ROOM]
.folder:
  mov al, [r8]
  inc r8
  test al, al
  jz .name
  mov [rcx], al
  inc rcx
  cmp rcx, r9
  jb .folder
.name:
  mov al, [rdx]
  inc rdx
  mov [rcx], al
  inc rcx
  test al, al
  jnz .name
  ret

; page_last(): the machine ends (the main thread, for each pipe): a last picture, if IRIX is still up, or if there is none yet.  What it
; shows once IRIX is down is the PROM's, which nobody would know it by
page_last:
  cmp qword [page], 0
  je .ret
  sub rsp, 40
  call os_up
  test eax, eax
  jnz .picture
  cmp dword [pictures], 0
  jne .out
.picture:
  mov dword [g_home_pic], PIC_FILE
  call page_picture
.out:
  add rsp, 40
.ret:
  ret
