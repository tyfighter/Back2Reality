;
; picture.asm - a picture of a machine's screen into a PNG file, and into Windows' clipboard
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A PNG's pixels are packed as zlib packs.  Here each row is packed by itself with the one code table
;  that needs no description (RFC 1951's fixed one), from runs of the same three bytes or of the row above:
;  a desktop's plain areas are gone with that, and it is done in a few milliseconds.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "ui.inc"
%include "win.inc"

extern shots                                      ; (frame.asm) a text that isn't empty: this is a test

global png_write, clip_picture

extern os_valloc, os_vfree                        ; (sys/osutil.asm)

MATCH_MIN  equ 6                                  ; a repetition is worth it from so many bytes on,
MATCH_MAX  equ 258                                ;   and can be so long

section .rdata
align 4, db 0
png_head:                                         ; the signature, and the first chunk up to its contents
  db 0x89, "PNG", 13, 10, 26, 10
  db 0, 0, 0, 13, "IHDR"
PNG_HEAD equ $ - png_head
png_end:
  db 0, 0, 0, 0, "IEND", 0xae, 0x42, 0x60, 0x82
PNG_END equ $ - png_end

section .bss
alignb 8
out_at:    resq 1                                 ; where the packed bytes go,
held:      resq 1                                 ;   and those that aren't a whole byte yet,
held_n:    resq 1                                 ;   so many
crc_table: resd 256
rows:      resq 1                                 ; the row before this one, and this one: a 0 (no filter), then R, G, B
adler_a:   resd 1
adler_b:   resd 1

section .text

; crc(rcx = bytes, rdx = how many) -> eax = a chunk's check
crc:
  lea r8, [crc_table]
  cmp dword [r8 + 4], 0
  jne .made
  xor r9d, r9d
.entry:
  mov eax, r9d
  mov r10d, 8
.bit:
  shr eax, 1
  jnc .nobit
  xor eax, 0xedb88320
.nobit:
  dec r10d
  jnz .bit
  mov [r8 + r9 * 4], eax
  inc r9d
  cmp r9d, 256
  jb .entry
.made:
  or eax, -1
.byte:
  test rdx, rdx
  jz .out
  movzx r9d, byte [rcx]
  inc rcx
  xor r9b, al
  shr eax, 8
  xor eax, [r8 + r9 * 4]
  dec rdx
  jmp .byte
.out:
  not eax
  ret

; put(eax = bits, the first one lowest, ecx = how many, at most 32): into the packed bytes (keeps all but rax, rcx, rdx)
put:
  mov edx, eax
  xchg ecx, [held_n]
  shl rdx, cl
  or [held], rdx
  add ecx, [held_n]
  mov rdx, [out_at]
  mov rax, [held]
.byte:
  cmp ecx, 8
  jb .out
  mov [rdx], al
  inc rdx
  shr rax, 8
  sub ecx, 8
  jmp .byte
.out:
  mov [held], rax
  mov [held_n], ecx
  mov [out_at], rdx
  ret

; code(eax = a letter of the fixed table, 0 to 287): its bits (they come with the highest one first)
code:
  mov ecx, 8
  cmp eax, 144
  jb .low
  cmp eax, 256
  jb .high
  cmp eax, 280
  jae .last
  sub eax, 256
  mov ecx, 7
  jmp .turn
.low:
  add eax, 0x30
  jmp .turn
.high:
  add eax, 0x190 - 144
  mov ecx, 9
  jmp .turn
.last:
  add eax, 0xc0 - 280
.turn:
  mov edx, ecx
  xor r8d, r8d
.bit:
  shr eax, 1
  adc r8d, r8d
  dec edx
  jnz .bit
  mov eax, r8d
  jmp put

; match(r14d = how long, 3 to 258, r15d = how far back)
match:
  push rbx
  push rsi
  ; the length: 257 to 284 with extra bits, 285 = 258
  mov eax, 285
  xor esi, esi
  cmp r14d, 258
  je .length
  lea ebx, [r14 - 3]
  mov eax, ebx
  add eax, 257
  cmp ebx, 8
  jb .length
  bsr ecx, ebx                                    ; (groups of 4, each twice as wide as the one before)
  sub ecx, 2
  mov esi, ecx                                    ; the extra bits
  mov eax, ebx
  shr eax, cl
  and eax, 3
  lea eax, [rax + rcx * 4 + 261]
.length:
  call code
  test esi, esi
  jz .distance
  mov eax, 1
  mov ecx, esi
  shl eax, cl
  dec eax
  and eax, ebx
  call put
.distance:                                        ; 0 to 29 in five bits, and extra bits
  lea ebx, [r15 - 1]
  mov eax, ebx
  xor esi, esi
  cmp ebx, 4
  jb .far
  bsr ecx, ebx
  dec ecx
  mov esi, ecx
  shr eax, cl
  and eax, 1
  lea eax, [rax + rcx * 2 + 2]
.far:
  xor r8d, r8d
  mov ecx, 5
.bit:
  shr eax, 1
  adc r8d, r8d
  dec ecx
  jnz .bit
  mov eax, r8d
  mov ecx, 5
  call put
  test esi, esi
  jz .out
  mov eax, 1
  mov ecx, esi
  shl eax, cl
  dec eax
  and eax, ebx
  call put
.out:
  pop rsi
  pop rbx
  ret

; alike(rsi = where, r13 = the row's end, r15 = how far back) -> eax = how many bytes are the same as there
alike:
  mov r8, rsi
  sub r8, r15
  mov r9, r13
  sub r9, rsi
  mov eax, MATCH_MAX
  cmp r9, rax
  cmova r9, rax
  xor eax, eax
.byte:
  cmp rax, r9
  jae .out
  mov cl, [r8 + rax]
  cmp cl, [rsi + rax]
  jne .out
  inc eax
  jmp .byte
.out:
  ret

; png_write(rcx = path, rdx = pixels 0xXXRRGGBB, the top row first, r8d = how wide, r9d = how high) -> eax = 1: written
FN png_write, 32 + 64, rbx, rsi, rdi, r12, r13, r14, r15
  mov [rsp + 56], rcx
  mov [rsp + 64], rdx
  mov [rsp + 72], r8d
  mov [rsp + 76], r9d
  lea r12d, [r8 + r8 * 2 + 1]                     ; a row's bytes
  mov eax, r9d                                    ; (at the worst 9 bits a byte)
  imul rax, r12
  mov rcx, rax
  shr rcx, 3
  lea rcx, [rax + rcx + 4096]
  lea rcx, [rcx + r12 * 2]
  call os_valloc
  mov rbx, rax
  test rax, rax
  jz .no
  mov [rows], rbx                                 ; two rows, then the file
  lea rdi, [rbx + r12 * 2 + 8]
  mov [rsp + 80], rdi
  lea rsi, [png_head]
  mov ecx, PNG_HEAD
  rep movsb
  mov eax, [rsp + 72]
  bswap eax
  stosd
  mov eax, [rsp + 76]
  bswap eax
  stosd
  mov eax, 0x00000208                             ; 8 bits, colours, no more to say
  stosd
  xor eax, eax
  stosb
  lea rcx, [rdi - 17]
  mov edx, 17
  call crc
  bswap eax
  stosd
  mov [rsp + 88], rdi                             ; the pixels' chunk: its length comes later
  add rdi, 4
  mov dword [rdi], 'IDAT'
  add rdi, 4
  mov word [rdi], 0x0178                          ; zlib's two bytes
  add rdi, 2
  mov [out_at], rdi
  and qword [held], 0
  and qword [held_n], 0
  mov dword [adler_a], 1
  and dword [adler_b], 0
  mov eax, 3                                      ; one block, the last, with the fixed table
  mov ecx, 3
  call put
  xor edi, edi                                    ; the row
.row:
  mov eax, edi                                    ; its bytes: the rows change places
  and eax, 1
  imul rax, r12
  mov rsi, [rows]
  add rsi, rax                                    ; this one
  mov r9, rsi
  mov byte [rsi], 0
  mov rdx, [rsp + 64]
  mov ecx, [rsp + 72]
.pixel:
  mov eax, [rdx]
  add rdx, 4
  bswap eax
  shr eax, 8                                      ; R, G, B from the lowest byte on
  mov [r9 + 1], ax
  shr eax, 16
  mov [r9 + 3], al
  add r9, 3
  dec ecx
  jnz .pixel
  mov [rsp + 64], rdx
  lea r13, [rsi + r12]                            ; its end
  ; zlib's check of all the bytes
  mov eax, [adler_a]
  mov ecx, [adler_b]
  mov r9, rsi
.adler:
  movzx edx, byte [r9]
  add eax, edx
  cmp eax, 65521
  jb .a
  sub eax, 65521
.a:
  add ecx, eax
  cmp ecx, 65521
  jb .b
  sub ecx, 65521
.b:
  inc r9
  cmp r9, r13
  jb .adler
  mov [adler_a], eax
  mov [adler_b], ecx
  ; a letter, or a repetition: of the pixel before, or of the row above
.at:
  cmp rsi, r13
  jae .rowdone
  mov rax, [rows]                                 ; (the row's second pixel on)
  mov ecx, edi
  and ecx, 1
  imul rcx, r12
  add rax, rcx
  add rax, 4
  xor r14d, r14d
  cmp rsi, rax
  jb .above
  mov r15d, 3
  call alike
  mov r14d, eax
  cmp eax, MATCH_MIN
  jae .match
.above:                                           ; (r12 behind, where the bytes went into the stream; the two rows lie
  test edi, edi                                   ; next to each other in turn, so it is looked at where it is)
  jz .letter
  mov rax, r12
  neg rax
  test edi, 1
  cmovz rax, r12
  add rax, rsi                                    ; the same place in the row above
  mov r9, r13
  sub r9, rsi
  mov ecx, MATCH_MAX
  cmp r9, rcx
  cmova r9, rcx
  xor ecx, ecx
.same:
  cmp rcx, r9
  jae .measured
  mov dl, [rax + rcx]
  cmp dl, [rsi + rcx]
  jne .measured
  inc ecx
  jmp .same
.measured:
  cmp ecx, MATCH_MIN
  jb .letter
  cmp r12d, 32768                                 ; (no further back than that: no row is so long)
  ja .letter
  mov r14d, ecx
  mov r15d, r12d
.match:
  call match
  add rsi, r14
  jmp .at
.letter:
  movzx eax, byte [rsi]
  inc rsi
  call code
  jmp .at
.rowdone:
  inc edi
  cmp edi, [rsp + 76]
  jb .row
  mov eax, 256                                    ; the end of the block
  call code
  mov rdi, [out_at]
  cmp dword [held_n], 0
  je .whole
  mov al, [held]
  stosb
.whole:
  mov eax, [adler_b]
  shl eax, 16
  or eax, [adler_a]
  bswap eax
  stosd
  mov rsi, [rsp + 88]
  mov rdx, rdi
  sub rdx, rsi
  sub edx, 8                                      ; the chunk's contents
  mov eax, edx
  bswap eax
  mov [rsi], eax
  lea rcx, [rsi + 4]
  add rdx, 4
  call crc
  bswap eax
  stosd
  lea rsi, [png_end]
  mov ecx, PNG_END
  rep movsb
  ; the file
  mov rcx, [rsp + 56]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  xor r8d, r8d
  xor r9d, r9d
  mov dword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov dword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileW
  mov rsi, rax
  xor r14d, r14d
  cmp rax, -1
  je .free
  mov rcx, rax
  mov rdx, [rsp + 80]
  mov r8, rdi
  sub r8, rdx
  mov r13d, r8d
  lea r9, [rsp + 88]
  mov dword [r9], 0
  mov qword [rsp + 32], 0
  call WriteFile
  cmp [rsp + 88], r13d
  sete r14b
  mov rcx, rsi
  call CloseHandle
.free:
  mov rcx, rbx
  call os_vfree
  mov eax, r14d
  OUT
.no:
  xor eax, eax
FNEND

; clip_picture(rcx = pixels 0xXXRRGGBB, the top row first, edx = how wide, r8d = how high): into Windows' clipboard, as a DIB
FN clip_picture, 32 + 16, rbx, rsi, rdi, r12, r13
  mov rsi, rcx
  mov r12d, edx
  mov r13d, r8d
  cmp byte [shots], 0                             ; (a test: the clipboard is somebody's)
  jne .out
  xor ecx, ecx
  call OpenClipboard
  test eax, eax
  jz .out
  call EmptyClipboard
  mov edx, r12d
  imul rdx, r13
  lea rdx, [rdx * 4 + 40]
  mov ecx, 2                                      ; GMEM_MOVEABLE
  call GlobalAlloc
  mov rbx, rax
  test rax, rax
  jz .close
  mov rcx, rax
  call GlobalLock
  mov rdi, rax
  test rax, rax
  jz .close
  mov dword [rdi], 40                             ; BITMAPINFOHEADER: 32 bits a pixel, the bottom row first
  mov [rdi + 4], r12d
  mov [rdi + 8], r13d
  mov dword [rdi + 12], 1 | 32 << 16
  xor eax, eax
  mov [rdi + 16], rax
  mov [rdi + 24], rax
  mov [rdi + 32], rax
  add rdi, 40
.row:
  dec r13d
  js .filled
  mov eax, r12d
  imul rax, r13
  lea rdx, [rsi + rax * 4]
  mov ecx, r12d
.pixel:
  mov eax, [rdx]
  add rdx, 4
  and eax, 0xffffff
  stosd
  dec ecx
  jnz .pixel
  jmp .row
.filled:
  mov rcx, rbx
  call GlobalUnlock
  mov ecx, 8                                      ; CF_DIB
  mov rdx, rbx
  call SetClipboardData
.close:
  call CloseClipboard
.out:
FNEND
