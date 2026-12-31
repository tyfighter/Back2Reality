;
; icons.asm - icons and the machines' pictures from their paths (icons.inc, chassis.inc): each is made once a size,
; for the atlas
;
; ══════════════════════════════════════════════════════════════════════════════════════════════
;  A path becomes short straight lines.  Then each pixel gets its distance to the nearest of them: a line
;  with round ends is all that is nearer than half its width, and a filled shape is what is inside
;  of its lines, or nearer than half a pixel.  The distance is the anti-aliasing too.  Four pixels
;  at a time, and only against the lines that come near their row.
;
;  An icon is one such shape, which gets its colour when it is drawn.  A picture is many, its parts, each
;  in a colour of its own, one over the other: they are put together here, so that it is a single box for the
;  card, and fades as a whole.  Windows gets the same as a window's icon.
; ══════════════════════════════════════════════════════════════════════════════════════════════
;

%define ICONS_HERE 1
%include "ui.inc"
%include "icons.inc"

global d_icon, d_picture, icon_of

extern at_put, mask_find
extern CreateIconFromResourceEx

SEGS      equ 512                                 ; the most lines a path becomes
BIGGEST   equ 384                                 ; the largest shape and picture, pixels both ways
%if BIGGEST * 4 >= ATLAS
  %error "a picture's four bytes a pixel lie side by side in the atlas"
%endif
ICON_MOST equ 128                                 ; the largest icon for Windows
ICONS_MADE equ 64                                 ; how many of them there can be

struc seg_t                                       ; a line, in pixels
  .x0:    resd 1
  .y0:    resd 1
  .dx:    resd 1
  .dy:    resd 1
  .inv:   resd 1                                  ; 1 / its length squared; 0: a dot
  .slope: resd 1                                  ; dx / dy
  .y1:    resd 1
  .pad:   resd 1
endstruc

struc part_t                                      ; a part of a picture (PART), its path behind it
  .bytes: resw 1                                  ; the path's; 0: this is the end
  .hue:   resb 1                                  ; its colour's place in the picture's row of them
  .width: resb 1                                  ; its lines', units of its path; 0: it is filled
  .from:  resb 1                                  ; it is there from so many pixels on, both ways,
  .upto:  resb 1                                  ;   up to so many, or 0
endstruc
struc pic_t                                       ; a picture
  .field: resw 1                                  ; the square that it is drawn on, units
  .hues:  resw 1                                  ; its colours: 0xAARRGGBB, a C_*, or 0: such parts
                                                  ; are left out
  .parts: resw 1                                  ; its parts (both from `pictures` on)
endstruc

section .rdata
align 16, db 0
four:     dd 0.5, 1.5, 2.5, 3.5                   ; four pixels' middles
ones:     dd 1.0, 1.0, 1.0, 1.0
full255:  dd 255.0, 255.0, 255.0, 255.0
sign4:    times 4 dd 0x80000000
positive: times 4 dd 0x7fffffff
half:     dd 0.5
near0:    dd 1e-9
much:     dd 1e9
ten:      dd 10.0
eight:    dd 5.092958                             ; steps a radian: 16 for half a circle
steps:    dd 0.0, 0.0833333, 0.1666667, 0.25, 0.3333333, 0.4166667, 0.5, 0.5833333, 0.6666667, 0.75, 0.8333333, 0.9166667, 1.0
; a rectangle with round corners: its points as x + a * w + c * r, y + b * h + d * r; to every second
; one leads an arc
rect:     db 0, 0, 1, 0,   1, 0, -1, 0,   1, 0, 0, 1,   1, 1, 0, -1,   1, 1, -1, 0
          db 0, 1, 1, 0,   0, 1, 0, -1,   0, 0, 0, 1,   0, 0, 1, 0

; PATH text ...: the bytes that path_lines reads, from a path's text (icons.inc).  A point is how
; far it is from where the pen is, as a font's outlines have it, in P_U parts of the text's unit; a
; number from -96 to 95 is one byte, another two.  A letter becomes one of PO_*, and numbers without
; one in front of them go on with it.
PO_END    equ 0xf0
PO_MOVE   equ 0xf1                                ; dx dy; more numbers are lines
PO_LINE   equ 0xf2                                ; dx dy
PO_CURVE  equ 0xf3                                ; the three points of a cubic
PO_CLOSE  equ 0xf4
PO_RECT   equ 0xf5                                ; dx dy, how wide, how high, its corners' radius
PO_CIRCLE equ 0xf6                                ; dx dy, its radius
PO_TIMES  equ 0xf7                                ; how often, and how much further down each time, tenths
PO_ARC    equ 0xf8                                ; + 2: the longer way, + 1: clockwise: the radius, dx dy
PO_FILL   equ 0xfc
PO_BOTH   equ 0xfd                                ; filled, and its lines too

%macro P_NUMBER 1                                 ; the text's next number -> P_V, in %1 parts of its unit
  %rep 9
    %substr P_C P_T P_I
    %if P_C != ' ' && P_C != ','
      %exitrep
    %endif
    %assign P_I P_I + 1
  %endrep
  %assign P_S 1
  %if P_C == '-'
    %assign P_S -1
    %assign P_I P_I + 1
  %endif
  %assign P_V 0
  %assign P_D 0                                   ; (behind the point: what to divide by)
  %rep 9
    %substr P_C P_T P_I
    %if P_C >= '0' && P_C <= '9'
      %assign P_V P_V * 10 + P_C - '0'
      %assign P_D P_D * 10
    %elif P_C == '.' && P_D == 0
      %assign P_D 1
    %else
      %exitrep
    %endif
    %assign P_I P_I + 1
  %endrep
  %if P_D == 0
    %assign P_D 1
  %endif
  %assign P_V P_V * %1
  %if P_V % P_D
    %error "a path's number isn't a whole one of its parts"
  %endif
  %assign P_V P_V / P_D * P_S
%endmacro
%macro P_BYTES 1-*                                ; numbers as they are kept
  %rep %0
    %assign P_B %1
    %if P_B >= -96 && P_B < 96
      db P_B + 96
    %else
      %assign P_B P_B + (PO_TWO_0)
      db 0xc0 + P_B / 256, P_B % 256
    %endif
    %rotate 1
  %endrep
%endmacro
%define PO_TWO_0 6144                             ; (two bytes: from -6144 to 6143)
%macro P_POINT 2                                  ; the next two numbers, a point -> its place in P_%1, P_%2
  P_NUMBER P_U
  %assign P_%1 P_V
  P_NUMBER P_U
  %assign P_%2 P_V
  %if P_OP >= 'a'
    %assign P_%1 P_%1 + P_X
    %assign P_%2 P_%2 + P_Y
  %endif
%endmacro
%macro P_AS 1                                     ; the operation, unless it goes on
  %if P_MODE != %1
    db %1
    %assign P_MODE %1
  %endif
%endmacro
%macro P_TO 2                                     ; the pen there, and the bytes for it
  P_BYTES %1 - P_X, %2 - P_Y
  %assign P_X %1
  %assign P_Y %2
%endmacro
%macro P_ARGS 0                                   ; what follows the letter P_OP
  %if P_OP == 'M' || P_OP == 'm'
    P_POINT 1, 2
    db PO_MOVE
    P_TO P_1, P_2
    %assign P_X0 P_X
    %assign P_Y0 P_Y
    %assign P_MODE PO_LINE
    %assign P_OP P_OP - 1                         ; (l behind m)
  %elif P_OP == 'L' || P_OP == 'l'
    P_POINT 1, 2
    P_AS PO_LINE
    P_TO P_1, P_2
  %elif P_OP == 'H' || P_OP == 'h'
    P_NUMBER P_U
    P_AS PO_LINE
    %if P_OP == 'h'
      %assign P_V P_V + P_X
    %endif
    P_TO P_V, P_Y
  %elif P_OP == 'V' || P_OP == 'v'
    P_NUMBER P_U
    P_AS PO_LINE
    %if P_OP == 'v'
      %assign P_V P_V + P_Y
    %endif
    P_TO P_X, P_V
  %elif P_OP == 'C' || P_OP == 'c'
    P_POINT 1, 2
    P_POINT 3, 4
    P_POINT 5, 6
    P_AS PO_CURVE
    P_BYTES P_1 - P_X, P_2 - P_Y, P_3 - P_X, P_4 - P_Y
    P_TO P_5, P_6
  %elif P_OP == 'A' || P_OP == 'a'                ; (circles only: the other radius, the slant)
    P_NUMBER P_U
    %assign P_3 P_V
    P_NUMBER P_U
    P_NUMBER 1
    P_NUMBER 2
    %assign P_4 P_V
    P_NUMBER 1
    %assign P_4 P_4 + P_V
    P_POINT 1, 2
    P_AS PO_ARC + P_4
    P_BYTES P_3
    P_TO P_1, P_2
  %elif P_OP == 'R'
    P_POINT 1, 2
    P_POINT 3, 4
    P_NUMBER P_U
    db PO_RECT
    P_TO P_1, P_2
    P_BYTES P_3, P_4, P_V
    %assign P_X P_X + P_V
    %assign P_MODE 0
  %elif P_OP == 'O'
    P_POINT 1, 2
    P_NUMBER P_U
    db PO_CIRCLE
    P_TO P_1, P_2
    P_BYTES P_V
    %assign P_X P_X - P_V
    %assign P_MODE 0
  %elif P_OP == 'N'
    P_NUMBER 1
    db PO_TIMES
    P_BYTES P_V
    P_NUMBER 10
    P_BYTES P_V
    %assign P_X 0
    %assign P_Y 0
    %assign P_MODE 0
  %else
    %error "a path's letter isn't known"
  %endif
%endmacro
%macro PATH 1+
  %strcat P_T %1, "  "
  %strlen P_N P_T
  %assign P_I 1
  %assign P_X 0
  %assign P_Y 0
  %assign P_MODE 0
  %assign P_OP 0
  %rep P_N
    %if P_I >= P_N
      %exitrep
    %endif
    %substr P_C P_T P_I
    %if P_C == ' '
      %assign P_I P_I + 1
    %elif P_C >= 'A'
      %assign P_OP P_C
      %assign P_I P_I + 1
      %if P_OP == 'Z' || P_OP == 'z'
        db PO_CLOSE
        %assign P_X P_X0
        %assign P_Y P_Y0
        %assign P_MODE 0
      %elif P_OP == 'F'
        db PO_FILL
      %elif P_OP == 'f'
        db PO_BOTH
      %endif
    %else
      P_ARGS
    %endif
  %endrep
  db PO_END
%endmacro
; PART its colour, its lines' width, tenths, from so many pixels on, up to so many, path
%macro PART 5+
  dw %%end - %%path
  db %1, %2 * P_U / 10, %3, %4
%%path:
  PATH %5
%%end:
%endmacro

%define P_U 20                                    ; the icons: twentieths of a unit
%unmacro ICON 2
%macro ICON 2
ic_%1:
  PATH %2
%endmacro
ICONS
%unmacro ICON 2
%macro ICON 2
  dw ic_%1 - icons
%endmacro
icons:    ICONS                                   ; where each one's path is
%define P_U 1
%include "chassis.inc"
; our own sign: a screen with hills on it
hues_logo:     dd 0xff5b4a9e, 0xffa99af2, 0xffffffff, C_TX2
%define P_U 20
parts_logo:
  PART 0, 0,  0, MOST, "FR1.5 2.5 17 12 2"
  PART 1, 0,  0, MOST, "FM1.5 11.5l4.5-4 4 3.2 3-2.2 5.5 4.2v-.2a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z"
  PART 2, 0,  0, MOST, "FO13.8 6 1.3"
  PART 3, 15, 0, MOST, "M7 17.5h6"
  dw 0
%macro PICTURE 3                                  ; its field, its colours, its parts
  dw %1, hues_%2 - pictures, parts_%3 - pictures
%endmacro
pictures:                                         ; by PIC_*
  PICTURE 1134, power,   tower
  PICTURE 1134, crimson, tower
  PICTURE 1112, onyx,    deskside
  PICTURE 1756, power,   predator                 ; the racks.  A Crimson's is a POWER Series' too
  PICTURE 1756, power,   predator
  PICTURE 1864, onyx,    terminator
  PICTURE 20 * P_U, logo, logo
%if $ - pictures != (PIC_LOGO + 1) * pic_t_size
  %error "icons.asm: pictures"
%endif

section .bss
segs_ptr: array SEGS * seg_t_size
nearby:   resq SEGS                               ; those that come near a row
image_ptr: array BIGGEST * BIGGEST + 16           ; a shape: how far each pixel is covered, 0 to 255
canvas_ptr: array BIGGEST * BIGGEST * 4           ; a picture: blue, green, red, how opaque
icon_res_ptr: array 40 + ICON_MOST * ICON_MOST * 4 + ICON_MOST * ICON_MOST / 8 ; an icon's resource
          resb 8
made:     resq ICONS_MADE                         ; the icons that there are, and which each is: PIC_* << 16 | its size
made_key: resd ICONS_MADE
made_n:   resd 1
pen:      resd 2                                  ; where the pen is, units,
start:    resd 2                                  ;   and where this part of the path began
scale:    resd 1                                  ; pixels a unit of the field
lower:    resd 1                                  ; what is drawn some times: how much further down each
base:     resd 1                                  ;   time, how far down now,
again:    resq 1                                  ;   and where that part of the path begins
radius:   resd 1                                  ; an arc's
segs_n:   resd 1
centre:   resd 2                                  ; for the FPU
angle:    resd 1
turn:     resd 1
here:     resd 2

section .text

; ── drawing them ──────────────────────────────────────────────────────────────────────────────
; d_icon(rcx = box_t, edx = IC_*, r8d = its size, units, r9d = its colour): in the middle of the box
FN d_icon, 32, rbx, rsi
  mov rbx, rcx
  mov esi, r9d
  PX r8d, r8d
  lea rax, [icons]
  movsx rcx, word [rax + rdx * 2]
  add rcx, rax
  mov edx, 20 * 20                                ; (P_U)
  mov r9d, 26                                     ; 1.3 units
  call path_mask
  mov rcx, rbx
  mov edx, esi
  mov r8, rax
  mov r9d, Q_MASK
  call d_mask
FNEND

; d_picture(rcx = box_t, edx = PIC_*, r8d = its size, units): in the middle of the box
FN d_picture, 32, rbx, rsi, rdi, r12
  mov rbx, rcx
  PX edi, r8d
  test edi, edi
  jz .out
  mov eax, BIGGEST                                ; (where a unit is very many pixels: it stays a little smaller)
  cmp edi, eax
  cmova edi, eax
  imul esi, edx, pic_t_size
  lea rax, [pictures]
  add rsi, rax
  mov rcx, rsi
  mov edx, [th_now + C_TX2 * 4]                   ; (a dark page's and a light one's differ)
  shl rdx, 32
  or rdx, rdi
  call mask_find
  mov r12, rax
  jnz .have
  mov rcx, rsi
  mov edx, edi
  call compose
  mov rcx, [canvas_ptr]
  lea edx, [rdi * 4]
  mov r8d, edi
  mov r9d, edx
  call at_put
  mov [r12 + mask_t.at], eax
  mov [r12 + mask_t.w], di
  mov [r12 + mask_t.h], di
.have:
  mov rcx, rbx
  or edx, -1
  mov r8, r12
  mov r9d, Q_PICTURE
  call d_mask
.out:
FNEND

; icon_of(ecx = PIC_*, not the logo; edx = a size, pixels) -> rax = Windows' icon of it, to keep; 0: there is none
FN icon_of, 32 + 32, rbx, rsi, rdi, r12
  mov eax, ICON_MOST
  cmp edx, eax
  cmova edx, eax
  mov ebx, edx
  mov r12d, ecx
  shl r12d, 16
  or r12d, edx
  xor eax, eax
  lea r8, [made_key]
  lea r9, [made]
.look:
  cmp eax, [made_n]
  jae .new
  cmp [r8 + rax * 4], r12d
  je .known
  inc eax
  jmp .look
.known:
  mov rax, [r9 + rax * 8]
  OUT
.new:
  imul ecx, ecx, pic_t_size
  lea rax, [pictures]
  add rcx, rax
  call compose
  ; a BITMAPINFOHEADER of twice the height, the pixels, the last row first, and a mask that says nothing
  mov rdi, [icon_res_ptr]
  mov ecx, (40 + ICON_MOST * ICON_MOST * 4 + ICON_MOST * ICON_MOST / 8) / 8
  xor eax, eax
  rep stosq
  mov rdi, [icon_res_ptr]
  mov dword [rdi], 40
  mov [rdi + 4], ebx
  lea eax, [rbx * 2]
  mov [rdi + 8], eax
  mov dword [rdi + 12], 1 | 32 << 16
  add rdi, 40
  mov edx, ebx                                    ; the row,
  lea r8d, [rbx * 4]                              ;   and how many bytes it has
.row:
  dec edx
  mov eax, edx
  imul eax, r8d
  mov rsi, [canvas_ptr]
  add rsi, rax
  mov ecx, ebx
  rep movsd
  test edx, edx
  jnz .row
  lea edx, [rbx + 31]                             ; the mask's rows are whole dwords
  shr edx, 5
  shl edx, 2
  imul edx, ebx
  imul r8d, ebx
  lea edx, [rdx + r8 + 40]
  mov rcx, [icon_res_ptr]
  mov r8d, 1                                      ; an icon, not a cursor
  mov r9d, 0x30000
  mov [rsp + 32], rbx
  mov [rsp + 40], rbx
  mov qword [rsp + 48], 0
  call CreateIconFromResourceEx
  mov ecx, [made_n]
  cmp ecx, ICONS_MADE
  jae .out
  lea r8, [made_key]
  mov [r8 + rcx * 4], r12d
  lea r9, [made]
  mov [r9 + rcx * 8], rax
  inc dword [made_n]
.out:
FNEND

; compose(rcx = pic_t, edx = its size, pixels, 1 to BIGGEST) -> canvas: the picture, so many pixels a row
FN compose, 32, rbx, rsi, rdi, r12, r13
  lea rax, [pictures]
  movsx r12, word [rcx + pic_t.hues]
  add r12, rax
  movzx r13d, word [rcx + pic_t.field]
  movsx rsi, word [rcx + pic_t.parts]
  add rsi, rax
  mov ebx, edx
  mov rdi, [canvas_ptr]
  mov ecx, edx
  imul ecx, edx
  xor eax, eax
  rep stosd
.part:
  cmp word [rsi + part_t.bytes], 0
  je .out
  movzx eax, byte [rsi + part_t.hue]
  mov edi, [r12 + rax * 4]
  test edi, edi
  jz .next                                        ; (this machine has no such part)
  movzx eax, byte [rsi + part_t.from]
  cmp ebx, eax
  jb .next
  mov al, [rsi + part_t.upto]
  dec eax                                         ; (0: no size is too large)
  cmp ebx, eax
  ja .next
  cmp edi, 256
  jae .colour
  lea rax, [th_now]
  mov edi, [rax + rdi * 4]
.colour:
  lea rcx, [rsi + part_t_size]
  mov edx, r13d
  mov r8d, ebx
  movzx r9d, byte [rsi + part_t.width]
  call path_image
  movd xmm5, edi                                  ; its colour over what is there: that one counts as far as it
  pmovzxbd xmm5, xmm5                             ;   shows through and is opaque
  cvtdq2ps xmm5, xmm5
  mov r8, [image_ptr]
  mov r9, [canvas_ptr]
  mov r10d, ebx
.row:
  xor ecx, ecx
.pixel:
  movzx eax, byte [r8 + rcx]
  test eax, eax
  jnz .some
  cmp qword [r8 + rcx], 0                         ; (most of a row, often)
  jne .on
  add ecx, 8
  jmp .more
.some:
  cmp eax, 255
  je .all
  cvtsi2ss xmm0, eax                              ; how much of the new one there is,
  movss xmm1, [full255]
  subss xmm1, xmm0
  pmovzxbd xmm2, [r9 + rcx * 4]
  cvtdq2ps xmm2, xmm2
  pshufd xmm3, xmm2, 0xff
  mulss xmm1, xmm3
  divss xmm1, [full255]                           ;   how much of the old one,
  movaps xmm4, xmm0
  addss xmm4, xmm1                                ;   and both
  shufps xmm0, xmm0, 0
  shufps xmm1, xmm1, 0
  mulps xmm0, xmm5
  mulps xmm2, xmm1
  addps xmm0, xmm2
  movaps xmm1, xmm4
  shufps xmm1, xmm1, 0
  divps xmm0, xmm1
  insertps xmm0, xmm4, 0x30
  cvtps2dq xmm0, xmm0
  packusdw xmm0, xmm0
  packuswb xmm0, xmm0
  movd [r9 + rcx * 4], xmm0
  jmp .on
.all:
  mov [r9 + rcx * 4], edi
.on:
  inc ecx
.more:
  cmp ecx, ebx
  jb .pixel
  add r8, BIGGEST
  lea r9, [r9 + rbx * 4]
  dec r10d
  jnz .row
.next:
  movzx eax, word [rsi + part_t.bytes]
  lea rsi, [rsi + rax + part_t_size]
  jmp .part
.out:
FNEND

; path_mask(rcx = a path, edx = the field it is drawn on, units, r8d = the shape's size, pixels, r9d = its lines' width,
; units) -> rax = its mask_t, 0: too large
FN path_mask, 32 + 16, rbx, rsi, rdi
  mov rsi, rcx
  mov edi, r8d
  mov [rsp + 32], edx
  mov [rsp + 36], r9d
  xor eax, eax
  lea r10d, [r8 - 1]
  cmp r10d, BIGGEST
  jae .out
  mov edx, r9d
  shl rdx, 32
  or rdx, r8
  call mask_find                                  ; (one path isn't drawn on two fields)
  mov rbx, rax
  jnz .have
  mov rcx, rsi
  mov edx, [rsp + 32]
  mov r8d, edi
  mov r9d, [rsp + 36]
  call path_image
  mov rcx, [image_ptr]
  mov edx, edi
  mov r8d, edi
  mov r9d, BIGGEST
  call at_put
  mov [rbx + mask_t.at], eax
  mov [rbx + mask_t.w], di
  mov [rbx + mask_t.h], di
.have:
  mov rax, rbx
.out:
FNEND

; path_image(rcx = a path, edx = its field, units, r8d = the shape's size, pixels, r9d = its lines'
; width, units) -> image: BIGGEST bytes a row
FN path_image, 32, rdi, r12
  mov edi, r8d
  mov r12d, r9d
  cvtsi2ss xmm0, r8d
  cvtsi2ss xmm1, edx
  divss xmm0, xmm1
  movss [scale], xmm0
  call path_lines                                 ; al: filled, ah: with lines
  cvtsi2ss xmm0, r12d
  mulss xmm0, [scale]
  mulss xmm0, [half]
  test ah, ah
  jnz .fill
  xorps xmm0, xmm0
.fill:
  movzx ecx, al
  mov edx, edi
  call path_pixels
FNEND

; ── a path as lines ───────────────────────────────────────────────────────────────────────────
; path_lines(rcx = path, PATH's bytes) -> segs, segs_n; al = 1: filled, ah = 1: its lines are drawn
FN path_lines, 32 + 48, rbx, rsi, rdi, r12, r13
  mov rsi, rcx
  mov r12d, 0x100                                 ; what comes back
  and dword [segs_n], 0
  mov ebx, 1                                      ; how often what is being read is still to be drawn,
  and dword [base], 0                             ;   and how far down now
  and qword [pen], 0
.next:
  movzx edi, byte [rsi]                           ; an operation,
  inc rsi
.same:                                            ;   its numbers from rsi on
  lea eax, [rdi - PO_END]
  JUMP rax, rcx, .ops
.ops:
  JUMPS .drawn, .move, .line, .curve, .close, .rect, .circle, .drawn, .arc, .arc, .arc, .arc, .fill, .both
.more:                                            ; a number: the same once more
  cmp byte [rsi], PO_END
  jae .next
  jmp .same
.both:
  mov r12b, 1
  jmp .next
.fill:
  mov r12d, 1
  jmp .next
.drawn:                                           ; that part again, further down?
  dec ebx
  jz .behind
  movss xmm0, [base]
  addss xmm0, [lower]
  movss [base], xmm0
  mov rsi, [again]
  jmp .top
.behind:                                          ; no: what comes behind it
  cmp edi, PO_END
  je .done
  call number
  mov ebx, eax
  call number
  cvtsi2ss xmm0, eax
  divss xmm0, [ten]
  movss [lower], xmm0
  mov [again], rsi
  xorps xmm0, xmm0
  movss [base], xmm0
.top:
  and dword [pen], 0
  movss [pen + 4], xmm0
  jmp .next
.move:
  call pair
  movq [pen], xmm0
  movq [start], xmm0
  inc edi                                         ; more numbers are lines
  jmp .more
.line:
  call pair
  call line_to
  jmp .more
.close:
  movq xmm0, [start]
  call line_to
  jmp .next
.curve:                                           ; twelve lines
  call pair
  movq [rsp + 40], xmm0
  call pair
  movq [rsp + 48], xmm0
  call pair
  movq [rsp + 56], xmm0
  movq xmm0, [pen]
  movq [rsp + 32], xmm0
  mov r13d, 1
.bit:
  lea rax, [steps]
  movss xmm5, [rax + r13 * 4]                     ; t
  shufps xmm5, xmm5, 0
  movaps xmm4, [ones]
  subps xmm4, xmm5                                ; 1 - t
  movq xmm0, [rsp + 32]
  movq xmm1, [rsp + 40]
  movq xmm2, [rsp + 48]
  movq xmm3, [rsp + 56]
%macro MIX 2                                      ; between the points %1 and %2
  mulps %1, xmm4
  movaps [rsp + 64], %2
  mulps %2, xmm5
  addps %1, %2
  movaps %2, [rsp + 64]
%endmacro
  MIX xmm0, xmm1
  MIX xmm1, xmm2
  MIX xmm2, xmm3
  MIX xmm0, xmm1
  MIX xmm1, xmm2
  MIX xmm0, xmm1
  call line_to
  inc r13d
  cmp r13d, 12
  jbe .bit
  jmp .more
.arc:
  call number
  cvtsi2ss xmm0, eax
  movss [radius], xmm0
  call pair
  mov eax, edi
  shr eax, 1
  and eax, 1
  mov edx, edi
  and edx, 1
  call arc_to
  jmp .more
.circle:
  call pair
  movq [rsp + 40], xmm0
  call number
  cvtsi2ss xmm0, eax
  movss [radius], xmm0
  movss xmm1, xmm0
  movq xmm0, [rsp + 40]
  subss xmm0, xmm1
  movq [pen], xmm0
  movq [start], xmm0
  addss xmm0, xmm1
  addss xmm0, xmm1
  xor eax, eax
  mov edx, 1
  call arc_to
  movq xmm0, [start]
  xor eax, eax
  mov edx, 1
  call arc_to
  jmp .next
.rect:
  call pair
  movq [rsp + 40], xmm0
  call pair0
  movq [rsp + 48], xmm0
  call number
  cvtsi2ss xmm0, eax
  movss [radius], xmm0
  xor edi, edi
.point:
  lea rax, [rect]
  movd xmm2, [rax + rdi * 4]                      ; a, b, c, d
  punpcklbw xmm2, xmm2
  punpcklwd xmm2, xmm2
  psrad xmm2, 24
  cvtdq2ps xmm2, xmm2
  movhlps xmm3, xmm2
  movq xmm1, [rsp + 48]
  mulps xmm2, xmm1                                ; a * w, b * h
  movss xmm1, [radius]
  shufps xmm1, xmm1, 0
  mulps xmm3, xmm1                                ; c * r, d * r
  movq xmm0, [rsp + 40]
  addps xmm0, xmm2
  addps xmm0, xmm3
  test edi, edi
  jnz .to
  movq [pen], xmm0
  jmp .step
.to:
  test edi, 1
  jz .round
  call line_to
  jmp .step
.round:
  xor eax, eax
  mov edx, 1
  call arc_to
.step:
  inc edi
  cmp edi, 9
  jb .point
  jmp .next
.done:
  mov eax, r12d
FNEND

; number: the path's next number (from rsi on) -> eax
number:
  movzx eax, byte [rsi]
  inc rsi
  sub eax, 0xc0
  jb .one
  shl eax, 8
  mov al, [rsi]
  inc rsi
  sub eax, PO_TWO_0
  ret
.one:
  add eax, 96
  ret

; pair: the next two, a point from where the pen is -> xmm0; pair0: as they are.  Both use rax, xmm1
pair:
  call pair0
  movq xmm1, [pen]
  addps xmm0, xmm1
  ret
pair0:
  call number
  movd xmm0, eax
  call number
  pinsrd xmm0, eax, 1
  cvtdq2ps xmm0, xmm0
  ret

; line_to(xmm0 = a point, units): a line from the pen to there, and the pen with it (uses rax, r10, xmm0-3)
line_to:
  movq xmm1, [pen]
  movq [pen], xmm0
  mov eax, [segs_n]
  cmp eax, SEGS
  jae .no
  inc dword [segs_n]
  shl eax, 5
  mov r10, [segs_ptr]
  add r10, rax
  movss xmm2, [scale]
  shufps xmm2, xmm2, 0
  mulps xmm0, xmm2
  mulps xmm1, xmm2
  movlps [r10 + seg_t.x0], xmm1
  extractps [r10 + seg_t.y1], xmm0, 1             ; (the next line's y0 to the last bit: a row of pixels
  subps xmm0, xmm1                                ; right on it crosses one of the two)
  movlps [r10 + seg_t.dx], xmm0
  movss xmm2, [r10 + seg_t.dy]
  xorps xmm3, xmm3
  ucomiss xmm2, xmm3
  je .flat
  movss xmm3, xmm0
  divss xmm3, xmm2
.flat:
  movss [r10 + seg_t.slope], xmm3
  mulss xmm2, xmm2
  mulss xmm0, xmm0
  addss xmm2, xmm0
  xorps xmm3, xmm3
  comiss xmm2, [near0]
  jbe .dot
  movss xmm3, [ones]
  divss xmm3, xmm2
.dot:
  movss [r10 + seg_t.inv], xmm3
.no:
  ret

; arc_to(xmm0 = a point, eax = 1: the longer way, edx = 1: clockwise): an arc of the circle of [radius] through the
; pen and there
FN arc_to, 32 + 32, rbx, rsi, rdi
  movlps [rsp + 32], xmm0
  mov ebx, edx
  ; its middle, on the line that halves the way at a right angle
  movq xmm1, [pen]
  movaps xmm2, xmm1
  subps xmm2, xmm0
  addps xmm1, xmm0
  movss xmm5, [half]
  shufps xmm5, xmm5, 0
  mulps xmm2, xmm5                                ; half the way back,
  mulps xmm1, xmm5                                ;   and halfway
  movaps xmm3, xmm2
  mulps xmm3, xmm3
  movaps xmm4, xmm3
  shufps xmm4, xmm4, 1
  addss xmm3, xmm4                                ; its length squared
  movss xmm4, [radius]
  mulss xmm4, xmm4
  subss xmm4, xmm3
  xorps xmm0, xmm0
  maxss xmm4, xmm0
  divss xmm4, xmm3
  sqrtss xmm4, xmm4
  cmp eax, edx
  jne .side
  xorps xmm4, [sign4]
.side:
  shufps xmm4, xmm4, 0
  shufps xmm2, xmm2, 0xe1                         ; y, x
  mulps xmm2, xmm4
  mov eax, 0x80000000
  movd xmm3, eax
  pslldq xmm3, 4
  xorps xmm2, xmm3                                ; k * y, -k * x
  addps xmm1, xmm2
  movlps [centre], xmm1
  ; the angles of both ends
  fld dword [pen + 4]
  fsub dword [centre + 4]
  fld dword [pen]
  fsub dword [centre]
  fpatan
  fstp dword [angle]
  fld dword [rsp + 36]
  fsub dword [centre + 4]
  fld dword [rsp + 32]
  fsub dword [centre]
  fpatan
  fsub dword [angle]
  fst dword [turn]
  fldz
  fcomip st1                                      ; 0 against the turn
  mov edx, 0
  setb dl                                         ; it goes clockwise
  cmp edx, ebx
  je .way
  fldpi
  fadd st0, st0
  test ebx, ebx
  jnz .add
  fchs
.add:
  faddp st1, st0
  fst dword [turn]
.way:
  fstp st0
  movss xmm0, [turn]
  andps xmm0, [positive]
  mulss xmm0, [eight]
  cvttss2si esi, xmm0
  inc esi                                         ; how many lines
  cvtsi2ss xmm1, esi
  movss xmm0, [turn]
  divss xmm0, xmm1
  movss [turn], xmm0
  mov edi, 1
.step:
  cmp edi, esi
  jae .last
  mov [here], edi
  fild dword [here]
  fmul dword [turn]
  fadd dword [angle]
  fsincos                                         ; cosine on top
  fmul dword [radius]
  fadd dword [centre]
  fstp dword [here]
  fmul dword [radius]
  fadd dword [centre + 4]
  fstp dword [here + 4]
  movq xmm0, [here]
  call line_to
  inc edi
  jmp .step
.last:
  movq xmm0, [rsp + 32]
  call line_to
FNEND
; ── lines as pixels ───────────────────────────────────────────────────────────────────────────
; path_pixels(ecx = 1: filled, edx = the picture's size, xmm0 = half its lines' width, pixels) -> image
%define PX4  xmm15                                ; four pixels' middles, across
%define PY   xmm14                                ;   and down
%define ONE  xmm13
%define EDGE xmm12                                ; what is nearer than this is touched: half the width and half a pixel
%define NEAR xmm6                                 ; the distance to the nearest line, squared
%define IN_  xmm7                                 ; is the pixel inside
FN path_pixels, 32 + 96, rbx, rsi, rdi
  movaps [rsp + 32], xmm6
  movaps [rsp + 48], xmm7
  movaps [rsp + 64], xmm12
  movaps [rsp + 80], xmm13
  movaps [rsp + 96], xmm14
  movaps [rsp + 112], xmm15
  movaps ONE, [ones]
  addss xmm0, [half]
  shufps xmm0, xmm0, 0
  movaps EDGE, xmm0
  lea rbx, [nearby]
  xor r8d, r8d                                    ; the row
.row:
  cvtsi2ss PY, r8d
  addss PY, [half]
  imul eax, r8d, BIGGEST
  mov rdi, [image_ptr]
  add rdi, rax
  xorps xmm0, xmm0                                ; nothing is there yet
  lea eax, [rdx + 15]
  and eax, -16
.clear:
  sub eax, 16
  movaps [rdi + rax], xmm0
  jnz .clear
  ; which lines come near this row?  And from where to where across do they reach (xmm4, xmm5)?
  movss xmm4, [much]
  xorps xmm5, xmm5
  subss xmm5, xmm4
  mov rsi, [segs_ptr]
  mov r10d, [segs_n]
  xor r11d, r11d                                  ; so many do
  test r10d, r10d
  jz .below
.look:
  movss xmm0, [rsi + seg_t.y0]
  movss xmm1, [rsi + seg_t.y1]
  movaps xmm2, xmm0
  minss xmm2, xmm1
  maxss xmm0, xmm1
  subss xmm2, EDGE
  addss xmm0, EDGE
  comiss xmm2, PY
  ja .far
  comiss xmm0, PY
  jb .far
  mov [rbx + r11 * 8], rsi
  inc r11d
  movss xmm0, [rsi + seg_t.x0]
  movss xmm1, [rsi + seg_t.dx]
  addss xmm1, xmm0
  minss xmm4, xmm0
  minss xmm4, xmm1
  maxss xmm5, xmm0
  maxss xmm5, xmm1
.far:
  add rsi, seg_t_size
  dec r10d
  jnz .look
  test r11d, r11d
  jz .below
  subss xmm4, EDGE
  addss xmm5, EDGE
  xorps xmm0, xmm0
  maxss xmm4, xmm0
  cvttss2si r9d, xmm4                             ; the column,
  and r9d, -4
  cvttss2si r10d, xmm5                            ;   and where to stop
  inc r10d
  cmp r10d, edx
  cmovg r10d, edx
  add rdi, r9
  shufps PY, PY, 0
  jmp .on
.four:
  cvtsi2ss PX4, r9d
  shufps PX4, PX4, 0
  addps PX4, [four]
  mov eax, 0x7e000000                             ; (far away)
  movd NEAR, eax
  shufps NEAR, NEAR, 0
  xorps IN_, IN_
  xor eax, eax
.seg:
  mov rsi, [rbx + rax * 8]
%macro ALL4 2                                     ; ALL4 xmm, a line's number: in all four places
  movss %1, [rsi + seg_t.%2]
  shufps %1, %1, 0
%endmacro
  ALL4 xmm0, x0
  movaps xmm1, PX4
  subps xmm1, xmm0                                ; from the line's beginning: across,
  ALL4 xmm0, y0
  movaps xmm2, PY
  subps xmm2, xmm0                                ;   down
  ; does it cross this row, right of the pixel?  An odd number of lines that do: the pixel is inside
  ALL4 xmm4, y1
  cmpleps xmm0, PY
  cmpleps xmm4, PY
  xorps xmm0, xmm4
  ALL4 xmm3, slope
  mulps xmm3, xmm2
  movaps xmm4, xmm1
  cmpltps xmm4, xmm3
  andps xmm0, xmm4
  xorps IN_, xmm0
  ; the nearest place on it: so far along, 0 to 1
  ALL4 xmm3, dx
  ALL4 xmm4, dy
  movaps xmm0, xmm1
  mulps xmm0, xmm3
  movaps xmm5, xmm2
  mulps xmm5, xmm4
  addps xmm0, xmm5
  ALL4 xmm5, inv
  mulps xmm0, xmm5
  minps xmm0, ONE
  xorps xmm5, xmm5
  maxps xmm0, xmm5
  mulps xmm3, xmm0
  mulps xmm4, xmm0
  subps xmm1, xmm3
  subps xmm2, xmm4
  mulps xmm1, xmm1
  mulps xmm2, xmm2
  addps xmm1, xmm2
  minps NEAR, xmm1
  inc eax
  cmp eax, r11d
  jb .seg
  sqrtps NEAR, NEAR
  test ecx, ecx
  jz .outline
  andps IN_, [sign4]
  xorps NEAR, IN_                                 ; (inside: below 0)
.outline:
  movaps xmm0, EDGE
  subps xmm0, NEAR
  minps xmm0, ONE
  xorps xmm1, xmm1
  maxps xmm0, xmm1
  mulps xmm0, [full255]
  cvtps2dq xmm0, xmm0
  packssdw xmm0, xmm0
  packuswb xmm0, xmm0
  movd [rdi], xmm0
  add rdi, 4
  add r9d, 4
.on:
  cmp r9d, r10d
  jl .four
.below:
  inc r8d
  cmp r8d, edx
  jb .row
  movaps xmm6, [rsp + 32]
  movaps xmm7, [rsp + 48]
  movaps xmm12, [rsp + 64]
  movaps xmm13, [rsp + 80]
  movaps xmm14, [rsp + 96]
  movaps xmm15, [rsp + 112]
FNEND
