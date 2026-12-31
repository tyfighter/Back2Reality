;
; fcg.asm - the Onyx's graphics adapter: an F chip and the FCG in front of a RealityEngine2
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The RealityEngine2's GE10 board hangs on the IO4 board by a flat cable (the FCI): an F chip on the
;  IO4 at one end, the FCG on the GE10 board at the other.  The FCG does what the MPG does on the
;  Power Series and the Crimson (sys/mpg.asm): it feeds the command processor's FIFO, takes what the
;  Geometry Engines send back, reaches the display board's VC bus and the JTAG chains, and raises the
;  interrupts.  Behind it are the same pipe (gfx/) with other microcode, the same raster managers and
;  the same display board.  docs/ip19.md "The graphics adapter" has the whole of it with the sources
;  and how sure each thing is; in short:
;
;  Windows.  Adapter 2 of the IO4 (a second pipe's is 3; a third pipe's is adapter 2 of a second IO4:
;  sys/io4.asm, which says whose pipe an adapter is).  Its small window (64 KiB) has the F
;  chip's registers at 0 and the FCG's at 0x8000-0xa81f, one to a doubleword.  Its large window (128
;  MiB) begins with the same 64 KiB, then has the VC bus's registers at 0x800000 (at 0x900000 and
;  0xA00000 again, for writes), and the GE10 EEPROM's bytes at 0xC00000, each in a doubleword of its
;  own.  An FCG register answers in both words of its doubleword (the PROM uses the second, IRIX the
;  first), and as a doubleword with its value in the second.
;
;  Commands.  They are not stored into these windows but into the CPU's write gatherer, at
;  0x1830_0000 | command << 5: a word at +0xC, or a doubleword at +0, with command 0 for data alone.
;  The gatherer sends bursts of them to the FIFO of the FCG that its WGDST register names.  Here, with
;  the CPUs on one host thread, each store goes into the FIFO at once (fcg_store), so the gatherer is
;  always empty and its flushes do nothing.  With a thread each, every CPU has its own, and what is in
;  it comes here together (fcg_store_n; sys/ip19.asm "The write gatherers").  An IP25's software stores
;  the command's number as a word of its own, before its data, all at 0x1830_0000 (CONFIRMED in the
;  6.5.22 kernel, its X server and its GL: docs/ip25.md "The write gatherer").
;
;  The stream is positional: a command word, then as many data words as the FCG's CMD_MAPPER says for
;  it (by its low 6 bits), then the next command word, whatever stores brought them.  A command with
;  bit 10 set has a count in its first data word instead.  Commands whose low 6 bits are 0 (but for
;  0x180) are the FCG's own: the registers of its DMA.  The rest goes to the command processor as the
;  MPG sends it: the first data word with the command's tag, the others with tag 0.
;
;  DMA, both ways, is by I/O addresses of 32 bits, which the IO4's map RAM translates (sys/io4.asm
;  io4_map).  Input DMA runs to its end at the store that starts it; its words go through the same
;  positional reading.
;
;  A context switch.  IRIX writes a command with bits 10 and 11 to IDMA_CNTL (0x8a00): the FCG sends
;  that command to the CP with its own state (what command is unfinished, and by how many words), then
;  each word that still comes as a pair {word, 1}, until the one stored with bit 16 of WGDST set.
;  The GEs write the lot to memory, and IRIX gives it back when the process runs again.
;
;  Interrupts.  One register a source with its level (0x9880-0x98b0: 6:0, 7 enables it), one
;  destination for all (0x9800); the GEs send their own, with a level and a destination of their
;  choosing.  Here: the vertical retrace (0x98a0), the output DMA's overrun (0x98b0) and the GEs'.
;  The FIFO's marks raise nothing, as it is always empty.
;
;  Threads: the CPUs' side is the CPUs' host thread, the GEs' stores come on the pipe's, as with the
;  MPG (sys/mpg.asm, docs/re-threads.md); nothing here but fcg_pk_* runs on the pipe's.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "hostcpu.inc"
%include "pipe.inc"                               ; (gfx/: a pipe's state, through rbp)
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global fcg_read, fcg_write, fcg_store, fcg_store_n, fcg_reset
global fcg_retrace, fcg_gef_int, fcg_overrun, fcg_odma, fcg_pk_config, fcg_pk_pixel
global od_line, od_page, pf_cyc
extern g_fcg, g_idle_active, g_mpg_trace, g_r4k_ctx, g_mt, r4k_written
extern ip19_int, io4_map, io4_pipe
extern pipe_fifo, pipe_take, pipe_give, pipe_publish, pipe_reset, pipe_sync, pipe_lock, pipe_unlock
extern g_pipe_nge                                 ; (gfx/pipe.asm: the pipe's GEs)
extern irixcur_reset
extern mpg_trace, mpg_regs_reset, mpg_odma_reset, mpg_count, mpg_gef_clear, mpg_service
extern mpg_vc_read, mpg_vc_write, mpg_jt_tms, mpg_jt_data, mpg_ee_write
extern pk_insert_n
PIPE_EXTERN mpg_regs, mpg_eeprom_ptr
PIPE_EXTERN pk_so, pk_dir, pk_end, pk_ds
PIPE_EXTERN g_pipe_no                             ; (gfx/pipes.asm: whose IO4's map RAM, io4_map)


; the F chip's registers (fchip.h)
F_VERSION       equ 0x00
F_MASTER_ID     equ 0x08
F_DMA_TIMEOUT   equ 0x38
F_INTR_MASK     equ 0x40
F_INTR_SET      equ 0x48
F_INTR_RESET    equ 0x50
F_SW_RESET      equ 0x58
F_TLB_FLUSH     equ 0x68                          ; base << 32 | mask
F_ERROR         equ 0x70
F_ERROR_CLEAR   equ 0x78
F_TLB_IO        equ 0x200                         ; eight entries' pages
F_TLB_PAGE      equ (1 << 21) - 1                 ;   address bits 33:13
F_TLB_VALID     equ 1 << 21
F_END           equ 0x280

; the FCG's (IRIX 6.5.5)
R_BOARD_ID      equ 0x8000
R_RETRACE_SEQ   equ 0x8010
R_VC_READY      equ 0x8018
R_FCI_ADDR      equ 0x8040                        ; bits 33:32 of every DMA address
R_MAPPER        equ 0x8800
R_IDMA_CNTL     equ 0x8a00
IDMA_PASS       equ 1 << 10                       ;   PASSTHRU
IDMA_UNSTOP     equ 1 << 11                       ;   UNSTOPPABLE
R_ODMA_COUNT    equ 0x9000
R_INTR_DST      equ 0x9800
R_VIDEO0        equ 0x98a0
R_OVERRUN       equ 0x98b0
R_GEF_CLEAR     equ 0x9900
R_ERROR         equ 0x9980
R_JTCNTL        equ 0xa800
R_JTDATA        equ 0xa808
R_JTTMS         equ 0xa810
R_MISC          equ 0xa818
R_END           equ 0xa820
BOARD_ID        equ 0xee180000                    ; top byte: the protocol; the rest * 8: where the
                                                  ; EEPROM is in the large window
MISC_READY      equ 1                             ; R_MISC: the JTAG controller is ready; 6:4 say how
                                                  ; many GEs the board has (venice_fcg.h: 7 twelve, 6
                                                  ; ten, 5 eight, 4 six, 3 four, 2 two, 1 one)

; sys/mpg.asm's registers that the two share (mpg_regs)
MR_RESET        equ 0x008
MR_UBUS2        equ 0x748                         ; the JTAG chain in bits 6:2, bit 7 one bit a time
MR_JTDATA       equ 0x750
MR_RETRACE_SEQ  equ 0x800

; the trace's records (sys/mpg.asm)
TK_FIFO         equ 1
TK_RWRITE       equ 2
TK_RREAD        equ 3
TK_VCREAD       equ 5

section .rdata
; the registers that keep what is written: offset, the bits they have (SGI's own table, in ide:
; docs/ip19.md)
fr_mask:
  dd 0x8020, 0xffff, 0x8028, 1, 0x8030, 0xff, 0x8038, 0xff, R_FCI_ADDR, 0xff
  dd R_INTR_DST, 0x3f, 0x9880, 0xff, 0x9888, 0xff, 0x9890, 0xff, 0x9898, 0xff
  dd R_VIDEO0, 0xff, 0x98a8, 0xff, R_OVERRUN, 0xff
  dd 0xa000, 0xff0, 0xa008, 0xff0, 0xa010, 0xff0
  dd 0
pf_endian:      db 3, 2, 0, 1                     ; the packer's ENDIAN as the MPG's (pk_end)
; run_in's masks, for a store as it comes, the offset in bits 31:0 and the word in 63:32
align 8
run_number:     dq 0xff << 5                      ; the command's low byte
run_which:      dq 12                             ; which word of its 16 bytes
run_second:     dq 4                              ; ... a doubleword's second
run_word:       dq 0xffffffff << 32
run_tag:        dq 0x3ff << 3                     ; the command, from where the CP has the tag

PIPE_STATE fcg
alignb 64
; where the stream is (word_in)
ps_count:       resd 1                            ; data words still to come
ps_pend:        resd 1                            ; 1: a command word came, its first data word not
ps_cmd:         resd 1                            ; the command
ps_var:         resd 1                            ; 1: its first data word is a count
ps_first:       resd 1                            ; 1: it was, and the next word carries the tag
ps_pass:        resd 1                            ; 1: PASSTHRU (a context switch)
mapper:         resb 64                           ; CMD_MAPPER: a command's data words, less 1
dm:             resd 16                           ; the FCG's commands' values, by command >> 6: 2, 3
                                                  ; the table (address, words), 4, 5 the piece, 12
                                                  ; the base, 13 the range
; output DMA's translation (fcg_odma)
od_line:        resd 1                            ; the 16 bytes last marked as written (their I/O
                                                  ; address: fcg_odma)
od_page:        resd 1                            ; the I/O page last translated, -1 none
alignb 8
od_pa:          resq 1                            ; ... where it is in memory, -1 nowhere
; the packer (fcg_pk_pixel)
pf_cyc:         resd 1                            ; the next cycle
pf_last:        resd 1                            ; the last one
pf_used:        resd 1                            ; after which the input is used up, a bit each
pf_nib:         resd 4                            ; NIBSEL_A-D
pf_size:        resd 4                            ; SIZE_A-D
fchip:          resd F_END / 4                    ; the F chip's registers, as the guest has them
fr_ptr:         array (R_END - 0x8000) / 8 * 4    ; the FCG's, register r at FR(r)
PIPE_STATE_END

%define FR(r) ((r) - 0x8000) / 2                  ; (from fr_ptr)

section .text

; ══════════════════════════════════════════════════════════════════════════════════════════════════
;  The windows
; ══════════════════════════════════════════════════════════════════════════════════════════════════

; u64 fcg_read(u32 offset ecx, u32 pipe edx, u32 words r8d): the doubleword at that offset of either
; window (the large one's first 64 KiB are the small one), for a read of a word or of both
fcg_read:
  mov edx, edx
  PIPE_ENTER rdx
  push rbx
  push rsi
  push rdi
  sub rsp, 40
  mov ebx, ecx
  mov edi, r8d
  xor eax, eax
  test rbp, rbp
  jz .out
  cmp ebx, 0x10000
  jae .large
  cmp ebx, 0x8000
  jae .reg
  cmp ebx, F_END                                  ; (the rest up to the FCG answers 0: the PROM looks
  jae .out                                        ; at 0x1000 for a bus error, the GL at 0x4000)
  and ebx, ~7
  lea rdx, [fchip]
  mov eax, [rdx + rbx]
  shl rax, 32
  mov ecx, [rdx + rbx + 4]
  or rax, rcx
  cmp ebx, F_ERROR_CLEAR                          ; the errors, which are 0 from then on (ide's fregs)
  jne .out
  mov rax, [rdx + F_ERROR]
  rol rax, 32
  and qword [rdx + F_ERROR], 0
  jmp .out
.reg:
  and ebx, ~7
  cmp ebx, R_END
  jae .out
  cmp ebx, R_BOARD_ID
  je .id
  cmp ebx, R_ODMA_COUNT
  je .count
  cmp ebx, R_RETRACE_SEQ
  je .seq
  cmp ebx, R_MISC
  je .misc
  cmp ebx, R_JTDATA
  je .jtdata
  cmp ebx, R_VC_READY
  je .ready
  lea eax, [rbx - 0x8000]                         ; the rest: what was written (the FIFO's count and
  shr eax, 3                                      ; pointers stay 0: it is empty)
  mov rdx, [fr_ptr]
  mov eax, [rdx + rax*4]
  jmp .value
.id:
  mov eax, BOARD_ID
  jmp .value
.count:
  call mpg_count
  jmp .value
.seq:
  mov eax, [mpg_regs + MR_RETRACE_SEQ]            ; (all of the GE's 32 bits, as on the MPG)
  jmp .value
.misc:
  mov eax, [g_pipe_nge]                           ; (half the GEs and one: 1 for one too)
  shr eax, 1
  inc eax
  shl eax, 4
  or eax, MISC_READY
  jmp .value
.jtdata:
  mov eax, [mpg_regs + MR_JTDATA]
  jmp .value
.ready:
  mov eax, 1                                      ; the VC bus's FIFO isn't full
.value:
  mov esi, eax
  cmp qword [g_mpg_trace], 0
  je .both
  mov ecx, ebx
  or ecx, TK_RREAD << 28 | 0xf << 24
  mov edx, esi
  call mpg_trace
.both:
  mov eax, esi
  cmp edi, 1
  ja .out
  shl rax, 32                                     ; a word: either one
  or rax, rsi
  jmp .out
.large:
  lea eax, [rbx - 0xc00000]
  cmp eax, 0x200000
  jae .not_ee
  shr eax, 3                                      ; the EEPROM: the byte in both words (the PROM takes
  mov rdx, [mpg_eeprom_ptr]                       ; a doubleword's second, IRIX the first)
  movzx eax, byte [rdx + rax]
  mov rcx, rax
  shl rcx, 32
  or rax, rcx
  jmp .out
.not_ee:
  xor eax, eax
  lea ecx, [rbx - 0x800000]
  cmp ecx, 0x300000
  jae .out
  shr ecx, 3
  movzx ebx, cx                                   ; the VC bus
  call pipe_lock
  mov ecx, ebx
  call mpg_vc_read
  mov esi, eax
  call pipe_unlock
  mov ecx, ebx
  or ecx, TK_VCREAD << 28 | 0xf << 24
  mov edx, esi
  call mpg_trace
  jmp .both
.out:
  add rsp, 40
  pop rdi
  pop rsi
  pop rbx
  PIPE_LEAVE
  ret

; void fcg_write(u32 offset ecx, u32 pipe edx, u32 value r8d): a word's store into either window.  Of a
; doubleword's the two words come one after the other, the second one last, which is the value.
fcg_write:
  mov edx, edx
  PIPE_ENTER rdx
  push rbx
  push rsi
  sub rsp, 32
  mov ebx, ecx
  mov esi, r8d
  test rbp, rbp
  jz .out
  mov dword [g_idle_active], 1                    ; the guest is busy (host/b2r.asm dev_wait)
  cmp ebx, 0x10000
  jae .large
  cmp ebx, 0x8000
  jae .reg
  ; the F chip's: plain storage, but for these
  cmp ebx, F_END
  jae .out
  mov eax, ebx
  and eax, ~7
  cmp eax, F_MASTER_ID
  jbe .out
  cmp eax, F_ERROR_CLEAR
  je .out
  cmp eax, F_INTR_SET
  je .f_set
  cmp eax, F_INTR_RESET
  je .f_clear
  cmp eax, F_SW_RESET
  je .f_reset
  lea rdx, [fchip]
  and ebx, ~3
  mov [rdx + rbx], esi
  cmp ebx, F_TLB_FLUSH + 4
  jne .out
  not esi                                         ; the entries whose page is the base, but for the
  and esi, F_TLB_PAGE                             ; mask's bits, are no longer valid (6.5.5)
  mov ecx, 7
.f_entry:
  mov eax, [rdx + F_TLB_IO + rcx*8 + 4]
  xor eax, [rdx + F_TLB_FLUSH]
  test eax, esi
  jnz .f_next
  and dword [rdx + F_TLB_IO + rcx*8 + 4], ~F_TLB_VALID
.f_next:
  dec ecx
  jns .f_entry
  jmp .out
.f_set:
  test ebx, 4
  jz .out
  and esi, 1
  or [fchip + F_INTR_MASK + 4], esi
  jmp .out
.f_clear:
  test ebx, 4
  jz .out
  and esi, 1
  not esi
  and [fchip + F_INTR_MASK + 4], esi
  jmp .out
.f_reset:                                         ; everything behind the F chip
  test ebx, 4
  jz .out
  test esi, 1
  jz .out
  call fcg_soft
  jmp .out
.large:
  lea eax, [rbx - 0xc00000]
  cmp eax, 0x200000
  jae .not_ee
  mov ecx, eax
  shr ecx, 3
  mov edx, esi
  call mpg_ee_write
  jmp .out
.not_ee:
  lea ecx, [rbx - 0x800000]                       ; the VC bus, directly, through its FIFO, or as a
  cmp ecx, 0x300000                               ; "push": all at once
  jae .out
  shr ecx, 3
  movzx ecx, cx
  mov edx, esi
  call mpg_vc_write
  jmp .out
  ; the FCG's registers
.reg:
  and ebx, ~7
  cmp ebx, R_END
  jae .out
  mov ecx, ebx
  or ecx, TK_RWRITE << 28 | 0xf << 24
  mov edx, esi
  call mpg_trace
  cmp ebx, R_JTTMS
  je .jttms
  cmp ebx, R_JTDATA
  je .jtdata
  cmp ebx, R_JTCNTL
  je .jtcntl
  cmp ebx, R_GEF_CLEAR
  je .gef_clear
  cmp ebx, R_IDMA_CNTL
  je .idma
  cmp ebx, R_ERROR
  je .error
  cmp ebx, R_RETRACE_SEQ
  je .seq
  lea eax, [rbx - R_MAPPER]
  cmp eax, 64 * 8
  jb .map
  lea rdx, [fr_mask]
.find:
  mov ecx, [rdx]
  test ecx, ecx
  jz .out
  cmp ecx, ebx
  je .found
  add rdx, 8
  jmp .find
.found:
  and esi, [rdx + 4]
  lea eax, [rbx - 0x8000]
  shr eax, 3
  mov rdx, [fr_ptr]
  mov [rdx + rax*4], esi
  jmp .out
.map:
  and esi, 0x1f0
  lea edx, [rbx - 0x8000]
  shr edx, 3
  mov rcx, [fr_ptr]
  mov [rcx + rdx*4], esi
  shr eax, 3
  shr esi, 4
  lea rdx, [mapper]
  mov [rdx + rax], sil
  jmp .out
.seq:
  and esi, 0x1fff
  mov [mpg_regs + MR_RETRACE_SEQ], esi
  jmp .out
.error:                                           ; a 1 clears its bit
  not esi
  mov rax, [fr_ptr]
  and [rax + FR(R_ERROR)], esi
  jmp .out
.gef_clear:                                       ; the host has taken the GEs' message: the queue
  call mpg_gef_clear                              ; goes on, with the CPUs on threads here, else at
  cmp dword [g_mt], 0                             ; the host's next round
  je .out
  call mpg_service
  jmp .out
.jtcntl:                                          ; the chain (3:0) and one bit a time (4), as the
  movzx esi, sil                                  ; MPG has them
  mov rax, [fr_ptr]
  mov [rax + FR(R_JTCNTL)], esi
  mov eax, esi
  and eax, 0xf
  shl eax, 2
  and esi, 0x10
  shl esi, 3
  or eax, esi
  mov [mpg_regs + MR_UBUS2], eax
  jmp .out
.jttms:
  movzx esi, sil
  mov rax, [fr_ptr]
  mov [rax + FR(R_JTTMS)], esi
  mov ecx, esi
  call mpg_jt_tms
  jmp .out
.jtdata:
  movzx esi, sil
  mov [mpg_regs + MR_JTDATA], esi
  mov ecx, esi
  call mpg_jt_data
  jmp .out
; IDMA_CNTL: a context switch begins (the header).  Every store before it has gone into the FIFO (a
; CPU's own gatherer with its threads too: it is emptied before any other store of the CPU's), and
; every input DMA has run to its end, so of the seven words of state the CP gets only the first two say
; anything: the command the stream stands in (bits 9:0, VAR 10, PRIV 11 as always, 13 when its first
; data word hasn't come) and the data words it misses.
.idma:
  and esi, 0xfff
  mov rax, [fr_ptr]
  mov [rax + FR(R_IDMA_CNTL)], esi
  mov dword [ps_pass], 0
  test esi, IDMA_PASS
  jz .out
  mov ecx, esi
  and ecx, 0x3ff
  mov esi, [ps_var]
  shl esi, 10
  or esi, [ps_cmd]
  mov eax, [ps_pend]
  shl eax, 13
  or esi, eax
  or esi, 1 << 11
  call cp_put
  mov esi, [ps_count]
  xor ecx, ecx
  call cp_put
  mov ebx, 5                                      ; the DMA's table (address, words, correction) and
.zero:                                            ; piece (address, words): none
  xor esi, esi
  xor ecx, ecx
  call cp_put
  dec ebx
  jnz .zero
  mov [ps_count], ebx
  mov [ps_pend], ebx
  mov [ps_first], ebx
  mov dword [ps_pass], 1
  call publish
.out:
  add rsp, 32
  pop rsi
  pop rbx
  PIPE_LEAVE
  ret

; void fcg_reset(u32 pipe ecx, u32 pipes edx): an IO4's reset: the F chips of those pipes (its own:
; sys/io4.asm io4_reset_one), their registers as it leaves them, and all behind them
fcg_reset:
  cmp dword [g_fcg], 0
  je .ret
  test edx, edx
  jz .ret
  push rbp
  push rbx
  push rsi
  push rdi
  sub rsp, 40
  mov ebx, ecx
  lea esi, [rcx + rdx]                            ; (the first pipe past them)
.pipe:
  lea rax, [g_pipes]
  mov rbp, [rax + rbx*8]
  lea rdi, [fchip]
  xor eax, eax
  mov ecx, F_END / 4
  rep stosd
  mov dword [fchip + F_VERSION + 4], 2            ; (1 has errors that IRIX names and works around)
  mov dword [fchip + F_MASTER_ID + 4], 0x20       ; what is at the cable's end: an FCG
  mov dword [fchip + F_DMA_TIMEOUT + 4], 0x3ff
  mov dword [fchip + F_INTR_MASK + 4], 1
  call fcg_soft
  inc ebx
  cmp ebx, esi
  jb .pipe
  add rsp, 40
  pop rdi
  pop rsi
  pop rbx
  pop rbp
.ret:
  ret

; fcg_soft(): the reset of what is behind the F chip of this pipe (rbp): the FCG's registers, its FIFO
; and the pipe.  The mapper stays: IRIX's textport resets the board and then writes the mapper's values
; to a wrong address (docs/ip19.md), and SGI's own register test doesn't ask what the reset leaves there.
; In the trace it is the MPG's RESET.
fcg_soft:
  push rdi
  sub rsp, 32
  mov ecx, TK_RWRITE << 28 | 0xf << 24 | MR_RESET
  mov edx, 1
  call mpg_trace
  call pipe_sync                                  ; (the pipe idle first)
  mov rdi, [fr_ptr]
  xor eax, eax
  mov ecx, (R_MAPPER - 0x8000) / 8
  rep stosd
  add rdi, 64 * 4
  mov ecx, (R_END - R_MAPPER) / 8 - 64
  rep stosd
  mov [ps_count], eax
  mov [ps_pend], eax
  mov [ps_first], eax
  mov [ps_pass], eax
  lea rdi, [dm]
  mov ecx, 16
  rep stosd
  mov dword [od_page], -1
  call mpg_regs_reset
  call mpg_odma_reset
  call pipe_reset
  call irixcur_reset
  call pipe_unlock
  add rsp, 32
  pop rdi
  ret

; ══════════════════════════════════════════════════════════════════════════════════════════════════
;  The FIFO's stream
; ══════════════════════════════════════════════════════════════════════════════════════════════════

; void fcg_store(u32 offset ecx, u32 word edx, u64 WGDST r8): a word stored into a CPU's write gatherer
; (pa 0x1830_0000 + offset); of a doubleword's the first comes at +0, the second at +4.  WGDST says whose
; FIFO it is for: the window in bits 32:30, the adapter in 29:27.
; void fcg_store_n(u64 *stores rcx, u32 n edx, u64 WGDST r8): n such stores (1 to PIPE_TAKE - 8) in
; order, {u32 offset, u32 word} each, all made with that WGDST.  (It may read up to 8 past the last.)
;
; In runs (2026-12-19).  Of what a game stores here 24% are commands, each with its first data word, and
; 76% the commands' other data words; one store in 2,000 is anything else.  Each of those two is one
; entry for the command processor, the command's tag and the word or 0 and the word, whatever came
; before it.  So run_in makes the entries eight stores at a time, where they go in the pipe's ring, and
; then follows the stream from command to command: each must be where the last one's data end, which the
; mapper says.  The run ends before the first store that isn't so, or that is one of the FCG's own, one
; with a count (VAR) or a flush: that one goes by itself, a word at a time (word_in), as all did until
; then, and as all do still in a context switch and in a trace.  A store took 2 ns so, 15% of the time
; of a game's drawing thread; now 0.2 ns (docs/perf-ledger.md).  An IP25's commands don't show in their
; addresses, so run_in25 goes from one to the next by the mapper's counts alone.
fcg_store:
  mov [rsp + 8], ecx                              ; (in the caller's 32 bytes)
  mov [rsp + 12], edx
  lea rcx, [rsp + 8]
  mov edx, 1
fcg_store_n:
  cmp dword [g_fcg], 0
  je .ret
  push rbp
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 40
  mov r12, rcx
  mov r13d, edx
  mov rdi, r8
  mov rcx, r8                                     ; the pipe: the IO4 with that window, the adapter
  shr rcx, 30
  and ecx, 7
  mov rdx, r8
  shr rdx, 27
  and edx, 7
  call io4_pipe
  cmp eax, [g_npipes]
  jae .out                                        ; (-1 too: nobody's)
  lea rbp, [g_pipes]
  mov rbp, [rbp + rax*8]
  mov dword [g_idle_active], 1
.next:                                            ; r13d stores from r12 on
  cmp r13d, 1
  je .one
  mov eax, [ps_pend]
  or eax, [ps_first]
  or eax, [ps_pass]
  jnz .one
  bt rdi, 16
  jc .one
  cmp qword [g_mpg_trace], 0
  jne .one
  cmp dword [g_family], FAMILY_IP25
  je .run25
  call run_in
.ran:
  lea r12, [r12 + rax*8]
  sub r13d, eax
  jz .sent
.one:
  mov ebx, [r12]
  mov esi, [r12 + 4]
  add r12, 8
  cmp dword [g_family], FAMILY_IP25               ; (every word is data there: a command's too)
  je .data
  mov ecx, ebx
  and ecx, 12
  cmp ecx, 4                                      ; a doubleword's second word: data
  je .data
  shr ebx, 5                                      ; the command, and VAR in bit 10
  movzx eax, bl
  test eax, eax
  jz .data
  cmp eax, 0xff                                   ; 0x0FF, 0x1FF, 0x2FF, 0x3FF: "send what you have"
  je .done
  mov [rsp + 32], esi
  mov esi, ebx
  call word_in
  mov esi, [rsp + 32]
.data:
  call word_in
  bt rdi, 16                                      ; (the last word of a context switch: the stream is
  jnc .done                                       ; read as before from here on)
  mov dword [ps_pass], 0
  mov rax, [fr_ptr]
  and dword [rax + FR(R_IDMA_CNTL)], ~IDMA_PASS
.done:
  dec r13d
  jnz .next
  jmp .sent
.run25:
  call run_in25
  jmp .ran
.sent:
  call publish
.out:
  add rsp, 40
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  pop rbp
.ret:
  ret

; publish(): with the CPUs on threads, what this one has just put into the pipe's FIFO goes to the pipe's
; thread (on one thread the host does that after each round of the CPUs: gfx/pipe.asm "Batches")
publish:
  cmp dword [g_mt], 0
  jne pipe_publish
  ret

; u32 run_in(): the first of the r13d stores at r12 that are commands and their data, up to one that
; isn't (above), into the pipe's FIFO; how many.  The stream is between two commands, or in one's data
; (ps_count), and so it is after them (ps_cmd: the last one's number, for a context switch).  Keeps rbp,
; rdi, r12, r13.
%macro RUN_FOUR 1                                 ; the stores at %1 on, without AVX-512: ymm1's lanes: -1 = no command
  vmovdqu ymm0, [r12 + rsi*8 + %1]
  vpbroadcastq ymm1, [run_number]
  vpand ymm1, ymm1, ymm0
  vpxor xmm2, xmm2, xmm2
  vpcmpeqq ymm1, ymm1, ymm2
  vpbroadcastq ymm2, [run_which]
  vpand ymm2, ymm2, ymm0
  vpbroadcastq ymm3, [run_second]
  vpcmpeqq ymm2, ymm2, ymm3
  vpor ymm1, ymm1, ymm2
  vpbroadcastq ymm2, [run_tag]
  vpsrlq ymm3, ymm0, 2
  vpand ymm2, ymm2, ymm3
  vpandn ymm2, ymm1, ymm2
  vpbroadcastq ymm3, [run_word]
  vpand ymm0, ymm0, ymm3
  vpor ymm0, ymm0, ymm2
  vmovdqu [r15 + rsi*8 + %1], ymm0
%endmacro
run_in:
  sub rsp, 40
  mov ecx, r13d
  call pipe_take
  mov r15, rax
  V4
  vpbroadcastq zmm16, [run_number]
  vpbroadcastq zmm17, [run_which]
  vpbroadcastq zmm18, [run_second]
  vpbroadcastq zmm19, [run_word]
  vpbroadcastq zmm20, [run_tag]
  V4_ELSE                                         ; (RUN_FOUR has them itself)
  V4_END
  lea r9, [mapper]
  mov ebx, [ps_count]                             ; the store where the next command is due
  mov r10d, -1                                    ; the last command's
  xor esi, esi
.block:                                           ; 64 stores, from r14d on
  mov r14d, esi
  xor edx, edx                                    ; a bit for each that is stored at a command's address
.eight:
  V4
  vmovdqu64 zmm21, [r12 + rsi*8]
  vptestmq k1, zmm21, zmm16                       ; its number's low byte isn't 0 ...
  vpandq zmm22, zmm21, zmm17
  vpcmpneqq k1{k1}, zmm22, zmm18                  ; ... nor is it a doubleword's second word
  vpandq zmm22, zmm21, zmm19                      ; the entry: 0, or the number << 3, and the word
  vpsrlq zmm21, zmm21, 2
  vpternlogq zmm22{k1}, zmm21, zmm20, 0xf8        ; (a | b & c)
  vmovdqu64 [r15 + rsi*8], zmm22
  kmovb eax, k1
  V4_ELSE                                         ; (four and four)
  RUN_FOUR 0
  vmovmskpd eax, ymm1
  RUN_FOUR 32
  vmovmskpd ecx, ymm1
  shl ecx, 4
  or eax, ecx
  xor eax, 0xff
  V4_END
  shlx rax, rax, rsi                              ; (by rsi mod 64)
  or rdx, rax
  add esi, 8
  cmp esi, r13d
  jae .last
  test esi, 63
  jnz .eight
  jmp .follow
.last:                                            ; (what is past the last store: not looked at)
  mov esi, r13d
  mov ecx, r13d
  sub ecx, r14d
  bzhi rdx, rdx, rcx
.follow:
  test rdx, rdx
  jz .followed
.command:
  tzcnt rax, rdx
  add eax, r14d                                   ; the next store at a command's address
  cmp eax, ebx
  jne .ends
  mov ecx, [r12 + rax*8]
  shr ecx, 5
  and ecx, 1 << 10 | 63                           ; VAR, and the mapper's index: not 0 (the FCG's own)
  lea r8d, [rcx - 1]                              ; nor 63 (the flushes have it)
  cmp r8d, 61
  ja .ends
  movzx ecx, byte [r9 + rcx]
  mov r10d, eax
  lea ebx, [rax + rcx + 1]
  blsr rdx, rdx
  jnz .command
.followed:
  mov eax, esi
  cmp ebx, esi                                    ; a command was due among these, and data came
  jb .ends
  cmp esi, r13d
  jb .block
.ends:                                            ; the stores before number eax and number ebx are as
  cmp eax, ebx                                    ; they should be
  cmova eax, ebx
  sub ebx, eax
  mov [ps_count], ebx
  cmp r10d, -1
  je .give
  mov ecx, [r12 + r10*8]
  shr ecx, 5
  and ecx, 0x3ff
  mov [ps_cmd], ecx
  mov dword [ps_var], 0
.give:
  vzeroupper
  mov esi, eax
  mov ecx, eax
  call pipe_give
  mov eax, esi
  add rsp, 40
  ret

; u32 run_in25(): run_in for an IP25's stores, which are the stream as it is: a command's word, its first
; data word, its others, the next command's.  The two before a command's others are one entry, so there
; are fewer entries than stores: how many stores.  What a command has besides its first data word comes
; eight at a time, up to seven too many, which the next ones write over (or nobody reads).  It ends
; before a command that run_in ends at too, and before one that is the last of the stores.
run_in25:
  sub rsp, 40
  lea ecx, [r13 + 8]
  call pipe_take
  mov r15, rax
  mov r8, rax                                     ; where the next entry goes
  V4
  vpbroadcastq zmm19, [run_word]
  V4_ELSE
  vpbroadcastq ymm5, [run_word]
  V4_END
  lea r9, [mapper]
  mov rsi, r12                                    ; the next store
  lea r11, [r12 + r13*8]                          ; the end of them
  mov r10d, -1                                    ; the last command
  mov ebx, [ps_count]
  test ebx, ebx
  jnz .data
.command:
  lea rax, [rsi + 16]
  cmp rax, r11
  ja .end
  mov ecx, [rsi + 4]
  mov eax, ecx
  and eax, 1 << 10 | 63                           ; VAR, and the mapper's index: not 0 (the FCG's own)
  lea edx, [rax - 1]
  cmp edx, 62
  ja .end
  and ecx, 0x3ff
  mov r10d, ecx
  movzx ebx, byte [r9 + rax]
  shl ecx, 3
  mov edx, [rsi + 12]
  mov [r8], ecx
  mov [r8 + 4], edx
  add rsi, 16
  add r8, 8
  test ebx, ebx
  jz .command
.data:                                            ; ebx data words, or as many as there are
  mov rcx, r11
  sub rcx, rsi
  shr ecx, 3
  cmp ecx, ebx
  cmova ecx, ebx
  sub ebx, ecx
.eight:
  V4
  vpandq zmm21, zmm19, [rsi]
  vmovdqu64 [r8], zmm21
  V4_ELSE
  vpand ymm0, ymm5, [rsi]
  vpand ymm1, ymm5, [rsi + 32]
  vmovdqu [r8], ymm0
  vmovdqu [r8 + 32], ymm1
  V4_END
  cmp ecx, 8
  jbe .last
  add rsi, 64
  add r8, 64
  sub ecx, 8
  jmp .eight
.last:
  lea rsi, [rsi + rcx*8]
  lea r8, [r8 + rcx*8]
  test ebx, ebx
  jz .command
.end:
  mov [ps_count], ebx
  cmp r10d, -1
  je .give
  mov [ps_cmd], r10d
  mov dword [ps_var], 0
.give:
  vzeroupper
  mov rcx, r8
  sub rcx, r15
  shr ecx, 3
  call pipe_give
  mov rax, rsi
  sub rax, r12
  shr eax, 3
  add rsp, 40
  ret

; word_in(esi = the word): the stream's next word (the header).  Keeps rbx, rdi, rbp, r12-r15.
word_in:
  cmp dword [ps_pass], 0
  jne .pass
  mov eax, [ps_count]
  test eax, eax
  jz .next
  dec eax
  mov [ps_count], eax
  xor ecx, ecx
  cmp dword [ps_first], 0
  je cp_put
  mov dword [ps_first], 0
  mov ecx, [ps_cmd]
  jmp cp_put
.next:
  cmp dword [ps_pend], 0
  jne .first
  mov eax, esi                                    ; a command word
  and eax, 0x3ff
  mov [ps_cmd], eax
  mov eax, esi
  shr eax, 10
  and eax, 1
  mov [ps_var], eax
  mov dword [ps_pend], 1
  ret
.first:                                           ; its first data word
  mov dword [ps_pend], 0
  mov ecx, [ps_cmd]
  cmp dword [ps_var], 0
  jne .var
  mov eax, ecx
  and eax, 63
  lea rdx, [mapper]
  movzx edx, byte [rdx + rax]
  mov [ps_count], edx
  test eax, eax
  jnz cp_put
  cmp ecx, 0x180                                  ; (feed_cp_from_gef: the CP's)
  je cp_put
  jmp own
.var:                                             ; a count, which the CP doesn't get
  mov [ps_count], esi
  mov dword [ps_first], 1
  ret
.pass:                                            ; a context switch: the word, and its privilege bit
  sub rsp, 40                                     ; (1 for all: WGDST's bit 15)
  xor ecx, ecx
  call cp_put
  add rsp, 40
  mov esi, 1
  xor ecx, ecx
  ; (falls into cp_put)

; cp_put(ecx = tag, esi = word): an entry for the command processor
cp_put:
  shl ecx, 3
  cmp qword [g_mpg_trace], 0
  jne .trace
.go:
  mov edx, esi
  jmp pipe_fifo                                   ; (offset, word)
.trace:
  push rcx
  sub rsp, 32
  or ecx, TK_FIFO << 28 | 0xf << 24
  mov edx, esi
  call mpg_trace
  add rsp, 32
  pop rcx
  jmp .go

; own(ecx = command, esi = its data word): a command the FCG carries out itself (cmds60.h's names)
own:
  shr ecx, 6
  cmp ecx, 1                                      ; 0x040 start_dma
  je input_dma
  cmp ecx, 7                                      ; 0x1C0 set_count: that many data words follow
  je .count
  cmp ecx, 14                                     ; 0x380 stoppable
  je .stop
  lea rax, [dm]                                   ; 0x080 set_tptr, 0x0C0 set_tlen, 0x100 set_ptr,
  mov [rax + rcx*4], esi                          ; 0x140 set_len, 0x300 set_base, 0x340 set_range
  ret
.count:
  mov [ps_count], esi
  ret
.stop:
  mov rax, [fr_ptr]
  and dword [rax + FR(R_IDMA_CNTL)], ~IDMA_UNSTOP
  ret

; input_dma(esi = data words for the running command): start_dma: the words of the piece, then of the
; pieces in the table {address, words}, read from memory into the stream.  The addresses count from the
; base; the range, the bytes from there that a process may use, isn't checked: IRIX gives all of it
; whenever it starts one, and no library of SGI's has ever started its own (docs/ip19.md).
input_dma:
  push rbx
  push rdi
  push r12
  push r13
  push r14
  push r15
  push rsi
  sub rsp, 32
  mov [ps_count], esi
  mov edi, [dm + 4*4]
  mov ebx, [dm + 5*4]
  call .piece
  mov r12d, [dm + 2*4]
  mov r13d, [dm + 3*4]
.entry:
  sub r13d, 2
  js .done
  mov eax, r12d
  add eax, [dm + 12*4]
  call look
  test rax, rax
  js .done
  mov rcx, [g_ram]
  mov edi, [rcx + rax]
  mov ebx, [rcx + rax + 4]
  add r12d, 8
  call .piece
  jmp .entry
.done:
  xor eax, eax
  mov [dm + 3*4], eax
  mov [dm + 5*4], eax
  add rsp, 32
  pop rsi
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rbx
  ret
; edi = the piece's address, ebx = its words
.piece:
  sub rsp, 40
  and edi, ~3
  add edi, [dm + 12*4]
.page:
  test ebx, ebx
  jz .pieced
  mov eax, edi
  call look
  test rax, rax
  js .pieced                                      ; (nothing there: the rest of it is lost)
  mov r14, rax
  add r14, [g_ram]
  mov ecx, edi
  and ecx, 0xfff
  mov r15d, 0x1000
  sub r15d, ecx
  shr r15d, 2                                     ; the words up to the page's end
  cmp r15d, ebx
  cmova r15d, ebx
  sub ebx, r15d
  lea edi, [rdi + r15*4]
.words:                                           ; r15d of them at r14
  mov esi, [ps_count]                             ; a command's data go together (fcg_store_n):
  cmp esi, r15d                                   ; {0, the word} each
  cmova esi, r15d
  mov eax, [ps_first]
  or eax, [ps_pass]
  jnz .word
  test esi, esi
  jz .word
  cmp qword [g_mpg_trace], 0
  jne .word
  sub [ps_count], esi
  mov ecx, esi
  call pipe_take                                  ; (1,024 at most: a page's)
  xor edx, edx
  V4
  mov r8d, 0xff
  kmovb k1, r8d
.eight:
  mov ecx, esi
  sub ecx, edx
  cmp ecx, 8
  jae .whole
  bzhi r8d, r8d, ecx                              ; (nothing past the last word is read)
  kmovb k1, r8d
.whole:
  vpmovzxdq zmm16{k1}{z}, [r14 + rdx*4]
  vpsllq zmm16, zmm16, 32
  vmovdqu64 [rax + rdx*8], zmm16
  add edx, 8
  cmp edx, esi
  jb .eight
  V4_ELSE
.four:
  lea ecx, [rdx + 4]
  cmp ecx, esi
  ja .one
  vpmovzxdq ymm0, [r14 + rdx*4]
  vpsllq ymm0, ymm0, 32
  vmovdqu [rax + rdx*8], ymm0
  mov edx, ecx
  jmp .four
.one:
  cmp edx, esi
  jae .given
  mov ecx, [r14 + rdx*4]
  shl rcx, 32
  mov [rax + rdx*8], rcx
  inc edx
  jmp .one
.given:
  vzeroupper
  V4_END
  lea r14, [r14 + rsi*4]
  sub r15d, esi
  mov ecx, esi
  call pipe_give
  jmp .more
.word:
  mov esi, [r14]
  call word_in
  add r14, 4
  dec r15d
.more:
  test r15d, r15d
  jnz .words
  jmp .page
.pieced:
  add rsp, 40
  ret

; look(eax = an I/O address) -> rax = where that is in memory, -1 nowhere.  Clobbers the volatile
; registers.
look:
  sub rsp, 40
  mov rcx, [fr_ptr]
  mov ecx, [rcx + FR(R_FCI_ADDR)]
  and ecx, 3
  shl rcx, 32
  mov eax, eax
  or rcx, rax
  mov edx, [g_pipe_no]
  call io4_map                                    ; (address, pipe)
  cmp rax, [g_ram_size]
  mov rcx, -1
  cmovae rax, rcx                                 ; (-1 too)
  add rsp, 40
  ret

; ══════════════════════════════════════════════════════════════════════════════════════════════════
;  What comes back: output DMA, interrupts
; ══════════════════════════════════════════════════════════════════════════════════════════════════

; void fcg_odma(u32 word ecx, u32 I/O address edx, u32 little r8d): a word of the GEs' into memory
; (sys/mpg.asm odma_run, which makes od_line and od_page -1 each time it starts: the CPUs may have
; changed the map and decoded what was written since).  Little Endian: the doubleword's other word.
; od_line is the I/O address's line: its page is where od_pa says while od_page holds, and the
; memory's address can pass 32 bits (the Onyx's RAM past 4 GiB).
fcg_odma:
  mov eax, edx
  shr eax, 12
  cmp eax, [od_page]
  jne .look
.have:
  mov rax, [od_pa]
  test rax, rax
  js .ret                                         ; (not mapped: lost)
  mov r10d, edx
  and r10d, ~15                                   ; the line (the doubleword's other word is in it)
  and edx, 0xffc
  test r8d, r8d
  jz .be
  xor edx, 4
.be:
  add rax, rdx
  mov r9, [g_ram]
  mov [r9 + rax], ecx
  cmp r10d, [od_line]
  je .ret
  mov [od_line], r10d
  mov rdx, rax
  and rdx, ~15
  mov rcx, [g_r4k_ctx]                            ; the CPUs' decoded instructions there are stale
  mov r8d, 16
  jmp r4k_written                                 ; (ctx, pa, bytes)
.ret:
  ret
.look:
  mov [od_page], eax
  push rcx
  push rdx
  push r8
  sub rsp, 32
  mov eax, edx
  and eax, ~0xfff
  call look
  mov [od_pa], rax
  add rsp, 32
  pop r8
  pop rdx
  pop rcx
  jmp .have

; void fcg_retrace(), fcg_overrun(): the vertical retrace, and the output DMA's count gone past its end:
; the source's interrupt, if it is on
fcg_retrace:
  mov rax, [fr_ptr]
  mov eax, [rax + FR(R_VIDEO0)]
  jmp raise
fcg_overrun:
  mov rax, [fr_ptr]
  mov eax, [rax + FR(R_OVERRUN)]
raise:
  test eax, 0x80
  jz .ret
  and eax, 0x7f
  shl eax, 8
  mov rcx, [fr_ptr]
  mov ecx, [rcx + FR(R_INTR_DST)]
  or ecx, eax
  jmp ip19_int                                    ; (level << 8 | destination)
.ret:
  ret

; void fcg_gef_int(u32 config ecx): the GEs' interrupt (register 0x6F): the level in 6:0, the
; destination in 13:7
fcg_gef_int:
  mov eax, ecx
  and eax, 0x7f
  shl eax, 8
  shr ecx, 7
  and ecx, 0x7f
  or ecx, eax
  jmp ip19_int

; ══════════════════════════════════════════════════════════════════════════════════════════════════
;  The packer (the GEs' registers 0x20-0x38; the words it makes go out as output DMA's)
; ══════════════════════════════════════════════════════════════════════════════════════════════════
;
; It makes words of memory from pixels the GEs read back.  An input is 48 bits, twelve nibbles; in each
; of up to four cycles NIBSEL picks eight of them (0xC zeros, 0xD ones) and SIZE says how many bits of
; that field go out: sizes 1-4 one bit (bit 0-3), 5-12 a nibble to a word.  DATA_USED ends the input
; after its cycle.  Checked against the 171 words SGI's own test expects (docs/ip19.md).  The input's
; assembly, the two word buffers, START and FLUSH are the MPG's (sys/mpg.asm pk_*).

; void fcg_pk_config(u32 register ecx, u32 value edx)
fcg_pk_config:
  lea eax, [rcx - 0x2a]
  cmp eax, 4
  jb .nib
  lea eax, [rcx - 0x30]
  cmp eax, 4
  jb .size
  cmp ecx, 0x35
  je .ctrl
  cmp ecx, 0x2e
  je .last
  cmp ecx, 0x2f
  je .used
  cmp ecx, 0x34
  je .dir
  cmp ecx, 0x36
  je .so
  cmp ecx, 0x37
  je .endian
  cmp ecx, 0x38
  je .ds
  ret                                             ; (0x23-0x25, 0x27-0x29, its state saved and given
.nib:                                             ; back: SGI's microcode doesn't)
  lea r8, [pf_nib]
  mov [r8 + rax*4], edx
  ret
.size:
  and edx, 15
  lea r8, [pf_size]
  mov [r8 + rax*4], edx
  ret
.ctrl:                                            ; all of it in one word
  lea r8, [pf_size]
  xor eax, eax
  mov r9d, edx
.ctrl_size:
  mov ecx, r9d
  and ecx, 15
  mov [r8 + rax*4], ecx
  shr r9d, 4
  inc eax
  cmp eax, 4
  jb .ctrl_size
  mov eax, edx
  shr eax, 16
  and eax, 1
  mov [pk_dir], eax
  mov eax, edx
  shr eax, 20
  and eax, 15
  mov [pf_used], eax
  shr edx, 24
.last:
  and edx, 3
  mov [pf_last], edx
  ret
.used:
  and edx, 15
  mov [pf_used], edx
  ret
.dir:
  and edx, 1
  mov [pk_dir], edx
  ret
.so:
  and edx, 31
  mov [pk_so], edx
  ret
.endian:                                          ; bit 0 all four bytes, bit 1 the units' order
  and edx, 3
  lea rax, [pf_endian]
  movzx eax, byte [rax + rdx]
  mov [pk_end], eax
  ret
.ds:
  and edx, 3
  mov [pk_ds], edx
  ret

; fcg_pk_pixel(rcx = an input's 48 bits): sys/mpg.asm pk_pixel's work
fcg_pk_pixel:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  shl rcx, 16
  shr rcx, 16
  mov rsi, 0xf << 52                              ; nibble 12 zeros, 13 ones
  or rsi, rcx
.cycle:
  mov ebx, [pf_cyc]
  and ebx, 3
  lea rax, [pf_nib]
  mov r8d, [rax + rbx*4]
  xor eax, eax                                    ; the field, its top nibble first
  mov r9d, 8
.nibble:
  rol r8d, 4
  mov ecx, r8d
  and ecx, 15
  shl ecx, 2
  mov rdx, rsi
  shr rdx, cl
  and edx, 15
  shl eax, 4
  or eax, edx
  dec r9d
  jnz .nibble
  lea rdx, [pf_size]
  mov edx, [rdx + rbx*4]
  xor edi, edi                                    ; 1: the input is done with after this cycle
  bt dword [pf_used], ebx
  adc edi, 0
  lea ecx, [rbx + 1]                              ; the cycle after it
  cmp ebx, [pf_last]
  jne .more
  xor ecx, ecx
  mov edi, 1
.more:
  mov [pf_cyc], ecx
  test edx, edx
  jz .none
  cmp edx, 4
  ja .wide
  lea ecx, [rdx - 1]                              ; one bit
  shr eax, cl
  mov edx, 1
  jmp .put
.wide:
  lea edx, [rdx*4 - 16]
  mov ecx, 32
  cmp edx, ecx
  cmova edx, ecx
.put:
  mov ecx, eax
  call pk_insert_n                                ; (the field, its bits)
.none:
  test edi, edi
  jz .cycle
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

PIPE_STATE_FITS PS_FCG
