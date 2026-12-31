;
; aso.asm - the Audio/Serial Option, a mezzanine board on the IO4 (--aso): its bus chips and its sound
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The board is an Indigo2's sound and six more serial ports for an Onyx or a Challenge.  docs/aso.md
;  has the registers with the evidence for each: IRIX's two drivers for it (kdsp_a2ev, asoser), its
;  headers (dang.h, hal2.h, hpc3.h), SGI's own test of the DANG in the field ide.
;
;      IBus ── DANG ── GIO bus ── HPC3 ─┬─ PBus ── HAL2, the converters, the digital in and out
;                                       └─ its two SCSI channels ── the serial half (sys/asoser.asm)
;
;  The DANG joins the IBus to a GIO bus, the graphics bus of the small machines.  In its small window
;  the lower half is its own registers (doublewords, the value in the low half), the upper half 32 KiB
;  of the GIO bus; its large window is 64 MiB of it.  DANG_UPPER_GIO_ADDR gives the address' top bits.
;  A GIO address that nobody answers is no bus error: the read returns something, and a bit in the
;  interrupt status stays on until DANG_CLR_TIMEOUT is written (IRIX's search for boards goes by it).
;
;  The HPC3 is at 0x1fb80000 of the GIO bus as in an Indy.  Here are its eight DMA channels for the
;  PBus (the sound), and the PBus' own devices:
;      n * 0x2000   channel n: the buffer pointer, +4 the next descriptor, +0x1000 the control register
;      0x10000      the two SCSI channels                 sys/asoser.asm
;      0x30000      the interrupts' status, two bits that a driver looks for the chip with
;      0x58000      HAL2: a status, a revision, an index and four data registers for its own registers
;      0x58400      the digital audio receiver, 0x58480 the transmitter; 0x58800 the volumes
;      0x59000      the PBus' holding register: a register is read twice, once for nothing, and then
;                   here, where the value of the last PBus read waits
;      0x59800      the serial half's control register and its revision
;      0x5c000      the channels' and the devices' bus timing: kept, no more
;
;  A channel follows a list of descriptors in memory: where the samples are, how many bytes, the next
;  descriptor.  IRIX gives each channel one descriptor that is its own next one, so a ring; it never
;  asks for an interrupt.  A timer of its own looks every millisecond where the buffer pointers are,
;  and has the difference taken as the samples played and recorded.  So a pointer has to move as
;  evenly as the converters take samples: it is worked out from the time whenever it is read.  But it
;  waits for a driver that is late: chan_run.
;
;  A sample is a 32-bit word with 24 bits in its low end, the left one first.  Three clock generators
;  make the sample rates from 48 or 44.1 kHz; channels on the same one stay together, as they count
;  its frames.  With the sound on a Windows device the generators follow that device's clock, by some
;  parts in a million (g_snd_trim, host/sound.asm): the samples go out as they are, none is made up or
;  left out when two crystals differ.
;
;  Memory's addresses are physical, 32 bits and the DANG's upper 8; the drivers keep below 1 GiB.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "mem.inc"
%define ARRAYS onyx                               ; (its arrays': mem.inc)

default rel
bits 64

%define ASO_ASM
%include "aso.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

global aso_read, aso_read_gio, aso_write, aso_write_gio, aso_reset, aso_tick, aso_due, g_aso
global aso_now, aso_lines, aso_fetch, aso_dma_pa
extern ip19_int, ip19_rtc, ip19_dev_at, ip19_dma_in, rtc_host, dev_update
extern io4_dma_error
extern asoser_reset, asoser_read, asoser_write, asoser_ctl_read, asoser_ctl_write, asoser_tick, asoser_due
extern asoser_pend, aso_sram_ptr                  ; (sys/asoser.asm)
extern snd_format, snd_words, snd_gain, snd_running, g_snd_trim ; (host/sound.asm)

DANG_REV        equ 3                             ; "revision C"; the drivers take B and C
HAL2_REV        equ 0x1010                        ; HAL2's: board 1, chip 1.0 (a GUESS: any but 0)
BUS_NS          equ 21                            ; the bus clock's tick (sys/ip19.asm)

; the DANG's registers, by doubleword (dang.h)
DR_PIOERR       equ 0x0000 / 8                    ; errors, and bits 11:8 the revision; the next one
DR_PIOCLR       equ 0x0008 / 8                    ;   clears them
DR_UPPER        equ 0x0018 / 8                    ; the GIO address' bits 31:26
DR_MIDDLE       equ 0x0020 / 8                    ;   and 25:15, for the small window
DR_GIORESET     equ 0x0040 / 8                    ; 0 resets the GIO bus
DR_CLRTIMEOUT   equ 0x0070 / 8
DR_UPPER8       equ 0x1040 / 8                    ; memory's address bits 39:32 for a GIO device's DMA,
DR_USE8         equ 0x1048 / 8                    ;   and whether to use them
DR_ISTAT        equ 0x1800 / 8
DR_IENA         equ 0x1808 / 8                    ; bit 0: turn the other bits written on, else off
DR_IERROR       equ 0x1810 / 8                    ; the vectors: errors, the GIO bus' three lines
DR_IGIO0        equ 0x1818 / 8
DR_N            equ 0x2080 / 8
DI_GIO0         equ 0x0080                        ; the status' bits
DI_TIMEOUT      equ 0x2000

HPC3_GIO        equ 0x1fb80000
HPC3_SIZE       equ 0x80000
SRAM_SPACE      equ 0x80000                       ; the HPC3's PROM space, where the serial half's memory
SRAM_SIZE       equ 0x20000                       ;   is (more than once: a GUESS)

; a sound channel's control register
CT_INT          equ 0x01                          ; read: an interrupt waits (reading takes it)
CT_ON           equ 0x02                          ; read: it runs
CT_RCV          equ 0x04                          ; into memory
CT_ACT          equ 0x10                          ; run (written with CT_LD)
CT_LD           equ 0x20

DEV_NONE        equ 0
DEV_DAC         equ 1                             ; what a channel's samples are: the converter's out,
DEV_IN          equ 2                             ;   an input,
DEV_AESTX       equ 3                             ;   the digital output's
NCH             equ 8
NGEN            equ 4                             ; the generators 1-3, and 0: the digital input's clock
RUN_WORDS       equ 65536                         ; at most, in one go (after the host has stalled)
%define US(n)   ((n) * 4294967296 / 1000000)      ; n us, as a part of a second / 2^32
HOLD            equ US(1500)                      ; how far a channel goes past a driver's look, the
OWED            equ US(10000)                     ;   most it makes up for at one, and when nobody
ALONE           equ US(200000)                    ;   looks any more (chan_run)
MXCSR_OWN       equ 0x9fc0                        ; to nearest, no exceptions, small numbers are 0
IN_WORDS        equ 256

struc gen_t                                       ; a clock generator
  .frames:  resq 1                                ; frames so far, and a part of one (0.64)
  .frac:    resq 1
  .step:    resq 1                                ; frames a tick of the bus clock (0.64),
  .base:    resq 1                                ;   and the same without g_snd_trim
  .at:      resq 1                                ; the bus clock it is worked out up to
  .rate:    resd 1                                ; frames a second
            resd 1
endstruc

section .data
g_aso:       dd -1                                ; its adapter on the IO4, 5 (--aso); -1: no board

section .bss
alignb 16
chan:        resb ach_t_size * NCH
gens:        resb gen_t_size * NGEN
last_now:    resq 1                               ; the time at the last look
dr_ptr:      array DR_N * 4                       ; the DANG's registers as written
IND_BYTES    equ 256 * 4 * 4 * 2
ind_ptr:     array IND_BYTES                      ; HAL2's own registers, four halfwords each: IND
iena:        resd 1                               ; its interrupts: enabled, sent (while the line and
isent:       resd 1                               ; the enable are both on)
giotime:     resd 1                               ; 1: a GIO address nobody answered
nrun:        resd 1                               ; sound channels running, 1: the converter's among
dac_on:      resd 1                               ; them, as host/sound.asm was told
misc:        resd 1                               ; the HPC3's 0x30004
hold:        resd 1                               ; the PBus' holding register
cfg:         resd 32                              ; the channels' and devices' bus timing
gpo:         resd 4                               ; 0x5e000, 0x5e800, 0x5f000, 0x5f800
aes:         resd 64                              ; the digital receiver and transmitter, a byte each
vol:         resd 4                               ; the volumes: right, left
pio5:        resd 4                               ; 0x59400 on
pio7:        resd 4                               ; 0x59c00 on
isr:         resd 1                               ; HAL2's status' written bits
idr:         resd 4                               ; its data registers
inbuf:       resd IN_WORDS

section .rdata
align 16
; the converter's output attenuation, 1.5 dB a step (the CS4216's data sheet)
att:
  dd 1.0000000, 0.8413951, 0.7079458, 0.5956621, 0.5011872, 0.4216965, 0.3548134, 0.2985383
  dd 0.2511886, 0.2113489, 0.1778279, 0.1496236, 0.1258925, 0.1059254, 0.0891251, 0.0749894
  dd 0.0630957, 0.0530884, 0.0446684, 0.0375837, 0.0316228, 0.0266073, 0.0223872, 0.0188365
  dd 0.0158489, 0.0133352, 0.0112202, 0.0094406, 0.0079433, 0.0066834, 0.0056234, 0.0047315
f_255th:     dd 0.0039215686                      ; 1/255

; HAL2's own registers' places in ind: its index register's bits 15:8 and 3:2, four halfwords each
%define IND(a)  ((((a) >> 8) * 4 + (((a) >> 2) & 3)) * 8)

section .text

; ── the time and the interrupt ──────────────────────────────────────────────────────────────────

; u64 aso_now(): the bus clock, up to the host's time where that is what it follows (as a CPU's read of
; it, sys/ip19.asm local_read); never less than before, but for a reset.
aso_now:
  sub rsp, 40
  cmp dword [rtc_host], 0
  je .cycles
  call dev_update
.cycles:
  mov rcx, [g_node]
  call ip19_rtc
  mov rcx, [last_now]
  cmp rax, rcx
  cmovb rax, rcx
  mov [last_now], rax
  add rsp, 40
  ret

; void aso_lines(): the DANG's interrupts: the vector goes out once when a line and its enable are both
; on, and again only after one of them was off.  (INFERRED: no driver for a board behind a DANG does
; anything to it at an interrupt.)  A PBus channel's interrupt is on the GIO bus' line 0 as the SCSI
; channels' is (a GUESS: the sound driver takes none).  Clobbers the volatile registers.
aso_lines:
  xor eax, eax
  cmp dword [giotime], 0
  je .notime
  mov eax, DI_TIMEOUT
.notime:
  cmp dword [asoser_pend], 0
  jne .gio0
  lea rcx, [chan]
  mov edx, NCH
.ch:
  cmp dword [rcx + ach_t.int], 0
  jne .gio0
  add rcx, ach_t_size
  dec edx
  jnz .ch
  jmp .have
.gio0:
  or eax, DI_GIO0
.have:
  mov rcx, [dr_ptr]
  mov [rcx + DR_ISTAT*4], eax
  and eax, [iena]
  mov ecx, [isent]
  mov [isent], eax
  not ecx
  and ecx, eax                                    ; (newly on)
  jz .out
  test ecx, DI_GIO0
  jz .error
  mov rcx, [dr_ptr]
  mov ecx, [rcx + DR_IGIO0*4]
  jmp ip19_int
.error:
  mov rcx, [dr_ptr]
  mov ecx, [rcx + DR_IERROR*4]
  jmp ip19_int
.out:
  ret

; ── the DANG ────────────────────────────────────────────────────────────────────────────────────

; void aso_reset(): as the IO4's reset leaves the board.  The machine's reset has the bus clock begin
; again from 0 (sys/ip19.asm ip19_reset): the board's time with it
aso_reset:
  push rdi
  sub rsp, 32
  xor eax, eax
  mov [last_now], rax
  mov rdi, [dr_ptr]
  mov ecx, DR_N
  rep stosd
  mov [iena], eax
  mov [isent], eax
  mov [giotime], eax
  mov rcx, [dr_ptr]
  mov dword [rcx + DR_UPPER*4], 7                 ; (dang.h's defaults)
  mov dword [rcx + 0x28/8*4], 1                   ; big-endian, GIO64, pipelined
  mov dword [rcx + 0x30/8*4], 1
  mov dword [rcx + 0x38/8*4], 1
  mov dword [rcx + DR_GIORESET*4], 1
  mov dword [rcx + 0x50/8*4], 0xe                 ; the audio's slot
  call hpc3_reset
  add rsp, 32
  pop rdi
  ret

; u64 aso_read(u32 offset ecx, u32 words r8d): the board's small window: the doubleword
aso_read:
  test ecx, 0x8000
  jnz .gio
  shr ecx, 3
  cmp ecx, DR_N
  jae .zero
  cmp ecx, DR_PIOCLR
  jbe .rev
  cmp ecx, DR_IENA
  je .iena
  mov rax, [dr_ptr]
  mov eax, [rax + rcx*4]
  ret
.rev:
  mov eax, DANG_REV << 8                          ; (and no errors)
  ret
.iena:
  mov eax, [iena]
  ret
.zero:
  xor eax, eax
  ret
.gio:
  and ecx, 0x7fff
  mov rax, [dr_ptr]
  mov eax, [rax + DR_MIDDLE*4]
  and eax, 0x7ff
  shl eax, 15
  or ecx, eax
  ; (falls into aso_read_gio)

; u64 aso_read_gio(u32 offset ecx, u32 words r8d): the large window
aso_read_gio:
  push rbx
  push rsi
  sub rsp, 40
  and ecx, 0x03ffffff
  mov rax, [dr_ptr]
  mov eax, [rax + DR_UPPER*4]
  shl eax, 26
  or ecx, eax
  mov ebx, ecx
  cmp r8d, 1
  ja .two
  and ecx, ~3
  call gio_read
  mov ecx, eax                                    ; (the caller takes the half that was asked for)
  shl rax, 32
  or rax, rcx
  jmp .out
.two:
  and ecx, ~7
  call gio_read
  mov esi, eax
  mov ecx, ebx
  and ecx, ~7
  or ecx, 4
  call gio_read
  shl rsi, 32
  mov eax, eax
  or rax, rsi
.out:
  BACK 40, rbx, rsi

; void aso_write(u32 offset ecx, u64 value rdx): a register of the DANG's
aso_write:
  shr ecx, 3
  cmp ecx, DR_N
  jae .ret
  cmp ecx, DR_IENA
  je .iena
  cmp ecx, DR_ISTAT
  je .ret
  cmp ecx, DR_CLRTIMEOUT
  je .notime
  mov rax, [dr_ptr]
  mov [rax + rcx*4], edx
  cmp ecx, DR_GIORESET
  jne .ret
  test edx, 1
  jz hpc3_reset
.ret:
  ret
.notime:
  and dword [giotime], 0
  jmp aso_lines
.iena:
  mov eax, edx
  and eax, ~1
  test edx, 1
  jz .off
  or [iena], eax
  jmp aso_lines
.off:
  not eax
  and [iena], eax
  jmp aso_lines

; void aso_write_gio(u32 offset ecx, u32 data edx, u32 be r8d, u32 1 = the small window r9d): a word on
; the GIO bus, be the byte lanes written (sys/sys.inc: 15 all of it, 12 its first halfword, 3 its
; second)
aso_write_gio:
  test r9d, r9d
  jz .large
  and ecx, 0x7fff
  mov rax, [dr_ptr]
  mov eax, [rax + DR_MIDDLE*4]
  and eax, 0x7ff
  shl eax, 15
  or ecx, eax
.large:
  and ecx, 0x03fffffc
  mov rax, [dr_ptr]
  mov eax, [rax + DR_UPPER*4]
  shl eax, 26
  or ecx, eax
  sub ecx, HPC3_GIO
  cmp ecx, HPC3_SIZE
  jb hpc3_write
  sub ecx, HPC3_SIZE
  cmp ecx, SRAM_SPACE
  jae gio_nobody
  and ecx, SRAM_SIZE - 4                          ; the serial half's memory
  mov rax, [aso_sram_ptr]
  add rax, rcx
  cmp r8d, 15
  je .word
  cmp r8d, 12
  je .high
  cmp r8d, 3
  jne .ret
  mov [rax], dx
.ret:
  ret
.high:
  shr edx, 16
  mov [rax + 2], dx
  ret
.word:
  mov [rax], edx
  ret

; eax = gio_nobody(): a GIO address without a device
gio_nobody:
  sub rsp, 40
  mov dword [giotime], 1
  call aso_lines
  xor eax, eax
  add rsp, 40
  ret

; u32 gio_read(u32 GIO address ecx, a word's)
gio_read:
  sub ecx, HPC3_GIO
  cmp ecx, HPC3_SIZE
  jb hpc3_read
  sub ecx, HPC3_SIZE
  cmp ecx, SRAM_SPACE
  jae gio_nobody
  and ecx, SRAM_SIZE - 4
  mov rax, [aso_sram_ptr]
  mov eax, [rax + rcx]
  ret

; ── the HPC3 ────────────────────────────────────────────────────────────────────────────────────

hpc3_reset:
  push rdi
  sub rsp, 32
  xor eax, eax
  lea rdi, [chan]
  mov ecx, ach_t_size * NCH / 4
  rep stosd
  lea rdi, [gens]
  mov ecx, gen_t_size * NGEN / 4
  rep stosd
  lea rdi, [misc]                                 ; (to inbuf)
  mov ecx, (inbuf - misc) / 4
  rep stosd
  mov rdi, [ind_ptr]
  mov ecx, IND_BYTES / 4
  rep stosd
  mov [nrun], eax
  call dac_state
  call asoser_reset
  mov rax, [last_now]
  lea rcx, [gens]
%assign i 0
%rep NGEN
  mov [rcx + i*gen_t_size + gen_t.at], rax
  %assign i i+1
%endrep
  call hal2_changed
  call aso_lines
  add rsp, 32
  pop rdi
  ret

; CHAN: r10 = the channel of offset ecx (below 0x10000); clobbers eax
%macro CHAN 0
  mov eax, ecx
  shr eax, 13
  imul eax, eax, ach_t_size
  lea r10, [chan]
  add r10, rax
%endmacro

; u32 hpc3_read(u32 offset ecx)
hpc3_read:
  cmp ecx, 0x10000
  jae .notch
  CHAN
  and ecx, 0x1ffc
  jz .bp
  cmp ecx, 4
  je .dp
  cmp ecx, 0x1000
  jne .zero
  push rbx                                        ; the control register: what runs, up to now
  sub rsp, 32
  mov rbx, r10
  call aso_now
  mov rcx, rax
  call sync
  xor eax, eax
  cmp dword [rbx + ach_t.on], 0
  je .off
  mov eax, CT_ON
.off:
  xor ecx, ecx
  xchg ecx, [rbx + ach_t.int]
  or eax, ecx
  mov ebx, eax
  test ecx, ecx
  jz .noint
  call aso_lines
.noint:
  mov eax, ebx
  BACK 32, rbx
.bp:
  push r10
  sub rsp, 32
  call aso_now
  mov rcx, rax
  call sync
  add rsp, 32
  pop r10
  call chan_look
  mov eax, [r10 + ach_t.bp]
  ret
.dp:
  push r10
  sub rsp, 32
  call aso_now
  mov rcx, rax
  call sync
  add rsp, 32
  pop r10
  mov eax, [r10 + ach_t.dp]
  ret
.notch:
  cmp ecx, 0x14000
  jb asoser_read
  cmp ecx, 0x58000
  jb .status
  cmp ecx, 0x5a000
  jb pbus_read
  cmp ecx, 0x5c000
  jb .zero
  cmp ecx, 0x5e000
  jae .out
  call cfg_place
  mov eax, [rax]
  ret
.out:
  cmp ecx, 0x60000
  jae .zero
  shr ecx, 11
  and ecx, 3
  lea rax, [gpo]
  mov eax, [rax + rcx*4]
  ret
.status:
  cmp ecx, 0x30004
  je .misc
  cmp ecx, 0x30000
  jne .zero                                       ; (0x30008 a serial EEPROM, 0x30010 its bus errors,
  mov eax, [asoser_pend]                          ; 0x40000, 0x48000 the serial half's mailboxes)
  shl eax, 8
  lea r10, [chan + ach_t_size * (NCH - 1)]
  mov ecx, NCH - 1
.pend:
  cmp dword [r10 + ach_t.int], 0
  je .nopend
  bts eax, ecx
.nopend:
  sub r10, ach_t_size
  dec ecx
  jns .pend
  ret
.misc:
  mov eax, [misc]
  ret
.zero:
  xor eax, eax
  ret

; rax = cfg_place(ecx = 0x5c000-0x5dfff): the bus timing register's place in cfg.  Clobbers ecx.
cfg_place:
  lea rax, [cfg]
  test ecx, 0x1000
  jnz .device
  shr ecx, 9                                      ; a channel's, 0x200 apart
  and ecx, 7
  lea rax, [rax + rcx*4]
  ret
.device:
  shr ecx, 8                                      ; a PBus device's, 0x100 apart
  and ecx, 15
  lea rax, [rax + rcx*4 + 8*4]
  ret

; void hpc3_write(u32 offset ecx, u32 data edx)
hpc3_write:
  cmp ecx, 0x10000
  jae .notch
  CHAN
  and ecx, 0x1ffc
  cmp ecx, 4
  je .dp
  cmp ecx, 0x1000
  jne .ret                                        ; (the buffer pointer comes from the descriptors)
  push r10
  push rdx
  sub rsp, 40
  call aso_now
  mov rcx, rax
  call sync
  mov edx, [rsp + 40]
  mov r10, [rsp + 48]
  mov [r10 + ach_t.ctl], edx
  test edx, CT_LD
  jz .done
  test edx, CT_ACT
  jz .stop
  cmp dword [r10 + ach_t.on], 0
  jne .done                                       ; (it runs)
  mov rcx, r10
  call chan_start
  jmp .done
.stop:
  mov rcx, r10
  call chan_stop
.done:
  add rsp, 56
  ret
.dp:
  mov [r10 + ach_t.dp], edx
.ret:
  ret
.notch:
  cmp ecx, 0x14000
  jb asoser_write
  cmp ecx, 0x30004
  je .misc
  cmp ecx, 0x58000
  jb .ret
  cmp ecx, 0x5a000
  jb pbus_write
  cmp ecx, 0x5c000
  jb .ret
  cmp ecx, 0x5e000
  jae .out
  call cfg_place
  mov [rax], edx
  ret
.out:
  cmp ecx, 0x60000
  jae .ret
  shr ecx, 11
  and ecx, 3
  lea rax, [gpo]
  mov [rax + rcx*4], edx
  ret
.misc:                                            ; (two bits: both drivers know the chip by them)
  and edx, 3
  mov [misc], edx
  ret

; ── the sound channels ──────────────────────────────────────────────────────────────────────────

; chan_start(rcx = channel): it takes its descriptor and runs from now on.  The generators are up to now.
chan_start:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov dword [rbx + ach_t.on], 1
  inc dword [nrun]
  imul eax, [rbx + ach_t.gen], gen_t_size
  lea rcx, [gens]
  mov rax, [rcx + rax + gen_t.frames]
  mov [rbx + ach_t.seen], rax
  and dword [rbx + ach_t.looks], 0
  mov rcx, rbx
  call aso_fetch
  test eax, eax
  jz .none
  call dac_state
  jmp .out
.none:
  mov rcx, rbx
  call chan_stop
.out:
  BACK 32, rbx

; chan_stop(rcx = channel)
chan_stop:
  cmp dword [rcx + ach_t.on], 0
  je .ret
  and dword [rcx + ach_t.on], 0
  dec dword [nrun]
  jmp dac_state
.ret:
  ret

; chan_look(r10 = channel): a driver has read its buffer pointer, up to now: it goes on from here
; (chan_run).  Clobbers rax, rcx, rdx.
chan_look:
  imul eax, [r10 + ach_t.gen], gen_t_size
  lea rcx, [gens]
  add rcx, rax
  mov rax, [rcx + gen_t.frames]
  mov [r10 + ach_t.looked], rax
  mov ecx, [rcx + gen_t.rate]
  imul rcx, rcx, OWED
  shr rcx, 32
  sub rax, rcx
  cmp rax, [r10 + ach_t.seen]                     ; (signed: there may be fewer frames in all)
  jle .owes
  mov [r10 + ach_t.seen], rax
.owes:
  mov rax, [r10 + ach_t.seen]
  mov [r10 + ach_t.from], rax
  mov dword [r10 + ach_t.looks], 1
  ret

; dac_state(): whether a channel for the converter runs, to host/sound.asm when that has changed: a
; channel started or stopped, or was given to the converter or taken from it.  Clobbers the volatile
; registers.
dac_state:
  lea rax, [chan]
  mov edx, NCH
  xor ecx, ecx
.ch:
  cmp dword [rax + ach_t.on], 0
  je .next
  cmp dword [rax + ach_t.dev], DEV_DAC
  jne .next
  mov ecx, 1
.next:
  add rax, ach_t_size
  dec edx
  jnz .ch
  cmp ecx, [dac_on]
  je .ret
  mov [dac_on], ecx
  jmp snd_running
.ret:
  ret

; u32 aso_fetch(ach_t *rcx): the descriptor the next pointer shows, into the channel, and the next
; pointer it has itself: 1.  So a descriptor changed in memory counts from the next time it is taken:
; how IRIX's driver ends a ring (its hal2_stop_dma gives the ring's descriptor another next one).
; None in memory: 0, with the IO4's error.  Clobbers the volatile registers.
aso_fetch:
  mov edx, [rcx + ach_t.dp]
  and edx, ~3
  call aso_dma_pa
  lea rax, [rdx + 12]
  cmp rax, [g_ram_size]
  ja .nowhere
  mov [rcx + ach_t.desc], rdx
  add rdx, [g_ram]
  mov eax, [rdx]                                  ; (memory is host-native words)
  mov [rcx + ach_t.bp], eax
  mov eax, [rdx + 4]
  mov [rcx + ach_t.flags], eax
  and eax, DS_COUNT
  mov [rcx + ach_t.left], eax
  mov eax, [rdx + 8]
  mov [rcx + ach_t.dp], eax
  mov eax, 1
  ret
.nowhere:
  sub rsp, 40
  mov rcx, rdx
  mov r8d, 16
  mov r9d, [g_aso]
  xor edx, edx
  call io4_dma_error
  add rsp, 40
  xor eax, eax
  ret

; rdx = aso_dma_pa(edx = a GIO device's address of memory): the physical one.  Clobbers rax.
aso_dma_pa:
  mov edx, edx
  mov rax, [dr_ptr]
  cmp dword [rax + DR_USE8*4], 0
  je .ret
  movzx eax, byte [rax + DR_UPPER8*4]
  shl rax, 32
  or rdx, rax
.ret:
  ret

; sync(rcx = the bus clock now): the generators and the sound channels up to it
sync:
  cmp dword [nrun], 0
  je .idle
  push rbx
  push rsi
  sub rsp, 40
  call gens_run
  lea rbx, [chan]
  mov esi, NCH
.ch:
  cmp dword [rbx + ach_t.on], 0
  je .next
  mov rcx, rbx
  call chan_run
.next:
  add rbx, ach_t_size
  dec esi
  jnz .ch
  BACK 40, rbx, rsi
.idle:

; gens_run(rcx = the bus clock now): every generator's frames up to it; then the rate it goes on with,
; which is the base's and g_snd_trim more (a signed part of it, 1 = 2^-32).  Clobbers the volatile
; registers.
gens_run:
  lea r8, [gens]
  mov r9d, NGEN
  movsxd r10, dword [g_snd_trim]
.gen:
  mov rax, rcx
  sub rax, [r8 + gen_t.at]
  jbe .trim
  mov [r8 + gen_t.at], rcx
  mul qword [r8 + gen_t.step]
  add [r8 + gen_t.frac], rax
  adc [r8 + gen_t.frames], rdx
.trim:
  mov rax, [r8 + gen_t.base]
  imul r10
  shrd rax, rdx, 32
  add rax, [r8 + gen_t.base]
  mov [r8 + gen_t.step], rax
  add r8, gen_t_size
  dec r9d
  jnz .gen
  ret

; chan_run(rcx = channel): the frames its generator has made since the last time, from memory or into it.
;
; It waits for a driver that is late.  IRIX's looks at the buffer pointers with every interrupt of its
; clock, 0.98 ms apart, and 6.5's keeps no more samples ahead of a pointer than 1/512 of a second takes:
; 1.75 ms at 8 kHz, 1.95 at 44.1.  The host raises that interrupt up to half a millisecond late as a
; rule, as fine as its timers go, and now and then a whole one: the channel had passed the last sample
; by then, and the ring's old lap was heard again (4.2 ms at 48 kHz, three times in 23 s, 2026-12-21).
; So it goes at most HOLD past where it was at a driver's look (chan_look), and after the next one it
; makes up for the rest, half as fast again as its clock: a driver that has looked needs a moment to
; put its samples there.  What is more than OWED is given up, the board's time stood still.  No sample
; is lost or heard twice, and the output has a margin for a delay (host/sound.asm).
; It just runs when nobody has looked at it since it started or for ALONE, and when its descriptor isn't
; what it was any more: that is how IRIX's driver ends a ring, and it doesn't look then.
chan_run:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  imul eax, [rbx + ach_t.gen], gen_t_size
  lea rcx, [gens]
  add rcx, rax
  mov rax, [rcx + gen_t.frames]
  cmp dword [rbx + ach_t.looks], 0
  je .upto
  mov r8, rax                                     ; the frames since the look
  sub r8, [rbx + ach_t.looked]
  mov ecx, [rcx + gen_t.rate]
  imul rdx, rcx, HOLD
  shr rdx, 32
  lea r9, [r8 + r8*2]
  shr r9, 1
  cmp r9, rdx
  cmovb rdx, r9
  add rdx, [rbx + ach_t.from]
  cmp rax, rdx
  jbe .upto                                       ; (it owes none)
  imul rcx, rcx, ALONE
  shr rcx, 32
  cmp r8, rcx
  jae .alone
  mov rcx, [rbx + ach_t.desc]
  add rcx, [g_ram]
  mov ecx, [rcx + 8]
  cmp ecx, [rbx + ach_t.dp]
  jne .alone
  mov rax, rdx
  jmp .upto
.alone:
  and dword [rbx + ach_t.looks], 0
.upto:
  mov rsi, rax
  sub rsi, [rbx + ach_t.seen]
  jbe .out
  mov [rbx + ach_t.seen], rax
  mov eax, [rbx + ach_t.wpf]
  imul rsi, rax                                   ; the words
  mov eax, RUN_WORDS
  cmp rsi, rax
  cmova rsi, rax
  mov r12d, 64                                    ; (descriptors at most: a ring of empty ones)
.more:
  test esi, esi
  jz .out
  mov edi, [rbx + ach_t.left]                     ; the words of this descriptor's
  shr edi, 2
  cmp edi, esi
  cmova edi, esi
  test edi, edi
  jz .end
  mov edx, [rbx + ach_t.bp]
  and edx, ~3
  call aso_dma_pa
  cmp dword [rbx + ach_t.dev], DEV_DAC
  je .dac
  cmp dword [rbx + ach_t.dev], DEV_IN
  je .in
.moved:
  sub esi, edi
  shl edi, 2
  add [rbx + ach_t.bp], edi
  sub [rbx + ach_t.left], edi
  cmp dword [rbx + ach_t.left], 4
  jae .more
.end:
  test dword [rbx + ach_t.flags], DS_XIE
  jz .quiet
  mov dword [rbx + ach_t.int], 1
  call aso_lines
.quiet:
  test dword [rbx + ach_t.flags], DS_EOX
  jnz .last
  dec r12d
  jz .out
  mov rcx, rbx
  call aso_fetch
  test eax, eax
  jnz .more
.last:
  mov rcx, rbx
  call chan_stop
.out:
  BACK 40, rbx, rsi, rdi, r12
.dac:
  lea rax, [rdx + rdi*4]
  cmp rax, [g_ram_size]
  ja .nowhere
  mov rcx, rdx
  add rcx, [g_ram]
  mov edx, edi
  call snd_words                                  ; (the samples, how many)
  jmp .moved
.nowhere:
  mov rcx, rdx
  lea r8d, [rdi*4]
  mov r9d, [g_aso]
  xor edx, edx
  call io4_dma_error
  jmp .last
.in:                                              ; an input: nothing is connected to it
  cmp edi, IN_WORDS
  jbe .in_some
  mov edi, IN_WORDS
.in_some:
  mov rcx, rdx
  lea rdx, [inbuf]
  lea r8d, [rdi*4]
  mov r9d, [g_aso]
  call ip19_dma_in
  jmp .moved

; ── the PBus' devices ───────────────────────────────────────────────────────────────────────────

; u32 pbus_read(u32 offset ecx): 0x58000-0x59fff.  Every read leaves its value in the holding register.
pbus_read:
  mov eax, ecx
  shr eax, 10
  and eax, 7
  cmp eax, 4
  je .hold
  cmp eax, 6
  je .serial
  cmp eax, 1
  je .aes
  jb .hal2
  cmp eax, 5
  je .five
  cmp eax, 7
  je .seven
  xor eax, eax                                    ; (3: a synthesizer it doesn't have)
  cmp ecx, 0x58c00
  jae .value
  shr ecx, 2
  and ecx, 3
  lea rax, [vol]
  mov eax, [rax + rcx*4]
  jmp .value
.hold:
  mov eax, [hold]
  ret
.five:
  lea rax, [pio5]
  jmp .kept
.seven:
  lea rax, [pio7]
.kept:
  shr ecx, 2
  and ecx, 3
  mov eax, [rax + rcx*4]
  jmp .value
.serial:
  call asoser_ctl_read
  jmp .value
.aes:                                             ; a byte; the driver has the bus wired for the upper
  shr ecx, 2                                      ; half and looks there, so it is in both
  and ecx, 63
  mov eax, 0x08                                   ; the receiver's second status: no signal
  cmp ecx, 1
  je .byte
  lea rax, [aes]
  movzx eax, byte [rax + rcx*4]
.byte:
  imul eax, eax, 0x0101
  jmp .value
.hal2:
  shr ecx, 4
  and ecx, 7
  cmp ecx, 1
  je .isr
  cmp ecx, 2
  je .hrev
  cmp ecx, 4
  jb .none
  lea rax, [idr]
  mov eax, [rax + rcx*4 - 4*4]
  jmp .value
.isr:
  mov eax, [isr]                                  ; (never busy)
  jmp .value
.hrev:
  mov eax, HAL2_REV
  jmp .value
.none:
  xor eax, eax
.value:
  mov [hold], eax
  ret

; void pbus_write(u32 offset ecx, u32 data edx)
pbus_write:
  mov eax, ecx
  shr eax, 10
  and eax, 7
  jz .hal2
  cmp eax, 1
  je .aes
  cmp eax, 2
  je .vol
  cmp eax, 6
  je asoser_ctl_write
  lea r10, [pio5]
  cmp eax, 5
  je .kept
  lea r10, [pio7]
  cmp eax, 7
  jne .ret                                        ; (the holding register keeps the last read)
.kept:
  shr ecx, 2
  and ecx, 3
  mov [r10 + rcx*4], edx
.ret:
  ret
.aes:
  shr ecx, 2
  and ecx, 63
  lea rax, [aes]
  mov [rax + rcx*4], edx
  ret
.vol:
  shr ecx, 2
  and ecx, 3
  movzx edx, dl
  lea rax, [vol]
  mov [rax + rcx*4], edx
  jmp gains
.hal2:
  movzx edx, dx
  shr ecx, 4
  and ecx, 7
  cmp ecx, 1
  je .isr
  cmp ecx, 3
  je .iar
  jb .ret
  lea rax, [idr]
  mov [rax + rcx*4 - 4*4], edx
  ret
.isr:
  and edx, 0x1c                                   ; the converters' mode, two resets (0 resets)
  push rdx
  sub rsp, 32
  call aso_now
  mov rcx, rax
  call sync
  add rsp, 32
  pop rdx
  mov [isr], edx
  jmp hal2_changed
.iar:                                             ; its index register: a read or a write of one of its
  mov eax, edx                                    ; own registers, at once
  shr eax, 8
  shl eax, 2
  mov ecx, edx
  shr ecx, 2
  and ecx, 3
  or eax, ecx
  mov r10, [ind_ptr]
  lea r10, [r10 + rax*8]
  test edx, 0x80
  jz .store
%assign i 0
%rep 4
  movzx eax, word [r10 + i*2]
  mov [idr + i*4], eax
  %assign i i+1
%endrep
  ret
.store:
  push r10
  sub rsp, 32
  call aso_now                                    ; (what has gone before goes at the old rate)
  mov rcx, rax
  call sync
  add rsp, 32
  pop r10
%assign i 0
%rep 4
  mov eax, [idr + i*4]
  mov [r10 + i*2], ax
  %assign i i+1
%endrep
  ; (falls into hal2_changed)

; hal2_changed(): a register of HAL2's was written: the generators' rates, which channel has which
; device, the volume.  The generators are up to now.
hal2_changed:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rdi, [ind_ptr]
  ; the generators: 48 kHz, 44.1 kHz or the digital input's clock, times inc / mod
  lea rbx, [gens]
  mov ecx, 48000                                  ; (0, the digital input's: nothing is there; 48 kHz)
  mov r8d, 1
  mov r9d, 1
  call gen_rate
%assign g 1
%rep 3
  add rbx, gen_t_size
  mov ecx, 48000
  mov eax, 44100
  cmp word [rdi + IND(0x2004 + g*0x100)], 1
  cmove ecx, eax
  movzx r8d, word [rdi + IND(0x2008 + g*0x100)]   ; inc
  lea r9d, [r8 - 1]
  movzx eax, word [rdi + IND(0x2008 + g*0x100) + 2] ; inc - mod - 1
  sub r9d, eax
  movzx r9d, r9w
  call gen_rate
  %assign g g+1
%endrep
  ; the channels: whose they are.  A device out of reset with its DMA on asks for the one it is set to
  lea rbx, [chan]
  mov ecx, NCH
.none:
  and dword [rbx + ach_t.wpf], 0
  mov dword [rbx + ach_t.dev], DEV_NONE
  add rbx, ach_t_size
  dec ecx
  jnz .none
  mov eax, [isr]
  and eax, 0x18                                   ; (all of it, the converters)
  cmp eax, 0x18
  jne .mapped
  movzx esi, word [rdi + IND(0x9104)]
  test esi, 0x08
  jz .nodac
  movzx ecx, word [rdi + IND(0x1404)]
  mov edx, DEV_DAC
  call chan_device
.nodac:
  test esi, 0x10
  jz .noadc
  movzx ecx, word [rdi + IND(0x1504)]
  mov edx, DEV_IN
  call chan_device
.noadc:
  test esi, 0x04
  jz .noaestx
  movzx ecx, word [rdi + IND(0x1304)]
  mov edx, DEV_AESTX
  call chan_device
.noaestx:
  test esi, 0x02
  jz .mapped
  movzx ecx, word [rdi + IND(0x1204)]
  mov edx, DEV_IN
  call chan_device
.mapped:
  call dac_state
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx

; gains(): the converter's output: the volume (0-255, a multiplying converter's: INFERRED from the
; driver, which goes to a new one in steps that grow with it) and the attenuation in the CS4216, which
; the driver leaves at 0.  A CPU that runs has the guest's rounding in MXCSR (r4k/r4kfpu.asm)
gains:
  sub rsp, 40
  stmxcsr [rsp + 32]
  mov dword [rsp + 36], MXCSR_OWN
  ldmxcsr [rsp + 36]
  xorps xmm0, xmm0
  xorps xmm1, xmm1
  mov rax, [ind_ptr]
  test word [rax + IND(0x1408)], 0x400            ; muted?
  jnz .set
  lea r10, [att]
  movzx eax, word [rax + IND(0x1408) + 2]
  mov ecx, eax
  shr eax, 7                                      ; (the register's bits 27:23, left; 22:18, right)
  and eax, 31
  cvtsi2ss xmm0, dword [vol + 4]
  mulss xmm0, [r10 + rax*4]
  mulss xmm0, [f_255th]
  shr ecx, 2
  and ecx, 31
  cvtsi2ss xmm1, dword [vol]
  mulss xmm1, [r10 + rcx*4]
  mulss xmm1, [f_255th]
.set:
  call snd_gain                                   ; (left, right)
  ldmxcsr [rsp + 32]
  add rsp, 40
  ret

; chan_device(ecx = a device's control register, edx = DEV_*): the channel it uses, its generator, its
; words a frame.  Keeps rsi.
chan_device:
  mov eax, ecx
  and eax, 7
  imul eax, eax, ach_t_size
  lea r10, [chan]
  add r10, rax
  mov [r10 + ach_t.dev], edx
  mov eax, ecx
  shr eax, 3
  and eax, 3
  mov [r10 + ach_t.gen], eax
  imul eax, eax, gen_t_size
  lea r11, [gens]
  add r11, rax
  mov rax, [r11 + gen_t.frames]
  mov [r10 + ach_t.seen], rax
  and dword [r10 + ach_t.looks], 0
  shr ecx, 8                                      ; 1 one sample, 2 two, 3 four; an input's is 0: two
  and ecx, 3
  mov eax, 2
  cmp ecx, 1
  jne .notone
  mov eax, 1
.notone:
  cmp ecx, 3
  jne .notfour
  mov eax, 4
.notfour:
  mov [r10 + ach_t.wpf], eax
  cmp edx, DEV_DAC
  jne .ret
  mov ecx, [r11 + gen_t.rate]
  mov edx, eax
  jmp snd_format                                  ; (its rate, its samples a frame)
.ret:
  ret

; gen_rate(rbx = generator, ecx = Hz, r8d = inc, r9d = mod): its rate from now on: Hz * inc / mod, as a
; step a bus clock tick: Hz * inc * 21 ns * 2^64 / (mod * 10^9).  inc and mod the same is a frame at every
; tick of its clock, and so are 0 and 0: the drivers write that before they change the clock, and IRIX
; 6.5's leaves it so when the ratio is the one it had (48 kHz to 44.1).  It waits for a frame then.
gen_rate:
  xor eax, eax
  mov [rbx + gen_t.rate], eax
  mov [rbx + gen_t.base], rax
  mov [rbx + gen_t.step], rax
  cmp r8d, r9d
  ja .ret                                         ; (faster than its clock: nothing)
  jb .ratio
  mov r8d, 1
  mov r9d, 1
.ratio:
  test r8d, r8d
  jz .ret
  mov eax, ecx
  imul rax, r8
  mov r10, rax
  mov ecx, r9d
  xor edx, edx
  mov r11d, r9d
  shr r11d, 1
  add rax, r11
  div rcx
  mov [rbx + gen_t.rate], eax
  imul rdx, r10, BUS_NS
  mov eax, 1000000000
  imul rcx, rax
  xor eax, eax
  div rcx
  mov [rbx + gen_t.base], rax
  mov r10, rax
  movsxd rcx, dword [g_snd_trim]
  imul rcx
  shrd rax, rdx, 32
  add rax, r10
  mov [rbx + gen_t.step], rax
.ret:
  ret

; ── what time does ──────────────────────────────────────────────────────────────────────────────

; void aso_tick(u64 bus clock rcx), every round
aso_tick:
  cmp dword [g_aso], 0
  jl .ret
  push rcx
  sub rsp, 32
  mov rax, [last_now]
  cmp rcx, rax
  cmovb rcx, rax
  mov [last_now], rcx
  cmp dword [nrun], 0
  je .quiet
  call sync
.quiet:
  mov rcx, [last_now]
  call asoser_tick
  add rsp, 40
.ret:
  ret

; u64 aso_due(): the device clock of the next thing it raises by itself; all ones: none
aso_due:
  or rax, -1
  cmp dword [g_aso], 0
  jl .ret
  sub rsp, 40
  call asoser_due                                 ; a bus clock, or all ones
  cmp rax, -1
  je .out
  mov rcx, rax
  call ip19_dev_at
.out:
  add rsp, 40
.ret:
  ret
