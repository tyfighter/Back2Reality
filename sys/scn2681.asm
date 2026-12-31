;
; scn2681.asm - Signetics SCN2681 DUART (up to three per CPU)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Placement (Ty): DUART0 at pa 0x1f800000 on the even CPU of a board, DUART1 at 0x1fa00000 on
;  every CPU, DUART2 at 0x1f400000 on single-CPU boards.  All three interrupt on Int1 (ORed with
;  SBCC level 1).  X1 = 3.6864 MHz (Ty).  Registers: IRIX struct cn_reg - register n is the byte
;  at offset 0x10 * n, i.e. data bits 31:24 of that word (RS3:RS0 = pa[7:4], an inference).
;
;      n   read                         write            (cn_reg name)
;      0   MR1A / MR2A                  MR1A / MR2A      cnc_mode   (channel A)
;      1   SRA                          CSRA             cnc_stat / cnc_clockselect
;      2   (BRG test)                   CRA              cnc_cmd
;      3   RHRA                         THRA             cnc_data
;      4   IPCR                         ACR              cn_inport_change
;      5   ISR                          IMR              cn_isr
;      6   CTU                          CTUR             cn_ctupper
;      7   CTL                          CTLR             cn_ctlower
;      8-11  the same for channel B
;      12  (reserved)                   (reserved)       cn_snipe
;      13  IP                           OPCR             cn_inport
;      14  start counter command        set OP bits      cn_startcount
;      15  stop counter command         reset OP bits    cn_stopcount
;
;  The console: channel A of CPU 0's DUART1 is the PROM's console port (the PROM's putc polls
;  0xbfa00010 and writes 0xbfa00030), so it is connected to the host's stdin/stdout.  CPU 0's
;  DUART0 is the keyboard's (IRIX duart(7)): channel A the keyboard (sys/kbd.asm: what the CPU
;  transmits goes to kbd_tx, keys arrive through duart_rx), channel B the mouse (sys/mouse.asm,
;  receive only).  Every other line is connected to nothing (transmitted characters vanish;
;  nothing is ever received).
;
;  Simplifications (deliberate):
;    - Transmission is instantaneous: a character written to THR is out at once, TxRDY never
;      drops while the transmitter is enabled, TxEMT is always 1.  Baud rates are ignored.
;    - The four channel modes are modelled (MR2[7:6]): normal, automatic echo, local loopback
;      (the PROM's UART test uses it), remote loopback.
;    - Counter/timer: timer mode from X1 or X1/16, counter mode from X1/16.  IP2 and the
;      transmitter clocks as C/T sources produce no ticks.
;    - Input port: IP5..IP0 read as 1 (GUESS: pulled up, nothing changes, no IPCR deltas).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global duart_init, duart_read, duart_write, duart_tick, duart_rx, duart_rx_pending
extern io4_duart_rx, io4_duart_rx_pending         ; (sys/io4.asm)

section .rdata

section .text

; rdi = &node->duart[index] from rcx = node, edx = index
%macro DUART_PTR 0
  imul eax, edx, duart_t_size
  lea rdi, [rcx + node_t.duart + rax]
%endmacro

; void duart_init(node_t *rcx, u32 index edx): power-up state, mark present
duart_init:
  push rdi
  DUART_PTR
  mov byte [rdi + duart_t.present], 1
  mov [rdi + duart_t.index], dl
  mov byte [rdi + duart_t.ip], 0x3f
  ; CPU 0's DUART1 channel A is the console, its DUART0 channel A the keyboard
  cmp dword [rcx + node_t.id], 0
  jne .done
  cmp edx, 1
  jne .kbd
  mov byte [rdi + duart_t.a + dch_t.port], 1
  jmp .done
.kbd:
  test edx, edx
  jnz .done
  mov byte [rdi + duart_t.a + dch_t.port], 2
.done:
  pop rdi
  ret

; rax = X1 ticks now (rcx = node).  Clobbers rdx.
x1_now:
  DEVCLOCK rcx
  mov rdx, [g_tick_mul]
  mul rdx
  shrd rax, rdx, 32
  ret

; ── counter/timer ───────────────────────────────────────────────────────────────────────────────
; ct_div(rdi = duart): eax = X1 ticks per C/T clock (1 or 16), 0 = no clock; edx = 1 timer mode
ct_div:
  movzx eax, byte [rdi + duart_t.acr]
  shr eax, 4
  and eax, 7
  xor edx, edx
  cmp eax, 4
  setae dl
  cmp eax, 6
  je .x1
  cmp eax, 7
  je .x16
  cmp eax, 3
  je .x16
  xor eax, eax
  ret
.x1:
  mov eax, 1
  ret
.x16:
  mov eax, 16
  ret

; ct_preload(rdi): eax = CTUR:CTLR, 0 → 65536
ct_preload:
  movzx eax, byte [rdi + duart_t.ctur]
  shl eax, 8
  mov al, [rdi + duart_t.ctlr]
  test eax, eax
  jnz .ok
  mov eax, 0x10000
.ok:
  ret

; ct_update(rcx = node, rdi = duart): set ISR[3] if the C/T reached its terminal count since the
; last look.  Returns eax = the C/T's current count (for CTU/CTL reads).  Clobbers rax, rcx, rdx,
; r8-r11.
ct_update:
  cmp byte [rdi + duart_t.ctrun], 0
  je .stopped
  call ct_div
  test eax, eax
  jz .stopped
  mov r10d, edx                                   ; timer mode?
  mov r9d, eax                                    ; ticks per clock
  call x1_now
  sub rax, [rdi + duart_t.ct_t0]
  xor edx, edx
  div r9                                          ; rax = C/T clocks since the start
  mov r8, rax
  call ct_preload
  mov r11d, eax                                   ; P
  test r10d, r10d
  jz .counter
  ; timer: square wave of period 2P, ISR[3] once per period; the count reloads every P
  lea rcx, [r11 * 2]
  mov rax, r8
  xor edx, edx
  div rcx                                         ; rax = full periods
  cmp rax, [rdi + duart_t.ct_seen]
  jbe .tcount
  mov [rdi + duart_t.ct_seen], rax
  or byte [rdi + duart_t.isrx], 8
.tcount:
  mov rax, r8
  xor edx, edx
  div r11
  mov eax, r11d
  sub eax, edx
  and eax, 0xffff
  ret
.counter:                                         ; counts down from P, ISR[3] at 0, wraps
  cmp r8, r11
  jb .cvalue
  cmp qword [rdi + duart_t.ct_seen], 0
  jne .cvalue
  mov qword [rdi + duart_t.ct_seen], 1
  or byte [rdi + duart_t.isrx], 8
.cvalue:
  mov eax, r11d
  sub eax, r8d
  and eax, 0xffff
  ret
.stopped:
  call ct_preload
  and eax, 0xffff
  ret

; ct_change(rbx = node, rdi = duart): the C/T's mode, source or preload is about to change (ACR's
; bits 6:4, CTUR, CTLR; a write of the same value changes nothing): it is brought up to now under
; the settings it has (ct_update, ISR[3] for what it has reached), and a running C/T counts on from
; now, so that the new settings apply from the change.
; GUESS: whether the chip finishes its current period with the old preload first isn't known here
; (docs/duart.md: no datasheet checked).  (Until 2026-12-13 a change applied from the C/T's start:
; a longer preload left ISR[3] silent until the arithmetic from the start had caught up.)  Keeps
; r9 (the byte to store); clobbers rax, rcx, rdx, r8, r10, r11.
ct_change:
  push r9
  mov rcx, rbx
  call ct_update
  pop r9
  cmp byte [rdi + duart_t.ctrun], 0
  je .out
  mov rcx, rbx
  call x1_now
  mov [rdi + duart_t.ct_t0], rax
  mov qword [rdi + duart_t.ct_seen], 0
.out:
  ret

; ── channel helpers ─────────────────────────────────────────────────────────────────────────────
; chan_sr(rsi = channel): al = SR
chan_sr:
  movzx eax, byte [rsi + dch_t.err]
  and eax, 0xf0
  cmp byte [rsi + dch_t.rxn], 0
  je .norx
  or eax, 1                                       ; RxRDY
  cmp byte [rsi + dch_t.rxn], 3
  jb .norx
  or eax, 2                                       ; FFULL
.norx:
  or eax, 8                                       ; TxEMT (transmission is instantaneous)
  cmp byte [rsi + dch_t.txen], 0
  je .done
  or eax, 4                                       ; TxRDY
.done:
  ret

; duart_isr(rdi = duart): eax = ISR
duart_isr:
  push rsi
  movzx r8d, byte [rdi + duart_t.isrx]
  and r8d, 0xcc                                   ; bits 2, 3, 6, 7
  lea rsi, [rdi + duart_t.a]
  call chan_sr
  mov ecx, eax
  shr ecx, 2
  and ecx, 1                                      ; TxRDYA → bit 0
  or r8d, ecx
  mov ecx, eax                                    ; MR1A[6]: FFULL instead of RxRDY
  test byte [rsi + dch_t.mr1], 0x40
  jz .ra
  shr ecx, 1
.ra:
  and ecx, 1
  shl ecx, 1
  or r8d, ecx
  lea rsi, [rdi + duart_t.b]
  call chan_sr
  mov ecx, eax
  shr ecx, 2
  and ecx, 1
  shl ecx, 4
  or r8d, ecx
  mov ecx, eax
  test byte [rsi + dch_t.mr1], 0x40
  jz .rb
  shr ecx, 1
.rb:
  and ecx, 1
  shl ecx, 5
  or r8d, ecx
  mov eax, r8d
  pop rsi
  ret

; duart_irq(rcx = node, rdi = duart): ISRC_DUARTn = (ISR & IMR) != 0
duart_irq:
  mov r11, rcx
  call duart_isr
  movzx edx, byte [rdi + duart_t.imr]
  and eax, edx
  movzx ecx, byte [rdi + duart_t.index]
  mov edx, ISRC_DUART0
  shl edx, cl
  test eax, eax
  jz .clear
  or [r11 + node_t.isrc], edx
  ret
.clear:
  not edx
  and [r11 + node_t.isrc], edx
  ret

; rx_push(rsi = channel, al = byte): eax = 1 if stored, 0 if the FIFO was full (overrun)
rx_push:
  movzx edx, byte [rsi + dch_t.rxn]
  cmp edx, 3
  jae .full
  mov [rsi + dch_t.rx + rdx], al
  inc byte [rsi + dch_t.rxn]
  mov eax, 1
  ret
.full:
  or byte [rsi + dch_t.err], 0x10                 ; overrun
  xor eax, eax
  ret

; tx_out(rsi = channel, al = byte): the character leaves the transmitter
tx_out:
  movzx edx, byte [rsi + dch_t.mr2]
  shr edx, 6
  cmp edx, 2
  je .loop                                        ; local loopback: back into our receiver
  cmp edx, 3
  je .drop                                        ; remote loopback: the CPU can't transmit
  cmp byte [rsi + dch_t.port], 1
  jne .kbd
  push rsi
  sub rsp, 32
  mov ecx, eax
  call con_putc
  add rsp, 32
  pop rsi
.drop:
  ret
.kbd:
  cmp byte [rsi + dch_t.port], 2
  jne .drop
  push rsi
  sub rsp, 32
  mov ecx, eax
  call kbd_tx
  add rsp, 32
  pop rsi
  ret
.loop:
  cmp byte [rsi + dch_t.rxen], 0
  je .drop
  jmp rx_push

; ════════════════════════════════════════════════════════════════════════════════════════════════

; u32 duart_read(node_t *rcx, u32 index edx, u32 pa r8d): the byte in data bits 31:24
duart_read:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov r12, rcx
  DUART_PTR
  mov eax, r8d
  shr eax, 4
  and eax, 15
  lea rsi, [rdi + duart_t.a]
  cmp eax, 8
  jb .cha
  lea rsi, [rdi + duart_t.b]
.cha:
  mov edx, eax
  and edx, 7
  cmp eax, 12
  jae .misc
  cmp edx, 0
  je .mr
  cmp edx, 1
  je .sr
  cmp edx, 3
  je .rhr
  cmp edx, 2
  je .zero                                        ; test registers
  ; 4..7 only exist once (channel A side)
  cmp eax, 4
  je .ipcr
  cmp eax, 5
  je .isr
  cmp eax, 6
  je .ctu
  cmp eax, 7
  je .ctl
  jmp .zero
.mr:
  cmp byte [rsi + dch_t.mrp], 0
  jne .mr2
  mov byte [rsi + dch_t.mrp], 1
  movzx eax, byte [rsi + dch_t.mr1]
  jmp .have
.mr2:
  movzx eax, byte [rsi + dch_t.mr2]
  jmp .have
.sr:
  call chan_sr
  jmp .have
.rhr:
  movzx eax, byte [rsi + dch_t.rx]                ; the oldest character (stale if empty)
  cmp byte [rsi + dch_t.rxn], 0
  je .have
  mov edx, [rsi + dch_t.rx]
  shr edx, 8
  mov [rsi + dch_t.rx], edx
  dec byte [rsi + dch_t.rxn]
  jmp .have
.ipcr:
  movzx eax, byte [rdi + duart_t.ipdelta]
  shl eax, 4
  movzx edx, byte [rdi + duart_t.ip]
  and edx, 15
  or eax, edx
  mov byte [rdi + duart_t.ipdelta], 0
  and byte [rdi + duart_t.isrx], ~0x80
  jmp .have
.isr:
  mov rcx, rbx
  call ct_update
  call duart_isr
  jmp .have
.ctu:
  mov rcx, rbx
  call ct_update
  shr eax, 8
  jmp .have
.ctl:
  mov rcx, rbx
  call ct_update
  movzx eax, al
  jmp .have
.misc:
  cmp eax, 13
  je .ip
  cmp eax, 14
  je .start
  cmp eax, 15
  je .stop
  jmp .zero                                       ; 12: reserved ("snipe")
.ip:
  movzx eax, byte [rdi + duart_t.ip]
  or eax, 0xc0
  jmp .have
.start:                                           ; start counter: (re)load the preload, run
  mov rcx, rbx
  call x1_now
  mov [rdi + duart_t.ct_t0], rax
  and qword [rdi + duart_t.ct_seen], 0
  mov byte [rdi + duart_t.ctrun], 1
  and byte [rdi + duart_t.isrx], ~8
  jmp .zero
.stop:                                            ; stop counter: clears ISR[3]; stops a counter
  mov rcx, rbx
  call ct_update
  and byte [rdi + duart_t.isrx], ~8
  call ct_div
  test edx, edx
  jnz .zero                                       ; timer mode keeps running
  mov byte [rdi + duart_t.ctrun], 0
.zero:
  xor eax, eax
.have:
  shl eax, 24
  mov ebx, eax
  mov rcx, r12
  call duart_irq
  mov rcx, r12
  call node_update_pins
  mov eax, ebx
  BACK 40, rbx, rsi, rdi, r12

; void duart_write(node_t *rcx, u32 index edx, u32 pa r8d, u32 data r9d, u32 be [rsp + 40])
duart_write:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov r12, rcx
  test dword [rsp + 40 + 32 + 40], BE_LANE3
  jz .out
  DUART_PTR
  shr r9d, 24                                     ; the byte
  mov eax, r8d
  shr eax, 4
  and eax, 15
  lea rsi, [rdi + duart_t.a]
  cmp eax, 8
  jb .cha
  lea rsi, [rdi + duart_t.b]
.cha:
  mov edx, eax
  and edx, 7
  cmp eax, 12
  jae .misc
  cmp edx, 0
  je .mr
  cmp edx, 1
  je .csr
  cmp edx, 2
  je .cr
  cmp edx, 3
  je .thr
  cmp eax, 4
  je .acr
  cmp eax, 5
  je .imr
  cmp eax, 6
  je .ctur
  cmp eax, 7
  je .ctlr
  jmp .done
.mr:
  cmp byte [rsi + dch_t.mrp], 0
  jne .mr2
  mov [rsi + dch_t.mr1], r9b
  mov byte [rsi + dch_t.mrp], 1
  jmp .done
.mr2:
  mov [rsi + dch_t.mr2], r9b
  jmp .done
.csr:
  mov [rsi + dch_t.csr], r9b
  jmp .done
.thr:
  cmp byte [rsi + dch_t.txen], 0
  je .done
  movzx edx, byte [rsi + dch_t.mr2]
  shr edx, 6
  cmp edx, 1
  je .done                                        ; automatic echo: the CPU can't transmit
  mov eax, r9d
  call tx_out
  jmp .done
.cr:
  mov eax, r9d
  shr eax, 4
  and eax, 7
  cmp eax, 1
  je .c_mrp
  cmp eax, 2
  je .c_rxreset
  cmp eax, 3
  je .c_txreset
  cmp eax, 4
  je .c_err
  cmp eax, 5
  je .c_brk
  jmp .c_en                                       ; 0 none, 6/7 start/stop break: ignored
.c_mrp:
  mov byte [rsi + dch_t.mrp], 0
  jmp .c_en
.c_rxreset:
  mov byte [rsi + dch_t.rxen], 0
  mov byte [rsi + dch_t.rxn], 0
  and byte [rsi + dch_t.err], ~0x10
  jmp .c_en
.c_txreset:
  mov byte [rsi + dch_t.txen], 0
  jmp .c_en
.c_err:
  mov byte [rsi + dch_t.err], 0
  jmp .c_en
.c_brk:
  lea rax, [rdi + duart_t.b]
  mov dl, ~0x04
  cmp rsi, rax
  jne .c_brka
  mov dl, ~0x40
.c_brka:
  and [rdi + duart_t.isrx], dl
.c_en:
  mov eax, r9d
  and eax, 3
  cmp eax, 1
  jne .c_rxoff
  mov byte [rsi + dch_t.rxen], 1
.c_rxoff:
  cmp eax, 2
  jne .c_tx
  mov byte [rsi + dch_t.rxen], 0
.c_tx:
  mov eax, r9d
  shr eax, 2
  and eax, 3
  cmp eax, 1
  jne .c_txoff
  mov byte [rsi + dch_t.txen], 1
.c_txoff:
  cmp eax, 2
  jne .done
  mov byte [rsi + dch_t.txen], 0
  jmp .done
.acr:
  mov al, [rdi + duart_t.acr]
  xor al, r9b
  test al, 0x70                                   ; (the C/T's mode and source: bits 6:4)
  jz .acr_set
  call ct_change
.acr_set:
  mov [rdi + duart_t.acr], r9b
  jmp .done
.imr:
  mov [rdi + duart_t.imr], r9b
  jmp .done
.ctur:
  cmp [rdi + duart_t.ctur], r9b
  je .done
  call ct_change
  mov [rdi + duart_t.ctur], r9b
  jmp .done
.ctlr:
  cmp [rdi + duart_t.ctlr], r9b
  je .done
  call ct_change
  mov [rdi + duart_t.ctlr], r9b
  jmp .done
.misc:
  cmp eax, 13
  je .opcr
  cmp eax, 14
  je .opset
  cmp eax, 15
  je .opreset
  jmp .done
.opcr:
  mov [rdi + duart_t.opcr], r9b
  jmp .done
.opset:
  or [rdi + duart_t.op], r9b
  jmp .done
.opreset:
  not r9d
  and [rdi + duart_t.op], r9b
.done:
  mov rcx, r12
  call duart_irq
  mov rcx, r12
  call node_update_pins
.out:
  BACK 40, rbx, rsi, rdi, r12

; void duart_tick(node_t *rcx, u32 index edx): the counter/timer's interrupt
duart_tick:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov r12, rcx
  DUART_PTR
  mov rcx, rbx
  call ct_update
  mov rcx, r12
  call duart_irq
  BACK 40, rbx, rsi, rdi, r12

; u32 duart_rx_pending(node_t *rcx, u32 index edx, u32 channel r8d) -> eax = the characters waiting in
; that channel's receive FIFO, not yet read by the guest (sys/mouse.asm: a block has been read once
; it is 0).  Clobbers rax.
duart_rx_pending:
  cmp dword [g_family], FAMILY_IP19               ; (the Onyx's serial ports: sys/io4.asm)
  jae io4_duart_rx_pending
  push rdi
  DUART_PTR
  lea rax, [rdi + duart_t.a]
  test r8d, r8d
  jz .ch
  lea rax, [rdi + duart_t.b]
.ch:
  movzx eax, byte [rax + dch_t.rxn]
  pop rdi
  ret

; u32 duart_rx(node_t *rcx, u32 index edx, u32 channel r8d, u32 byte r9d): a character arrives on
; the line.  Returns 1 if the receiver took it, 0 if it can't (disabled, or FIFO full: the host
; keeps it and offers it again later - flow control instead of overruns).
duart_rx:
  cmp dword [g_family], FAMILY_IP19
  jae io4_duart_rx
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov r12, rcx
  DUART_PTR
  lea rsi, [rdi + duart_t.a]
  test r8d, r8d
  jz .ch
  lea rsi, [rdi + duart_t.b]
.ch:
  xor ebx, ebx
  cmp byte [rsi + dch_t.rxen], 0
  je .done
  movzx edx, byte [rsi + dch_t.mr2]
  shr edx, 6
  cmp edx, 2
  je .done                                        ; local loopback: the line is disconnected
  cmp byte [rsi + dch_t.rxn], 3
  jae .done
  mov eax, r9d
  call rx_push
  mov ebx, 1
  movzx edx, byte [rsi + dch_t.mr2]
  shr edx, 6
  cmp edx, 1
  jne .done
  cmp byte [rsi + dch_t.port], 1                  ; automatic echo
  jne .done
  sub rsp, 32
  mov ecx, r9d
  call con_putc
  add rsp, 32
.done:
  test dword [g_trace], TRACE_DUART
  jz .notrace
  call rx_trace
.notrace:
  mov rcx, r12
  call duart_irq
  mov rcx, r12
  call node_update_pins
  mov eax, ebx
  BACK 40, rbx, rsi, rdi, r12

; rx_trace(rsi = channel, rdi = DUART, r9d = byte, ebx = taken): -U.  Logs "duart rx XX taken,
; fifo N imr M" or "duart rx XX refused: rxen E fifo N imr M".
rx_trace:
  push r12
  sub rsp, 32
  mov r12d, r9d
  LOG "duart rx ", HEX8 r12d
  test ebx, ebx
  jz .refused
  LOG " taken, fifo "
  jmp .fifo
.refused:
  LOG " refused: rxen ", DEC byte [rsi + dch_t.rxen], " fifo "
.fifo:
  LOG DEC byte [rsi + dch_t.rxn], " imr ", HEX8 byte [rdi + duart_t.imr], NL
  mov r9d, r12d
  add rsp, 32
  pop r12
  ret
