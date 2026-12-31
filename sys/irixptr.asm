;
; irixptr.asm - IRIX's pointer: the mouse's idevPtrInfo in guest RAM, found by what it holds, read
; and written so the guest's pointer can be put where the host's cursor is (sys/mouse.asm host mode)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  IRIX's input layer ("idev", SGI's sys/idev.h, part of the driver kit: third-party input modules
;  are built against it) keeps each pointing device's pointer in an idevPtrInfo, inside the
;  idevInfo the device's STREAMS module allocates when the X server opens it:
;      typedef struct idev_dev_ptr_info {      // offset
;          short xAxis, yAxis;                 // +0, +2: the valuators that move the pointer
;          short minX, maxX;                   // +4, +6: the bounds (the screen; a grab's window)
;          short minY, maxY;                   // +8, +A
;          short x, y;                         // +C, +E: the pointer, screen pixels, y down
;          idevTransform yTransform;           // +10 (16 bytes): acceleration
;          idevTransform xTransform;           // +20
;      } idevPtrInfo;                          // 0x30 bytes
;      typedef struct idev_transform {
;          unsigned char possible, which;      // +0, +1: IDEV_ACCEL 1, IDEV_SCALE 2, IDEV_CURVE 4
;          unsigned short flags;               // +2: IDEV_INVERT 1
;          short numerator, denominator;       // +4, +6
;          unsigned short m1, cM, inflection, threshold;   // +8 .. +E
;      } idevTransform;
;  CONFIRMED the same, byte for byte, in IRIX 5.3's, 6.2's, 6.5.5's and 6.5.30's sys/idev.h.  It
;  holds only shorts and chars, so it is the same in a 32-bit kernel and a 64-bit one (the
;  idevInfo around it isn't: its pointers move it, +56 or +112), and it is 4-aligned in either.
;
;  What the kernel does with it, per mouse block: the counts through each axis's transform (5.3's
;  idevTransformCoord / adjustDelta, CONFIRMED in the code: d up to threshold, past it
;  threshold + (d - threshold) * numerator / denominator, in 1/256ths and rounded; IRIX 6.2's is
;  the same arithmetic, CONFIRMED in the 6.2 CD's /unix at 0x80040E80, build/ip17/ida62/unix62.dis,
;  that routine being adjustDelta INFERRED from idev.c's local names in the file, adjustDelta then
;  idevTransformCoord, and the routine after the next, idevGenPtrEvent), added to x, y, clamped to
;  the bounds;
;  a pointer event with the new x, y (absolute, sys/shmiq.h) to the X server, and the kernel's
;  cursor moved there.  The X server sets the bounds (idevSetPtrBounds: the screen, or a grab's
;  confine-to window), the transforms (idevSetPtrCtrl: XChangePointerControl, X's default 2/1
;  past 4) and the pointer itself when it warps (idevSetPtr).  All of them are named in IRIX 6.2's
;  /unix symbol table (idevGenPtrEvent 0x8004108C, idevSetPtr 0x800424FC ...), but the table is in
;  the file, not in memory, and this structure has no symbol: it is in the kernel's heap.
;
;  What the X server does with the events: it takes each axis that changed in a pointer event as
;  its pointer's new coordinate (CONFIRMED on the Crimson, 2026-11-29, a scripted boot with the
;  login screen up: with x, y written and one count sent on both axes, X's pointer went exactly
;  there - its cursor changed for the window under it, and a double click there logged the user
;  in; with one count on x only, X took the new x and kept its own y).  So writing x, y short of
;  a place and then sending a block that moves the kernel's pointer the rest of the way puts X's
;  pointer at any position in one block.  That block is one count on each axis (under any
;  threshold above 0 one count makes one pixel), unless the threshold is 0 and the acceleration
;  slows: then one count can make nothing at all, the pointer doesn't move and X sees no motion.
;  SGIQuake does that in full screen, XChangePointerControl(1, 4, 0): x 1/4 past 0, one count 0
;  pixels, two 1 (its view didn't turn under host mode, Ty 2026-11-30).  So irixptr_get gives each
;  axis's step: the fewest counts that make a pixel, and the pixels they make (ip_step).  The
;  kernel's valuators (sysValue, the raw counts) aren't the pointer: X ignores them for it (the
;  same test, with them written instead: X didn't move).
;
;  Finding it (irixptr_scan): by what it holds, not by any kernel's code or symbols, so it doesn't
;  depend on the /unix (patches, 32 or 64 bits, the Onyx's IRIX 6.5 alike).  Every 4-aligned place
;  in guest RAM where:
;    - xAxis and yAxis are under 16 and different;
;    - 0 <= minX <= x <= maxX < 4096, and the same for y (a grab's bounds are fine);
;    - each transform: possible 1-7, which only bits of possible, flags 0 or 1, numerator and
;      denominator 1 or more; both transforms with the same possible.
;  (X's own settings aren't required: a user can change them.)  On the Crimson's login screen that
;  matched one structure of 128 MiB: the mouse's, at pa 0x00C1E488, x 640, y 512 where the
;  kernel's cursor was, bounds 0..1279, 0..1023, both transforms 2/1 past 4.  A stale copy (an X
;  server that exited) could match too, so no candidate is used until a mouse block has moved it
;  as the transforms say (irixptr_check): the one that moves is the live one.  Before every read
;  and write the structure is checked again; one that stops passing is forgotten (and found again
;  when needed).
;
;  That block (irixptr_again works it out) is a step on each axis: the fewest counts that move the
;  pointer at all (ip_step), the most any candidate needs, so whichever is live moves.  One count
;  would do under X's own settings, but under SGIQuake's 1/4 past 0 one count moves nothing: no
;  candidate moved, and a capture made while Quake ran full screen never found the pointer (two
;  counts there, one pixel).  The direction on each axis: towards the middle of the first
;  candidate's bounds, so a pointer at an edge isn't held there.
;
;  The scan reads all of guest RAM: 3.2 ms for the Crimson's 128 MiB (measured 2026-11-30 on
;  build/ip17/sgi/ramdump17.bin, large pages, the same cold or warm: memory-bound, about 42 GB/s), the
;  emulator's thread busy and the guest stopped for all of it.  Once, at a capture, that's
;  nothing.  sys/mouse.asm's search while a capture is on raw motion for want of the pointer (from
;  the boot until X opens the mouse, a search every second or so) would make it a stall every
;  second, so that one takes a slice a poll instead (irixptr_part: IP_SLICE, 1 MiB, about 25 us),
;  then irixptr_again looks at the candidates once more just before the block that tells them
;  apart, as a whole scan does at its end: they were found while the guest ran.
;
;  Guest RAM is host-native words: the word at pa at g_ram + pa, a halfword at pa at pa ^ 2.  So
;  the word at +4 is minX << 16 | maxX, at +8 minY << 16 | maxY, at +C x << 16 | y; a transform's
;  words: possible << 24 | which << 16 | flags, numerator << 16 | denominator, m1 << 16 | cM,
;  inflection << 16 | threshold.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)
default rel
bits 64

global irixptr_scan, irixptr_part, irixptr_again
global irixptr_check, irixptr_get, irixptr_set, irixptr_forget
global irixptr_counts, irixptr_ratio
extern g_ram, g_ram_size
extern log_str, log_hex64, log_dec, log_nl

IP_NC       equ 8                                 ; candidates kept from a scan
IP_SLICE    equ 1 << 20                           ; irixptr_part's slice of RAM (a multiple of 16)

section .rdata
align 16
pf_mask:    times 4 dd 0xF8F8FFFE                 ; a transform's first word: which, flags too big
pf_poss:    times 4 dd 0x07000000                 ; possible

section .bss
alignb 8
ip_pa:      resq 1                                ; the pointer's pa (0: none known; 64 bits: the
                                                  ; Onyx's RAM goes past 4 GiB)
ip_cand:    resq IP_NC                            ; the last scan's candidates' pa's
ip_n:       resd 1                                ;   how many
ip_before:  resd IP_NC                            ;   and x << 16 | y when the scan saw them

section .text

; ip_valid(rsi = guest RAM, rdx = pa) -> eax = 1 if an idevPtrInfo could be at pa (the header's
; rules).  Clobbers rcx, r8, r9, r10, r11.
ip_valid:
  xor eax, eax
  mov ecx, [rsi + rdx]                            ; xAxis << 16 | yAxis
  mov r8d, ecx
  shr r8d, 16
  movzx ecx, cx
  cmp r8d, 16
  jae .out
  cmp ecx, 16
  jae .out
  cmp r8d, ecx
  je .out
  mov ecx, [rsi + rdx + 4]                        ; minX << 16 | maxX
  mov r10d, [rsi + rdx + 12]                      ; x << 16 | y
  mov r8d, ecx
  shr r8d, 16                                     ; minX (as unsigned: a negative one fails)
  movzx ecx, cx                                   ; maxX
  mov r9d, r10d
  shr r9d, 16                                     ; x
  cmp ecx, 4096
  jae .out
  cmp r9d, r8d
  jb .out
  cmp r9d, ecx
  ja .out
  mov ecx, [rsi + rdx + 8]                        ; minY << 16 | maxY
  mov r8d, ecx
  shr r8d, 16
  movzx ecx, cx
  movzx r9d, r10w                                 ; y
  cmp ecx, 4096
  jae .out
  cmp r9d, r8d
  jb .out
  cmp r9d, ecx
  ja .out
  lea r11, [rdx + 16]                             ; the transforms
  call ip_tvalid
  test eax, eax
  jz .out
  mov r10d, [rsi + rdx + 16]
  lea r11, [rdx + 32]
  call ip_tvalid
  test eax, eax
  jz .out
  xor eax, eax
  mov ecx, [rsi + rdx + 32]
  xor ecx, r10d                                   ; the same possible
  shr ecx, 24
  jnz .out
  mov eax, 1
.out:
  ret

; ip_tvalid(rsi = guest RAM, r11 = a transform's pa) -> eax = 1 if it could be one.  Clobbers rcx,
; r8, r9.
ip_tvalid:
  xor eax, eax
  mov ecx, [rsi + r11]                            ; possible << 24 | which << 16 | flags
  mov r8d, ecx
  shr r8d, 24                                     ; possible: 1-7
  jz .out
  cmp r8d, 7
  ja .out
  mov r9d, ecx
  shr r9d, 16
  movzx r9d, r9b                                  ; which: only bits of possible
  not r8d
  test r9d, r8d
  jnz .out
  test ecx, 0xfffe                                ; flags: IDEV_INVERT at most
  jnz .out
  mov ecx, [rsi + r11 + 4]                        ; numerator << 16 | denominator, both >= 1
  test cx, cx
  jle .out
  shr ecx, 16
  test cx, cx
  jle .out
  mov eax, 1
.out:
  ret

; ip_range(rsi = guest RAM, rbx = the first place, 16-aligned; rdi = the end): the candidates among
; the places from rbx up to rdi (the header's rules) added to ip_cand, up to IP_NC (then the rest
; isn't looked at).  Clobbers rax, rbx, rcx, rdx, r8-r13, xmm0-4.  A vector test of each place's
; first transform word, four places at a time, then the rest of the rules for the few that pass.
ip_range:
  movaps xmm3, [pf_mask]                          ; (xmm0-5: volatile)
  movaps xmm4, [pf_poss]
  pxor xmm2, xmm2
  cmp rbx, rdi
  jae .out
.vec:
  movups xmm0, [rsi + rbx + 16]                   ; yTransform's first word for 4 places
  movaps xmm1, xmm0
  pand xmm0, xmm3
  pcmpeqd xmm0, xmm2                              ; which, flags small
  pand xmm1, xmm4
  pcmpeqd xmm1, xmm2                              ; possible 0
  pandn xmm1, xmm0
  movmskps r12d, xmm1
  test r12d, r12d
  jnz .some
.vnext:
  add rbx, 16
  cmp rbx, rdi
  jb .vec
.out:
  ret
.some:                                            ; r12d: the places of the 4 worth a look
  xor r13d, r13d
.lane:
  bt r12d, r13d
  jnc .lnext
  lea rdx, [rbx + r13*4]
  call ip_valid
  test eax, eax
  jz .lnext
  mov eax, [ip_n]
  cmp eax, IP_NC
  jae .out
  lea rcx, [rbx + r13*4]
  lea r8, [ip_cand]
  mov [r8 + rax*8], rcx
  inc dword [ip_n]
.lnext:
  inc r13d
  cmp r13d, 4
  jb .lane
  jmp .vnext

; u32 irixptr_scan(): (the emulator's thread) every candidate in guest RAM (the header), up to
; IP_NC, all at once (3.2 ms for 128 MiB: the header) -> as irixptr_again: eax = how many; ecx,
; edx = the counts a block should send to tell them apart.  The pointer known so far is forgotten.
irixptr_scan:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  and qword [ip_pa], 0
  and dword [ip_n], 0
  mov rsi, [g_ram]
  xor ebx, ebx                                    ; the place: pa of an idevPtrInfo
  mov rdi, [g_ram_size]
  sub rdi, 0x30 + 16                              ; the last place a whole one (and a vector) fits
  call ip_range
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  jmp irixptr_again

; u32 irixptr_part(rcx = where to go on: 0 to start) -> eax = the candidates so far, rcx = where the
; next slice starts (0: all of RAM looked at; irixptr_again then).  irixptr_scan a slice of IP_SLICE
; bytes at a time, so a search the guest runs between doesn't stop it for all of RAM at once (the
; header).  From 0 it starts afresh: the pointer known so far and the candidates forgotten.
irixptr_part:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rbx, rcx
  test rbx, rbx
  jnz .on
  and qword [ip_pa], 0
  and dword [ip_n], 0
.on:
  mov rsi, [g_ram]
  mov r14, [g_ram_size]
  sub r14, 0x30 + 16                              ; (irixptr_scan's end)
  lea rdi, [rbx + IP_SLICE]
  cmp rdi, r14
  jb .slice
  mov rdi, r14
.slice:
  cmp dword [ip_n], IP_NC                         ; (none can be added: no need to look)
  jae .next
  call ip_range
.next:
  xor ecx, ecx                                    ; this slice's end: the next one's start
  cmp rdi, r14
  jae .out
  mov rcx, rdi
.out:
  mov eax, [ip_n]
  BACK 40, rbx, rsi, rdi, r12, r13, r14

; u32 irixptr_again() -> eax = the candidates of the last scan that still pass (the others dropped),
; each one's position taken now (irixptr_check measures its move from there); ecx, edx = the
; counts a block should send to tell them apart: on each axis the step (ip_step) of the candidate
; that needs the most counts to move, towards the middle of the first's bounds (the header).  Just
; before that block: a candidate found a while ago (irixptr_part's, the guest running since) may
; have been freed, or moved.
irixptr_again:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov rsi, [g_ram]
  xor ebx, ebx                                    ; the candidate looked at
  xor edi, edi                                    ; the ones kept
  mov r12d, 1                                     ; the counts on x, the most a candidate needs
  mov r13d, 1                                     ; on y
.cand:
  cmp ebx, [ip_n]
  jae .kept
  lea rax, [ip_cand]
  mov r14, [rax + rbx*8]
  mov rdx, r14
  call ip_valid
  test eax, eax
  jz .next
  lea rax, [ip_cand]                              ; kept, where it is now
  mov [rax + rdi*8], r14
  mov ecx, [rsi + r14 + 12]                       ; x << 16 | y
  lea rax, [ip_before]
  mov [rax + rdi*4], ecx
  inc edi
  lea r11, [r14 + 32]                             ; x's step: n << 16 | pixels
  call ip_step
  shr eax, 16
  cmp eax, r12d
  jbe .ystep
  mov r12d, eax
.ystep:
  lea r11, [r14 + 16]                             ; y's
  call ip_step
  shr eax, 16
  cmp eax, r13d
  jbe .next
  mov r13d, eax
.next:
  inc ebx
  jmp .cand
.kept:
  mov [ip_n], edi
  test edi, edi
  jz .out
  mov r8, [ip_cand]                               ; the direction: + unless the first is past the
  mov r9d, [rsi + r8 + 4]                         ; middle of its bounds; minX << 16 | maxX
  mov r10d, r9d
  shr r10d, 16
  movzx r9d, r9w
  add r9d, r10d
  shr r9d, 1                                      ; the middle
  movzx r10d, word [rsi + r8 + 12 + 2]            ; x (the high half of the word at +C)
  cmp r10d, r9d
  jbe .yc
  neg r12d
.yc:
  mov r9d, [rsi + r8 + 8]
  mov r10d, r9d
  shr r10d, 16
  movzx r9d, r9w
  add r9d, r10d
  shr r9d, 1
  movzx r10d, word [rsi + r8 + 12]                ; y
  cmp r10d, r9d
  jbe .out
  neg r13d
.out:
  mov eax, edi
  mov ecx, r12d
  mov edx, r13d
  BACK 40, rbx, rsi, rdi, r12, r13, r14

; ip_motion(rsi = guest RAM, r11 = a transform's pa, eax = counts) -> eax = the pixels they make
; (the header's rule; IDEV_INVERT turns it round).  Clobbers rcx, rdx, r8, r9.
ip_motion:
  mov r8d, eax                                    ; (the sign)
  test eax, eax
  jns .pos
  neg eax
.pos:
  mov ecx, [rsi + r11]
  test ecx, 0x00010000                            ; which: IDEV_ACCEL
  jz .sign
  movzx r9d, word [rsi + r11 + 12]                ; threshold (the low half of the word at +C)
  cmp eax, r9d
  jbe .sign
  sub eax, r9d                                    ; T + (((d - T) << 8) * num / den + 0x80) >> 8,
  shl eax, 8                                      ; as adjustDelta
  movsx ecx, word [rsi + r11 + 4 + 2]             ; numerator (the high half of the word at +4)
  imul eax, ecx
  movsx ecx, word [rsi + r11 + 4]                 ; denominator
  cdq
  idiv ecx
  shl r9d, 8
  add eax, r9d
  sub eax, -128
  sar eax, 8
.sign:
  test r8d, r8d
  jns .inv
  neg eax
.inv:
  test dword [rsi + r11], 1                       ; flags: IDEV_INVERT
  jz .out
  neg eax
.out:
  ret

; ip_step(rsi = guest RAM, r11 = a transform's pa) -> eax = n << 16 | (p & 0xffff): the fewest
; counts n, 1 to MS_COUNT_MAX (sys.inc), whose motion p (signed: IDEV_INVERT) isn't 0.  One unless a
; threshold of 0 and a slowing acceleration turn one count into nothing (SGIQuake's 1/4 past 0:
; n 2, p 1; the header).  None of them moves it: 1 << 16, one count of no pixels, as before.
; Clobbers rcx, rdx, r8, r9, r10.
ip_step:
  mov r10d, 1
.try:
  mov eax, r10d
  call ip_motion
  test eax, eax
  jnz .got
  inc r10d
  cmp r10d, MS_COUNT_MAX
  jbe .try
  mov eax, 1 << 16
  ret
.got:
  movzx eax, ax
  shl r10d, 16
  or eax, r10d
  ret

; irixptr_counts(ecx = the axis, 0 x or 1 y; edx = the pixels wanted, signed, y down) -> eax = the
; counts for a block on that axis (screen direction, |c| <= MS_COUNT_MAX): the most whose motion
; through the axis's transform (adjustDelta, ip_motion: monotonic in |c|) doesn't pass the pixels
; wanted; edx = the pixels they make.  0, 0 when none are wanted, none would move it, or IRIX's
; pointer isn't known.  sys/mouse.asm's relative mode keeps the rest for the next block, so the kernel
; makes exactly the motion taken, through whatever acceleration the X server has set (SGIQuake's
; 1/4 past 0: 4 counts a pixel).
irixptr_counts:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  xor eax, eax
  xor r12d, r12d                                  ; (the pixels made)
  mov rdi, [ip_pa]
  test rdi, rdi
  jz .out
  test edx, edx
  jz .out
  mov rsi, [g_ram]
  lea r13, [rdi + 32]                             ; x's transform
  test ecx, ecx
  jz .axis
  lea r13, [rdi + 16]                             ; y's
.axis:
  mov r14d, edx                                   ; the pixels wanted
  mov r11, r13                                    ; the counts' sign: a block's most counts' motion
  mov eax, MS_COUNT_MAX                           ; against the pixels' (IDEV_INVERT turns it round)
  call ip_motion
  mov ebx, 1
  xor eax, r14d
  jns .sign
  or ebx, -1
.sign:
  mov eax, r14d                                   ; |pixels|
  cdq
  xor eax, edx
  sub eax, edx
  mov r14d, eax
  xor edi, edi                                    ; the most counts with |motion| <= |pixels|:
  mov r12d, MS_COUNT_MAX                          ; between edi and r12d
.search:
  cmp edi, r12d
  jae .found
  lea eax, [rdi + r12 + 1]
  shr eax, 1
  mov [rsp + 32], eax                             ; (mid)
  imul eax, ebx
  mov r11, r13
  call ip_motion
  cdq
  xor eax, edx
  sub eax, edx
  mov ecx, [rsp + 32]
  cmp eax, r14d
  ja .over
  mov edi, ecx
  jmp .search
.over:
  lea r12d, [rcx - 1]
  jmp .search
.found:
  mov eax, edi
  imul eax, ebx
  mov [rsp + 32], eax
  mov r11, r13
  call ip_motion                                  ; their pixels
  mov r12d, eax
  xor eax, eax
  test r12d, r12d                                 ; (none: no block)
  jz .out
  mov eax, [rsp + 32]
.out:
  mov edx, r12d
  BACK 40, rbx, rsi, rdi, r12, r13, r14

; irixptr_ratio(ecx = the axis, 0 x or 1 y) -> eax = numerator, edx = denominator: the axis's
; acceleration when it is a plain ratio (IDEV_ACCEL with a threshold of 0: SGIQuake's 1/4), else 1,
; 1 (none, or one that starts past a threshold: below it a count is a pixel); 1, 1 while IRIX's
; pointer isn't known.  sys/mouse.asm's relative mode takes the mouse's counts as counts through
; it, as IRIX would take a mouse's.  Clobbers r8-r10.
irixptr_ratio:
  push rsi
  mov eax, 1
  mov edx, 1
  mov r8, [ip_pa]
  test r8, r8
  jz .out
  mov rsi, [g_ram]
  lea r9, [r8 + 32]                               ; x's transform
  test ecx, ecx
  jz .axis
  lea r9, [r8 + 16]                               ; y's
.axis:
  test dword [rsi + r9], 0x00010000               ; which: IDEV_ACCEL
  jz .out
  cmp word [rsi + r9 + 12], 0                     ; threshold (the low half of the word at +C)
  jne .out
  movsx r10d, word [rsi + r9 + 4 + 2]             ; numerator
  movsx r8d, word [rsi + r9 + 4]                  ; denominator
  test r10d, r10d
  jle .out
  test r8d, r8d
  jle .out
  mov eax, r10d
  mov edx, r8d
.out:
  pop rsi
  ret

; u32 irixptr_check(ecx = x counts, edx = y counts of the block taken since the scan) -> eax = 1
; when a candidate has moved by them as its transforms say (clamped to its bounds) and is now the
; pointer (logged), else 0.  Asked again each poll until it answers or the caller gives up.
irixptr_check:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov r12d, ecx
  mov r13d, edx
  mov rsi, [g_ram]
  xor ebx, ebx                                    ; the candidate
.cand:
  cmp ebx, [ip_n]
  jae .none
  lea rax, [ip_cand]
  mov rdi, [rax + rbx*8]
  mov rdx, rdi
  call ip_valid
  test eax, eax
  jz .next
  lea r11, [rdi + 32]                             ; x: before + the motion, clamped
  mov eax, r12d
  call ip_motion
  lea rcx, [ip_before]
  mov r14d, [rcx + rbx*4]
  mov ecx, r14d
  sar ecx, 16
  add eax, ecx
  movsx ecx, word [rsi + rdi + 4 + 2]             ; minX
  cmp eax, ecx
  jge .x0
  mov eax, ecx
.x0:
  movsx ecx, word [rsi + rdi + 4]                 ; maxX
  cmp eax, ecx
  jle .x1
  mov eax, ecx
.x1:
  movzx ecx, word [rsi + rdi + 12 + 2]            ; x now
  cmp eax, ecx
  jne .next
  mov ecx, r14d                                   ; (moved on x: [rsp + 32] = 1)
  shr ecx, 16
  xor ecx, eax
  setnz byte [rsp + 32]
  lea r11, [rdi + 16]                             ; y
  mov eax, r13d
  call ip_motion
  movsx ecx, r14w
  add eax, ecx
  movsx ecx, word [rsi + rdi + 8 + 2]             ; minY
  cmp eax, ecx
  jge .y0
  mov eax, ecx
.y0:
  movsx ecx, word [rsi + rdi + 8]                 ; maxY
  cmp eax, ecx
  jle .y1
  mov eax, ecx
.y1:
  movzx ecx, word [rsi + rdi + 12]                ; y now
  cmp eax, ecx
  jne .next
  movzx ecx, r14w                                 ; (it must have moved on one axis at least:
  cmp eax, ecx                                    ; one that stood still tells nothing - a stale
  jne .this                                       ; copy, a candidate at its bound)
  cmp byte [rsp + 32], 0
  je .next
.this:
  mov [ip_pa], rdi                                ; this one
  call ip_log
  mov eax, 1
  jmp .out
.next:
  inc ebx
  jmp .cand
.none:
  xor eax, eax
.out:
  BACK 40, rbx, rsi, rdi, r12, r13, r14

; ip_log(): "irixptr: IRIX's pointer (the mouse's idevPtrInfo) at pa P: bounds A..B, C..D;
; acceleration N/D past T (of K found, moved by a mouse block)"
ip_log:
  push rbx
  push rsi
  sub rsp, 40
  mov rsi, [g_ram]
  mov rbx, [ip_pa]
  movsx ecx, word [rsi + rbx + 4 + 2]
  movsx r8d, word [rsi + rbx + 4]
  movsx r9d, word [rsi + rbx + 8 + 2]
  movsx r10d, word [rsi + rbx + 8]
  movsx r11d, word [rsi + rbx + 32 + 4 + 2]
  ; xTransform: numerator / denominator past threshold
  LOG "irixptr: IRIX's pointer (the mouse's idevPtrInfo) at pa ", HEX64 rbx, ": bounds ", DEC ecx, \
      "..", DEC r8d, ", ", DEC r9d, "..", DEC r10d, "; acceleration ", DEC r11d, "/"
  movsx ecx, word [rsi + rbx + 32 + 4]
  movzx edx, word [rsi + rbx + 32 + 12]
  LOG DEC ecx, " past ", DEC edx, " (of ", DEC dword [ip_n], \
      " found, moved by a mouse block)", NL
  BACK 40, rbx, rsi

; u32 irixptr_get() -> eax = 1 with ecx = x, edx = y, r8d = minX | maxX << 16, r9d = minY | maxY
; << 16, r10d = x's step, r11d = y's (ip_step: the fewest counts that move the pointer << 16 | the
; pixels they make, signed, in the low half); eax = 0 if none is known, or the one known no longer
; passes (it is forgotten, logged).
irixptr_get:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  xor eax, eax
  mov rdi, [ip_pa]
  test rdi, rdi
  jz .out
  mov rsi, [g_ram]
  mov rdx, rdi
  call ip_valid
  test eax, eax
  jz .lost
  lea r11, [rdi + 16]                             ; y's step
  call ip_step
  mov ebx, eax
  lea r11, [rdi + 32]                             ; x's
  call ip_step
  mov r10d, eax
  mov r11d, ebx
  movzx r8d, word [rsi + rdi + 4 + 2]             ; minX | maxX << 16
  movzx ecx, word [rsi + rdi + 4]
  shl ecx, 16
  or r8d, ecx
  movzx r9d, word [rsi + rdi + 8 + 2]             ; minY | maxY << 16
  movzx ecx, word [rsi + rdi + 8]
  shl ecx, 16
  or r9d, ecx
  movzx ecx, word [rsi + rdi + 12 + 2]            ; x, y
  movzx edx, word [rsi + rdi + 12]
  mov eax, 1
  jmp .out
.lost:
  LOG "irixptr: IRIX's pointer at pa ", HEX64 rdi, " no longer looks like one: forgotten", NL
  and qword [ip_pa], 0
  xor eax, eax
.out:
  BACK 32, rbx, rsi, rdi

; void irixptr_set(ecx = x, edx = y): the pointer's x, y (one word; on one thread the guest isn't
; running while the emulator's thread is here; with -M another CPU's thread may be: not seen, not
; excluded, docs/input.md).  Only after irixptr_get said it is there.
irixptr_set:
  mov rax, [ip_pa]
  test rax, rax
  jz .out
  shl ecx, 16
  movzx edx, dx
  or ecx, edx
  mov rdx, [g_ram]
  mov [rdx + rax + 12], ecx
.out:
  ret

; void irixptr_forget(): no pointer known (found again when needed)
irixptr_forget:
  mov qword [ip_pa], 0
  ret
