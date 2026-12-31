;
; uitest.asm - the menus "Copy files", "Shared folders" and "Desktop size", their dialogs and messages,
; and the question before a window closes, without the emulator, as a DLL: what host/copyui.asm, host/
; shareui.asm, host/sizeui.asm, host/control.asm, host/dialog.asm, host/copy.asm and host/share.asm
; need of the other modules, for test/uitest.py, which plays IRIX, the window and the person (run by
; hand)
;
;  g_calls is for the test to fill in: its own functions for the link's (host/link.asm), for the CD
;  that sets a disk up (host/media.asm's media_setup), for a line of the log, and for the sizes that
;  fill a window (gfx/screen.asm's scr_want).  g_places says where the fields are that it reads, as in
;  copytest.asm.  g_hit is what scr_spot was asked last: x, y, and how often it was; g_hit_win is the
;  window.  The pipes are gfx/pipes.asm's own (new_pipe makes one), and so are the video formats
;  (gfx/vof.asm); in the EEPROM's place each pipe has p_format.  g_up is whether IRIX is up.
;
%include "pipe.inc"
%include "link.inc"
%include "copy.inc"

default rel
bits 64

global link_open, link_put, link_get, link_shut, link_close, link_wait, media_setup, log_str
global log_nl, log_wide, log_flush, rtc_behind, media_menu, media_shown, media_chosen, media_request, media_closed
global g_scr_menu, g_scr_popup, g_scr_syscmd, g_scr_drop, g_scr_out, scr_spot, g_hit, g_hit_win, out_push
global out_request, g_calls, g_places, g_rtc_date, g_rtc_years, new_pipe, scr_want, mpg_size, mpg_size_is
global log_dec, raster_screen, g_scr_close, g_vk_closed, g_vk_quiet, os_up, g_up, page_tick, page_menus, page_insert, page_stop
global page_ask, g_home
PIPE_EXTERN g_vof_w, g_vof_h, g_recfg             ; (gfx/vof.asm)

PIPE_STATE mpg                                    ; (a part of the block whose module isn't here)
p_format:    resd 1                               ; the size of the format in the pipe's EEPROM
p_array:     array 64                             ; (pipe_new: a pipe has arrays)
PIPE_STATE_END

section .data
align 8
g_calls:      times 10 dq 0
g_home:       dq 0                                ; not 0: B2R's interface runs the machine (host/page.asm)
g_rtc_date:   dq 0
g_scr_menu:   dq 0                                ; (gfx/screen.asm's six hooks, which ctl_init sets)
g_scr_popup:  dq 0
g_scr_syscmd: dq 0
g_scr_drop:   dq 0
g_scr_out:    dq 0
g_scr_close:  dq 0
g_vk_closed:  dd 0
g_vk_quiet:   dd 0
g_up:         dd 0
align 8
g_hit_win:    dq 0
g_rtc_years:  dd 0
g_hit:        dd 0, 0, 0
g_places:     dd tc_t.state, tc_t.err, tc_t.eof, tc_t.news, tc_t_size
              dd cj_t.hwnd, cj_t.win, cj_t.names, cj_t.globs, cj_t.kind, cj_t.flags, cj_t.user, cj_t.dir
              dd PIPE_OFS(g_vof_w), PIPE_OFS(g_vof_h), PIPE_OFS(g_recfg), PIPE_OFS(p_format)

section .text

link_open:   jmp [g_calls + 0*8]
link_put:    jmp [g_calls + 1*8]
link_get:    jmp [g_calls + 2*8]
link_shut:   jmp [g_calls + 3*8]
link_close:  jmp [g_calls + 4*8]
link_wait:   jmp [g_calls + 5*8]
media_setup: jmp [g_calls + 6*8]
log_str:     jmp [g_calls + 7*8]
scr_want:    jmp [g_calls + 8*8]
page_ask:                                         ; (0: no interface shows it)
  xor eax, eax
  cmp [g_home], rax
  je .none
  jmp [g_calls + 9*8]
.none:
  ret

; no CD-ROM drives here (host/media.asm), no drags out (host/dragout.asm), no interface that runs the
; machine (host/page.asm), and a line of the log has no end.  (log_wide, log_flush: only host/share.asm's
; log lines, which aren't asked for)
out_push:
log_dec:
raster_screen:
log_nl:
log_wide:
log_flush:
media_menu:
media_shown:
media_chosen:
media_closed:
page_tick:
page_menus:
page_insert:
page_stop:
  ret
media_request:
out_request:
  xor eax, eax
  ret

; eax = scr_spot(rcx = a window's handle, eax = x, edx = y): the place there (gfx/screen.asm): one display,
; at 0, 0
scr_spot:
  mov [g_hit_win], rcx
  mov [g_hit], eax
  mov [g_hit + 4], edx
  inc dword [g_hit + 8]
  shl edx, 12
  or eax, edx
  ret

; eax = os_up() (host/b2r.asm)
os_up:
  mov eax, [g_up]
  ret

; new_pipe(): one more pipe, 1280 x 1024 in its EEPROM
new_pipe:
  push rbp
  sub rsp, 32
  call pipe_new
  mov dword [p_format], 1280 | 1024 << 16
  add rsp, 32
  pop rbp
  ret

; sys/mpg.asm's two, with the pipe in rbp
mpg_size:
  shl edx, 16
  or edx, ecx
  mov [p_format], edx
  mov eax, 1
  ret
mpg_size_is:
  mov eax, [p_format]
  ret

; rax = rtc_behind(): the guest's date, and edx = the years it is behind (sys/ds1216.asm)
rtc_behind:
  mov rax, [g_rtc_date]
  mov edx, [g_rtc_years]
  ret
