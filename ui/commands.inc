;
; commands.inc - all that a click in the interface can do: CMD_NAME, carried out by do_NAME (ui.inc "commands").  The table
; of them is frame.asm's
;
%macro COMMANDS 0
  COMMAND NONE
  ; a window's own (frame.asm)
  COMMAND MIN
  COMMAND MAX
  COMMAND CLOSE
  COMMAND SCROLL                                  ; (which part)
  COMMAND FIELD                                   ; (which text) a text to edit
  COMMAND TAB                                     ; (its number in the strip)
  COMMAND TABX                                    ; its cross
  ; the main window and the library (library.asm); the argument is a machine's number
  COMMAND FOLD                                    ; the list of machines goes, or comes back
  COMMAND PICK
  COMMAND START
  COMMAND SHOW                                    ; its tab or its window comes to the front
  COMMAND STOP                                    ; asks to shut it down
  COMMAND SETTINGS                                ; (and which page above the number)
  COMMAND MORE                                    ; a menu of the rest
  COMMAND PART                                    ; (Overview, Files, Log)
  COMMAND OPENDIR                                 ; its folder, in Windows' Explorer
  COMMAND NEW
  COMMAND PROMS
  COMMAND PREFS
  COMMAND COLOURS                                 ; (which)
  COMMAND LIBDIR
  COMMAND OPEN                                    ; a machine whose folder lies elsewhere
  COMMAND ADDPROMS
  COMMAND COPYLOG
  ; a machine's tab (view.asm)
  COMMAND OUT                                     ; it becomes a window of its own,
  COMMAND DOCK                                    ;   and a tab again
  COMMAND FULL                                    ; over all of the monitor, or not any more
  COMMAND PICTURE                                 ; what it shows, into a file
  COMMAND CON                                     ; its console: a tab
  COMMAND CONTEXT                                 ; the mouse on its text
  COMMAND CONCOPY
  COMMAND CONPASTE
  COMMAND TOOL                                    ; (TOOL_* above the number) a menu of its row of tools
  COMMAND POWER                                   ; (STOP_* above the number)
  COMMAND SHUT                                    ; its tab, or its window, closes
  COMMAND ACTUAL                                  ; its window becomes as large as its desktop
  COMMAND DISC                                    ; (the drive and which one above the number) a CD that was in it before
  COMMAND SHARING                                 ; (which, or how, above the number) a folder for IRIX
  COMMAND BARTAB                                  ; (bar.asm) another machine fills the monitor
  ; menus and questions (menu.asm, ask.asm)
  COMMAND ITEM                                    ; (which line)
  COMMAND ANSWER                                  ; (which button)
  COMMAND REMOVE                                  ; a machine goes from the library
  ; settings and a new machine (settings.asm, newmach.asm)
  COMMAND PAGE                                    ; (which)
  COMMAND SET                                     ; (a control's number * 256 + what is chosen)
  COMMAND COMBO                                   ; (a control's number) the menu of what can be chosen
  COMMAND SLIDE                                   ; (a control's number)
  COMMAND DISK                                    ; (a disk's number * 16 + DO_*)
  COMMAND SHARE                                   ; (a folder's number * 16 + DO_*)
  COMMAND BROWSE                                  ; (which file)
  COMMAND SAVE
  COMMAND STEP                                    ; (0: back, 1: on)
%endmacro
%ifndef COMMANDS_TABLE
  %assign CMD_N 0
  %macro COMMAND 1
    CMD_%1 equ CMD_N
    %assign CMD_N CMD_N + 1
  %endmacro
  COMMANDS
%endif
