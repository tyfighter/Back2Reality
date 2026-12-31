;
; ioboard.asm - the IO3 board in MP Bus slot F (pa 0x17c00000-0x17ffffff)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The register map is IRIX clover2.h ("IO2 Board Addresses"; project memory "IRIX 5.3
;  headers").  What the PROM and IRIX use is modelled (below, and further down: the interrupt
;  fabric, error capture, SCSI DMA, VME loopback); the rest shows itself through the access log:
;
;    - every register the code below doesn't know is backed by plain storage: a read returns
;      what was last written there (0 at power-up), and both are logged as unknown.  That is
;      enough for write/read-back tests and keeps the log honest about what is faked.
;    - modelled so far:
;        ID      0x17fffff0  byte 0 (data bits 31:24) = 3: IO3 rev 1 (IO3_REV1_ID).
;                0x17fffff3  ID2, byte 3 (bits 7:0) = 0: the bi-endian IO3 (IO3_REV2_ID2).
;                            GUESS from the PROM file name "io3bprom".
;        SWITCH  0x17f30000  read: the switch register, data bits 23:16 (the PROM reads
;                            0xb7f30000 and shifts right by 16).  Patterns: PON 0x81, SYMMON
;                            0x82, NODIAG 0x84, MPDEBUG 0x88.  0 by default (-s on the command
;                            line).
;        PROM    0x17e00004 + 8 i   the 256 KB diagnostic PROM (IO3_PROM_ADDR), four byte-wide
;                            64 KB chips read in parallel: the word holds byte i of chip 0 in
;                            bits 31:24 ... chip 3 in bits 7:0.  The IP PROM copies chip k to
;                            0xb0600000 + k * 0x10000, so the image file (io3bprom.*.bin) is
;                            that 256 KB region in order: chip k = file bytes [64K k, 64K k + 64K).
;                            (Inferred from the IP15 PROM's copy loop at 0xbfc051a8.)
;        A24/DMA mapper (8K entries)
;                0x17fa0000  write (A24MAPW): entry (data >> 16) & 0x1fff = data & 0xffff
;                0x17fb0000  write (A24MAPR): select entry (data >> 16) & 0x1fff for reading
;                0x17f28000  read (A24MAPDATA): the selected entry << 12 (MAPD_MASK 0x0ffff000)
;                            (From the PROM's "I/O Mapper" test at 0xbfc16f90.)
;        NVRAM   0x17f10000 + 8 i      the SmartWatch-socketed 2 KB SRAM (ds1216.asm)
;        SCSI    0x17f08007/0x17f08107, 0x17f0c007/0x17f0c107   the WD33C93As (wd33c93.asm)
;        VME     0x17c00000-0x17c1ffff  A16 (non-privileged, supervisor): no VME cards, so every
;                            access is an MP Bus error like an absent device (BET 5 reading,
;                            4 writing).  Without this the monitor's probes "found" a National
;                            Instruments GPIB board.
;        IOLED   0x17f20000  byte 0 (data bits 31:24): the LED bits as written, and clover2.h's
;                            read-only bits: IOLED_IDDATA 0x80 and IOLED_RMW 0x40 read 0,
;                            IOLED_INT 0x20 ("interrupt being processed by IO2") reads 1.
;                            GUESS: IOLED_INT is active low - the IRIX 5.3 kernel (unix.IP5,
;                            the static routine after setmpvector, 0x8001d33c) writes CLEARMASK
;                            and then waits for it to read 1; our board never has an interrupt
;                            half delivered.
;        MPBERR0/1 0x17f48000 / 0x17f4c000  the MP Bus error capture (io_berr below); with
;                            nothing captured MPBERR1's bit 8 ("valid", active low) reads 1 -
;                            ide prints the MP Bus error registers after a test unless it is
;                            set (0xb00501d8).
;        SCSInCNTR 0x17f54000 / 0x17f58000  the SCSI DMA registers (dma_lo): stored, bit 31
;                            (DMA_BUSERR) reads 1 = no MP Bus error.  The IO3 monitor treats a
;                            0 there as "Bus error during SCSI DMA", so it is active low.
;        MODE    0x17f40000-3   stored; byte 3 bits 0x40 / 0x80 drive SCSI0 / SCSI1's reset
;                            pins (SCSI0_RESET, SCSI1_RESET)
;        IOTIMER 0x17f44000  read: a counter of 32 bits that never stops, IOTIMER_HZ (16 MHz) steps
;                            a second: of the host's clock on host time (host/b2r.asm
;                            host_iotimer), else of the reading CPU's cycles.  No CPU reads less than
;                            another has read: IRIX 5.3 takes a time that went back for one that went
;                            once round, 268 s.  It notes the counter at each entry into the kernel
;                            and each way out (its accounts of every process's time) and at each
;                            clock tick (gettimeofday is the tick and what the counter has done
;                            since).  A write isn't seen (GUESS: nothing writes it).
;        ENET    0x17fc0000 / 0x17fc0008 (RDP / RAP), the ID PROM at 0x17ff0000 + 8 i, MODE3 bit 0
;                (reset), the ring RAM 0x17ff4000-0x17ff7fff (storage): sys/lance.asm, unless
;                the board file sets BOARD_LANCE 0 (none does); then plain storage
;        Interrupts.  IO3 levels: 0 = SCSI/ENET in the IO2-compatible scheme (the PROM uses it
;        for both SCSI controllers), 1-7 VME, 8 SCSI0, 9 SCSI1, 10 ENET.
;          INTMASK 0x17fe0000  read: mask bits 7:0 in data bits 31:24, the requests ("pending")
;                              of levels 7:0 in bits 23:16; levels 15:8 likewise in bits 15:8
;                              and 7:0 (GUESS for the IO3 extension)
;          CLEARMASK 0x17fe0000 write: disable the levels written; SETMASK 0x17fe8000: enable.
;                              Writes use the read's lanes: levels 7:0 in data bits 31:24,
;                              15:8 in bits 15:8 (mask_bits)
;          IOINTVECTOR 0x17f60000 + 8 L   per level: bits 11:8 destination CPU, bits 7:0
;                              status.  12 bits are stored.  Bit 12 (clover2.h INTSTAT_BERR)
;                              reads 1: it is active low - the IRIX 5.3 kernel's IO interrupt
;                              routine (unix.IP5 0x8001d4f4) reports "Bus error during VME DMA"
;                              when it reads 0.  No bus errors during DMA are modelled.
;                              Vectors 0, 8, 9 and 10 read their bits 7:0 as live request status
;                              - the PROM's vector test only compares their bits 11:8 - vector
;                              0: bit 0 SCSI0, bit 1 SCSI1 (the PROM wants 1 = asserted on IO3);
;                              vectors 8/9: bit 0; vector 10 (ENET, not modelled): 0.
;          Delivery: when a source asserts its interrupt (on each of its enabled levels), or an
;          enabled level's request is up when it becomes enabled, the board sends a Sync Bus
;          interrupt from id F to the vector's destination CPU, which latches the level in its
;          SBCC's fintpending (the PROM's check at 0xbfc067a4).  GUESS: edge triggered per
;          source - level 0 is shared, and the PROM resets SCSI0 while SCSI1 still has an
;          interrupt pending.  Sending a level's interrupt clears that level's mask bit: the
;          software re-arms it with SETMASK.  ide's SCSI interrupt test (io 10, 0xb0081ebc) sets
;          the mask, waits for fintpending and then requires the mask bit to read 0 ("CLEARMASK
;          register didn't get cleared").
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "hostcpu.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%define ARRAYS mpbus                              ; (its arrays': mem.inc)

default rel
bits 64

extern r3k_be_mask
extern host_iotimer                               ; (host/b2r.asm)

global io_read, io_write, g_ioprom, g_ioprom_size, g_switch
extern nv_read, nv_write, scsi_read, scsi_write, scsi_pin_reset, scsi_poll, scsi_tick, g_scsi_irq
extern sbcc_io_irq
%if BOARD_LANCE
extern lance_read, lance_write, lance_reset_pin, lance_tick, lance_idprom, g_lance_irq
global io_store_ptr, io_map_ptr                   ; (the LANCE's DMA: its ring RAM, the mapper)
%endif
%if BOARD_DMA_SNOOP
extern l2_dma, l2_written, g_fx_ctx
%endif

IO_BASE      equ PA_MPDEV + 15 * PA_MPDEV_SIZE    ; 0x17c00000
; (a device read's extra latency: g_io_lat, the board's BOARD_IO_EXTRA << 32)
OFF_PROM     equ 0x200000                         ; 0x17e00000
OFF_PROM_END equ 0x280000
OFF_SWITCH   equ 0x330000                         ; 0x17f30000
OFF_ID       equ 0x3ffff0                         ; 0x17fffff0
OFF_MAPW     equ 0x3a0000                         ; 0x17fa0000
OFF_MAPR     equ 0x3b0000                         ; 0x17fb0000
OFF_MAPDATA  equ 0x328000                         ; 0x17f28000

section .rdata
align 16
io_swap:       db 3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12 ; (io_scsi_dma)

section .data
align 8
g_switch:      dd 0

section .bss
alignb 64
g_ioprom:      resq 1                             ; the PROM image file bytes (not swizzled)
g_ioprom_size: resd 1
               resd 1
io_store_ptr:  array PA_MPDEV_SIZE                ; backing for everything not modelled
io_map_ptr:    array 8192 * 2                     ; the A24/DMA mapper
alignb 64
io_mapsel:     resd 1
io_mask:       resd 1                             ; interrupt level enables
io_last:       resd 1                             ; enabled requests already delivered
io_lastsrc:    resd 1                             ; the interrupt sources' lines last time
io_vec:        resd 16                            ; interrupt vectors (12 bits each)
io_berr0:      resd 1                             ; captured MP Bus error: the address ...
io_berr1:      resd 1                             ; ... and MPBERR1 (bit 8 = 0: valid)
io_berr_valid: resb 1                             ; 1 = a capture is held
alignb 8
io_timer:      resq 1                             ; the most any CPU has read of IOTIMER, on cycle time

section .text

OFF_NVRAM     equ 0x310000                        ; 0x17f10000
OFF_NVRAM_END equ 0x314000
OFF_SCSI0A    equ 0x308004                        ; the words holding 0x17f08007 / 0x17f08107
OFF_SCSI0D    equ 0x308104
OFF_SCSI1A    equ 0x30c004
OFF_SCSI1D    equ 0x30c104
OFF_MODE      equ 0x340000                        ; 0x17f40000
OFF_IOTIMER   equ PA_IOTIMER - IO_BASE            ; 0x17f44000
OFF_INTMASK   equ 0x3e0000                        ; 0x17fe0000 (read) / CLEARMASK (write)
OFF_SETMASK   equ 0x3e8000                        ; 0x17fe8000
OFF_VEC       equ 0x360000                        ; 0x17f60000
OFF_VEC_END   equ 0x360080
OFF_VME_END   equ 0x020000                        ; 0x17c00000-0x17c1ffff: VME A16
OFF_SCSI0CNT  equ 0x354000                        ; 0x17f54000 SCSI0CNTR (the driver's dma_lo)
OFF_SCSI1CNT  equ 0x358000                        ; 0x17f58000 SCSI1CNTR
OFF_MPBERR1   equ 0x34c000                        ; 0x17f4c000 MPBERR1
OFF_MPBERR0   equ 0x348000                        ; 0x17f48000 MPBERR0
OFF_IOLED     equ 0x320000                        ; 0x17f20000 IO board LED / status
OFF_ERDP      equ 0x3c0000                        ; 0x17fc0000 the LANCE's RDP (sys/lance.asm)
OFF_ERAP      equ 0x3c0008                        ; 0x17fc0008 its RAP
OFF_EIDPROM   equ 0x3f0000                        ; 0x17ff0000 + 8 i: the Ethernet ID PROM

; ecx = the interrupt sources' lines: bit 0 SCSI0, 1 SCSI1, 2 the LANCE (BOARD_LANCE)
%macro IO_SOURCES 0
  mov ecx, [g_scsi_irq]
%if BOARD_LANCE
  mov eax, [g_lance_irq]
  shl eax, 2
  or ecx, eax
%endif
%endmacro

; eax = the interrupt requests by level (bit L), from the devices' lines.  Clobbers ecx.
io_requests:
  IO_SOURCES
  xor eax, eax
  test ecx, 7
  setnz al                                        ; level 0: SCSI0 | SCSI1 | ENET
  bt ecx, 2
  jnc .noenet
  or eax, 1 << 10                                 ; level 10: ENET
.noenet:
  and ecx, 3
  shl ecx, 8                                      ; levels 8, 9: SCSI0, SCSI1
  or eax, ecx
  ret

; void io_update_irq(): deliver rising enabled requests over the Sync Bus
global io_update_irq
io_update_irq:
  push rbx
  push rsi
  sub rsp, 40
  ; a source that has just asserted interrupts on its levels (level 0 is shared by every
  ; source, so it fires once per source assertion, not once per change of the OR) ...
  IO_SOURCES
  mov edx, [io_lastsrc]
  mov [io_lastsrc], ecx
  not edx
  and ecx, edx                                    ; sources that rose
  xor ebx, ebx
  test ecx, 7
  setnz bl                                        ; level 0
  bt ecx, 2
  jnc .noenet
  or ebx, 1 << 10                                 ; level 10: ENET
.noenet:
  and ecx, 3
  shl ecx, 8                                      ; levels 8, 9
  or ebx, ecx
  ; ... and so does a level that becomes enabled while its request is up
  call io_requests
  and eax, [io_mask]
  mov esi, eax
  mov ecx, [io_last]
  not ecx
  and ecx, eax
  or ebx, ecx
  and ebx, [io_mask]                              ; deliver these
  mov [io_last], esi
  andn eax, ebx, [io_mask]                        ; ... and the board disarms them (see above)
  mov [io_mask], eax
.next:
  test ebx, ebx
  jz .out
  tzcnt edx, ebx
  btr ebx, edx
  lea rax, [io_vec]
  mov ecx, [rax + rdx*4]
  shr ecx, 8
  and ecx, 15
  cmp ecx, [g_ncpus]
  jae .next                                       ; not a CPU we have
  lea rax, [g_node]
  mov rcx, [rax + rcx*8]
  call sbcc_io_irq                                ; (rcx = node, edx = level)
  jmp .next
.out:
  BACK 40, rbx, rsi

; void io_tick(): the SCSI controllers' timed completions
global io_tick
io_tick:
  sub rsp, 40
  call scsi_tick
%if BOARD_LANCE
  call lance_tick                                 ; (the transmitter's ring poll)
%endif
  call io_update_irq
  add rsp, 40
  ret

; scsi_now(): before a read of the interrupt state (INTMASK, a live vector): a SCSI command whose
; time has come completes now, and its interrupt goes out, as io_tick would at the round's end, so
; that a guest polling the board sees it when it is due (its time is CPU 0's cycles, valid in the
; middle of a quantum: sys/wd33c93.asm).  (Until 2026-12-13 only io_tick looked: up to a round
; late.)  Clobbers the volatile registers.
scsi_now:
  sub rsp, 40
  xor ecx, ecx
  call scsi_poll
  mov ecx, 1
  call scsi_poll
  call io_update_irq
  add rsp, 40
  ret

; u64 io_read(node_t *rcx, u32 pa edx)
io_read:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  mov eax, edx
  sub eax, IO_BASE
  cmp eax, OFF_VME_END
  jb .vme
  cmp eax, OFF_PROM
  jb .store
  cmp eax, OFF_PROM_END
  jb .prom
  cmp eax, OFF_NVRAM
  jb .scsi
  cmp eax, OFF_NVRAM_END
  jb .nvram
  cmp eax, OFF_SWITCH
  je .switch
  cmp eax, OFF_ID
  je .id
  cmp eax, OFF_MAPDATA
  je .mapdata
  cmp eax, OFF_INTMASK
  je .intmask
  cmp eax, OFF_MPBERR1
  je .mpberr1
  cmp eax, OFF_MPBERR0
  je .mpberr0
  cmp eax, OFF_IOTIMER
  je .iotimer
  cmp eax, OFF_IOLED
  je .ioled
  cmp eax, OFF_SCSI0CNT
  je .dmalo
  cmp eax, OFF_SCSI1CNT
  je .dmalo
  cmp eax, OFF_VEC
  jb .store
  cmp eax, OFF_VEC_END
  jb .vec
%if BOARD_LANCE
  cmp eax, OFF_ERDP
  je .erdp
  cmp eax, OFF_ERAP
  je .erap
  mov ecx, eax
  sub ecx, OFF_EIDPROM
  cmp ecx, 32 * 8
  jb .eidprom
%endif
.store:
  mov r8, [io_store_ptr]
  mov eax, [r8 + rax]
  test dword [g_trace], TRACE_UNKNOWN
  jz .out
  mov [rsp + 32], eax
  mov rcx, rbx
  mov edx, LOGK_READ
  mov r8d, esi
  mov r9d, eax
  call node_log_access
  mov eax, [rsp + 32]
  jmp .out
.iotimer:
  cmp dword [g_dev_host], 0
  je .iotimer_cyc
  call host_iotimer
  jmp .out
.iotimer_cyc:                                     ; (cycles * 16 MHz / cycles a second; a CPU that is
  DEVCLOCK rbx                                    ; behind another in its cycles sees the counter
  mov ecx, IOTIMER_HZ                             ; stand)
  mul rcx
  mov ecx, [g_cpu_hz]
  div rcx
  mov rcx, [io_timer]
  cmp rax, rcx
  cmovb rax, rcx
  mov [io_timer], rax
  jmp .out
.vme:                                             ; no VME cards: an absent device
  mov rcx, rbx
  mov edx, 5                                      ; IOEACK
  mov r8d, esi
  call node_bus_error
  xor eax, eax
  test dword [g_trace], TRACE_UNKNOWN
  jz .out
  mov rcx, rbx
  mov edx, LOGK_READ
  mov r8d, esi
  xor r9d, r9d
  call node_log_access
  xor eax, eax
  jmp .out
.scsi:
  xor ecx, ecx
  xor edx, edx
  cmp eax, OFF_SCSI0A
  je .sc
  inc edx
  cmp eax, OFF_SCSI0D
  je .sc
  inc ecx
  xor edx, edx
  cmp eax, OFF_SCSI1A
  je .sc
  inc edx
  cmp eax, OFF_SCSI1D
  jne .store
.sc:
  call scsi_read                                  ; the byte is guest byte 3: bits 7:0
  mov [rsp + 32], eax
  call io_update_irq
  mov eax, [rsp + 32]
  jmp .dev
.nvram:
  test eax, 7
  jnz .store
  sub eax, OFF_NVRAM
  shr eax, 3
  mov ecx, eax
  call nv_read
  shl eax, 24
  jmp .dev
.prom:
  test eax, 7
  jz .store                                       ; even words: the Ethernet DRAM (ETMEM)
  sub eax, OFF_PROM + 4
  shr eax, 3                                      ; byte index in each chip
  mov ecx, [g_ioprom_size]
  shr ecx, 2                                      ; chip size
  cmp eax, ecx
  jae .zero
  mov r8, [g_ioprom]
  add r8, rax
  movzx eax, byte [r8]
  shl eax, 8
  mov al, [r8 + rcx]
  shl eax, 8
  mov al, [r8 + rcx*2]
  shl eax, 8
  lea r9, [rcx + rcx*2]
  mov al, [r8 + r9]
  jmp .dev
.zero:
  xor eax, eax
  jmp .dev
%if BOARD_LANCE
.erdp:
  xor ecx, ecx
  call lance_read
  jmp .dev
.erap:
  mov ecx, 1
  call lance_read
  jmp .dev
.eidprom:                                         ; byte i in bits 15:8; bits 7:0 the status,
  test ecx, 7                                     ; EBE (bit 2, active low) = 1: no DMA bus
  jnz .store                                      ; error (sys/lance.asm)
  shr ecx, 3
  lea r8, [lance_idprom]
  movzx eax, byte [r8 + rcx]
  shl eax, 8
  or eax, 4
  jmp .dev
%endif
.switch:
  mov eax, [g_switch]
  movzx eax, al
  shl eax, 16
  jmp .dev
.id:
  mov eax, 3 << 24                                ; IO3; ID2 bit 0 = 0 (bi-endian)
  jmp .dev
.mapdata:
  mov eax, [io_mapsel]
  mov r8, [io_map_ptr]
  movzx eax, word [r8 + rax*2]
  shl eax, 12
  jmp .dev
.mpberr1:                                         ; the capture, or stored with bit 8 = 1
  mov eax, [io_berr1]                             ; (valid is active low: ide's 0xb00501d8
  cmp byte [io_berr_valid], 0                     ; reports an error unless it is set)
  jne .dev
  mov r8, [io_store_ptr]
  mov eax, [r8 + OFF_MPBERR1]
  or eax, 0x100
  jmp .dev
.mpberr0:                                         ; the captured address, or stored
  mov eax, [io_berr0]
  cmp byte [io_berr_valid], 0
  jne .dev
  mov r8, [io_store_ptr]
  mov eax, [r8 + OFF_MPBERR0]
  jmp .dev
.ioled:                                           ; LED bits as stored, read-only bits live
  mov r8, [io_store_ptr]
  mov eax, [r8 + OFF_IOLED]
  and eax, ~0xE0000000                            ; IOLED_IDDATA, _RMW: 0
  or eax, 0x20000000                              ; IOLED_INT = 1: no interrupt in progress
  jmp .dev
.dmalo:                                           ; stored, but bit 31 = 1: no MP Bus error
  mov r8, [io_store_ptr]                          ; during DMA (DMA_BUSERR is active low: the
  mov eax, [r8 + rax]                             ; IO3 monitor's check at 0xb0604348)
  or eax, 0x80000000
  jmp .dev
.intmask:
  call scsi_now
  call io_requests
  mov ecx, [io_mask]
  movzx edx, cl
  shl edx, 24
  movzx r8d, al
  shl r8d, 16
  or edx, r8d
  mov r8d, ecx
  and r8d, 0xff00                                 ; mask 15:8 → bits 15:8
  or edx, r8d
  mov r8d, eax
  shr r8d, 8
  movzx r8d, r8b                                  ; requests 15:8 → bits 7:0
  or edx, r8d
  mov eax, edx
  jmp .dev
.vec:
  test eax, 7
  jnz .store
  sub eax, OFF_VEC
  shr eax, 3                                      ; level
  cmp eax, 10
  ja .v_read
  cmp eax, 1                                      ; a live vector (0, 8, 9, 10): SCSI caught up
  jb .v_now                                       ; first (scsi_now)
  cmp eax, 8
  jb .v_read
.v_now:
  mov [rsp + 32], eax
  call scsi_now
  mov eax, [rsp + 32]
.v_read:
  lea r8, [io_vec]
  mov edx, [r8 + rax*4]
  mov ecx, [g_scsi_irq]
  cmp eax, 0
  je .v0
  cmp eax, 8
  je .v8
  cmp eax, 9
  je .v9
  cmp eax, 10
  je .vlive
  mov eax, edx                                    ; stored, 12 bits
  or eax, 0x1000                                  ; INTSTAT_BERR = 1: no bus error
  jmp .dev
.v0:
  and ecx, 3                                      ; bit 0 SCSI0, bit 1 SCSI1
%if BOARD_LANCE
  mov eax, [g_lance_irq]                          ; bit 2 the LANCE (1 = asserted: ide io 13
  shl eax, 2                                      ; waits for it, 0xa0125fcc)
  or ecx, eax
%endif
  jmp .vlive2
.v8:
  and ecx, 1
  jmp .vlive2
.v9:
  shr ecx, 1
  and ecx, 1
  jmp .vlive2
.vlive:
  xor ecx, ecx
%if BOARD_LANCE
  mov ecx, [g_lance_irq]                          ; vector 10: bit 0 the LANCE (GUESS)
%endif
.vlive2:
  and edx, 0xf00
  or edx, ecx
  or edx, 0x1000                                  ; INTSTAT_BERR = 1: no bus error
  mov eax, edx
.dev:
  test dword [g_trace], TRACE_DEV
  jz .out
  mov [rsp + 32], eax
  mov rcx, rbx
  mov edx, LOGK_READ | LOGK_DEV
  mov r8d, esi
  mov r9d, eax
  call node_log_access
  mov eax, [rsp + 32]
.out:
  mov eax, eax
  mov rdx, [g_io_lat]
  or rax, rdx
  BACK 40, rbx, rsi

; void io_write(node_t *rcx, u32 pa edx, u32 data r8d, u32 be r9d)
;   Everything is also merged into the backing store (so unknown registers read back).
io_write:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  mov r13d, edx
  sub r13d, IO_BASE                               ; offset
  mov r10, [io_store_ptr]
  add r10, r13
  lea r11, [r3k_be_mask]
  mov eax, r12d
  and eax, 15
  mov eax, [r11 + rax*4]
  mov ecx, edi
  and ecx, eax
  andn eax, eax, [r10]
  or eax, ecx
  mov [r10], eax
  mov eax, r13d
  cmp eax, OFF_VME_END
  jb .vme
  cmp eax, OFF_MAPW
  je .mapw
  cmp eax, OFF_MAPR
  je .mapr
  cmp eax, OFF_MODE
  je .mode
  cmp eax, OFF_MPBERR0
  je .mpberr0
  cmp eax, OFF_INTMASK
  je .clearmask
  cmp eax, OFF_SETMASK
  je .setmask
  cmp eax, OFF_NVRAM
  jb .scsi
  cmp eax, OFF_NVRAM_END
  jb .nvram
  cmp eax, OFF_VEC
  jb .unknown
  cmp eax, OFF_VEC_END
  jb .vec
%if BOARD_LANCE
  cmp eax, OFF_ERDP
  je .erdp
  cmp eax, OFF_ERAP
  je .erap
%endif
.unknown:
  test dword [g_trace], TRACE_UNKNOWN
  jz .out
  mov edx, r12d
  shl edx, 8
  or edx, LOGK_WRITE
  jmp .log
.vme:                                             ; no VME cards: an absent device
  mov rcx, rbx
  mov edx, 4                                      ; IOWACK
  mov r8d, esi
  call node_bus_error
  jmp .unknown
%if BOARD_LANCE
.erdp:                                            ; the halfword in data bits 15:0
  xor ecx, ecx
  jmp .ewrite
.erap:
  mov ecx, 1
.ewrite:
  mov edx, edi
  call lance_write
  call io_update_irq
  jmp .devlog
%endif
.mapw:                                            ; entry (data >> 16) = data & 0xffff
  mov eax, edi
  shr eax, 16
  and eax, 0x1fff
  mov r10, [io_map_ptr]
  mov [r10 + rax*2], di
  jmp .devlog
.mapr:
  mov eax, edi
  shr eax, 16
  and eax, 0x1fff
  mov [io_mapsel], eax
  jmp .devlog
.mpberr0:                                         ; a word write re-arms the capture
  cmp r12d, 15
  jne .out
  mov byte [io_berr_valid], 0
  jmp .out
.mode:                                            ; byte 3: the SCSI reset pins
  mov r10, [io_store_ptr]
  movzx eax, byte [r10 + r13]                     ; (host byte 0 = guest byte 3)
  mov [rsp + 24], eax
  xor ecx, ecx
  xor edx, edx
  test eax, 0x40
  setnz dl
  call scsi_pin_reset
  mov eax, [rsp + 24]
  mov ecx, 1
  xor edx, edx
  test eax, 0x80
  setnz dl
  call scsi_pin_reset
%if BOARD_LANCE
  mov eax, [rsp + 24]                             ; bit 0 (ET_NRESET): 1 holds the LANCE in reset
  xor ecx, ecx                                    ; on IO3 (sys/lance.asm)
  test eax, 1
  setnz cl
  call lance_reset_pin
%endif
  call io_update_irq
  jmp .devlog
.clearmask:
  call mask_bits
  not eax
  and [io_mask], eax
  mov eax, [io_mask]
  and [io_last], eax                              ; a re-enabled level can fire again
  call io_update_irq
  jmp .devlog
.setmask:
  call mask_bits
  or [io_mask], eax
  call io_update_irq
  jmp .devlog
.scsi:
  xor ecx, ecx
  xor edx, edx
  cmp eax, OFF_SCSI0A
  je .sc
  inc edx
  cmp eax, OFF_SCSI0D
  je .sc
  inc ecx
  xor edx, edx
  cmp eax, OFF_SCSI1A
  je .sc
  inc edx
  cmp eax, OFF_SCSI1D
  jne .unknown
.sc:
  test r12d, 1
  jz .devlog                                      ; not the controller's byte
  mov r8d, edi
  movzx r8d, r8b
  call scsi_write
  call io_update_irq
  jmp .devlog
.nvram:
  test eax, 7
  jnz .unknown
  test r12d, BE_LANE3
  jz .unknown
  sub eax, OFF_NVRAM
  shr eax, 3
  mov ecx, eax
  mov edx, edi
  shr edx, 24
  call nv_write
  jmp .devlog
.vec:
  test eax, 7
  jnz .unknown
  sub eax, OFF_VEC
  shr eax, 3
  mov r10, [io_store_ptr]
  mov ecx, [r10 + r13]                            ; the merged word
  and ecx, 0xfff
  lea r10, [io_vec]
  mov [r10 + rax*4], ecx
  jmp .devlog
.devlog:
  test dword [g_trace], TRACE_DEV
  jz .out
  mov edx, r12d
  shl edx, 8
  or edx, LOGK_WRITE | LOGK_DEV
.log:
  mov rcx, rbx
  mov r8d, esi
  mov r9d, edi
  call node_log_access
.out:
  BACK 32, rbx, rsi, rdi, r12, r13

; mask_bits(): eax = the levels a CLEARMASK/SETMASK write names (edi = data, r12d = be).  The
; same lanes as an INTMASK read: levels 7:0 in data bits 31:24, levels 15:8 in bits 15:8.  The
; PROM byte-writes 1 << L for levels below 8 and word-writes 1 << L (0x100, 0x200) above
; (0xbfc069d0); ide's SCSI interrupt test word-writes 0x01000700 to clear levels 0, 8, 9 and 10
; (io 10, 0xb008215c).  GUESS: bits 23:16 and 7:0 of a write are ignored.
mask_bits:
  mov eax, edi
  shr eax, 24                                     ; levels 7:0
  cmp r12d, BE_LANE3
  je .done                                        ; a byte write carries only those
  mov ecx, edi
  and ecx, 0xff00                                 ; levels 15:8
  or eax, ecx
.done:
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  MP Bus error capture.  The IO board watches the MP Bus and latches the first failing cycle:
;  MPBERR0 (0x17f48000) = its address, MPBERR1 (0x17f4c000) = clover2.h's union mpberr1 -
;  bit 8 valid (active low), bit 6 read, bits 5:4 errtype (0 cache, 1 DMA, 2 3-way, 3 PIO),
;  bits 3:0 the bus master's MP Bus ID; bits 31:16 (wbaddr) are kept as stored.  A word write
;  to MPBERR0 re-arms it (ide's 0xb0050244 and 0xb00501d8 do sw $zero there after reading).
;  ide's io 12 (0xb0066fb0) reads a word of absent memory and wants MPBERR0 = that pa, a read,
;  errtype 0 and its own CPU as the master.  GUESSES: a CPU's absent-device cycles are PIO (3);
;  MODE2 / MODE3 (bytes 2 and 3 of these words) read as the capture while it is held.
; ════════════════════════════════════════════════════════════════════════════════════════════════

global io_berr

; void io_berr(node_t *rcx, u32 pa edx, u32 type r8d): a CPU's cycle failed (MPSR BET type, or
; 1: an IP17's uncached memory read, a DMA-class cycle with wbaddr = pa[31:16]).
; Preserves everything but rax and r8.
io_berr:
  cmp byte [io_berr_valid], 0
  jne .out
  mov byte [io_berr_valid], 1
  mov [io_berr0], edx
  cmp r8d, 1
  je .dma
  mov eax, 0x30                                   ; PIO
  cmp r8d, 4                                      ; IOWACK: a write
  je .w
  test r8d, r8d
  jnz .r                                          ; IOEACK: a PIO read
  xor eax, eax                                    ; NBREAD: a memory (cache) read
.r:
  or eax, 0x40
.w:
  mov r8d, [rcx + node_t.id]
  and r8d, 15
  or eax, r8d
  push rcx
  mov rcx, [io_store_ptr]
  mov r8d, [rcx + OFF_MPBERR1]
  and r8d, 0xffff0000
  or eax, r8d
  pop rcx
  mov [io_berr1], eax
.out:
  ret
.dma:                                             ; the IP17's uncached memory reads go over the
  mov eax, 0x50                                   ; MP Bus as DMA-class reads (errtype 1, read):
  mov r8d, [rcx + node_t.id]                      ; ide's io 9 (0xa0124b3c) and ECC_INTR want
  and r8d, 15                                     ; that and MPBERR0 = pa.  wbaddr (bits 31:16)
  or eax, r8d                                     ; = pa[31:16] for ECC_INTR (0xa012bd24);
  mov r8d, edx                                    ; GUESS that the capture always sets it
  and r8d, 0xffff0000
  or eax, r8d
  mov [io_berr1], eax
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  SCSI DMA.  Each controller's DMA engine walks its own 64 entries of the mapper - SCSI0 from
;  entry 0x1fc0, SCSI1 from 0x1f80 (clover2.h's IO3 map; the monitor's 0xb0603ae4 / 0xb0603bf4
;  use exactly these bases) - one 4 KB page per entry, starting at the byte offset the driver
;  wrote to the controller's dma_lo register (SCSInCNTR, bits 11:0; bit 15 DMA_READFLAG = into
;  memory).  The monitor's 0xb0603e58 loads the entries with (entry << 16) | (pa >> 12), and its
;  0xb06039f8 writes dma_lo = (buffer & 0xfff) | read flag.  Memory beyond the RAM is skipped.
;  DMA is instantaneous (the controller adds a transfer delay to its completion).
; ════════════════════════════════════════════════════════════════════════════════════════════════

global io_scsi_dma

; void io_scsi_dma(u32 ctl ecx, u8 *buf rdx, u32 bytes r8d, u32 into_memory r9d)
;   A page of the window at a time.  The RAM holds each guest word as a host word, so the byte at A is at
; A ^ 3 (r3k.inc section 2): whole words are copied with their bytes turned round, anything else byte by
; byte.  (Until 2026-12-19 everything went byte by byte, and each 16 were made known to the CPUs on their
; own: some 2.5 us a page, with the device lock held.)
io_scsi_dma:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48                                     ; [rsp + 32] the line l2_dma is at
  mov rsi, rdx                                    ; host buffer
  mov r12d, r8d                                   ; bytes left
  mov r13d, r9d
  mov eax, OFF_SCSI0CNT
  mov r14d, 0x1fc0                                ; map base
  test ecx, ecx
  jz .c0
  mov eax, OFF_SCSI1CNT
  mov r14d, 0x1f80
.c0:
  mov r8, [io_store_ptr]
  mov ebx, [r8 + rax]
  and ebx, 0xfff                                  ; byte offset into the mapped window
.page:
  test r12d, r12d
  jz .done
  mov eax, ebx
  shr eax, 12
  and eax, 63
  add eax, r14d
  mov r11, [io_map_ptr]
  movzx edi, word [r11 + rax*2]                   ; the page
  shl edi, 12
  mov eax, ebx
  and eax, 0xfff
  or edi, eax                                     ; edi = pa
  mov r15d, 4096
  sub r15d, eax
  cmp r15d, r12d
  cmova r15d, r12d                                ; r15d = the bytes that go to or from this page
  cmp edi, [g_ram_size]
  jae .next
%if BOARD_DMA_SNOOP
  cmp dword [g_family], FAMILY_IP17               ; the CPUs' L2s, where they are modelled (l2.asm: the
  jae .copy                                       ; R3000 boards on the accurate core), see each line
  cmp qword [g_fx_ctx], 0
  jne .copy
  mov eax, edi
.line:
  mov [rsp + 32], eax
  mov ecx, eax
  mov edx, r13d
  call l2_dma
  mov eax, [rsp + 32]
  and eax, ~15
  add eax, 16
  lea ecx, [rdi + r15]
  cmp eax, ecx
  jb .line
.copy:
%endif
  mov eax, edi
  or eax, r15d
  test eax, 3
  jnz .bytes
  mov rax, [g_ram]
  add rax, rdi                                    ; rax = to, rdx = from
  mov rdx, rsi
  test r13d, r13d
  jnz .words
  xchg rax, rdx
.words:
  vbroadcasti128 ymm1, [io_swap]
  mov ecx, r15d
  sub ecx, 32
  jb .rest
.w32:
  vmovdqu ymm0, [rdx]
  vpshufb ymm0, ymm0, ymm1
  vmovdqu [rax], ymm0
  add rdx, 32
  add rax, 32
  sub ecx, 32
  jae .w32
.rest:
  add ecx, 32
  jz .copied
.w4:
  mov r8d, [rdx]
  bswap r8d
  mov [rax], r8d
  add rdx, 4
  add rax, 4
  sub ecx, 4
  jnz .w4
.copied:
  vzeroupper
  jmp .there
.bytes:
  xor ecx, ecx
.byte:
  lea eax, [rdi + rcx]
  xor eax, 3
  add rax, [g_ram]
  test r13d, r13d
  jz .out
  mov dl, [rsi + rcx]
  mov [rax], dl
  jmp .byte_next
.out:
  mov dl, [rax]
  mov [rsi + rcx], dl
.byte_next:
  inc ecx
  cmp ecx, r15d
  jb .byte
.there:
%if BOARD_DMA_SNOOP
  test r13d, r13d
  jz .next
  mov ecx, edi
  mov edx, r15d
  call l2_written                                 ; (the CPUs' decoded pages hear about it)
%endif
.next:
  add rsi, r15
  add ebx, r15d
  sub r12d, r15d
  jmp .page
.done:
  BACK 48, rbx, rsi, rdi, r12, r13, r14, r15

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  VME loopback.  The CPU's VME windows make the IO3 board a VME master.  No VME cards are
;  installed, so the only slave on the bus is the IO3 board itself, which answers into memory.
;
;  A24: pa 0x12000000-0x12ffffff non-privileged, 0x13000000-0x13ffffff supervisor (clover2.h
;  VME_A24NPBASE / VME_A24SBASE).  The board answers A24 addresses below 0x800000 ("IO2/3 does
;  not respond to any A24 address with the highest bit on", clover2.h) through mapper entry
;  (address >> 12) - the A24 part of the 8K map: pa = entry << 12 | (address & 0xfff).  ide's
;  "memory test via vme24 space" (0xb0065580) maps entry i, writes through 0xb2000000 + (i << 12)
;  and reads the page back through DIRECT_MEM.
;
;  A32: pa 0x20000000-0x2fffffff non-privileged, 0x30000000-0x3fffffff supervisor (the one-VME-bus
;  layout in clover2.h).  The VME address is {MODE0 bits 3:0, pa[27:0]}: IRIX's M0_MASTER = 1 gives
;  its documented "VME address 0x10000000:0x1FFFFFFF".  The slave side (clover2.h's mapper note):
;  "the MSB bit has to be set in order for the mapper to be activated, the next 3 bits must match
;  bit 28-30 of the MODE register which are set to 0, the next 3 bits are don't care, then the next
;  13 are decoded by the mapper", i.e. VME 1000 xxx i:13 off:12 -> entry i.  ide's VME32 test
;  (0xb0065cf0) writes MODE0 = 8 for its mapped pass (entry (pa >> 12) & 0x1fff) and MODE0 = 0
;  for its "Unmapped" pass, where a write to pa 0x20000000 + X must land in memory at X.
;  GUESSES: the "bits 30:28" the slave compares against are fixed at 0 (not a register); an
;  address with VME[31:28] = 0 is the unmapped slave window, memory pa = VME[27:0].
;
;  Anything else is an absent device (bus error IOEACK / IOWACK).  Byte lanes pass straight
;  through (VME is big-endian, like memory).  GUESS: the MODE1 LE32/LE64 swizzles are not applied.
; ════════════════════════════════════════════════════════════════════════════════════════════════

global io_vme_read, io_vme_write

; rax = the RAM byte offset for VME pa edx, or -1 if nobody answers.  Clobbers rcx, r8.
vme_pa:
  mov eax, edx
  cmp eax, 0x20000000
  jae .a32
  and eax, 0xffffff
  cmp eax, 0x800000
  jae .none
.mapped:                                          ; eax = the address, entry = eax >> 12 (13 bits)
  mov ecx, eax
  shr ecx, 12
  and ecx, 0x1fff
  mov r8, [io_map_ptr]
  movzx ecx, word [r8 + rcx*2]
  shl ecx, 12
  and eax, 0xffc
  or eax, ecx
.check:
  cmp eax, [g_ram_size]
  jae .none
  ret
.a32:
  mov r8, [io_store_ptr]
  movzx ecx, byte [r8 + OFF_MODE + 3]             ; MODE0 = byte 0 = data bits 31:24
  and ecx, 15
  shl ecx, 28
  and eax, 0x0fffffff
  or eax, ecx                                     ; the VME address
  mov ecx, eax
  shr ecx, 28
  jz .unmapped
  cmp ecx, 8
  je .mapped
  jmp .none
.unmapped:
  and eax, ~3
  jmp .check
.none:
  mov rax, -1
  ret

; u64 io_vme_read(node_t *rcx, u32 pa edx)
io_vme_read:
  push rbx
  sub rsp, 48
  mov rbx, rcx
  call vme_pa
  test rax, rax
  js .absent
%if BOARD_DMA_SNOOP
  mov [rsp + 32], rax
  mov ecx, eax
  xor edx, edx
  call l2_dma                                     ; an IO read: the L2s give up M (l2.asm)
  mov rax, [rsp + 32]
%endif
  mov rcx, [g_ram]
  mov eax, [rcx + rax]
  mov rdx, [g_io_lat]
  or rax, rdx
  BACK 48, rbx
.absent:
  mov rcx, rbx
  mov r8d, edx                                    ; the pa
  mov edx, 5                                      ; IOEACK
  call node_bus_error
  mov rax, [g_io_lat]
  BACK 48, rbx

; void io_vme_write(node_t *rcx, u32 pa edx, u32 data r8d, u32 be r9d)
io_vme_write:
  push rbx
  push rsi
  sub rsp, 56
  mov rbx, rcx
  mov esi, r8d
  call vme_pa
  test rax, rax
  js .absent
%if BOARD_DMA_SNOOP
  mov [rsp + 32], rax
  mov [rsp + 40], r9
  mov ecx, eax
  mov edx, 1
  call l2_dma                                     ; an IO write: the L2s drop the line
  mov rax, [rsp + 32]
  mov r9, [rsp + 40]
%endif
  mov rcx, [g_ram]
  and r9d, 15                                     ; only the bytes written (node.asm MERGE)
  V4
  kmovd k1, r9d
  vmovd xmm0, esi
  vmovdqu8 [rcx + rax]{k1}, xmm0
  V4_ELSE
  add rcx, rax
  push rax
  mov eax, esi
  V3_LANES rcx, r9d
  pop rax
  V4_END
%if BOARD_DMA_SNOOP
  mov ecx, eax
  mov edx, 4
  call l2_written
%endif
  jmp .out
.absent:
  mov rcx, rbx
  mov r8d, edx                                    ; the pa
  mov edx, 4                                      ; IOWACK
  call node_bus_error
.out:
  BACK 56, rbx, rsi
