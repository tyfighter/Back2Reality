;
; irixfile.asm - what a Windows file is in IRIX: its name, its date, and whether it is a program; for
; what goes in on a CD (host/iso9660.asm), what is copied in (host/copy.asm) and a folder that both
; see (host/share.asm)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Names.  The Windows name in ISO 8859-1, as IRIX has them: a character outside it is "_" (a
;  surrogate pair one "_"), and 253 characters are the most (what IRIX's mount_iso9660 takes of a
;  name; its file systems take 255).  Names of one folder that come out the same are told apart by
;  "~1", "~2", ... before the last dot: the caller's part, since Windows has no two names the same in
;  a folder, so only a changed name can be another's.
;
;  Names in a shared folder have to lead back to their file, from either side, with nothing
;  remembered.  So there every name has one form on the other side, and that one's is the name again:
;    - a Windows name in ISO 8859-1 is those bytes; one with a character outside it is UTF-8, all of
;      it (IRIX shows it as odd letters, but it can be used);
;    - a character of an IRIX name that Windows doesn't allow, \ / : * ? " < > | or a control
;      character, is U+F000 + itself, a character of the private area, as WSL and Cygwin have it; so
;      is a dot or a space at the end, and the first letter of what this Windows takes for a device
;      (nul; older ones: aux.c);
;    - to Windows makefile is Makefile.  The second of two such names ends with two characters,
;      U+F100 + a byte each, a sum of the IRIX name: it stays readable and is never the first one's;
;    - a name whose way there and back doesn't end where it began has no form: its file isn't shown.
;
;  Dates.  The last write's, in UTC.  But the guest's clock is in 1999 (sys/ds1216.asm "The year"),
;  and to a guest in 1999 this year's files are 27 years in the future: ls shows them oddly and make
;  never finds them done.  So a date later than the guest's clock moves back by the years the
;  guest's clock is behind the host's, and is the guest's present at the latest.  An older date
;  stays: a file from 1995 is from 1995.
;
;  Programs.  "#!", an ELF program or shared object, a MIPS ECOFF file marked executable
;  (mount_iso9660's own rule for a disc without Rock Ridge, less the ELF object files).
;
;  Paths.  Windows' own with \\?\ in front, so that they may be longer than 260 characters.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "irixfile.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global if_name, if_apart, if_date, if_exec, if_path
global if_device, if_stored, if_shown, if_to_utf8, if_from_utf8

extern FileTimeToSystemTime, GetFullPathNameW

TWIN        equ 0xf000                            ; + a character that Windows doesn't allow
MARK        equ 0xf100                            ; + a byte of a name's sum
UNITS_MAX   equ 255                               ; a Windows name's longest

section .rdata
align 4
; the characters below 128 that no Windows name has: the first 32, " * / : < > ? \ |
barred:     dd 0xffffffff, 0xd4008404, 0x10000000, 0x10000000

section .text

; eax = if_name(rcx = a Windows name, UTF-16, rdx = room for IF_ROOM bytes): its IRIX name there, and
; its bytes; edx = 1 when it isn't quite the same name.  Not NUL-terminated
if_name:
  push rsi
  push rdi
  mov rsi, rcx
  mov rdi, rdx
  xor ecx, ecx
  xor r8d, r8d
.ch:
  movzx eax, word [rsi]
  add rsi, 2
  test eax, eax
  jz .end
  mov edx, eax
  and edx, 0xfc00
  cmp edx, 0xdc00                                 ; a pair's second half: the first was its "_"
  je .half
  cmp eax, 0x20
  jb .sub
  cmp eax, 0x7f
  jb .put
  cmp eax, 0xa0
  jb .sub
  cmp eax, 0x100
  jb .put
.sub:
  mov r8d, 1
  mov eax, '_'
.put:
  cmp ecx, IF_MAX
  jae .long
  mov [rdi + rcx], al
  inc ecx
  jmp .ch
.half:
  mov r8d, 1
  jmp .ch
.long:
  mov r8d, 1
.end:
  test ecx, ecx
  jnz .some
  mov byte [rdi], '_'                             ; (nothing but half a pair)
  mov r8d, 1
  inc ecx
.some:
  mov eax, ecx
  mov edx, r8d
  pop rdi
  pop rsi
  ret

; eax = if_apart(rcx = an IRIX name, edx = its bytes, r8d = N, r9 = room for IF_ROOM bytes): the name
; with "~N" before its last dot (one that isn't its first character) or at its end, and its bytes
if_apart:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  mov rdi, r9
  mov ebx, edx
  mov eax, r8d                                    ; "~N" in digits, right to left
  lea r8, [rsp + 32]
  mov ecx, 10
.digit:
  xor edx, edx
  div ecx
  add dl, '0'
  dec r8
  mov [r8], dl
  test eax, eax
  jnz .digit
  dec r8
  mov byte [r8], '~'
  lea r9, [rsp + 32]
  sub r9, r8                                      ; r8, r9d = it, and its length
  mov edx, ebx                                    ; edx = the last dot, or the end
.dot:
  dec edx
  jle .nodot
  cmp byte [rsi + rdx], '.'
  jne .dot
  jmp .split
.nodot:
  mov edx, ebx
.split:
  mov r10d, ebx
  sub r10d, edx                                   ; r10d = the bytes from the dot on
  lea eax, [r10 + r9]
  mov r11d, edx
  lea ecx, [rax + r11]                            ; too long: the front is cut (an extension that
  sub ecx, IF_MAX                                 ; leaves no front at all goes as well)
  jle .fits
  sub r11d, ecx
  jg .fits
  xor r10d, r10d
  mov r11d, IF_MAX
  sub r11d, r9d
.fits:
  mov rax, rsi
  mov ecx, r11d
  rep movsb
  mov rsi, r8
  mov ecx, r9d
  rep movsb
  lea rsi, [rax + rdx]
  mov ecx, r10d
  rep movsb
  lea eax, [r11 + r9]
  add eax, r10d
  BACK 32, rbx, rsi, rdi

; rax = if_date(rcx = a FILETIME, rdx = the guest's date, r8d = the years it is behind the host's):
; the date for a file last written then: the year << 40, month << 32, day << 24, hour << 16, minute
; << 8, second, as rtc_date (sys/ds1216.asm) has them, which compares as the dates do; from 1970 on,
; where IRIX's time starts
if_date:
  push rbx
  push rsi
  sub rsp, 56
  mov rbx, rdx
  mov esi, r8d
  lea rdx, [rsp + 32]                             ; a SYSTEMTIME
  call FileTimeToSystemTime
  test eax, eax
  jz .now
  movzx eax, word [rsp + 32]
  shl rax, 8
  mov al, [rsp + 32 + 2]
  shl rax, 8
  mov al, [rsp + 32 + 6]
  shl rax, 8
  mov al, [rsp + 32 + 8]
  shl rax, 8
  mov al, [rsp + 32 + 10]
  shl rax, 8
  mov al, [rsp + 32 + 12]
  cmp rax, rbx
  jbe .old
  shl rsi, 40
  sub rax, rsi
  mov rcx, rax
  shr rcx, 24
  cmp cx, 0x021d                                  ; 29 February goes to the 28th, unless the year
  jne .day                                        ; has one
  bt rax, 40
  jc .feb
  bt rax, 41
  jnc .day
.feb:
  sub rax, 1 << 24
.day:
  cmp rax, rbx
  jbe .old
.now:
  mov rax, rbx
.old:
  mov rcx, 1970 << 40
  cmp rax, rcx
  jae .out
  mov rax, (1970 << 40) | (1 << 32) | (1 << 24)
.out:
  BACK 56, rbx, rsi

; eax = if_exec(rcx = a file's first bytes, edx = how many, 20 or all it has): 1: it looks like a
; program
if_exec:
  cmp edx, 20
  jb .short
  cmp dword [rcx], 0x464c457f                     ; 7f "ELF": e_type, in either byte order, 2 or 3
  je .elf
  movzx eax, word [rcx]
  xchg al, ah
  cmp eax, 0x160                                  ; MIPSEBMAGIC, _2 and _3 (MIPS I, II, III)
  je .ecoff
  cmp eax, 0x163
  je .ecoff
  cmp eax, 0x140
  je .ecoff
  jmp .script
.elf:
  movzx eax, byte [rcx + 16]
  or al, [rcx + 17]
  and eax, ~1
  cmp eax, 2
  je .yes
  jmp .no
.ecoff:
  test byte [rcx + 19], 2                         ; f_flags' F_EXEC
  jnz .yes
  jmp .no
.short:
  cmp edx, 2
  jb .no
.script:
  cmp word [rcx], '#!'
  jne .no
.yes:
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; carry = if_device(rcx = a name, edx = its bytes): clear: what is before its first dot is, or was, a
; device's name to Windows.  Clobbers rax, rcx, rdx, r10, r11
if_device:
  xor r10d, r10d                                  ; its first four characters, in capitals
  xor r11d, r11d                                  ; how many there are
.ch:
  movzx eax, byte [rcx]
  inc rcx
  cmp al, '.'
  je .end
  cmp al, ' '                                     ; ("CON .txt" is one as well)
  je .next
  cmp al, 'a'
  jb .add
  cmp al, 'z'
  ja .add
  sub al, 32
.add:
  inc r11d
  cmp r11d, 4
  ja .no
  shl r10d, 8
  or r10d, eax
.next:
  dec edx
  jnz .ch
.end:
  cmp r11d, 4
  je .four
  cmp r10d, 'NOC'                                 ; CON, PRN, AUX, NUL, last character first
  je .yes
  cmp r10d, 'NRP'
  je .yes
  cmp r10d, 'XUA'
  je .yes
  cmp r10d, 'LUN'
  je .yes
.no:
  stc
  ret
.four:
  movzx eax, r10b                                 ; COM0 to COM9, LPT0 to LPT9
  sub eax, '0'
  cmp eax, 9
  ja .no
  shr r10d, 8
  cmp r10d, 'MOC'
  je .yes
  cmp r10d, 'TPL'
  jne .no
.yes:
  clc
  ret

; ── a shared folder's names ─────────────────────────────────────────────────────────────────────

; eax = utf8(rcx = bytes, edx = how many): the largest character in them, read as UTF-8; -1: they
; aren't UTF-8, or have a character that if_stored puts for another one (then they are taken as ISO
; 8859-1: so no two names are the same on Windows).  Half a surrogate pair counts as a character
; (Windows' names can have one).  Clobbers rcx, rdx, r8 to r11
utf8:
  xor r11d, r11d                                  ; the largest so far
  add rdx, rcx                                    ; (edx's upper half is 0)
.ch:
  cmp rcx, rdx
  jae .end
  movzx eax, byte [rcx]
  inc rcx
  cmp eax, 0x80
  jb .got
  mov r8d, 1                                      ; how many more there are, the least character that
  mov r9d, 0x80                                   ;   takes as many
  mov r10d, eax
  and eax, 0x1f
  and r10d, 0xe0
  cmp r10d, 0xc0
  je .more
  mov r10b, [rcx - 1]
  mov r8d, 2
  mov r9d, 0x800
  mov eax, r10d
  and eax, 0x0f
  and r10d, 0xf0
  cmp r10d, 0xe0
  je .more
  mov r10b, [rcx - 1]
  mov r8d, 3
  mov r9d, 0x10000
  mov eax, r10d
  and eax, 0x07
  and r10d, 0xf8
  cmp r10d, 0xf0
  jne .no
.more:
  cmp rcx, rdx
  jae .no
  movzx r10d, byte [rcx]
  inc rcx
  xor r10d, 0x80
  cmp r10d, 0x40
  jae .no
  shl eax, 6
  or eax, r10d
  dec r8d
  jnz .more
  cmp eax, r9d
  jb .no
  cmp eax, 0x110000
  jae .no
.got:
  mov r8d, eax
  shr r8d, 9
  cmp r8d, TWIN >> 9                              ; (and MARK's)
  je .ours
.count:
  cmp eax, r11d
  jbe .ch
  mov r11d, eax
  jmp .ch
.end:
  mov eax, r11d
  ret
.ours:
  movzx r8d, al
  cmp eax, MARK                                   ; (a mark: if_stored looks at that)
  jae .count
  cmp r8d, 128
  jae .count
  bt [barred], r8d                                ; what isn't allowed, a last dot or space,
  jc .no
  cmp r8d, '.'
  je .no
  cmp r8d, ' '
  je .no
  test r11d, r11d                                 ;   and a device's first letter
  jnz .count
  or r8d, 0x20
  sub r8d, 'a'
  cmp r8d, 'z' - 'a'
  ja .count
.no:
  mov eax, -1
  ret

; eax = if_stored(rcx = an IRIX name, edx = its bytes, r8 = room for 256 units, r9d = 1: it is the
; second of two that differ only in capitals): the name Windows has it under in a shared folder,
; with a 0 after it, and its units; 0: it can't have one
if_stored:
  push rbx
  push rbp
  push rsi
  push rdi
  push r12
  sub rsp, 32 + 2*536
  mov rsi, rcx
  mov ebx, edx
  mov rdi, r8
  mov r12d, r9d
  xor eax, eax
  test ebx, ebx
  jz .out
  cmp ebx, UNITS_MAX
  ja .out
  call utf8
  cmp eax, -1
  je .latin
  cmp eax, 0x100
  jae .utf8

.latin:                                           ; a byte is a character
  xor ebp, ebp
.byte:
  movzx eax, byte [rsi + rbp]
  test eax, eax
  jz .out
  mov [rdi + rbp*2], ax
  inc ebp
  cmp ebp, ebx
  jb .byte
  jmp .rules

.utf8:                                            ; (it is right, so nothing is checked again)
  xor ebp, ebp
  mov rcx, rsi
  lea rdx, [rsi + rbx]
.ch:
  movzx eax, byte [rcx]
  inc rcx
  test eax, eax
  jz .out
  cmp eax, 0x80
  jb .unit
  mov r8d, eax
  shl r8d, 25
  not r8d
  lzcnt r8d, r8d                                  ; the 1s after its first: how many bytes follow
  mov r9d, 0x3f
  shrx r9d, r9d, r8d
  and eax, r9d
.more:
  movzx r9d, byte [rcx]
  inc rcx
  and r9d, 0x3f
  shl eax, 6
  or eax, r9d
  dec r8d
  jnz .more
  cmp eax, 0x10000
  jb .unit
  sub eax, 0x10000
  mov r9d, eax
  shr r9d, 10
  add r9d, 0xd800
  mov [rdi + rbp*2], r9w
  inc ebp
  and eax, 0x3ff
  add eax, 0xdc00
.unit:
  mov [rdi + rbp*2], ax
  inc ebp
  cmp rcx, rdx
  jb .ch
  cmp ebp, 3                                      ; does it end as the second of two does?  Then it is
  jb .rules                                       ; taken as ISO 8859-1
  movzx eax, byte [rdi + rbp*2 - 1]
  cmp eax, MARK >> 8
  jne .rules
  movzx eax, byte [rdi + rbp*2 - 3]
  cmp eax, MARK >> 8
  jne .rules
  sub ebx, 6                                      ; (the mark's bytes)
  call name_sum
  add ebx, 6
  xchg al, ah
  mov cl, [rdi + rbp*2 - 4]
  mov ch, [rdi + rbp*2 - 2]
  cmp ax, cx
  je .latin

.rules:                                           ; what Windows doesn't allow
  xor ecx, ecx
.look:
  movzx eax, word [rdi + rcx*2]
  cmp eax, 128
  jae .fine
  bt [barred], eax
  jnc .fine
  add eax, TWIN
  mov [rdi + rcx*2], ax
.fine:
  inc ecx
  cmp ecx, ebp
  jb .look
  mov ax, [rdi + rbp*2 - 2]
  cmp ax, '.'
  je .last
  cmp ax, ' '
  jne .ended
.last:
  add ax, TWIN
  mov [rdi + rbp*2 - 2], ax
.ended:
  mov rcx, rsi
  mov edx, ebx
  call if_device
  jc .nodev
  mov rax, 0x005c003a0043                         ; "C:\" and it: does Windows take that for a device?
  mov [rsp + 32], rax
  xor ecx, ecx
.copy:
  mov ax, [rdi + rcx*2]
  mov [rsp + 32 + 6 + rcx*2], ax
  inc ecx
  cmp ecx, ebp
  jb .copy
  mov word [rsp + 32 + 6 + rcx*2], 0
  lea rcx, [rsp + 32]
  mov edx, 260
  lea r8, [rsp + 32 + 536]
  xor r9d, r9d
  mov word [r8], 0
  call GetFullPathNameW
  cmp word [rsp + 32 + 536], '\'                  ; (\\.\nul)
  jne .nodev
  or word [rdi], TWIN
.nodev:
  test r12d, r12d
  jz .whole
  call name_sum
  movzx ecx, ah
  movzx eax, al
  add ecx, MARK
  add eax, MARK
  mov [rdi + rbp*2], cx
  mov [rdi + rbp*2 + 2], ax
  add ebp, 2
.whole:
  xor eax, eax
  cmp ebp, UNITS_MAX
  ja .out
  mov [rdi + rbp*2], ax
  mov eax, ebp
.out:
  add rsp, 32 + 2*536
  pop r12
  pop rdi
  pop rsi
  pop rbp
  pop rbx
  ret

; eax = name_sum(rsi = an IRIX name, ebx = its bytes): 16 bits of its CRC-32C.  Clobbers rcx
name_sum:
  or eax, -1
  xor ecx, ecx
.byte:
  crc32 eax, byte [rsi + rcx]
  inc ecx
  cmp ecx, ebx
  jb .byte
  mov ecx, eax
  shr ecx, 16
  xor eax, ecx
  movzx eax, ax
  ret

; eax = if_shown(rcx = a name in a shared folder, UTF-16, edx = its units, r8 = room for IF_ROOM
; bytes): its IRIX name (no 0 after it) and that one's bytes; 0: it has none.  edx = 1: it ends with
; the mark of a name that differs from another only in capitals
if_shown:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32 + 528
  mov rsi, rcx
  mov ebx, edx
  mov rdi, r8
  xor r13d, r13d
  cmp ebx, 1
  jb .none
  cmp ebx, UNITS_MAX
  ja .none
  cmp ebx, 3
  jb .plain
  movzx eax, byte [rsi + rbx*2 - 1]
  cmp eax, MARK >> 8
  jne .plain
  movzx eax, byte [rsi + rbx*2 - 3]
  cmp eax, MARK >> 8
  jne .plain
  inc r13d                                        ; it may be the second of two
  mov r12d, 1
  call .try
  test eax, eax
  jnz .out
  xor r12d, r12d
  call .try
  test eax, eax
  jnz .out
  xor r13d, r13d
.plain:
  mov r12d, 1
  call .try
  test eax, eax
  jnz .out
  xor r12d, r12d
  call .try
.out:
  mov edx, r13d
  add rsp, 32 + 528
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
.none:
  xor eax, eax
  jmp .out

; its name if the characters of the private area stand for others (r12d = 1) or for themselves (0),
; with a mark at the end or not (r13d); 0 if that one's way back doesn't end here
.try:
  sub rsp, 40
  mov r11d, ebx
  sub r11d, r13d
  sub r11d, r13d                                  ; the units to look at
  xor ecx, ecx
  xor r10d, r10d                                  ; the largest
.max:
  call .unit
  or r10d, eax                                    ; (one above 0xff is all that matters)
  inc ecx
  cmp ecx, r11d
  jb .max
  xor ecx, ecx
  xor r8d, r8d
.ch:
  call .unit
  cmp r10d, 0x100
  jae .wide
.byte:
  cmp r8d, UNITS_MAX
  jae .no
  mov [rdi + r8], al
  inc r8d
.next:
  inc ecx
  cmp ecx, r11d
  jb .ch
  mov [rsp + 32], r8d
  mov rcx, rdi                                    ; and back
  mov edx, r8d
  lea r8, [rsp + 40 + 8 + 32]
  mov r9d, r13d
  call if_stored
  cmp eax, ebx
  jne .no
  xor ecx, ecx
.same:
  mov ax, [rsi + rcx*2]
  cmp ax, [rsp + 40 + 8 + 32 + rcx*2]
  jne .no
  inc ecx
  cmp ecx, ebx
  jb .same
  mov eax, [rsp + 32]
  add rsp, 40
  ret
.no:
  xor eax, eax
  add rsp, 40
  ret

.wide:                                            ; as UTF-8
  cmp eax, 0x80
  jb .byte
  cmp eax, 0x800
  jae .three
  cmp r8d, UNITS_MAX - 2
  ja .no
  mov edx, eax
  shr edx, 6
  or edx, 0xc0
  mov [rdi + r8], dl
  inc r8d
  jmp .tail
.three:
  mov edx, eax
  and edx, 0xfc00
  cmp edx, 0xd800                                 ; a surrogate pair is one character
  jne .bmp
  lea edx, [rcx + 1]
  cmp edx, r11d
  jae .bmp
  movzx edx, word [rsi + rdx*2]
  sub edx, 0xdc00
  cmp edx, 0x400
  jae .bmp
  cmp r8d, UNITS_MAX - 4
  ja .no
  inc ecx
  sub eax, 0xd800
  shl eax, 10
  lea eax, [rax + rdx + 0x10000]
  mov edx, eax
  shr edx, 18
  or edx, 0xf0
  mov [rdi + r8], dl
  mov edx, eax
  shr edx, 12
  and edx, 0x3f
  or edx, 0x80
  mov [rdi + r8 + 1], dl
  add r8d, 2
  jmp .mid
.bmp:
  cmp r8d, UNITS_MAX - 3
  ja .no
  mov edx, eax
  shr edx, 12
  or edx, 0xe0
  mov [rdi + r8], dl
  inc r8d
.mid:
  mov edx, eax
  shr edx, 6
  and edx, 0x3f
  or edx, 0x80
  mov [rdi + r8], dl
  inc r8d
.tail:
  and eax, 0x3f
  or eax, 0x80
  jmp .byte

; eax = the unit ecx, or what it stands for
.unit:
  movzx eax, word [rsi + rcx*2]
  test r12d, r12d
  jz .self
  mov r9d, eax
  shr r9d, 8
  cmp r9d, TWIN >> 8
  jne .self
  movzx eax, al
.self:
  ret

; eax = if_to_utf8(rcx = bytes of IRIX's, edx = how many, r8 = room for twice as many): the same text
; in UTF-8, and its bytes: what is UTF-8 with a character outside ISO 8859-1 as it is, else that
; character set's.  eax = if_from_utf8(rcx = UTF-8, edx = its bytes, r8 = room for as many): back
if_to_utf8:
  push rsi
  push rdi
  push rbx
  mov rsi, rcx
  mov ebx, edx
  mov rdi, r8
  call utf8
  mov ecx, ebx
  cmp eax, -1
  je .latin
  cmp eax, 0x100
  jae .same
.latin:
  mov r8, rdi
  jecxz .done
.byte:
  lodsb
  test al, al
  jns .put
  mov dl, al
  shr dl, 6
  or dl, 0xc0
  mov [rdi], dl
  inc rdi
  and al, 0x3f
  or al, 0x80
.put:
  stosb
  dec ecx
  jnz .byte
.done:
  mov rax, rdi
  sub rax, r8
  pop rbx
  pop rdi
  pop rsi
  ret
.same:
  mov eax, ebx
  rep movsb
  pop rbx
  pop rdi
  pop rsi
  ret

if_from_utf8:
  push rsi
  push rdi
  push rbx
  mov rsi, rcx
  mov ebx, edx
  mov rdi, r8
  call utf8
  mov ecx, ebx
  cmp eax, 0x100                                  ; (or -1: it is none)
  jae if_to_utf8.same
  mov r8, rdi
  jecxz .done
.byte:
  lodsb
  dec ecx
  test al, al
  jns .put
  mov dl, al                                      ; (two bytes: it is right and below 0x100)
  shl dl, 6
  lodsb
  dec ecx
  and al, 0x3f
  or al, dl
.put:
  stosb
  test ecx, ecx
  jnz .byte
.done:
  jmp if_to_utf8.done

; rax = if_path(rcx = a path, UTF-16, rdx = room for IF_PATH bytes): the full path with \\?\ in front
; of it, in that room: C:\x as \\?\C:\x, \\server\share as \\?\UNC\server\share; what starts with \\?\
; or \\.\ stays.  No "\" at its end (C:\ as \\?\C:).  rdx = the same as people write it, r8 = its end.
; 0: Windows says why
if_path:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  lea rbx, [rdx + 16]                             ; (room for \\?\UNC)
  mov r8, rbx
  mov edx, IF_UNITS
  xor r9d, r9d
  call GetFullPathNameW
  test eax, eax
  jz .out
  cmp eax, IF_UNITS
  jae .long
  mov rdi, rbx
  lea r8, [rdi + rax*2]                           ; its end
  cmp word [r8 - 2], '\'
  jne .noslash
  sub r8, 2
  mov word [r8], 0
.noslash:
  mov rdx, rdi
  mov rax, 0x005c003f005c005c                     ; "\\?\" as UTF-16
  cmp dword [rdi], 0x005c005c                     ; "\\"
  jne .drive
  cmp [rdi], rax
  je .rooted
  mov rcx, 0x005c002e005c005c                     ; "\\.\"
  cmp [rdi], rcx
  je .rooted
  mov [rdi - 12], rax
  mov dword [rdi - 4], 0x004e0055                 ; "UN", and "C" over the first \ of \\server
  mov word [rdi], 'C'
  sub rdi, 12
  mov rdx, rdi
  jmp .rooted
.drive:
  mov [rdi - 8], rax
  sub rdi, 8
.rooted:
  mov rax, rdi
.out:
  BACK 32, rbx, rsi, rdi
.long:
  xor eax, eax
  jmp .out
