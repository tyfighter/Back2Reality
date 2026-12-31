;
; capture.asm - the raster stage's state and the words after it, as a file: a capture
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  docs/re-renderer.md "Captures" has the design and why.  A capture is a window of a session that gfxview can
;  draw on its own, with no CPU, CP, GE or trace: the state of everything after the GEF at one moment,
;  then the words that followed.  gfxview writes them from a stream (-C FILE -K RECORD, the check:
;  its redraw must equal the straight run) and draws them (gfxview FILE.rcap).  The emulator writes
;  them on drive.py's request (-K PREFIX; "capture N", "capture stop", "state N": host/b2r.asm
;  capreq), a path that hasn't run live yet: its first runs are Ty's to approve (docs/re-renderer.md "Captures").
;
;  The file (.rcap), every section starting on a 4096-byte boundary, zeros between:
;    +0    "B2R-RCAP"
;    +8    u32 CAP_VERSION, u32 the header's bytes (CAP_HDR)
;    +16   u64 when raster.asm was assembled (g_raster_state +16)
;    +24   RS_LAYOUT bytes: raster.asm's layout (g_raster_state +24); a capture whose differ is refused
;    +72   u32 DISPLAY_WORDS, u32 the frame buffer's width (g_recfg's w x FB_BANDS: 7680 for 1280 x
;          1024), u32 its height; a capture of another size than the run's is refused
;    +84   u32 the RM type (g_recfg's rmt, 4 or 5: --rmtype, since 2026-12-12), which says how large
;          texture memory's banks are; a capture of another type than the run's is refused
;    +88   u64 each section's offset: +88 raster.asm's state, +96 its arrays (texture memory, the open
;          image's pixels, the DG2's SRAM: each a section, one after another), +104 the display
;          tables (vk_lut: gamma, colormap, DIDs, cursor, IMP), +112 the frame buffer (every plane,
;          vk_dump_fb's layout: livestate.py fb and fbcmp.py read it there), +120 the copy buffer (w x
;          h, the same pixels), +128 the words
;    +136  u64 where the capture was taken: gfxview, the stream's record; the emulator, how far its
;          -g trace had got (sys/mpg.asm mpg_trace_pos), -1 without one
;    +144  u64 the words' records, written at the end (0 while a capture is still open: then the
;          file's end says)
;    the words: getest -r's records (docs/re-renderer.md): 0x0D000000 | reg << 16 | bits 47:32, then
;          bits 31:0, a Triangle Bus word; 0x0F000000 | VC address, value, a VC write (a GE's 0x41 /
;          0x42 pair as one, as getest -r writes it).  So rastcmp and rerast read the tail as a .rast.
;
;  Where the words come from: every raster-side word goes through g_gef_word (gef.asm; gfxview's
;  own Triangle Bus records too), so a capture points it at cap_word, which writes the record and
;  goes on to what was there (raster_word): nothing to pay while no capture is on.  The VC writes
;  have two doors, the CPU's (gfx_vc) and the GE's (gfx_mpg_vc), and their callers call cap_vc /
;  cap_mpg_vc first while g_cap_on (gfx_vc's own display-list calls aren't a door: they are
;  replayed from the SRAM's words).  Records go into a buffer, written when it fills, on the caller's
;  thread (the emulator's: as -g's trace is).
;
;  The state is taken at a safe point: between words (gfxview between records; the emulator in
;  gfx_tick, where no GE is in a block).  The draws pending are drawn first (vk_fb_out), so the draw
;  list is empty and isn't saved.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "gfx.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern CloseHandle, SetFilePointerEx
extern os_valloc, os_vfree, os_create_shared, os_write  ; (sys/osutil.asm)
extern log_str, log_dec, log_nl, log_flush
extern g_raster_state, raster_state_fix
PIPE_EXTERN g_gef_word                            ; (gfx/gef.asm)
extern vk_fb_out, vk_fb_in
PIPE_EXTERN vk_lut                                ; (gfx/vk.asm)
PIPE_EXTERN g_recfg                               ; (gfx/vof.asm: the configuration, gfx.inc recfg)

global cap_start, cap_stop, cap_state, cap_load, cap_vc, cap_mpg_vc, g_cap_on

CAP_VERSION equ 4                                 ; 4 (2026-12-17): raster.asm's state one range and
                                                  ; three arrays, the display tables' colormap
                                                  ; last (layout.py); 3 (2026-12-14): the display
                                                  ; tables' gamma table the guest's (0x00BBGGRR
                                                  ; words, raster.asm gfx_vc); 2
                                                  ; (2026-12-06): the colour bands' A the alpha
                                                  ; planes, the window ID and the popup planes in the
                                                  ; plane words' band (gfx.inc)
CAP_HDR     equ 4096
CAP_BUF     equ 16 << 20                          ; the words' buffer: about a second of a busy session
RS_LAYOUT   equ 40                                ; g_raster_state's layout bytes (raster.asm)
RS_ARRAYS   equ 3                                 ; its arrays; where g_raster_state has
RS_PTRS     equ 4                                 ; their pointers' places,
RS_SIZE     equ 24                                ; the range's size,
RS_ASIZES   equ 28                                ; the arrays' sizes,
RS_VCLO     equ 60                                ; and vcpair_lo's place in the range
DISP_BYTES  equ DISPLAY_WORDS * 4

; header fields
H_VERSION   equ 8
H_STAMP     equ 16
H_LAYOUT    equ 24
H_DWORDS    equ 72
H_FBW       equ 76
H_FBH       equ 80
H_RMT       equ 84
H_STATE     equ 88
H_ARRAYS    equ 96
H_DISP      equ 104
H_FB        equ 112
H_CB        equ 120
H_WORDS     equ 128
H_WHERE     equ 136
H_NWORDS    equ 144

section .rdata
s_bad:      db "capture: not a capture file, or another version", 0
s_layout:   db "capture: refused: written by a raster.asm with another layout (a capture is for the build that made it)", 0
s_size:     db "capture: refused: its frame buffer is another size than this run's (--vof)", 0
s_rmt:      db "capture: refused: made with another RM type than this run's (--rmtype)", 0
s_short:    db "capture: the file is cut short", 0

PIPE_STATE capture
g_cap_on:   resd 1                                ; 1: a capture is open (its callers test this)
alignb 8
cap_h:      resq 1                                ; the open capture's file
cap_buf:    resq 1                                ; its records so far (os_valloc, CAP_BUF)
cap_len:    resq 1                                ; ... bytes
cap_next:   resq 1                                ; g_gef_word before the capture (raster_word)
cap_words:  resq 1                                ; the words recorded
cap_vcs:    resq 1                                ; the VC writes recorded
cap_io:     resq 1                                ; (cap_end's words and VCs)
cw_h:       resq 1                                ; cap_write_state: the file
cap_bad:    resd 1                                ; a write failed (logged once)
cap_lo:     resd 1                                ; the GE's VC pair: its low word (gfx_mpg_vc's vcpair_lo)
cap_hdr_ptr: array CAP_HDR                        ; the header
cap_zero_ptr: array 4096                          ; (padding)
PIPE_STATE_END

; cap_flush(): the buffer to the file.  Any registers may be live in the callers' callers (the GEs'
; code calls through g_gef_word), but cap_word and cap_rec save what they must; this aligns its own
; stack and clobbers the volatile ones.
cap_flush:
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 48])
  and rsp, -16
  sub rsp, 48 + 16
  mov [rsp + 48], rax
  mov r8, [cap_len]
  test r8, r8
  jz .out
  mov rcx, [cap_h]
  mov rdx, [cap_buf]
  call os_write
  test eax, eax
  jnz .ok
  call write_failed
.ok:
  mov qword [cap_len], 0
.out:
  mov rsp, [rsp + 48]
  ret

; write_failed(): log it, once a capture
write_failed:
  cmp dword [cap_bad], 0
  jne .ret
  mov dword [cap_bad], 1
  sub rsp, 40
  LOG "capture: a write failed (disk full?): the capture is incomplete", NL
  add rsp, 40
.ret:
  ret

; cap_rec(eax = the record's first word, r11d = its second): one record into the buffer, flushed
; first when full.  Keeps every register but rax, r10, r11 (and xmm0-5 when it flushes).
cap_rec:
  mov r10, [cap_len]
  cmp r10, CAP_BUF - 8
  jbe .room
  push rcx
  push rdx
  push r8
  push r9
  push rax
  push r11
  call cap_flush
  pop r11
  pop rax
  pop r9
  pop r8
  pop rdx
  pop rcx
  xor r10d, r10d
.room:
  add r10, [cap_buf]
  mov [r10], eax
  mov [r10 + 4], r11d
  add qword [cap_len], 8
  ret

; cap_word(reg ecx, the 48 bits rdx): g_gef_word while a capture is open.  The word as getest -r's
; record (word_r there: the same form, the same bits), then on to raster_word with the same arguments.
cap_word:
  mov rax, rdx
  shr rax, 32                                     ; bits 47:32
  mov r11d, ecx
  shl r11d, 16
  or eax, r11d
  or eax, 0x0d000000
  mov r11d, edx
  call cap_rec
  inc qword [cap_words]
  jmp [cap_next]

; cap_vc(VC address ecx, value edx): a CPU VC write, before gfx_vc takes it.  Keeps every register
; but rax, r10, r11.
cap_vc:
  movzx eax, cx
  or eax, 0x0f000000
  mov r11d, edx
  call cap_rec
  inc qword [cap_vcs]
  ret

; cap_mpg_vc(value ecx, high edx): a GE's MPG-side 0x41 / 0x42 store, before gfx_mpg_vc takes it: the
; low word is kept, the high word (the VC address) makes the pair one 0x0F record, as gfx_mpg_vc
; makes it one gfx_vc call.  Keeps every register but rax, r10, r11.
cap_mpg_vc:
  test edx, edx
  jnz .high
  mov [cap_lo], ecx
  ret
.high:
  movzx eax, cx
  or eax, 0x0f000000
  mov r11d, [cap_lo]
  call cap_rec
  inc qword [cap_vcs]
  ret

; put(rcx = data, rdx = bytes): to the file cw_h, then zeros to the next 4096-byte boundary.
; Clobbers the volatile registers.
put:
  push rbx
  push rsi
  sub rsp, 56
  mov rsi, rdx
  mov r8, rdx
  mov rdx, rcx
  mov rcx, [cw_h]
  call os_write
  test eax, eax
  jnz .pad
  call write_failed
.pad:
  mov r8, rsi
  neg r8
  and r8d, 4095
  jz .out
  mov rcx, [cw_h]
  mov rdx, [cap_zero_ptr]
  call os_write
  test eax, eax
  jnz .out
  call write_failed
.out:
  BACK 56, rbx, rsi

; ROUND4K reg: up to a multiple of 4096
%macro ROUND4K 1
  add %1, 4095
  and %1, -4096
%endmacro

; fb_sizes() -> eax = the frame buffer's bytes, every plane (vk_fb_out 0: FB_BANDS bands of w x h
; pixels of four u16; whole tiles, so a multiple of 4096), ecx = the copy buffer's (vk_fb_out 2: one
; band)
fb_sizes:
  mov ecx, [g_recfg + recfg.w]
  imul ecx, [g_recfg + recfg.h]
  shl ecx, 3
  imul eax, ecx, FB_BANDS
  ret
%if (TILE * TILE * 8 * FB_BANDS) % 4096
%error "capture.asm: the frame buffer's section isn't a multiple of 4096"
%endif

; cap_write_state(rcx = the file, rdx = where (the header's +136)): the header and the state, every
; section; the file is left at the words' offset.  The frame buffer first (vk_fb_out draws what is
; pending, so the state after it is the one that goes with those pixels).  Clobbers the volatile
; registers.
cap_write_state:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov [cw_h], rcx
  mov r13, rdx
  xor ecx, ecx
  call vk_fb_out                                  ; the frame buffer, in rb until the next read-back
  mov r12, rax
  mov rdi, [cap_hdr_ptr]                          ; the header
  xor eax, eax
  mov ecx, CAP_HDR / 8
  rep stosq
  mov rdi, [cap_hdr_ptr]
  mov rax, 'B2R-RCAP'
  mov [rdi], rax
  mov dword [rdi + H_VERSION], CAP_VERSION
  mov dword [rdi + H_VERSION + 4], CAP_HDR
  lea rsi, [g_raster_state + 16]                  ; the stamp and the layout
  lea rcx, [rdi + H_STAMP]
  mov edx, 8 + RS_LAYOUT
.cp:
  movzx eax, byte [rsi]
  mov [rcx], al
  inc rsi
  inc rcx
  dec edx
  jnz .cp
  mov dword [rdi + H_DWORDS], DISPLAY_WORDS
  imul eax, [g_recfg + recfg.w], FB_BANDS
  mov [rdi + H_FBW], eax
  mov eax, [g_recfg + recfg.h]
  mov [rdi + H_FBH], eax
  mov eax, [g_recfg + recfg.rmt]
  mov [rdi + H_RMT], eax
  mov eax, CAP_HDR                                ; the sections' offsets
  mov [rdi + H_STATE], rax
  mov ecx, [g_raster_state + RS_SIZE]
  ROUND4K rcx
  add rax, rcx
  mov [rdi + H_ARRAYS], rax
%assign RS_K 0
%rep RS_ARRAYS
  mov ecx, [g_raster_state + RS_ASIZES + RS_K * 4]
  ROUND4K rcx
  add rax, rcx
%assign RS_K RS_K + 1
%endrep
  mov [rdi + H_DISP], rax
  mov ecx, DISP_BYTES
  ROUND4K rcx
  add rax, rcx
  mov [rdi + H_FB], rax
  mov rdx, rax
  call fb_sizes
  add rdx, rax
  mov [rdi + H_CB], rdx
  ROUND4K rcx
  add rdx, rcx
  mov [rdi + H_WORDS], rdx
  mov [rdi + H_WHERE], r13
  mov rcx, [cap_hdr_ptr]
  mov edx, CAP_HDR
  call put
  mov ecx, [g_raster_state]                       ; raster.asm's state (its place in pipe_t)
  add rcx, rbp
  mov edx, [g_raster_state + RS_SIZE]
  call put
%assign RS_K 0
%rep RS_ARRAYS                                    ; ... its arrays
  mov ecx, [g_raster_state + RS_PTRS + RS_K * 4]
  mov rcx, [rbp + rcx]
  mov edx, [g_raster_state + RS_ASIZES + RS_K * 4]
  call put
%assign RS_K RS_K + 1
%endrep
  mov rcx, [vk_lut]                               ; the display tables
  mov edx, DISP_BYTES
  call put
  call fb_sizes                                   ; the frame buffer
  mov rcx, r12
  mov edx, eax
  call put
  mov ecx, 2                                      ; the copy buffer
  call vk_fb_out
  mov r12, rax
  call fb_sizes
  mov edx, ecx
  mov rcx, r12
  call put
  BACK 32, rbx, rsi, rdi, r12, r13

; open_new(rcx = path) -> rax = the handle, or -1 (logged)
open_new:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call os_create_shared                           ; (readable while it is written)
  cmp rax, -1
  jne .out
  LOG "capture: cannot create ", STR rbx, NL
  mov rax, -1
.out:
  BACK 32, rbx

; u32 cap_state(char *path rcx, u64 where rdx): the state alone, as a capture with no words (drive.py
; state N: any pixel of the frame buffer, every plane).  0 = ok.  It doesn't disturb a capture that is
; open.  Aligns its own stack.
cap_state:
  push rbx
  push rsi
  push r12
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 32])
  and rsp, -16
  sub rsp, 32 + 16
  mov [rsp + 32], rax
  mov rsi, rcx
  mov r12, rdx
  call open_new
  cmp rax, -1
  je .fail
  mov rbx, rax
  mov rcx, rax
  mov rdx, r12
  call cap_write_state
  mov rcx, rbx
  call CloseHandle
  LOG "capture: the state alone written: "
  mov rcx, rsi
  call log_path
  xor eax, eax
  jmp .out
.fail:
  mov eax, 1
.out:
  mov rsp, [rsp + 32]
  pop r12
  pop rsi
  pop rbx
  ret

; log_path(rcx = path): it, then a new line (log_str's), flushed: a capture is news at once
log_path:
  sub rsp, 40
  call log_str
  call log_nl
  call log_flush
  add rsp, 40
  ret

; u32 cap_start(char *path rcx, u64 where rdx): open a capture: the state now, then every word and
; VC write until cap_stop.  One at a time: an open one is closed first.  0 = ok.  Aligns its own stack.
cap_start:
  push rbx
  push r12
  push r13
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 32])
  and rsp, -16
  sub rsp, 32 + 16
  mov [rsp + 32], rax
  mov r12, rcx
  mov r13, rdx
  call cap_stop
  mov rcx, r12
  call open_new
  cmp rax, -1
  je .fail
  mov [cap_h], rax
  mov ecx, CAP_BUF
  call os_valloc
  test rax, rax
  jz .fail_close
  mov [cap_buf], rax
  xor eax, eax
  mov [cap_len], rax
  mov [cap_words], rax
  mov [cap_vcs], rax
  mov [cap_bad], eax
  mov rcx, [cap_h]
  mov rdx, r13
  call cap_write_state
  mov eax, [g_raster_state]                       ; a GE VC pair half done: its low word
  add eax, [g_raster_state + RS_VCLO]
  mov eax, [rbp + rax]
  mov [cap_lo], eax
  mov rax, [g_gef_word]                           ; the words through cap_word from here
  mov [cap_next], rax
  lea rax, [cap_word]
  mov [g_gef_word], rax
  mov dword [g_cap_on], 1
  LOG "capture: open, the state written: "
  mov rcx, r12
  call log_path
  xor eax, eax
  jmp .out
.fail_close:
  mov rcx, [cap_h]
  call CloseHandle
.fail:
  mov eax, 1
.out:
  mov rsp, [rsp + 32]
  pop r13
  pop r12
  pop rbx
  ret

; void cap_stop(): close the open capture, if any: the words written, their count into the header,
; and logged.  Aligns its own stack.
cap_stop:
  cmp dword [g_cap_on], 0
  je .none
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 48])
  and rsp, -16
  sub rsp, 48 + 16
  mov [rsp + 48], rax
  mov rax, [cap_next]
  mov [g_gef_word], rax
  and dword [g_cap_on], 0
  call cap_flush
  mov rcx, [cap_h]                                ; the count into the header
  mov edx, H_NWORDS
  xor r8d, r8d
  xor r9d, r9d                                    ; FILE_BEGIN
  call SetFilePointerEx
  mov rax, [cap_words]
  add rax, [cap_vcs]
  mov [cap_io], rax                               ; (the 8 bytes)
  mov rcx, [cap_h]
  lea rdx, [cap_io]
  mov r8d, 8
  call os_write
  mov rcx, [cap_h]
  call CloseHandle
  mov rcx, [cap_buf]
  call os_vfree
  LOG "capture: closed: words ", DEC qword [cap_words], ", VC writes ", DEC qword [cap_vcs], NL
  mov rsp, [rsp + 48]
.none:
  ret

; (rax, rdx) = cap_load(u8 *file rcx, u64 bytes rdx): gfxview's restore.  Checks the header (refused,
; logged, rax = 0, when it isn't a capture, is cut short or is from another layout of raster.asm),
; then copies raster.asm's state back, fixes what bytes can't carry (raster_state_fix), copies the
; display tables, and sends the frame buffer and the copy buffer to the GPU (vk_fb_in: vk_pipe
; first).  Returns rax = the words' first record and rdx = how many.  Aligns its own stack.
cap_load:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  mov rax, rsp                                    ; (aligning the stack: its own at [rsp + 32])
  and rsp, -16
  sub rsp, 32 + 16
  mov [rsp + 32], rax
  mov rbx, rcx
  mov r12, rdx
  cmp r12, CAP_HDR
  jb .bad
  mov rax, 'B2R-RCAP'
  cmp [rbx], rax
  jne .bad
  cmp dword [rbx + H_VERSION], CAP_VERSION
  jne .bad
  cmp dword [rbx + H_DWORDS], DISPLAY_WORDS
  jne .layout
  imul eax, [g_recfg + recfg.w], FB_BANDS         ; (the run's frame buffer: --vof)
  cmp [rbx + H_FBW], eax
  jne .size
  mov eax, [g_recfg + recfg.h]
  cmp [rbx + H_FBH], eax
  jne .size
  lea rsi, [rbx + H_LAYOUT]                       ; raster.asm's layout
  lea rdi, [g_raster_state + 24]
  mov ecx, RS_LAYOUT
  repe cmpsb
  jne .layout
  mov eax, [g_recfg + recfg.rmt]
  cmp [rbx + H_RMT], eax
  jne .rmt
  mov rax, [rbx + H_STAMP]
  cmp rax, [g_raster_state + 16]
  je .same
  LOG "capture: from another assembly of raster.asm, same layout: loading", NL
.same:
  cmp [rbx + H_WORDS], r12                        ; (everything before the words is there)
  ja .short
  mov edi, [g_raster_state]                       ; its state
  add rdi, rbp
  mov rsi, [rbx + H_STATE]
  add rsi, rbx
  mov ecx, [g_raster_state + RS_SIZE]
  rep movsb
  mov rdx, [rbx + H_ARRAYS]                       ; its arrays
  add rdx, rbx
%assign RS_K 0
%rep RS_ARRAYS
  mov edi, [g_raster_state + RS_PTRS + RS_K * 4]
  mov rdi, [rbp + rdi]
  mov rsi, rdx
  mov ecx, [g_raster_state + RS_ASIZES + RS_K * 4]
  mov eax, ecx
  rep movsb
  ROUND4K rax
  add rdx, rax
%assign RS_K RS_K + 1
%endrep
  call raster_state_fix
  mov rdi, [vk_lut]                               ; the display tables
  mov rsi, [rbx + H_DISP]
  add rsi, rbx
  mov ecx, DISP_BYTES
  rep movsb
  xor ecx, ecx                                    ; the frame buffer
  mov rdx, [rbx + H_FB]
  add rdx, rbx
  call vk_fb_in
  mov ecx, 2                                      ; the copy buffer
  mov rdx, [rbx + H_CB]
  add rdx, rbx
  call vk_fb_in
  mov rdx, r12                                    ; the words: to the end of the file
  sub rdx, [rbx + H_WORDS]
  shr rdx, 3
  mov r13, rdx
  LOG "capture: restored, then words: ", DEC r13, NL
  mov rax, [rbx + H_WORDS]
  add rax, rbx
  mov rdx, r13
  jmp .out
.bad:
  lea rcx, [s_bad]
  jmp .fail
.size:
  lea rcx, [s_size]
  jmp .fail
.layout:
  lea rcx, [s_layout]
  jmp .fail
.rmt:
  lea rcx, [s_rmt]
  jmp .fail
.short:
  lea rcx, [s_short]
.fail:
  call log_str
  call log_nl
  xor eax, eax
  xor edx, edx
.out:
  mov rsp, [rsp + 32]
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

PIPE_STATE_FITS PS_CAPTURE
