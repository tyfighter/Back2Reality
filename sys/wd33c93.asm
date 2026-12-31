;
; wd33c93.asm - the IO3 board's two Western Digital WD33C93A SCSI bus interface controllers
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Ports (clover2.h): SCSI0 at 0x17f08007 (address / auxiliary status) and 0x17f08107 (data),
;  SCSI1 at 0x17f0c007 / 0x17f0c107.  Offset 7 is guest byte 3 of the word: data bits 7:0.
;
;    address port, write    selects register n (0x00-0x1f)
;    address port, read     the auxiliary status: bit 7 INT, 6 LCI (last command ignored),
;                           5 BSY, 4 CIP (command in progress), 0 DBR (data buffer ready)
;    data port              reads / writes register n; the address then advances, except for
;                           the auxiliary status (0x1f), command (0x18) and data (0x19) registers
;
;  Registers: 00 own ID (bit 3 EAF: advanced features) ... 02 timeout period, 03-0e CDB,
;  0f target LUN, 10 command phase, 11 synchronous transfer, 12-14 transfer count, 15 destination
;  ID, 16 source ID, 17 SCSI status (reading it clears INT), 18 command, 19 data.
;
;  What is modelled: register storage, the address auto-increment, reset (the RESET command, and
;  the chip's master reset pin, driven by the IO board's MODE3 register bits 0x40 / 0x80; it
;  resets the SCSI bus too, so the targets: IRIX's wd93_resetbus pulses it), and
;  selection of targets: the disks and CD-ROMs of scsidev.asm answer, an empty ID times out.
;  Commands complete after a delay, then raise INT with a SCSI status:
;
;      reset (command or pin)              00h, or 01h when EAF is set ("reset with advanced
;                                          features"; a pin reset clears the own ID register)
;      select / select-and-transfer        to an absent target: 42h (timeout during selection)
;      to nobody                           after the timeout period: register 02 x 8 ms (GUESS:
;                                          the period formula with a 10 MHz chip clock), >= 8 ms
;      select-and-transfer (08h, 09h)      to a device (scsidev.asm): the whole command runs -
;      to a device                         CDB from registers 03-0e (LUN in 0f), the data
;                                          phase by DMA (ioboard.asm io_scsi_dma) for up to the
;                                          transfer count (12-14, decremented by what moved),
;                                          then: target LUN register 0f = the status byte,
;                                          command phase 10 = 60h, SCSI status 16h (select-and-
;                                          transfer completed).
;                                          A data phase longer than the count stops when the
;                                          count runs out: SCSI status 48h / 49h (unexpected
;                                          information phase, data out / in), command phase 46h
;                                          (data transfer completed).  The driver maps the next
;                                          64 pages, reloads the count, sets command phase 44h /
;                                          45h and issues select-and-transfer again, which
;                                          resumes the data phase.  (Inferred from IRIX 5.3's
;                                          wd93intr, 0x800b6bb4: mkfs writes 654,848 bytes in
;                                          one WRITE(10), the map holds 256K.  The resumption
;                                          skips selection and the identify; GUESS.)
;                                          Completion after 100 us + 8 cycles per byte (GUESS).
;      select (06h, 07h) to a device       no transfer: 11h, "select complete" (GUESS; the
;                                          monitor's driver doesn't use it)
;      abort / disconnect / set IDI        immediate, no interrupt (GUESS)
;      anything else                       logged; 41h (GUESS, meant as "invalid command";
;                                          IRIX wd93.h names 41h ST_UNEXPDISC, unexpected
;                                          disconnect - the chip's real status is unchecked)
;  A command written while INT is pending or a command is in progress (CIP) is ignored and sets
;  LCI.
;
;  INT drives the IO board's interrupt logic (ioboard.asm): g_scsi_irq bit n = controller n.  After a reset
;  the CPUs hear of it later than its reader (scsi_tick).
;  Time is CPU 0's cycle count; with the CPUs on threads it goes as fast as the faster of that and the
;  devices' clock (scsi_now).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

global scsi_read, scsi_write, scsi_pin_reset, scsi_poll, scsi_tick, scsi_pending, scsi_paused, g_scsi_irq
global scsi_clock
extern sdev_type, sdev_exec, sdev_out_done, sdev_reset, g_sx, io_scsi_dma
extern g_mt, mt_work                              ; (host/b2r.asm: 1: the CPUs on threads; mt.asm)

AUX_INT      equ 0x80
AUX_LCI      equ 0x40
AUX_BSY      equ 0x20
AUX_CIP      equ 0x10
; (the delays, in the run's cycles: scsi_clock)

struc wd_t
  .regs:    resb 32
  .addr:    resd 1
  .aux:     resd 1
  .status:  resd 1          ; the SCSI status the running command will end with
  .inreset: resd 1          ; the master reset pin is asserted
  .done:    resq 1          ; cycle at which the running command (CIP) completes
  ; a select-and-transfer's data phase (sat), kept across a pause for its resumption
  .xptr:    resq 1          ; host pointer to the rest of the data
  .xleft:   resd 1          ; bytes the target still wants to move (0: nothing pending)
  .xtotal:  resd 1          ; bytes of the whole data phase
  .xdir:    resd 1          ; 1 in, 2 out (sx_t.dir)
  .xtarget: resd 1
  .xstatus: resd 1          ; the target's status byte, for the completion
endstruc

section .bss
alignb 64
wd:          resb 2 * wd_t_size
g_scsi_irq:  resd 1
cyc_20us:    resd 1                               ; the delays in the run's cycles (scsi_clock): a
cyc_100us:   resd 1                               ; reset's 20 us, a transfer's 100 us, and 8 ms
             alignb 8
cyc_8ms:     resq 1
wd_clk:      resq 1                               ; the controllers' time (scsi_now), and where the
wd_cpu:      resq 1                               ; clocks it follows were: CPU 0's, the devices'
wd_dev:      resq 1

section .rdata

section .text

; scsi_clock(): the delays in cycles of the run's clock (sys/machine.asm sys_select, once g_cpu_hz is
; known)
scsi_clock:
  mov ecx, [g_cpu_hz]
  mov eax, ecx
  xor edx, edx
  mov r8d, 50000
  div r8d
  mov [cyc_20us], eax
  mov eax, ecx
  xor edx, edx
  mov r8d, 10000
  div r8d
  mov [cyc_100us], eax
  mov eax, ecx
  xor edx, edx
  mov r8d, 1000
  div r8d
  shl rax, 3
  mov [cyc_8ms], rax
  ret

; rax = scsi_now(): the controllers' time, in cycles: CPU 0's.  With the CPUs on threads CPU 0's go at
; the host's pace for what it does, or stand while it has no processor there, so then the time goes on
; as fast as the faster of CPU 0's cycles and the devices' clock (as sys/s1scsi.asm s1_now, where
; why).  Keeps every register but rax.
scsi_now:
  push rcx
  push rdx
  mov rax, [g_node]
  mov rax, [rax + node_t.cpu]
  mov rcx, [rax + r3k_t.now]
  mov rax, rcx
  sub rax, [wd_cpu]
  mov [wd_cpu], rcx
  mov rcx, [g_dev_now]
  mov rdx, rcx
  sub rdx, [wd_dev]
  mov [wd_dev], rcx
  cmp dword [g_mt], 0
  je .add
  cmp rax, rdx
  cmovl rax, rdx
.add:
  add rax, [wd_clk]
  mov [wd_clk], rax
  pop rdx
  pop rcx
  ret

; rbx = &wd[ecx]
%macro WD 0
  imul ebx, ecx, wd_t_size
  lea rax, [wd]
  add rbx, rax
%endmacro

; set_irq(ecx = controller): g_scsi_irq bit = INT
set_irq:
  mov eax, 1
  shl eax, cl
  test dword [rbx + wd_t.aux], AUX_INT
  jz .clr
  or [g_scsi_irq], eax
  ret
.clr:
  not eax
  and [g_scsi_irq], eax
  ret

; complete(rbx = chip, ecx = n): the running command ends: INT with its status (a reset's: scsi_tick)
complete:
  and dword [rbx + wd_t.aux], ~(AUX_CIP | AUX_BSY)
  or dword [rbx + wd_t.aux], AUX_INT
  mov eax, [rbx + wd_t.status]
  mov [rbx + wd_t.regs + 0x17], al
  cmp al, 1
  ja set_irq
  ret

; start(rbx = chip, ecx = n, eax = SCSI status, rdx = delay in cycles)
start:
  mov [rbx + wd_t.status], eax
  or dword [rbx + wd_t.aux], AUX_CIP | AUX_BSY
  call scsi_now
  add rax, rdx
  mov [rbx + wd_t.done], rax
  jmp mt_work                                     ; (the system thread's passes end it)

; u32 scsi_pending(): non-zero while either chip has a command running.  Its time is CPU 0's cycles, so the
; host doesn't wait then (dev_wait): a guest waiting for the disk gets it as fast as the cycles can go.
scsi_pending:
  lea rcx, [wd]
  mov eax, [rcx + wd_t.aux]
  or eax, [rcx + wd_t_size + wd_t.aux]
  and eax, AUX_CIP
  ret

; void scsi_tick(): the run loop's rounds, or the system thread's passes: commands whose time has come end,
; and a reset's interrupt goes out, 8 ms after its status can be read (GUESS).  IRIX's wd93halt resets both
; chips and polls for their status with no lock, while its interrupt handler waits on another CPU.  On the
; real machine the one that polls takes INT back before the other has come as far as reading the chip.  Here
; an access to it lasts as long as hundreds of instructions: the two met at its one address register
; ("Unexpected info phase" as a machine with several CPUs restarts), and the handler followed a null
; pointer for the status 41h that it read (one restart of twenty stopped).
scsi_tick:
  push rbx
  xor ecx, ecx
.chip:
  call scsi_poll
  WD
  test dword [rbx + wd_t.aux], AUX_INT
  jz .next
  call scsi_now
  sub rax, [rbx + wd_t.done]
  cmp rax, [cyc_8ms]
  jb .next
  call set_irq
.next:
  inc ecx
  cmp ecx, 2
  jb .chip
  pop rbx
  ret

; void scsi_poll(u32 n ecx): finish the running command if its time has come
scsi_poll:
  push rbx
  WD
  test dword [rbx + wd_t.aux], AUX_CIP
  jz .out
  call scsi_now
  cmp rax, [rbx + wd_t.done]
  jb .out
  call complete
.out:
  pop rbx
  ret

; sat(rbx = chip, esi = n): a select-and-transfer to a present target.  A new command runs the
; CDB (scsidev.asm sdev_exec); a resumption (the same target, command phase register 10 >= 44h,
; a data phase left over) continues that data phase.  Either way the data moves by DMA for up to
; the transfer count.  If the count runs out while the target still wants data, the chip stops
; there: SCSI status 48h (data out) / 49h (data in), command phase 46h, the rest kept for a
; resumption.  Otherwise the command completes: LUN register = the target's status byte, command
; phase 60h, SCSI status 16h.
sat:
  push rdi
  push r12
  push r13
  sub rsp, 32
  movzx r12d, byte [rbx + wd_t.regs + 0x15]
  and r12d, 7                                     ; target
  cmp dword [rbx + wd_t.xleft], 0
  je .new
  cmp r12d, [rbx + wd_t.xtarget]
  jne .new
  cmp byte [rbx + wd_t.regs + 0x10], 0x44
  jae .resume
.new:
  mov ecx, esi
  mov edx, r12d
  movzx r8d, byte [rbx + wd_t.regs + 0x0f]
  and r8d, 7                                      ; LUN
  lea r9, [rbx + wd_t.regs + 0x03]                ; CDB
  call sdev_exec
  test dword [g_trace], TRACE_SCSI
  jz .notrace
  call sat_trace
.notrace:
  mov [rbx + wd_t.xtarget], r12d
  mov eax, [g_sx + 0]                             ; sx_t.status
  mov [rbx + wd_t.xstatus], eax
  mov eax, [g_sx + 4]                             ; sx_t.dir: 1 in, 2 out
  mov [rbx + wd_t.xdir], eax
  xor ecx, ecx
  test eax, eax
  cmovnz ecx, [g_sx + 8]                          ; sx_t.len (none without a direction)
  mov [rbx + wd_t.xleft], ecx
  mov [rbx + wd_t.xtotal], ecx
  mov rax, [g_sx + 16]                            ; sx_t.ptr
  mov [rbx + wd_t.xptr], rax
  jmp .data
.resume:
  test dword [g_trace], TRACE_SCSI
  jz .data
  call resume_trace
.data:
  ; the data phase: as much as both sides want
  movzx edi, byte [rbx + wd_t.regs + 0x12]
  shl edi, 8
  mov dil, [rbx + wd_t.regs + 0x13]
  shl edi, 8
  mov dil, [rbx + wd_t.regs + 0x14]               ; transfer count
  mov r13d, [rbx + wd_t.xleft]
  cmp r13d, edi
  jbe .n
  mov r13d, edi
.n:
  test r13d, r13d
  jz .moved
  mov ecx, esi
  mov rdx, [rbx + wd_t.xptr]
  mov r8d, r13d
  xor r9d, r9d
  cmp dword [rbx + wd_t.xdir], 1
  sete r9b
  call io_scsi_dma
  add [rbx + wd_t.xptr], r13
  sub [rbx + wd_t.xleft], r13d
.moved:
  sub edi, r13d                                   ; what's left of the count
  mov [rbx + wd_t.regs + 0x14], dil
  shr edi, 8
  mov [rbx + wd_t.regs + 0x13], dil
  shr edi, 8
  mov [rbx + wd_t.regs + 0x12], dil
  mov edx, r13d
  shl edx, 3
  add edx, [cyc_100us]                            ; 100 us + 8 cycles a byte
  cmp dword [rbx + wd_t.xleft], 0
  je .complete
  ; the count ran out in the data phase: the target asks for more
  mov byte [rbx + wd_t.regs + 0x10], 0x46         ; data transfer completed
  mov eax, 0x48                                   ; unexpected information phase: data out
  cmp dword [rbx + wd_t.xdir], 1
  jne .pause
  mov eax, 0x49                                   ; ... data in
.pause:
  mov ecx, esi
  call start
  jmp .out
.complete:
  push rdx
  push rdx
  cmp dword [rbx + wd_t.xdir], 2
  jne .nodata
  mov ecx, esi
  mov edx, r12d
  mov r8d, [rbx + wd_t.xtotal]
  call sdev_out_done
.nodata:
  pop rdx
  pop rdx
  mov eax, [rbx + wd_t.xstatus]
  mov [rbx + wd_t.regs + 0x0f], al
  mov byte [rbx + wd_t.regs + 0x10], 0x60
  mov eax, 0x16
  mov ecx, esi
  call start
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  ret

; resume_trace(rbx = chip, esi = n, r12d = target): -S, a resumed data phase.  Logs "scsiN:
; target T resume count C left L".
resume_trace:
  sub rsp, 40
  movzx ecx, byte [rbx + wd_t.regs + 0x12]
  shl ecx, 8
  mov cl, [rbx + wd_t.regs + 0x13]
  shl ecx, 8
  mov cl, [rbx + wd_t.regs + 0x14]
  LOG "scsi", DEC esi, ": target ", DEC r12d, " resume count ", HEX32 ecx, " left ", \
      HEX32 dword [rbx + wd_t.xleft], NL
  add rsp, 40
  ret

; sat_trace(rbx = chip, esi = n, r12d = target): -S.  Logs "scsiN: target T cdb XX XX ...
; count C phase L moved M status S": the CDB (10 bytes from register 03), the transfer count
; programmed (registers 12-14), the data phase the device wants, how much of it the count lets
; through, and the device's status byte.
sat_trace:
  push rdi
  push r13
  sub rsp, 40
  LOG "scsi", DEC esi, ": target ", DEC r12d, " cdb"
  xor edi, edi
.cdb:
  movzx ecx, byte [rbx + wd_t.regs + 0x03 + rdi]
  LOG " ", HEX8 ecx
  inc edi
  cmp edi, 10
  jb .cdb
  LOG " count "
  movzx edi, byte [rbx + wd_t.regs + 0x12]
  shl edi, 8
  mov dil, [rbx + wd_t.regs + 0x13]
  shl edi, 8
  mov dil, [rbx + wd_t.regs + 0x14]
  LOG HEX32 edi, " phase "
  mov r13d, [g_sx + 8]
  xor ecx, ecx
  cmp dword [g_sx + 4], 0
  cmovne ecx, r13d
  mov r13d, ecx
  call log_hex32
  mov ecx, r13d
  cmp ecx, edi
  cmova ecx, edi
  LOG " moved ", HEX32 ecx, " status ", HEX8 byte [g_sx + 0], NL
  add rsp, 40
  pop r13
  pop rdi
  ret

; void scsi_pin_reset(u32 n ecx, u32 asserted edx): the master reset pin, and the bus's reset line
scsi_pin_reset:
  push rbx
  push rdi
  WD
  cmp edx, [rbx + wd_t.inreset]
  je .out
  mov [rbx + wd_t.inreset], edx
  test edx, edx
  jz .release
  ; asserted: everything stops, registers clear, INT drops
  xor eax, eax
  lea rdi, [rbx + wd_t.regs]
  mov qword [rdi], rax
  mov qword [rdi + 8], rax
  mov qword [rdi + 16], rax
  mov qword [rdi + 24], rax
  mov [rbx + wd_t.aux], eax
  mov [rbx + wd_t.addr], eax
  mov [rbx + wd_t.xleft], eax                     ; (a paused data phase is gone)
  call set_irq
  call sdev_reset                                 ; (ecx: the controller still)
  jmp .out
.release:                                         ; reset done: status 00h (own ID is cleared)
  xor eax, eax
  mov edx, [cyc_20us]
  call start
.out:
  pop rdi
  pop rbx
  ret

; u32 scsi_read(u32 n ecx, u32 port edx): port 0 = address/aux, 1 = data
scsi_read:
  push rbx
  push rsi
  sub rsp, 40
  mov esi, ecx
  WD
  call scsi_poll
  mov ecx, esi
  test edx, edx
  jnz .data
  mov eax, [rbx + wd_t.aux]                       ; the auxiliary status
  jmp .out
.data:
  mov edx, [rbx + wd_t.addr]
  cmp edx, 0x1f
  je .aux
  movzx eax, byte [rbx + wd_t.regs + rdx]
  cmp edx, 0x18
  je .out                                         ; command, data: no advance
  cmp edx, 0x19
  je .zero
  cmp edx, 0x17
  jne .inc
  and dword [rbx + wd_t.aux], ~(AUX_INT | AUX_LCI) ; reading the SCSI status clears INT
  push rax
  push rax
  call set_irq
  pop rax
  pop rax
.inc:
  inc edx
  and edx, 0x1f
  mov [rbx + wd_t.addr], edx
  jmp .out
.zero:
  xor eax, eax                                    ; no data transfers yet
  jmp .out
.aux:
  mov eax, [rbx + wd_t.aux]
.out:
  movzx eax, al
  BACK 40, rbx, rsi

; void scsi_write(u32 n ecx, u32 port edx, u32 byte r8d)
scsi_write:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov esi, ecx
  WD
  mov edi, r8d
  movzx edi, dil
  call scsi_poll
  mov ecx, esi
  test edx, edx
  jnz .data
  and edi, 0x1f
  mov [rbx + wd_t.addr], edi
  jmp .out
.data:
  cmp dword [rbx + wd_t.inreset], 0
  jne .out
  mov edx, [rbx + wd_t.addr]
  cmp edx, 0x18
  je .command
  cmp edx, 0x19
  je .out                                         ; data: no transfers yet
  cmp edx, 0x1f
  je .out
  mov [rbx + wd_t.regs + rdx], dil
  inc edx
  and edx, 0x1f
  mov [rbx + wd_t.addr], edx
  jmp .out
.command:
  mov [rbx + wd_t.regs + 0x18], dil
  test dword [g_trace], TRACE_DEV | TRACE_UNKNOWN
  jz .nolog
  LOG "scsi", DEC esi, ": command ", HEX8 edi, NL
  mov ecx, esi
.nolog:
  test dword [rbx + wd_t.aux], AUX_INT | AUX_CIP
  jz .run
  or dword [rbx + wd_t.aux], AUX_LCI              ; busy or interrupt pending: ignored
  jmp .out
.run:
  and dword [rbx + wd_t.aux], ~AUX_LCI
  mov eax, edi
  and eax, 0x7f                                   ; bit 7: single-byte transfer (SBT)
  test eax, eax
  jz .reset
  cmp eax, 0x06
  jb .immediate                                   ; abort, assert ATN, negate ACK, disconnect...
  cmp eax, 0x09
  jbe .select                                     ; select (with/without ATN, and transfer)
  cmp eax, 0x10
  je .immediate                                   ; set IDI
  ; unknown: invalid command
  mov eax, 0x41
  mov edx, [cyc_20us]
  call start
  jmp .out
.reset:
  xor eax, eax
  mov [rbx + wd_t.xleft], eax                     ; (a paused data phase is gone)
  test byte [rbx + wd_t.regs + 0x00], 0x08        ; EAF
  jz .r
  mov eax, 1
.r:
  mov edx, [cyc_20us]
  call start
  jmp .out
.select:
  push rax                                        ; (the command)
  push rax
  mov ecx, esi
  movzx edx, byte [rbx + wd_t.regs + 0x15]        ; destination ID
  and edx, 7
  call sdev_type
  test eax, eax
  pop rax
  pop rax
  jz .nobody
  cmp eax, 0x08
  jae .sat
  ; plain selection (no transfer): not used by the monitor's driver; completes as "select
  ; complete" so a caller would continue on its own (GUESS)
  mov eax, 0x11
  mov edx, [cyc_20us]
  call start
  jmp .out
.sat:
  call sat
  jmp .out
.nobody:                                          ; nobody is there: timeout during selection
  movzx eax, byte [rbx + wd_t.regs + 0x02]
  test eax, eax
  jnz .t
  mov eax, 1
.t:
  mov rdx, [cyc_8ms]
  imul rdx, rax
  mov eax, 0x42
  call start
  jmp .out
.immediate:
.out:
  mov ecx, esi
  call set_irq
  BACK 32, rbx, rsi, rdi

; u32 scsi_paused(u32 n ecx, u32 target edx): eax = 1 while controller n has a data phase with the
; target to go on with: xptr is into the target's image, which must stay mapped (host/media.asm)
scsi_paused:
  push rbx
  WD
  xor eax, eax
  cmp dword [rbx + wd_t.xleft], 0
  je .out
  cmp edx, [rbx + wd_t.xtarget]
  sete al
.out:
  pop rbx
  ret
