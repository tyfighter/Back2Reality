;
; irixfile.inc - what a Windows file is in IRIX (host/irixfile.asm)
;

%ifndef IRIXFILE_INC
%define IRIXFILE_INC 1

IF_MAX        equ 253                             ; the longest IRIX name made,
IF_ROOM       equ 256                             ;   and the room to give for one
IF_UNITS      equ 32768                           ; a path's longest, UTF-16 units,
IF_PATH       equ (IF_UNITS + 400) * 2 + 16       ;   and the room for one, and for a name after it

%endif
