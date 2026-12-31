;
; io4.asm - the IO4 board: its windows on the Ebus, and the EPC with what hangs on it
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The IO4 joins the Ebus to an I/O bus of its own (the IBus) with seven adapters: the EPC (serial
;  ports, clock, NVRAM, Ethernet, parallel port, flash PROM), the S1 (SCSI: sys/s1scsi.asm), F chips
;  (graphics through an FCG: sys/fcg.asm; VME), and what is on its mezzanine boards: the DANG of the
;  Audio/Serial Option (sys/aso.asm).  docs/ip19.md "The IO4" has the registers with the evidence for
;  each; "io4.h", "epc.h" below are IRIX's (sys/EVEREST).
;
;  One IO4, or two for a third pipe: IRIX takes two graphics pipes on an IO4 at most (6.5.5's
;  evio_init panics "Too Many FCGs").  The first is the master, with the EPC, the S1 and pipes 0 and
;  1; the second has pipe 2 at its adapter 2 and nothing else (a Decision: a real IO4's base board
;  always has an EPC and an S1, which IRIX would take for more serial ports, an Ethernet and SCSI
;  buses).  Each has its own IA registers, errors and map RAM (io4_t); sys/ip19.asm puts them in
;  their slots (ip19_setup) and says which a configuration register is for.
;
;  Where it answers (io4.h 148-235):
;      configuration registers      ip19.asm config_read: io4_cfg_read, io4_cfg_write
;      small window, adapter n      0x1000_0000 + (SW << 19) + (n << 16), 64 KiB; and once more at
;                                   0x4_0000_0000 + ..., where the IP21 and the IP25 have them: the
;                                   IO4 PROM's segment loader prints through those on an IP19 too
;      large window, adapter n      0x4_0000_0000 + (LW << 30) + (n << 27), 128 MiB
;  SW and LW are registers 1 and 0, which the PROM sets (to 1).  Adapter 0 has no small window; its
;  large one is the mapping RAM (8192 entries, one a doubleword: VME's DMA).
;
;      adapter 1   the EPC                        small window below, large window: the flash
;      adapter 2   the F chip of the graphics     with -G only (the second IO4: pipe 2's)
;      adapter 3   the F chip of a second pipe    with --pipes 2 or 3
;      adapter 4   the S1                         two WD33C95As
;      adapter 5   the Audio/Serial Option        with --aso: in the lower of the two mezzanine
;                                                 places (6 is the upper one)
;
;  A PIO to an adapter that isn't there sets EBUSERROR bit 3; an error on top of another sets bit 0
;  too; each new one sends the vector in INTRVECTOR while INTRMASK has bit 1 (the IP19 PROM's test,
;  0xbfc0f260 on, wants exactly that).  A read gets a bus error, a write nothing.
;
;  The EPC's small window (epc.h 52-145).  Its registers are doublewords with the value in the low
;  half, so a 32-bit access at +4 is the same; the byte devices behind it are at +7:
;      0x2000   the Ethernet address PROM          0x3000   the DS1397 clock and 4 KiB of NVRAM
;      0x4000   DUART0: keyboard (A), mouse (B)    0x5000   DUART1: ttyd3 (A), ttyd2 (B)
;      0x6000   DUART2: ttyd1, the console (A), ttyd4 (B)
;      0x7000 - 0x9000  the parallel port, the Ethernet's transceiver, the external interrupts
;      0xa000   its own registers: interrupts, the Ethernet's and the parallel port's DMA, errors
;
;  Its interrupts.  Eight sources, each with a line, an enable bit (IMSET sets, IMRST clears, ISTAT
;  shows them) and a vector register.  A source whose line and enable are both on sends its vector
;  once and turns its enable off; software turns it on again when it has served it (INFERRED from
;  every handler of IRIX's: docs/ip19.md "The EPC's interrupts").
;
;  Time: the Ebus's clock (ip19_rtc), so cycles until the operating system's clock runs, then the
;  host's time.  The serial ports send at once; nothing waits for a character's time, only the
;  transmitter's interrupt for the CPU that wrote (scc_empty).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%define ARRAYS onyx                               ; (its arrays': mem.inc)

default rel
bits 64

global io4_cfg_read, io4_cfg_write, io4_read, io4_write, io4_write_word, io4_tick_all, io4_due
global io4_reset, io4_flash_load, io4_dma_error, epc_line, g_io4_nvram
global io4_duart_rx, io4_duart_rx_pending, io4_map, io4_setup, io4_pipe
global scc_tick, scc_waits                        ; (sys/ip19.asm ct_thread)
extern ip19_int, ip19_rtc, ip19_dev_at, ip19_to_me, ip19_gone_on
extern s1_read, s1_write, s1_reset, s1_tick
extern epcnet_read, epcnet_write, epcnet_reset, epcnet_tick, epcnet_due
extern lance_idprom                               ; (sys/lance.asm: the station address, --mac's or ours)
extern fcg_read, fcg_write, fcg_reset, g_fcg, g_npipes
extern aso_read, aso_read_gio, aso_write, aso_write_gio, aso_reset, aso_tick, aso_due, g_aso
                                                  ; (sys/aso.asm)
extern ip19_irixfix_board                         ; (sys/irixfix.asm)
extern rtc_date, rtc_days, rtc_set_date, rtc_to_second, rtc_ahead
extern rtc_host                                   ; (sys/ip19.asm: the guest's clock runs)
extern kbd_tx

BERR            equ -1
IA_REV          equ 3                             ; the IA chip's revision (2 or less: the kernel's
                                                  ; workaround for old ones, 6.5.5)
ADAP_EPC        equ 0x0e                          ; IODEV's adapter types (io4.h 51-58)
ADAP_SCSI       equ 0x0d
ADAP_FCHIP      equ 0x0f
ADAP_DANG       equ 0x2b
FCG_ADAP        equ 2                             ; an IO4's first RealityEngine2's adapter; its
                                                  ; second's is the next (sys/fcg.asm)
FCG_INTR_DST    equ 0x9800                        ; its register for the interrupts' destination
IO4_MAX         equ 2                             ; IO4 boards at most: two with three pipes
EBE_NOADAP      equ 0x08                          ; EBUSERROR: a PIO to an adapter that isn't there
EBE_NOANSWER    equ 0x24                          ;   nobody answered the IA's address
EBE_MORE        equ 0x01                          ;   an error while one was held

; the EPC's interrupt sources (epc.h 92-100)
EPCI_DUART0     equ 0
EPCI_DUART12    equ 1
EPCI_NET        equ 2
EPCI_PROF       equ 3
EPCI_PPORT      equ 5
; its registers, as doubleword indices from 0xa000
EPR_ISTAT       equ 0x100 / 8
EPR_IMSET       equ 0x108 / 8
EPR_IMRST       equ 0x110 / 8
EPR_IID0        equ 0x118 / 8                     ; source n's vector: EPR_IID0 + n
EPR_PRST        equ 0x400 / 8
EPR_PRSTSET     equ 0x408 / 8
EPR_PRSTCLR     equ 0x410 / 8
EPR_IERR        equ 0x418 / 8
EPR_IERRC       equ 0x420 / 8

; a channel of a Z85130 (docs/ip19.md "The serial ports")
struc scc_t
  .wr:      resb 16                               ; the write registers as written
  .wr7p:    resb 1                                ; WR7' (written through 7 while WR15 bit 0 is on)
  .ptr:     resb 1                                ; the register the next control access is for
  .rxn:     resb 1                                ; characters in the receive FIFO, the oldest first
  .rxip:    resb 1                                ; interrupt pending: receive, transmit
  .txip:    resb 1
  .pad:     resb 3
  .rx:      resb 8
  .txat:    resq 1                                ; the transmitter's interrupt waits for the CPU that
                                                  ; set it off (scc_empty): the bus clock then; 0: none
  .txby:    resq 1                                ; that CPU, a node_t,
  .txnow:   resq 1                                ; and its cycle then
endstruc
SCC_FIFO        equ 8
SCC_BIT         equ 4960                          ; a bit at 9600 baud, 104 us, in bus clocks of 21 ns
SCC_LATEST      equ 476190                        ; 10 ms

; an IO4 board: its IA's registers and errors, which pipes are behind its F chips, its map RAM
struc io4_t
  .ia:      resd 64                               ; the IA's registers
  .ebuserr: resd 1                                ; EBUSERROR, IBUSERROR (a reset clears .ia and these)
  .ibuserr: resd 1
  .pipe0:   resd 1                                ; the pipe at its adapter 2 (its place in g_pipes),
  .npipes:  resd 1                                ;   and how many it has, at adapters 2 and 3
  .mapram:  resd 8192
endstruc

section .bss
alignb 64
io4s_ptr:    array io4_t_size * IO4_MAX           ; the IO4s, the master's first
alignb 64
io4_n:       resd 1                               ; how many (io4_setup)
epc_en:      resd 1                               ; the EPC's interrupt enables and lines, a bit a
epc_ln:      resd 1                               ; source
ep:          resd 512                             ; the EPC's registers (0xa000 on)
scc:         resb 6 * scc_t_size                  ; DUART0 A, B, DUART1 A, B, DUART2 A, B
scc_by:      resq 1                               ; the CPU, a node_t, that writes a register (io4_write)
scc_waits:   resq 1                               ; the CPU that a transmitter's interrupt waits for, the
                                                  ; latest if there are more; 0: none
; the DS1397
rtc_ix:      resd 1                               ; the register its index port points at
rtc_page:    resd 1                               ; the NVRAM page
rtc_set:     resd 1                               ; 1: the registers below hold a time being set
rtc_pf:      resd 1                               ; register C's flags
rtc_wd:      resd 1                               ; the day of the week less the date's, 0-6
alignb 8
rtc_next:    resq 1                               ; the bus clock of the next periodic interrupt
rtc_set_at:  resq 1                               ; the bus clock a time was last written at
rtc_sec:     resq 1                               ; the second last seen (register C's UF)
rtc_taps:    resq 1                               ; the periodic tap's edges at the last look (its PF)
rtc_cpu_at:  resq 1                               ; CPU 0's cycle when the guest last read the time,
rtc_dev_at:  resq 1                               ; and the device clock (rtc_step)
pp_end:      resq 1                               ; the bus clock a parallel port transfer ends at; 0: none
rtc_r:       resb 64                              ; the registers (0-9 only while rtc_set)
alignb 16
g_io4_nvram: resb 4096
flash_cmd:   resd 2                               ; a bank's command state (0: reading)
flash_ptr:   array 1 << 20                        ; as the bus has it: big-endian bytes

section .rdata
align 4
ia_mask:                                          ; what of the IA's registers can be written
  dd 0x3ff, 0x1fffff, 0xffffffff, 0xffff, 0xff, 0, 0, 0      ; LW, SW, ADAP, INTRVECTOR, GFXCOMMAND
  dd 0, 0, 0, 0, 0, 0, 1, 0xfffff                             ; ..., RESET, ENDIAN, ETIMEOUT
  dd 0xfffff, 3, 0, 0, 0, 0, 0, 0, 0, 0                       ; RTIMEOUT, INTRMASK, the cache tags
rtc_rates:                                        ; register A's rate -> periods a second (DS1287)
  dw 0, 256, 128, 8192, 4096, 2048, 1024, 512, 256, 128, 64, 32, 16, 8, 4, 2

section .text

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The board
; ════════════════════════════════════════════════════════════════════════════════════════════════

; void io4_setup(u32 boards ecx): how many IO4s the machine has, 1 or 2, and which pipes are on
; each: on the master pipes 0 and 1 (as many as there are, with -G), on the second the rest.  Once,
; before the first io4_reset (sys/ip19.asm ip19_setup, when g_fcg and g_npipes are known)
io4_setup:
  mov [io4_n], ecx
  xor eax, eax                                    ; the pipes behind F chips
  cmp dword [g_fcg], 0
  je .some
  mov eax, [g_npipes]
.some:
  mov rdx, [io4s_ptr]
  and dword [rdx + io4_t.pipe0], 0
  mov r8d, 2
  cmp eax, r8d
  cmovb r8d, eax
  mov [rdx + io4_t.npipes], r8d
  sub eax, r8d
  mov dword [rdx + io4_t_size + io4_t.pipe0], 2
  mov [rdx + io4_t_size + io4_t.npipes], eax
  ret

; u32 io4_pipe(u32 window ecx, u32 adapter edx) -> eax: the pipe behind that adapter of the IO4 with
; that large window, -1: none (a write gatherer's WGDST names its FCG so: sys/fcg.asm fcg_store).
; With one IO4 the window isn't looked at.  Clobbers r8.
io4_pipe:
  mov r8, [io4s_ptr]
  cmp dword [io4_n], 2
  jb .board
  mov eax, [r8 + io4_t_size + io4_t.ia + 0*4]
  and eax, 7
  cmp eax, ecx
  jne .board
  add r8, io4_t_size
.board:
  lea eax, [rdx - FCG_ADAP]
  cmp eax, [r8 + io4_t.npipes]
  jae .none
  add eax, [r8 + io4_t.pipe0]
  ret
.none:
  mov eax, -1
  ret

; void io4_reset(): every IO4 as its reset leaves it
io4_reset:
  push rbx
  sub rsp, 32
  xor ebx, ebx
.board:
  mov ecx, ebx
  call io4_reset_one
  inc ebx
  cmp ebx, [io4_n]
  jb .board
  BACK 32, rbx

; void io4_reset_one(u32 board ecx): an IO4 as its reset leaves it: its IA's registers and errors,
; its F chips and the pipes behind them, and on the master the EPC with its serial ports, the S1, the
; Ethernet and the Audio/Serial Option (the map RAM, the flash, the NVRAM and the clock stay)
io4_reset_one:
  push rbx
  push rdi
  sub rsp, 40
  mov ebx, ecx
  imul eax, ecx, io4_t_size
  mov rdi, [io4s_ptr]
  add rdi, rax
  mov rdx, rdi
  xor eax, eax
  mov ecx, 64 + 2                                 ; (.ia, .ebuserr and .ibuserr)
  rep stosd
  mov ecx, [rdx + io4_t.pipe0]
  mov edx, [rdx + io4_t.npipes]
  call fcg_reset                                  ; (its first pipe, how many)
  test ebx, ebx
  jnz .out
  xor eax, eax
  mov [epc_en], eax
  mov [epc_ln], eax
  mov [pp_end], rax
  lea rdi, [ep]
  mov ecx, 512
  rep stosd
  lea rdi, [scc]
  mov ecx, 6 * scc_t_size
  rep stosb
  mov [rtc_pf], eax
  and qword [flash_cmd], 0
  and byte [rtc_r + 11], 0x8f                     ; (register B: the interrupt enables)
  cmp byte [rtc_r + 10], 0                        ; a new clock chip: the oscillator on, 24 hours,
  jne .rtc                                        ; binary
  mov byte [rtc_r + 10], 0x20
  mov byte [rtc_r + 11], 0x06
.rtc:
  call s1_reset
  call epcnet_reset
  cmp dword [g_aso], 0
  jl .out
  call aso_reset
.out:
  add rsp, 40
  pop rdi
  pop rbx
  ret

; u32 io4_cfg_read(u32 register ecx, u32 board edx): a configuration register.  Clobbers r8.
io4_cfg_read:
  and ecx, 63
  imul edx, edx, io4_t_size
  mov r8, [io4s_ptr]
  add r8, rdx
  cmp ecx, 1
  je .rev
  cmp ecx, 5
  je .iodev0
  cmp ecx, 6
  je .iodev1
  cmp ecx, 7
  je .ib
  cmp ecx, 8
  je .ibc
  cmp ecx, 9
  je .eb
  cmp ecx, 10
  je .ebc
  mov eax, [r8 + io4_t.ia + rcx*4]
  ret
.rev:                                             ; REVTYPE: type 3, the IA's revision, and from
  mov eax, [r8 + io4_t.ia + 1*4]                  ; bit 8 what was written here (the small
  shl eax, 8                                      ; window's number)
  or eax, IA_REV << 4 | 3
  ret
.iodev0:                                          ; adapters 0-3, a byte each, the first one lowest:
  xor eax, eax                                    ; the master's EPC at 1, F chips at 2 and 3
  test edx, edx
  jnz .fchips
  mov eax, ADAP_EPC << 8
.fchips:
  mov ecx, [r8 + io4_t.npipes]
  test ecx, ecx
  jz .iodev
  or eax, ADAP_FCHIP << 16
  cmp ecx, 2
  jb .iodev
  or eax, ADAP_FCHIP << 24
.iodev:
  ret
.iodev1:                                          ; adapters 4-7: the master's S1 at 4, and the
  xor eax, eax                                    ; Audio/Serial Option's DANG at 5 or 6
  test edx, edx
  jnz .iodev
  mov eax, ADAP_SCSI
  mov ecx, [g_aso]
  test ecx, ecx
  js .iodev
  lea ecx, [rcx*8 - 4*8]
  mov edx, ADAP_DANG
  shl edx, cl
  or eax, edx
  ret
.ib:
  mov eax, [r8 + io4_t.ibuserr]
  ret
.ibc:
  xor eax, eax
  xchg eax, [r8 + io4_t.ibuserr]
  ret
.eb:
  mov eax, [r8 + io4_t.ebuserr]
  ret
.ebc:
  xor eax, eax
  xchg eax, [r8 + io4_t.ebuserr]
  ret

; void io4_cfg_write(u32 register ecx, u64 value rdx, u32 board r8d)
io4_cfg_write:
  and ecx, 63
  cmp ecx, 0x1a
  jae .ret
  cmp ecx, 13                                     ; RESET
  je .reset
  imul r8d, r8d, io4_t_size
  mov r9, [io4s_ptr]
  add r9, r8
  lea rax, [ia_mask]
  mov eax, [rax + rcx*4]
  test eax, eax
  jz .ret
  and eax, edx
  mov [r9 + io4_t.ia + rcx*4], eax
.ret:
  ret
.reset:
  test edx, 1
  jz .ret
  mov ecx, r8d
  jmp io4_reset_one

; void io4_dma_error(u64 pa rcx, u32 bytes r8d, u32 adapter r9d, u32 edx = 1 into memory): a device's
; DMA where there is no memory: no board answers the IA.  EBUSERROR bits 5 and 2, and the sticky bit
; when more than one line of 128 bytes is concerned; the address and what it was in EBUSERROR1 and 2
; (everror.h); the IO4's error interrupt.  SGI's field ide, scsi_dmaintr, makes it on purpose.  The
; devices that do DMA by physical addresses are the master's.  Clobbers the volatile registers.
io4_dma_error:
  mov r10, [io4s_ptr]
  cmp dword [r10 + io4_t.ebuserr], 0
  jne .held
  mov [r10 + io4_t.ia + 0x0b*4], ecx
  mov rax, rcx
  shr rax, 32
  movzx eax, al
  shl r9d, 16
  or eax, r9d
  mov ecx, 1 << 22                                ; a DMA read, or
  mov r11d, 1 << 20                               ; a DMA write
  test edx, edx
  cmovnz ecx, r11d
  or eax, ecx
  mov [r10 + io4_t.ia + 0x0c*4], eax
.held:
  mov ecx, EBE_NOANSWER
  cmp r8d, 128
  jbe .one
  or ecx, EBE_MORE
.one:
  mov rdx, [io4s_ptr]                             ; the master IO4's: goes on in io4_error_at

; void io4_error_at(u32 EBUSERROR bits ecx, io4_t *rdx): an error latched in that IO4, and its
; interrupt
io4_error_at:
  mov eax, [rdx + io4_t.ebuserr]
  test eax, eax
  jz .first
  or ecx, EBE_MORE
.first:
  or eax, ecx
  mov [rdx + io4_t.ebuserr], eax
  test dword [rdx + io4_t.ia + 0x11*4], 2
  jz .ret
  mov ecx, [rdx + io4_t.ia + 3*4]
  jmp ip19_int
.ret:
  ret

; ── the windows ─────────────────────────────────────────────────────────────────────────────────

; WHERE: rdx = pa.  Out: r11 = the IO4 whose window it is (its io4_t), eax = the adapter, r10d = the
; offset in its window; jumps to %1 for a large window, %2 when no IO4 has the window, else goes on
; (a small one).  Clobbers rcx.
%macro WHERE 2
  mov r11, [io4s_ptr]
  mov rax, rdx
  shr rax, 30
  test eax, 16                                    ; pa 0x4_0000_0000 and up?
  jz %%small
  and eax, 7                                      ; (its window, pa 32:30)
  jz %%small                                      ; 0: the small windows once more
  mov ecx, [r11 + io4_t.ia + 0*4]
  and ecx, 7
  cmp eax, ecx
  je %%large
  cmp dword [io4_n], 2                            ; (the second IO4's?)
  jb %2
  add r11, io4_t_size
  mov ecx, [r11 + io4_t.ia + 0*4]
  and ecx, 7
  cmp eax, ecx
  jne %2
%%large:
  mov r10d, edx
  and r10d, 0x07ffffff
  mov eax, edx
  shr eax, 27
  and eax, 7
  jmp %1
%%small:
  mov eax, edx
  shr eax, 19
  movzx eax, al                                   ; the window (0x1000_0000 + window << 19)
  test eax, eax                                   ; (0: not set up yet)
  jz %2
  mov ecx, [r11 + io4_t.ia + 1*4]
  and ecx, 15
  cmp eax, ecx
  je %%found
  cmp dword [io4_n], 2
  jb %2
  add r11, io4_t_size
  mov ecx, [r11 + io4_t.ia + 1*4]
  and ecx, 15
  cmp eax, ecx
  jne %2
%%found:
  mov eax, edx
  shr eax, 16
  and eax, 7
  movzx r10d, dx
%endmacro

; io4_read(node_t *rcx, u64 pa rdx, u32 words r8d) → rax = the doubleword, edx = 0; or edx = BERR,
; eax = the bit of the CPU's ERTOIP it leaves (everest.h): nobody has the address, or this board drops
; the access.  (The words the CPU asked for matter only to the graphics adapter and the GIO bus.)
io4_read:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  WHERE .large, .none
  mov ecx, r10d
  mov r9, [io4s_ptr]
  cmp r11, r9
  jne .gfx                                        ; (the second IO4 has graphics alone)
  cmp eax, 1
  je .epc
  cmp eax, 4
  je .s1
  cmp eax, [g_aso]
  je .aso
.gfx:
  cmp dword [g_fcg], 0                            ; (a machine without graphics)
  je .noadap
  sub eax, FCG_ADAP
  cmp eax, [r11 + io4_t.npipes]
  jae .noadap
  add eax, [r11 + io4_t.pipe0]
  mov edx, eax
  call fcg_read                                   ; (offset, pipe, words)
  jmp .ok64
.noadap:
  mov ecx, EBE_NOADAP
  mov rdx, r11
  call io4_error_at
  mov eax, ERT_DROPPED
  mov edx, BERR
  jmp .out
.none:
  mov eax, ERT_ADDR_ERR
  mov edx, BERR
  jmp .out
.epc:
  call epc_read
  jmp .ok
.s1:
  call s1_read
  jmp .ok
.aso:
  call aso_read                                   ; (offset, words)
  jmp .ok64
.large_aso:
  mov r9, [io4s_ptr]
  cmp r11, r9
  jne .gfx
  call aso_read_gio                               ; (offset, words)
  jmp .ok64
.large:
  mov ecx, r10d
  test eax, eax
  jz .map
  cmp eax, [g_aso]
  je .large_aso
  cmp eax, 1
  jne .gfx
  mov r9, [io4s_ptr]                              ; (the flash: the master's EPC's)
  cmp r11, r9
  jne .noadap
  jmp .flash
.map:
  shr ecx, 3
  and ecx, 8191
  mov eax, [r11 + io4_t.mapram + rcx*4]
  jmp .ok
.flash:
  call flash_read
  jmp .ok64
.ok:
  mov eax, eax
.ok64:
  xor edx, edx
.out:
  BACK 32, rbx

; u32 io4_write(node_t *rcx, u64 pa rdx, u64 value r8, u32 be r9d): pa either word of the
; doubleword.  Returns 0, or ERTOIP's bit as io4_read does.
io4_write:
  sub rsp, 40
  mov [scc_by], rcx
  WHERE .large, .none
  mov ecx, r10d
  mov rdx, r8
  mov r10, [io4s_ptr]
  cmp r11, r10
  jne .noadap                                     ; (the second IO4 has graphics alone)
  cmp eax, 1
  je .epc
  cmp eax, 4
  je .s1
  cmp eax, [g_aso]
  je .aso
.noadap:                                          ; (a graphics adapter's windows, the Audio/Serial
                                                  ; Option's GIO bus: io4_write_word)
  mov ecx, EBE_NOADAP
  mov rdx, r11
  call io4_error_at
  mov eax, ERT_DROPPED
  jmp .err
.none:
  mov eax, ERT_ADDR_ERR
  jmp .err
.epc:
  call epc_write
  jmp .out
.s1:
  call s1_write
  jmp .out
.aso:
  call aso_write                                  ; (offset, value: a register of its DANG's)
  jmp .out
.large:
  mov ecx, r10d
  mov rdx, r8
  test eax, eax
  jz .map
  cmp eax, 1
  jne .noadap
  mov r10, [io4s_ptr]                             ; (the flash: the master's EPC's)
  cmp r11, r10
  jne .noadap
  jmp .flash
.map:
  shr ecx, 3
  and ecx, 8191
  mov [r11 + io4_t.mapram + rcx*4], edx
  jmp .out
.flash:
  mov r8d, r9d
  call flash_write
.out:
  xor eax, eax
.err:
  add rsp, 40
  ret

; u32 io4_write_word(node_t *rcx, u64 pa rdx, u32 data r8d, u32 be r9d): 1 if the address is a graphics
; adapter's or on the Audio/Serial Option's GIO bus, which take words one by one, and that has taken
; this one; 0: another register's, for the caller to put together (sys/ip19.asm node_bus_write).  pa is
; in a small window or a large one, be the byte lanes written.
io4_write_word:
  cmp dword [g_fcg], 0
  jne .look
  cmp dword [g_aso], 0
  jl .no
.look:
  mov [rsp + 8], rcx                              ; (in its caller's 32 bytes)
  WHERE .large, .no
  mov ecx, 1                                      ; (1: a small window)
  cmp eax, [g_aso]
  jne .fchip
  test r10d, 0x8000                               ; the lower half is the DANG's own registers
  jz .no
.aso:
  mov rax, [io4s_ptr]                             ; (it is on the first IO4)
  cmp r11, rax
  jne .no
  mov edx, r8d
  mov r8d, r9d
  mov r9d, ecx
  mov ecx, r10d
  sub rsp, 40
  call aso_write_gio                              ; (offset, word, its lanes, the small window)
  add rsp, 40
  mov eax, 1
  ret
.large:
  xor ecx, ecx
  cmp eax, [g_aso]
  je .aso
.fchip:
  sub eax, FCG_ADAP
  cmp eax, [r11 + io4_t.npipes]                   ; (none without graphics: io4_setup)
  jae .no
  add eax, [r11 + io4_t.pipe0]
  sub rsp, 56
  cmp r10d, FCG_INTR_DST                          ; (the driver sets the board up: its own code gets
  je .start                                       ; its fix, sys/irixfix.asm)
.write:
  mov ecx, r10d
  mov edx, eax
  call fcg_write                                  ; (offset, pipe, word)
  add rsp, 56
  mov eax, 1
  ret
.start:
  mov [rsp + 32], eax
  mov [rsp + 36], r10d
  mov [rsp + 40], r8d
  mov rcx, [rsp + 56 + 8]
  call ip19_irixfix_board
  mov eax, [rsp + 32]
  mov r10d, [rsp + 36]
  mov r8d, [rsp + 40]
  jmp .write
.no:
  xor eax, eax
  ret

; u64 io4_map(u64 address rcx, u32 pipe edx) → rax = the physical address of a pipe's F chip's DMA
; address (34 bits: the map RAM's slice in 33:32, which the adapter gives; the address), or -1 where
; the map has nothing.  The map RAM is that of the pipe's IO4.  Its entry is for 2 MiB: with bit 31
; the place of a table of 512 words in memory, a page of 4 KiB each, as IRIX has them; without it the
; 2 MiB's own place (docs/ip19.md "The IO4").  Clobbers r9, r10.
io4_map:
  mov r10, [io4s_ptr]
  cmp dword [io4_n], 2
  jb .board
  cmp edx, [r10 + io4_t_size + io4_t.pipe0]
  jb .board
  add r10, io4_t_size
.board:
  mov r9, rcx
  shr r9, 21
  and r9d, 8191
  mov eax, [r10 + io4_t.mapram + r9*4]
  test eax, eax
  jz .nowhere
  js .table
  shl rax, 11
  and ecx, 0x1fffff
  or rax, rcx
  ret
.table:
  and eax, 0x3fffffff
  shl rax, 11
  mov r9d, ecx
  shr r9d, 12
  and r9d, 511
  lea rax, [rax + r9*4]
  cmp rax, [g_ram_size]
  jae .nowhere
  mov r9, [g_ram]
  mov eax, [r9 + rax]
  test eax, eax
  jz .nowhere
  shl rax, 12
  and ecx, 0xfff
  or rax, rcx
  ret
.nowhere:
  mov rax, -1
  ret

; void io4_tick_all(): what time does, every round
io4_tick_all:
  push rbx
  sub rsp, 32
  mov rcx, [g_node]
  call ip19_rtc
  mov rbx, rax
  mov rcx, rax
  call rtc_tick
  mov rax, [pp_end]
  test rax, rax
  jz .nopp
  cmp rbx, rax
  jb .nopp
  and qword [pp_end], 0                           ; the parallel port's transfer is over
  mov eax, [ep + 0x310/8*4]
  mov [ep + 0x318/8*4], eax
  mov ecx, EPCI_PPORT
  mov edx, 1
  call epc_line
.nopp:
  call s1_tick
  mov rcx, rbx
  call scc_tick
  mov rcx, rbx
  call epcnet_tick
  mov rcx, rbx
  call aso_tick
  BACK 32, rbx

; u64 io4_due(): the device clock (g_dev_now) of the next thing it raises by itself; all ones: none
io4_due:
  sub rsp, 40
  call epcnet_due
  mov [rsp + 32], rax
  call aso_due
  cmp rax, [rsp + 32]
  jae .noaso
  mov [rsp + 32], rax
.noaso:
  test byte [rtc_r + 11], 0x40                    ; the periodic interrupt on?
  jz .none
  mov rcx, [rtc_next]
  call ip19_dev_at
  cmp rax, [rsp + 32]
  jae .none
  mov [rsp + 32], rax
.none:
  test byte [rtc_r + 11], 0x30                    ; the alarm's, the update's: the next second
  jz .nosec
  call rtc_to_second
  add rax, [g_dev_now]
  cmp rax, [rsp + 32]
  jae .nosec
  mov [rsp + 32], rax
.nosec:
  mov rcx, [pp_end]                               ; the parallel port's transfer
  test rcx, rcx
  jz .nopp
  call ip19_dev_at
  cmp rax, [rsp + 32]
  jae .nopp
  mov [rsp + 32], rax
.nopp:
  mov rcx, -1                                     ; the first of the transmitters' interrupts
  lea r10, [scc]
  mov edx, 6
.port:
  mov rax, [r10 + scc_t.txat]
  dec rax                                         ; (none: all ones)
  cmp rax, rcx
  cmovb rcx, rax
  add r10, scc_t_size
  dec edx
  jnz .port
  inc rcx
  jz .noport
  add rcx, SCC_BIT                                ; (looked at again then; past that each pass looks)
  call ip19_dev_at
  cmp rax, [g_dev_now]
  je .noport
  cmp rax, [rsp + 32]
  jae .noport
  mov [rsp + 32], rax
.noport:
  mov rax, [rsp + 32]
  add rsp, 40
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The flash PROMs (epc.h 81: the low 512 KiB at 0 of the EPC's large window, the high at 0x100000)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; Each bank is two byte-wide 256K x 8 chips (Am28F020 or Intel's 28F020), read and written as
; halfwords.  What a program of them writes: 0x20 twice erases, 0x40 then the data programs, 0xa0
; and 0xc0 verify (they read the byte), 0x90 the chips' IDs, 0 and 0xff reading.

; void io4_flash_load(u8 *file rcx, u32 bytes edx): roms/io4prom.bin, the file SGI's flashio takes:
; what the flash holds once flashio has programmed it (6.5.5: the header at 0 with
; another magic number, the segment table at 0x100, the segments at 0x1000)
io4_flash_load:
  push rsi
  push rdi
  mov rsi, rcx
  mov r8d, edx
  mov rdi, [flash_ptr]
  or eax, -1
  mov ecx, (1 << 20) / 4
  rep stosd
  cmp r8d, 0x320
  jb .out
  mov r9, rsi
  mov rdi, [flash_ptr]
  mov ecx, 24                                     ; evpromhdr_t
  rep movsb
  mov rdi, [flash_ptr]
  mov dword [rdi], 0x344b464a                     ; "JFK4" (PROM_MAGIC) for "JKSW" (PROM_NEWMAGIC)
  lea rsi, [r9 + 0x18]                            ; seginfo_t
  add rdi, 0x100
  mov ecx, 0x308
  rep movsb
  lea rsi, [r9 + 0x320]
  mov rdi, [flash_ptr]
  add rdi, 0x1000
  mov ecx, r8d
  sub ecx, 0x320
  cmp ecx, (1 << 20) - 0x1000
  jbe .fits
  mov ecx, (1 << 20) - 0x1000
.fits:
  rep movsb
.out:
  pop rdi
  pop rsi
  ret

; flash_at: ecx = the window's offset → ecx = the flash's, edx = the bank
%macro FLASH_AT 0
  mov edx, ecx
  shr edx, 20
  and edx, 1
  mov eax, edx
  shl eax, 19
  and ecx, 0x7ffff
  or ecx, eax
%endmacro

; flash_read(ecx = offset) → rax = the doubleword
flash_read:
  FLASH_AT
  lea rax, [flash_cmd]
  mov eax, [rax + rdx*4]
  cmp eax, 0x9090
  je .id
  and ecx, ~7
  mov rax, [flash_ptr]
  mov rax, [rax + rcx]
  bswap rax
  ret
.id:                                              ; the makers' and the parts' numbers: AMD's
  mov rax, 0x01012a2a01012a2a
  ret

; flash_write(ecx = offset of either word, rdx = data, r8d = be): a halfword (the only size the
; flash takes) in the word's high or low half
flash_write:
  mov r9, rdx
  mov eax, r8d
  cmp eax, 12                                     ; the word's first halfword (host lanes 3, 2)
  je .first
  cmp eax, 3
  jne .ret
  add ecx, 2
  jmp .half
.first:
  shr r9d, 16
.half:
  FLASH_AT
  lea r10, [flash_cmd]
  lea r10, [r10 + rdx*4]
  mov r11, [flash_ptr]
  add r11, rcx                                    ; the halfword in the flash, big-endian
  movzx r9d, r9w
  mov eax, [r10]
  cmp eax, 0x4040                                 ; the data after a program command: bits can only
  jne .cmd                                        ; go to 0
  mov eax, r9d
  rol ax, 8
  and [r11], ax
  mov dword [r10], 0
  ret
.cmd:
  cmp r9d, 0x2020
  jne .set
  cmp eax, 0x2020                                 ; the second one: the whole bank, to ones
  jne .set
  and dword [r10], 0
  push rdi
  shl edx, 19
  mov rdi, [flash_ptr]
  add rdi, rdx
  mov ecx, (1 << 19) / 4
  mov eax, -1
  rep stosd
  pop rdi
  ret
.set:
  mov [r10], r9d
.ret:
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The EPC
; ════════════════════════════════════════════════════════════════════════════════════════════════

; void epc_line(u32 source ecx, u32 on edx): an interrupt source's line
epc_line:
  mov eax, 1
  shl eax, cl
  test edx, edx
  jz .off
  or [epc_ln], eax
  jmp epc_send
.off:
  not eax
  and [epc_ln], eax
  ret

; epc_send(): the vector of every source whose line and enable are on, the enable off with it
epc_send:
  mov eax, [epc_ln]
  and eax, [epc_en]
  jz .ret
  push rbx
  sub rsp, 32
  mov ebx, eax
.next:
  bsf ecx, ebx
  jz .out
  btr ebx, ecx
  btr dword [epc_en], ecx
  lea rax, [ep + EPR_IID0*4]
  mov ecx, [rax + rcx*4]
  call ip19_int
  jmp .next
.out:
  add rsp, 32
  pop rbx
.ret:
  ret

; u32 epc_read(u32 offset ecx): a doubleword of the small window
epc_read:
  mov eax, ecx
  shr eax, 12
  cmp eax, 10
  je .regs
  cmp eax, 3
  je .rtc
  cmp eax, 4
  jb .low
  cmp eax, 6
  jbe scc_read
  cmp eax, 8
  je epcnet_read                                  ; the transceiver, the collision counters
  xor eax, eax                                    ; (the parallel port's and the external
  ret                                             ; interrupts' registers)
.low:
  cmp eax, 2
  je .mac
  xor eax, eax
  ret
.mac:                                             ; the Ethernet address, the last byte first, a byte
  shr ecx, 4                                      ; each 16 (lance_idprom has them in that order)
  and ecx, 7
  xor eax, eax
  cmp ecx, 6
  jae .nomac
  lea rax, [lance_idprom]
  movzx eax, byte [rax + rcx]
.nomac:
  ret
.rtc:
  mov eax, ecx
  shr ecx, 3
  and ecx, 31
  shr eax, 8
  and eax, 15
  jz .nv                                          ; a byte of the page
  cmp eax, 1
  je .page
  cmp eax, 2
  jne .zero
  test ecx, ecx
  jnz rtc_read
  mov eax, [rtc_ix]
  ret
.page:
  mov eax, [rtc_page]
  ret
.nv:
  mov eax, [rtc_page]
  shl eax, 5
  add eax, ecx
  lea rdx, [g_io4_nvram]
  movzx eax, byte [rdx + rax]
  ret
.zero:
  xor eax, eax
  ret
.regs:
  shr ecx, 3
  and ecx, 511
  cmp ecx, 0x200 / 8
  jb .own
  cmp ecx, 0x300 / 8
  jb epcnet_read_reg
.own:
  cmp ecx, EPR_ISTAT
  je .istat
  cmp ecx, EPR_IMSET                              ; (ide reads it, and writes it back)
  je .istat
  cmp ecx, EPR_IERRC
  je .zero
  lea rdx, [ep]
  mov eax, [rdx + rcx*4]
  ret
.istat:
  mov eax, [epc_en]
  ret
epcnet_read_reg:
  lea ecx, [rcx*8 + 0xa000]
  jmp epcnet_read

; void epc_write(u32 offset ecx, u64 value rdx)
epc_write:
  mov eax, ecx
  shr eax, 12
  cmp eax, 10
  je .regs
  cmp eax, 3
  je .rtc
  cmp eax, 4
  jb .ret
  cmp eax, 6
  jbe scc_write
  cmp eax, 8
  je epcnet_write
.ret:
  ret
.rtc:
  mov eax, ecx
  shr ecx, 3
  and ecx, 31
  shr eax, 8
  and eax, 15
  jz .nv
  cmp eax, 1
  je .page
  cmp eax, 2
  jne .ret
  test ecx, ecx
  jnz rtc_write
  and edx, 63
  mov [rtc_ix], edx
  ret
.page:
  and edx, 127
  mov [rtc_page], edx
  ret
.nv:
  mov eax, [rtc_page]
  shl eax, 5
  add eax, ecx
  lea rcx, [g_io4_nvram]
  mov [rcx + rax], dl
  ret
.regs:
  shr ecx, 3
  and ecx, 511
  cmp ecx, 0x200 / 8
  jb .own
  cmp ecx, 0x300 / 8
  jb .net
.own:
  cmp ecx, EPR_IMSET
  je .imset
  cmp ecx, EPR_IMRST
  je .imrst
  cmp ecx, EPR_ISTAT
  je .ret
  cmp ecx, EPR_PRSTSET
  je .prstset
  cmp ecx, EPR_PRSTCLR
  je .prstclr
  cmp ecx, EPR_PRST
  jae .ret                                        ; (the error registers: nothing to clear)
  cmp ecx, EPR_IID0 + 8
  jb .vector
  cmp ecx, 0x308 / 8                              ; PPBASEHI
  je .bits8
  cmp ecx, 0x310 / 8                              ; PPLEN
  je .bits12
  cmp ecx, 0x320 / 8                              ; PPCTRL
  je .ppctrl
  cmp ecx, 0x318 / 8                              ; PPCOUNT
  je .ret
  jmp .store
.vector:
  and edx, 0xffff
  jmp .store
.bits8:
  and edx, 0xff
  jmp .store
.bits12:
  and edx, 0xfff
.store:
  lea rax, [ep]
  mov [rax + rcx*4], edx
  ret
  ; The parallel port's control: bit 5 starts a transfer of PPLEN bytes, bit 6 the way in.  Nothing is
  ; connected: with bit 3 the EPC makes the printer's acknowledge itself and the bytes go out, each in
  ; the strobe's set-up, width and hold times (bits 31:24, 15:7, 23:16, us: epc.h); without it the
  ; transfer waits for a printer, and IRIX's driver for its time-out.  Bit 5 off takes the interrupt
  ; away (INFERRED: 6.5.5 and ide's epc_plptest clear it first)
.ppctrl:
  mov eax, [ep + 0x320/8*4]
  mov [ep + 0x320/8*4], edx
  test edx, 0x20
  jz .ppstop
  test eax, 0x20
  jnz .ret
  and dword [ep + 0x318/8*4], 0
  test edx, 0x40
  jnz .ret
  test edx, 8
  jz .ret
  mov eax, edx
  shr eax, 24
  mov ecx, edx
  shr ecx, 7
  and ecx, 511
  add eax, ecx
  shr edx, 16
  movzx edx, dl
  add eax, edx
  imul eax, [ep + 0x310/8*4]                      ; us
  imul rax, rax, 1000
  xor edx, edx
  mov ecx, 21
  div rcx                                         ; (a bus clock: 21 ns)
  push rax
  sub rsp, 32
  mov rcx, [g_node]
  call ip19_rtc
  add rsp, 32
  pop rcx
  add rax, rcx
  mov [pp_end], rax
  ret
.ppstop:
  and qword [pp_end], 0
  mov ecx, EPCI_PPORT
  xor edx, edx
  jmp epc_line
.imset:
  movzx edx, dl
  or [epc_en], edx
  jmp epc_send
.imrst:
  not edx
  and [epc_en], edx
  ret
.prstset:
  and edx, 0x3ff
  mov eax, [ep + EPR_PRST*4]
  or edx, eax
  jmp .prst
.prstclr:
  not edx
  mov eax, [ep + EPR_PRST*4]
  and edx, eax
.prst:                                            ; (edx = new, eax = old)
  mov [ep + EPR_PRST*4], edx
  mov r8d, eax                                    ; the Ethernet's part: its reset, the hold-off
  mov ecx, 0xa400
  jmp epcnet_write
.net:
  lea ecx, [rcx*8 + 0xa000]
  jmp epcnet_write

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The clock (a DS1397: a DS1287's registers)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; Registers 0-9 are the time and the alarm, A-D the control, 14-63 RAM.  The time is the machine's
; (sys/ds1216.asm: rtc_date), the year IRIX's way, years since 1970, two digits.  Writes of registers
; 0-9 are gathered (rtc_set) and set the clock when B's SET bit goes off, or else at the next access
; that isn't one, or a tick 10 ms later.  The day of the week is a counter of its own (rtc_wd).  Its
; three interrupts, periodic, alarm and update-ended, are one line.  SGI's field ide tests all of it
; (epc_rtcreg, epc_rtcinc, epc_rtcint: docs/ip19.md "SGI's diagnostics").

; rtc_step(): the guest looks at the time: it reads it, holds it still (B's SET bit) to read or to
; write it, or waits for the next second (register C, the alarm's and the update's interrupts).  On
; host time the chip keeps the host's seconds, but until the guest's clock runs the bus clock counts
; the CPU's cycles (sys/ip19.asm "Time"), dozens of times as fast.  IRIX's kernel waits 2 s by the one
; there for the other to move (6.5.5: init_timebase), and says "System time-of-day chip
; is not advancing" when it hasn't; the field ide holds the chip for each read and waits 1.5 s for an
; interrupt.  So between two looks up to RTC_STEP seconds of the bus clock apart the chip moves on as
; far as the bus clock did; a longer gap, or the guest's clock running, puts it back on the host's
; time.
RTC_STEP     equ 5
rtc_step:
  mov rax, [g_node]
  mov rax, [rax + node_t.cpu]
  mov rcx, [rax + r3k_t.now]                      ; (r4k_t.now: the same place)
  mov rdx, [g_dev_now]
  mov rax, rcx
  sub rax, [rtc_cpu_at]                           ; the cycles since
  mov r8, rdx
  sub r8, [rtc_dev_at]                            ; the host's, in the same unit
  mov [rtc_cpu_at], rcx
  mov [rtc_dev_at], rdx
  cmp dword [g_dev_host], 0
  je .none
  cmp dword [rtc_host], 0
  jne .none
  mov ecx, [g_cpu_hz]
  imul rcx, rcx, RTC_STEP
  cmp rax, rcx
  ja .none
  sub rax, r8
  jbe .ret
  add [rtc_ahead], rax
.ret:
  ret
.none:
  mov qword [rtc_ahead], 0
  ret

; rtc_load(): the time into rtc_r
rtc_load:
  push rbx
  push rsi
  sub rsp, 40
  call rtc_date                                   ; year << 40 | month << 32 | day << 24 | h:m:s
  mov rsi, rax
  lea rbx, [rtc_r]
  mov [rbx + 0], al                               ; seconds
  shr rax, 8
  mov [rbx + 2], al                               ; minutes
  shr rax, 8
  mov [rbx + 4], al                               ; hours
  shr rax, 8
  mov [rbx + 7], al                               ; day
  shr rax, 8
  mov [rbx + 8], al                               ; month
  shr rax, 8
  sub eax, 1970
  xor edx, edx
  mov ecx, 100
  div ecx
  mov [rbx + 9], dl
  mov rcx, rsi                                    ; the day of the week: 1 is Sunday
  shr rcx, 40
  mov rdx, rsi
  shr rdx, 32
  movzx edx, dl
  mov r8, rsi
  shr r8, 24
  movzx r8d, r8b
  call rtc_days
  add rax, 4                                      ; (1970-01-01 was a Thursday)
  mov ecx, [rtc_wd]
  add rax, rcx
  xor edx, edx
  mov ecx, 7
  div rcx
  inc edx
  mov [rbx + 6], dl
  BACK 40, rbx, rsi

; rtc_commit(): the time written becomes the clock's
rtc_commit:
  cmp dword [rtc_set], 0
  je .ret
  and dword [rtc_set], 0
  push rbx
  sub rsp, 32
  lea rbx, [rtc_r]
  movzx ecx, byte [rbx + 9]
  add ecx, 1970
  movzx edx, byte [rbx + 8]
  test edx, edx
  jnz .m
  inc edx
.m:
  movzx r8d, byte [rbx + 7]
  test r8d, r8d
  jnz .d
  inc r8d
.d:
  movzx r9d, byte [rbx + 4]
  shl r9d, 8
  mov r9b, [rbx + 2]
  shl r9d, 8
  mov r9b, [rbx + 0]
  call rtc_set_date
  movzx ebx, byte [rbx + 6]                       ; the day of the week written: how far it is from
  and dword [rtc_wd], 0                           ; the date's
  call rtc_load
  movzx eax, byte [rtc_r + 6]
  sub ebx, eax
  jns .wd
  add ebx, 7
.wd:
  mov [rtc_wd], ebx
  add rsp, 32
  pop rbx
.ret:
  ret

; a register's value between binary and what B's DM bit says (eax; clobbers ecx, edx)
%macro TO_DM 0
  test byte [rtc_r + 11], 4
  jnz %%bin
  xor edx, edx
  mov ecx, 10
  div ecx
  shl eax, 4
  or eax, edx
%%bin:
%endmacro
%macro FROM_DM 0
  test byte [rtc_r + 11], 4
  jnz %%bin
  mov edx, eax
  and edx, 15
  shr eax, 4
  imul eax, eax, 10
  add eax, edx
%%bin:
%endmacro

; u32 rtc_read(): the register at rtc_ix
rtc_read:
  mov ecx, [rtc_ix]
  cmp ecx, 10
  jae .ctl
  cmp dword [rtc_set], 0
  je .now
  test byte [rtc_r + 11], 0x80                    ; being set
  jnz .reg
  sub rsp, 40
  call rtc_commit
  add rsp, 40
.now:
  sub rsp, 40
  call rtc_step
  call rtc_load
  add rsp, 40
.reg:
  mov ecx, [rtc_ix]
  lea rdx, [rtc_r]
  movzx eax, byte [rdx + rcx]
  cmp ecx, 5                                      ; the alarm's: as written
  ja .dm
  test ecx, 1
  jnz .raw
  cmp ecx, 4
  jne .dm
  test byte [rtc_r + 11], 2                       ; the 12-hour way: 1-12, bit 7 the afternoon
  jnz .dm
  xor r8d, r8d
  cmp eax, 12
  jb .am
  sub eax, 12
  mov r8d, 0x80
.am:
  test eax, eax
  jnz .h12
  mov eax, 12
.h12:
  TO_DM
  or eax, r8d
  ret
.dm:
  TO_DM
  test ecx, ecx
  jnz .raw
  and eax, 0x7f                                   ; the seconds' bit 7 isn't there
.raw:
  ret
.ctl:
  cmp ecx, 12
  je .c
  cmp ecx, 13
  je .d
  lea rdx, [rtc_r]
  movzx eax, byte [rdx + rcx]
  ret
.d:                                               ; the battery is good
  mov eax, 0x80
  ret
.c:                                               ; the flags, which the read clears, and the line
  sub rsp, 40
  test byte [rtc_r + 11], 0x80
  jnz .held
  call rtc_second
.held:
  call rtc_edge
  mov eax, [rtc_pf]
  and dword [rtc_pf], 0
  movzx ecx, byte [rtc_r + 11]
  and ecx, 0x70
  test eax, ecx
  jz .noirq
  or eax, 0x80
.noirq:
  mov [rsp + 32], eax
  mov ecx, EPCI_PROF
  xor edx, edx
  call epc_line
  mov eax, [rsp + 32]
  add rsp, 40
  ret

; rtc_second(): register C's UF, a second has gone by since the last look, and AF, the time is the
; alarm's (register 0 the seconds, 1 their alarm, 2 and 3 the minutes, 4 and 5 the hours, 24 of them)
rtc_second:
  push rbx
  push rsi
  sub rsp, 40
  call rtc_step
  call rtc_date
  cmp rax, [rtc_sec]
  je .same
  mov [rtc_sec], rax
  or dword [rtc_pf], 0x10
  mov rbx, rax
  mov esi, 1
.part:
  lea rcx, [rtc_r]
  movzx eax, byte [rcx + rsi]
  cmp eax, 0xc0                                   ; (any will do)
  jae .match
  FROM_DM
  cmp al, bl
  jne .same
.match:
  shr rbx, 8
  add esi, 2
  cmp esi, 5
  jbe .part
  or dword [rtc_pf], 0x20
.same:
  BACK 40, rbx, rsi

; rtc_edge(): register C's PF, set by the divider's tap register A names whether or not its interrupt
; is on: an edge of it since the last look
rtc_edge:
  sub rsp, 40
  call rtc_period
  test rax, rax
  jz .out
  mov [rsp + 32], rax
  mov rcx, [g_node]
  call ip19_rtc
  xor edx, edx
  div qword [rsp + 32]
  cmp rax, [rtc_taps]
  je .out
  mov [rtc_taps], rax
  or dword [rtc_pf], 0x40
.out:
  add rsp, 40
  ret

; rtc_line(): the clock's interrupt: a flag of register C whose enable in B is on
rtc_line:
  movzx eax, byte [rtc_r + 11]
  and eax, [rtc_pf]
  xor edx, edx
  test eax, 0x70
  setnz dl
  mov ecx, EPCI_PROF
  jmp epc_line

; void rtc_write(edx = value): the register at rtc_ix
rtc_write:
  mov ecx, [rtc_ix]
  movzx edx, dl
  cmp ecx, 10
  jae .ctl
  push rbx
  sub rsp, 32
  mov ebx, edx
  cmp dword [rtc_set], 0
  jne .setting
  call rtc_step
  call rtc_load
  mov dword [rtc_set], 1
.setting:
  mov rcx, [g_node]
  call ip19_rtc
  mov [rtc_set_at], rax
  mov eax, ebx
  mov r8d, [rtc_ix]
  cmp r8d, 5                                      ; (the alarm's as it is)
  ja .dm
  test r8d, 1
  jnz .put
  cmp r8d, 4
  jne .dm
  test byte [rtc_r + 11], 2
  jnz .dm
  and eax, 0x7f                                   ; the 12-hour way
  FROM_DM
  cmp eax, 12
  jne .h
  xor eax, eax
.h:
  test ebx, 0x80
  jz .put
  add eax, 12
  jmp .put
.dm:
  FROM_DM
.put:
  lea rdx, [rtc_r]
  mov [rdx + r8], al
  BACK 32, rbx
.ctl:
  lea rax, [rtc_r]
  cmp ecx, 11
  je .b
  cmp ecx, 12                                     ; C and D: read only
  je .ret
  cmp ecx, 13
  je .ret
  mov [rax + rcx], dl
  cmp ecx, 10
  je rtc_rate
.ret:
  ret
.b:
  movzx r8d, byte [rax + 11]
  mov [rax + 11], dl
  test edx, 0x80
  jnz .b_set
  push r8
  sub rsp, 32
  call rtc_commit
  add rsp, 32
  pop r8
  jmp .b_pie
.b_set:
  and byte [rax + 11], ~0x10                      ; SET on: no update interrupts, and the registers
  cmp dword [rtc_set], 0                          ; hold still
  jne .b_pie
  push r8
  sub rsp, 32
  call rtc_step
  call rtc_load
  add rsp, 32
  pop r8
  mov dword [rtc_set], 1
.b_pie:
  push r8
  sub rsp, 32
  call rtc_line
  add rsp, 32
  pop r8
  movzx eax, byte [rtc_r + 11]
  not r8d
  and eax, r8d
  test eax, 0x40                                  ; the periodic interrupt turned on: a period
  jz .ret                                         ; from now

; rtc_rate(): the next periodic interrupt a period from now
rtc_rate:
  sub rsp, 40
  mov rcx, [g_node]
  call ip19_rtc
  mov [rtc_next], rax
  call rtc_period
  add [rtc_next], rax
  add rsp, 40
  ret

; rax = rtc_period(): the periodic interrupt's, in bus clock ticks (0: none)
rtc_period:
  movzx eax, byte [rtc_r + 10]
  and eax, 15
  lea rcx, [rtc_rates]
  movzx ecx, word [rcx + rax*2]
  xor eax, eax
  test ecx, ecx
  jz .ret
  mov eax, 47619047
  xor edx, edx
  div ecx
.ret:
  ret

; rtc_tick(u64 now rcx): the interrupts, and a time written a while ago
rtc_tick:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  cmp dword [rtc_set], 0
  je .noset
  test byte [rtc_r + 11], 0x80
  jnz .noset
  mov rax, rbx
  sub rax, [rtc_set_at]
  cmp rax, 476190                                 ; 10 ms
  jb .noset
  call rtc_commit
.noset:
  test byte [rtc_r + 11], 0x30                    ; the alarm's, the update's
  jz .pie
  test byte [rtc_r + 11], 0x80
  jnz .pie
  call rtc_second
  call rtc_line
.pie:
  test byte [rtc_r + 11], 0x40
  jz .out
  cmp rbx, [rtc_next]
  jb .out
  call rtc_period
  test rax, rax
  jz .out
  add [rtc_next], rax
  cmp [rtc_next], rbx                             ; (far behind: from now on)
  ja .flag
  add rax, rbx
  mov [rtc_next], rax
.flag:
  or dword [rtc_pf], 0x40
  mov ecx, EPCI_PROF
  mov edx, 1
  call epc_line
.out:
  BACK 32, rbx

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The serial ports: three Z85130s (epc.h 400-423)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; A chip's four bytes: channel B's control, A's control, B's data, A's data.  Port n here = chip * 2 +
; (0: A, 1: B).  Every character goes out at once, so the transmitter is always empty; its
; interrupt comes after each one written, and when it is enabled (scc_empty: when).

; SCC_OF: ecx = the window's offset → ecx = the port, r10 = its scc_t, edx kept, the carry flag's
; place taken by r11d: 1 the data register, 0 the control one
%macro SCC_OF 0
  mov eax, ecx
  shr ecx, 12
  sub ecx, 4                                      ; the chip
  shr eax, 3
  mov r11d, eax
  shr r11d, 1
  and r11d, 1
  and eax, 1
  xor eax, 1                                      ; 1: channel B
  lea ecx, [rcx*2 + rax]
  imul eax, ecx, scc_t_size
  lea r10, [scc]
  add r10, rax
%endmacro

; u32 scc_read(u32 offset ecx)
scc_read:
  SCC_OF
  test r11d, r11d
  jnz .data
  movzx eax, byte [r10 + scc_t.ptr]
  mov byte [r10 + scc_t.ptr], 0
  movzx r8d, byte [r10 + scc_t.wr + 15]           ; WR15 bit 0 and WR7' bit 6: the write registers
  and r8d, 1                                      ; can be read
  movzx r9d, byte [r10 + scc_t.wr7p]
  shr r9d, 6
  and r8d, r9d
  lea r9, [.table]
  movsxd rax, dword [r9 + rax*4]
  add rax, r9
  jmp rax
align 4
.table:
  dd .rr0 - .table, .rr1 - .table, .rr2 - .table, .rr3 - .table
  dd .rr4 - .table, .rr5 - .table, .rr2 - .table, .rr7 - .table
  dd .data - .table, .rr9 - .table, .zero - .table, .rr11 - .table
  dd .rr12 - .table, .rr13 - .table, .rr14 - .table, .rr15 - .table
.rr4:
  test r8d, r8d
  jz .rr0
  movzx eax, byte [r10 + scc_t.wr + 4]
  ret
.rr0:                                             ; CTS and carrier on, the transmitter empty
  mov eax, 0x6c
  cmp byte [r10 + scc_t.rxn], 0
  je .ret
  or eax, 1
.ret:
  ret
.rr5:
  test r8d, r8d
  jz .rr1
  movzx eax, byte [r10 + scc_t.wr + 5]
  ret
.rr1:                                             ; all sent, no errors
  mov eax, 7
  ret
.rr2:
  mov eax, ecx
  and eax, ~1
  imul eax, eax, scc_t_size
  lea r9, [scc]
  movzx eax, byte [r9 + rax + scc_t.wr + 2]
  ret
.rr7:
  test r8d, r8d
  jz .rr3
  movzx eax, byte [r10 + scc_t.wr7p]
  ret
.rr3:                                             ; channel A's: both channels' pending interrupts
  xor eax, eax
  test ecx, 1
  jnz .ret
  movzx eax, byte [r10 + scc_t.rxip]
  shl eax, 5
  movzx edx, byte [r10 + scc_t.txip]
  shl edx, 4
  or eax, edx
  movzx edx, byte [r10 + scc_t_size + scc_t.rxip]
  shl edx, 2
  or eax, edx
  movzx edx, byte [r10 + scc_t_size + scc_t.txip]
  shl edx, 1
  or eax, edx
  ret
.rr9:
  test r8d, r8d
  jz .rr13
  movzx eax, byte [r10 + scc_t.wr + 3]
  ret
.rr11:
  test r8d, r8d
  jz .rr15
  movzx eax, byte [r10 + scc_t.wr + 10]
  ret
.rr12:
  movzx eax, byte [r10 + scc_t.wr + 12]
  ret
.rr13:
  movzx eax, byte [r10 + scc_t.wr + 13]
  ret
.rr14:
  test r8d, r8d
  jz .zero
  movzx eax, byte [r10 + scc_t.wr7p]
  ret
.rr15:
  movzx eax, byte [r10 + scc_t.wr + 15]
  ret
.zero:
  xor eax, eax
  ret
.data:                                            ; the oldest character received
  movzx eax, byte [r10 + scc_t.rx]
  cmp byte [r10 + scc_t.rxn], 0
  je .ret
  dec byte [r10 + scc_t.rxn]
  mov r8, [r10 + scc_t.rx]
  shr r8, 8
  mov [r10 + scc_t.rx], r8
  push rax
  sub rsp, 32
  call scc_irq
  add rsp, 32
  pop rax
  ret

; void scc_write(u32 offset ecx, u32 value edx)
scc_write:
  SCC_OF
  movzx edx, dl
  test r11d, r11d
  jnz scc_send
  movzx eax, byte [r10 + scc_t.ptr]
  mov byte [r10 + scc_t.ptr], 0
  test eax, eax
  jz .wr0
  cmp eax, 8
  je scc_send
  cmp eax, 9
  je .wr9
  cmp eax, 7
  jne .store
  test byte [r10 + scc_t.wr + 15], 1              ; WR7'
  jz .store
  mov [r10 + scc_t.wr7p], dl
  ret
.store:
  movzx r8d, byte [r10 + scc_t.wr + rax]
  mov [r10 + scc_t.wr + rax], dl
  cmp eax, 1
  jne .ret
  not r8d                                         ; WR1: the transmitter's interrupt turned on: the
  and r8d, edx                                    ; transmitter is empty
  test r8d, 2
  jz .irq
  call scc_empty
.irq:
  jmp scc_irq
.ret:
  ret
.wr0:
  mov eax, edx
  and eax, 7
  mov r8d, edx
  shr r8d, 3
  and r8d, 7
  cmp r8d, 1                                      ; point high
  jne .ptr
  or eax, 8
.ptr:
  mov [r10 + scc_t.ptr], al
  cmp r8d, 5                                      ; reset the transmitter's interrupt
  jne .ret
  mov byte [r10 + scc_t.txip], 0
  jmp scc_irq
.wr9:                                             ; the chip's: resets in bits 7:6, MIE bit 3
  mov eax, ecx
  and eax, ~1
  imul eax, eax, scc_t_size
  lea r8, [scc]
  add r8, rax                                     ; channel A
  mov eax, edx
  shr eax, 6
  jz .mie
  test eax, 2                                     ; channel A
  jz .noa
  mov r9, r8
  call .reset
.noa:
  mov eax, edx
  test eax, 0x40                                  ; channel B
  jz .mie
  lea r9, [r8 + scc_t_size]
  call .reset
.mie:
  mov [r8 + scc_t.wr + 9], dl
  jmp scc_irq
.reset:                                           ; (r9: a channel)
  xor eax, eax
  mov [r9 + scc_t.wr], rax
  mov [r9 + scc_t.wr + 8], rax
  mov [r9 + scc_t.wr + 16], rax
  mov [r9 + scc_t.rx], rax
  mov [r9 + scc_t.txat], rax
  ret

; scc_send(ecx = port, r10 = its scc_t, edx = character): out it goes
scc_send:
  test byte [r10 + scc_t.wr + 14], 0x10           ; local loopback: to its own receiver
  jnz .loop
  push rcx
  push r10
  sub rsp, 40
  cmp ecx, 4
  jne .notcon
  mov ecx, edx
  call con_putc                                   ; the console
  jmp .sent
.notcon:
  test ecx, ecx
  jnz .sent
  mov ecx, edx
  call kbd_tx                                     ; the keyboard
.sent:
  add rsp, 40
  pop r10
  pop rcx
.empty:
  call scc_empty
  jmp scc_irq
.loop:
  movzx eax, byte [r10 + scc_t.rxn]
  cmp eax, SCC_FIFO
  jae .empty
  mov [r10 + scc_t.rx + rax], dl
  inc byte [r10 + scc_t.rxn]
  jmp .empty

; scc_empty(ecx = port, r10 = its scc_t): its transmitter is empty: a character has gone, or its
; interrupt has been turned on.  The interrupt, if it is on.
; The chip's comes when the character has moved on into the shift register, up to a bit's time later.
; Here it waits until the CPU that wrote has gone on (ip19_gone_on, scc_tick), whose thread the host may
; hold up for long.  IRIX 6.2's driver sends a message's first character from whichever CPU has it,
; and counts it after the store, without a lock; the interrupt's handler goes on from that count on
; another CPU.  Until 2026-12-21 the interrupt was there at once, and so was the handler: with four
; CPUs on threads 86 lines of 600 had a character twice and the next one never (docs/ip19.md "The
; serial ports").  Waiting for a bit's time too filled the driver's queue, and then IRIX lets the program
; write again two ticks later: 1.6 s for 20 KB instead of 0.1.
; At once if the CPU that wrote is the one that the interrupt goes to, which takes it when it is
; through with what it does.  Keeps ecx and r10.
scc_empty:
  test byte [r10 + scc_t.wr + 1], 2
  jz .ret
  push rcx
  push r10
  sub rsp, 32
  mov eax, EPR_IID0 + EPCI_DUART0
  mov edx, EPR_IID0 + EPCI_DUART12
  cmp ecx, 2
  cmovb edx, eax
  lea rax, [ep]
  mov edx, [rax + rdx*4]
  mov rcx, [scc_by]
  call ip19_to_me
  mov r10, [rsp + 32]
  mov byte [r10 + scc_t.txip], al
  xor r8d, r8d
  test eax, eax
  jnz .at
  mov rcx, [scc_by]
  mov [scc_waits], rcx
  mov [r10 + scc_t.txby], rcx
  mov rax, [rcx + node_t.cpu]
  mov rax, [rax + r3k_t.now]                      ; (r4k_t's is at the same place)
  mov [r10 + scc_t.txnow], rax
  mov rcx, [g_node]                               ; (io4_tick_all's clock)
  call ip19_rtc
  mov r10, [rsp + 32]
  lea r8, [rax + 1]                               ; (never 0)
.at:
  mov [r10 + scc_t.txat], r8
  add rsp, 32
  pop r10
  pop rcx
.ret:
  ret

; void scc_tick(u64 bus clock rcx): the transmitters' interrupts whose CPU has gone on; after
; SCC_LATEST the others too.  Every round or system pass; and with the CPUs on threads the CPU that set
; one off looks itself, under the device lock, whenever its thread comes out of the core while
; scc_waits says so (sys/ip19.asm ct_thread): some 10 us after its store.
scc_tick:
  cmp qword [scc_waits], 0
  jne .look
  ret
.look:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  and qword [scc_waits], 0
  lea rdi, [scc]
  xor ebx, ebx
.port:
  mov rax, [rdi + scc_t.txat]
  test rax, rax
  jz .next
  add rax, SCC_LATEST
  cmp rsi, rax
  jge .come
  mov rcx, [rdi + scc_t.txby]
  mov rdx, [rdi + scc_t.txnow]
  call ip19_gone_on
  test eax, eax
  jnz .come
  mov rax, [rdi + scc_t.txby]
  mov [scc_waits], rax
  jmp .next
.come:
  and qword [rdi + scc_t.txat], 0
  mov byte [rdi + scc_t.txip], 1
  mov ecx, ebx
  mov r10, rdi
  call scc_irq
.next:
  add rdi, scc_t_size
  inc ebx
  cmp ebx, 6
  jb .port
  BACK 32, rbx, rsi, rdi

; scc_irq(ecx = port, r10 = its scc_t): its pending interrupts, and the EPC's line
scc_irq:
  xor eax, eax
  cmp byte [r10 + scc_t.rxn], 0
  je .rx
  test byte [r10 + scc_t.wr + 1], 0x18            ; WR1 bits 4:3: the receiver's interrupts on
  setnz al
.rx:
  mov [r10 + scc_t.rxip], al
  test byte [r10 + scc_t.wr + 1], 2
  jnz .tx
  mov byte [r10 + scc_t.txip], 0
  and qword [r10 + scc_t.txat], 0
.tx:
  lea r8, [scc]
  cmp ecx, 2
  jb .duart0
  mov r9, r8                                      ; DUART1 and 2 share a line
  add r9, 2 * scc_t_size
  call .chip
  mov edx, eax
  lea r9, [r8 + 4 * scc_t_size]
  call .chip
  or edx, eax
  mov ecx, EPCI_DUART12
  jmp epc_line
.duart0:
  mov r9, r8
  call .chip
  mov edx, eax
  mov ecx, EPCI_DUART0
  jmp epc_line
.chip:                                            ; eax = 1: the chip at r9 interrupts (keeps edx)
  xor eax, eax
  test byte [r9 + scc_t.wr + 9], 8                ; MIE
  jz .none
  mov al, [r9 + scc_t.rxip]
  or al, [r9 + scc_t.txip]
  or al, [r9 + scc_t_size + scc_t.rxip]
  or al, [r9 + scc_t_size + scc_t.txip]
.none:
  ret

; The host's characters, with sys/scn2681.asm's duart_rx's arguments (which hands the Onyx's here):
; DUART0 is the keyboard (channel 0) and the mouse (1), DUART1 channel 0 the console.
; DUART_PORT: edx = index, r8d = channel → ecx = the port, r10 = its scc_t
%macro DUART_PORT 0
  mov ecx, r8d
  test edx, edx
  jz %%have
  mov ecx, 4
%%have:
  imul eax, ecx, scc_t_size
  lea r10, [scc]
  add r10, rax
%endmacro

; u32 io4_duart_rx(node_t *rcx, u32 index edx, u32 channel r8d, u32 byte r9d): 1: taken
io4_duart_rx:
  DUART_PORT
  test byte [r10 + scc_t.wr + 3], 1               ; the receiver on
  jz .no
  movzx eax, byte [r10 + scc_t.rxn]
  cmp eax, SCC_FIFO
  jae .no
  mov [r10 + scc_t.rx + rax], r9b
  inc byte [r10 + scc_t.rxn]
  sub rsp, 40
  call scc_irq
  add rsp, 40
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; u32 io4_duart_rx_pending(node_t *rcx, u32 index edx, u32 channel r8d)
io4_duart_rx_pending:
  DUART_PORT
  movzx eax, byte [r10 + scc_t.rxn]
  ret
