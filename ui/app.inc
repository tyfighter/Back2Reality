;
; app.inc - what the interface's pages share: the library's state, where tabs are, menus and questions, processes
; (docs/interface.md)
;
%ifndef APP_INC
%define APP_INC 1
%include "ui.inc"
%include "icons.inc"
%include "win.inc"
%include "machine.inc"
%include "page.inc"

; what the Library tab shows
LIB_MACH   equ 0                                  ; the machine that is chosen in the list
LIB_PROMS  equ 1
LIB_PREFS  equ 2
extern lib_sel, lib_view, lib_part, list_paint, page_paint, mach_word                                     ; (library.asm)
extern machs_ptr, machs_n, models, lib_dir, lib_theme, lib_window, lib_load, lib_save, lib_add            ; (machine.asm)
extern mach_load, mach_save, mach_look, mach_image, set_defaults, set_read, set_write, set_fit
extern tell_cpus, tell_mem, tell_graphics, tell_desktop, tell_disk, tell_network, tell_sound, tell_shares, unit_text
extern w_copy, w_len, w_same, w_begins, w_num, w_trim, w_file, w_find, path_join, path_whole              ; (words.asm)
extern file_read, file_text, file_write, file_there, file_bytes
extern fr_now, frames_ptr, fr_open, fr_close, fr_dirty, fr_all_dirty, fr_paint, fr_find, fr_caption, fr_client
extern fr_front, fr_down_zone, fr_focus, fr_theme, g_dark, g_theme                                        ; (frame.asm)
extern main_frame, tab_find, tab_put, tab_show, tab_leave, tab_out, tab_dock, tab_place, main_open        ; (tabs.asm)
extern lib_front, tab_label, tab_main, tab_gone
extern view_paint, view_pictures                                                                          ; (view.asm)
extern con_paint, con_key, con_char, con_more, con_free                                                   ; (console.asm)
extern mach_start, mach_ask, mach_stop, mach_clock, mach_hosts, mach_find, mach_tabs, mach_note, mach_full ; (process.asm)
extern mach_paged, mach_dirty, mach_shots, machs_on, tell_since, tell_last, mach_size_text, mach_fps_text
extern menu_new, menu_add, menu_open, menu_line, menu_head, menu_shut, tab_menu                            ; (menu.asm)
extern ask_open, ask_tell, ask_cant, ask_close, ask_theirs, ask_lost, ask_drop, app_quit, app_left, app_back ; (ask.asm)
extern proms_paint, proms_none, proms_need, proms_find, proms_place, proms_lack, proms_look, proms_take, proms_said ; (proms.asm)
PROM_BOOT  equ 0                                  ; which of a machine's PROMs: the processor board's, its configuration,
PROM_E2    equ 1
PROM_IO    equ 2                                  ;   the I/O board's, the GEs'
PROM_GE    equ 3
PROM_KINDS equ 4

; the menus of a machine's row of tools (CMD_TOOL)
TOOL_POWER equ 0
TOOL_SIZE  equ 1
TOOL_CD    equ 2
TOOL_FILES equ 3
extern shots                                      ; (frame.asm) a text that isn't empty: this is a test
STOP_RESET equ 3                                  ; mach_stop's, besides the machine's own (host/page.inc): off, and on again
WM_TRAY    equ WM_APP + 5002                      ; B2R's icon at the clock was clicked: lParam says how

; where a machine's screen is: tab_place's answer
IN_NONE    equ 0
IN_MAIN    equ 1                                  ; a tab of the main window
IN_OWN     equ 2                                  ; a window of its own

%endif
