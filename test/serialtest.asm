;
; serialtest.asm - what the Audio/Serial Option's ports lead to (host/serial.asm) as a DLL, for
; test/serialtest.py, which plays Windows with a COM port, and has Windows' real pipes (build.ps1 -Test)
;
;  The module is a part of this file; the functions of Windows' that it calls are the test's (theirs.inc).
;
%include "theirs.inc"

default rel
bits 64

global asoser_plug

section .bss
alignb 4
asoser_plug:  resd 6                              ; (sys/asoser.asm's: where each port leads)

THEIRS SetCommState, SetCommTimeouts, SetupComm, EscapeCommFunction, GetCommModemStatus, ClearCommError
THEIRS ConnectNamedPipe, DisconnectNamedPipe, GetOverlappedResult, CreateEventA, CloseHandle, GetLastError
STACKED CreateFileA, CreateNamedPipeA, ReadFile, WriteFile
THEIRS_END

%include "serial.asm"
