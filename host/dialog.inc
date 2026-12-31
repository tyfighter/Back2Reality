;
; dialog.inc - Windows' own dialogs and words (host/dialog.asm)
;

%ifndef DIALOG_INC
%define DIALOG_INC 1

DLG_WORDS     equ 260                             ; room for Windows' words for an error, UTF-16 units
DLG_SHORT     equ 64                              ; a path's or a name's longest in a menu, and the
DLG_LINE      equ DLG_SHORT * 2 + 4               ;   room for it there

; dlg_pick's
DP_IMAGE      equ 0                               ; a CD image
DP_FOLDER     equ 1                               ; a folder
DP_FILES      equ 2                               ; files, one or several

; message boxes
MB_YESNOCANCEL equ 0x0003
MB_YESNO      equ 0x0004
MB_ICONERROR  equ 0x0010
MB_ICONQUESTION equ 0x0020
MB_ICONWARNING equ 0x0030
MB_ICONINFO   equ 0x0040
MB_DEFBUTTON2 equ 0x0100
IDCANCEL      equ 2
IDYES         equ 6
IDNO          equ 7

%endif
