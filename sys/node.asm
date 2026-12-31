;
; node.asm - one CPU and its board-local world: bus callbacks, address decode, local registers
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  One module for the IP7, the IP13 and the IP15 (2026-12-29; before, one copy each): what software
;  can tell of the three apart is in g_board, the run's board_t: the size of the L2 and the place of
;  its tags' bits, and the latencies.  sys/psboard.asm has their three board_ts.
;
;  The R3000 core (r3k/r3k.asm) calls the two bus callbacks for everything outside its own
;  [0, r3k_t.ram_size) (r3k.inc section 12).  Every board has an L2 model, and so host/b2r.asm
;  sets ram_size to 0: all RAM goes through the callbacks, and the L2 (l2.asm) answers it;
;  stores to lines the L2 has granted the core (wg_offer below) skip bus_write.  bus_ctx is this
;  CPU's node_t, so every access knows which CPU made it - the CPU-local devices at
;  0x18000000-0x1fffffff are a different set of chips for every CPU.
;
;  Physical address decode (project memories "SGI system bus + address map", "CPU interrupt
;  wiring", "MPSR", "L2 / read-buffer diag windows"; Ty is the source unless noted):
;
;    0x00000000-0x0fffffff  memory.  [0, ram_size) is RAM; above it nothing answers: reads take
;                           a bus error (GUESS: no responder on the MP Bus), writes are dropped.
;    0x10000000-0x11ffffff  DIRECT_MEM, IRIX "32Mb of phys mem".  The PROM keeps its stack and
;                           variables here (0xb0003000-0xb0014000) before memory is sized.
;                           Modelled as an alias of the first 32 MiB of RAM.  GUESS - nobody
;                           has seen it used outside the PROM (Ty).
;    0x12000000-0x13ffffff  VME A24 via the primary IO board: the board answers its own A24
;                           accesses through its mapper (loopback, ioboard.asm io_vme_*).
;    0x14000000-0x17ffffff  MP Bus device n at 0x14000000 + n * 4 MiB.  ID 15 (primary IO board)
;                           goes to ioboard.asm, IDs 12 and 13 (the RealityEngine's pipes 0 and
;                           1) to mpg.asm, where a pipe is absent itself without a GE8 EEPROM image
;                           (and pipe 1 without --pipes 2); every other ID is absent (bus error on
;                           reads).
;    0x18000000-0x1fffffff  CPU-local, decoded below in 1 MiB units (dev_tab).
;    0x20000000-0x3fffffff  VME A32 via the primary IO board (one-VME-bus layout): loopback into
;                           memory, unmapped or through the mapper (ioboard.asm io_vme_*).
;    0xf0000000-0xffffffff  TOPMEM, IRIX "back door memory": RAM again, from pa 0.  The PROM sizes
;                           memory through it (0xbfc02650: TLB-maps one page per 8 MiB step at
;                           0xf0000000 + 8 MiB n and checks patterns there).  Beyond ram_size:
;                           no RAM (as below 0x10000000).
;    other                  absent (the secondary IO board's VME windows included).
;
;  CPU-local (per CPU):
;    0x18000000             3-way trigger (IP7 class: THREEWAY_TADDR), write only
;    0x1c000000 + off       L2 data RAM (IP7 class), off < L2 size
;    0x1c800004 + 16 n      L2 tag word of line n (IP7 class)
;    0x1e000000-0x1effffff  SBCC: locks, registers, diagnostic locks (sbcc.asm)
;    0x1f000000             MPSR, read only (32-bit)
;    0x1f080000             read: clear the MP Bus error interrupt (SBE_ADDR)
;    0x1f100000             read: clear the timer 0 interrupt (TIM0_ACK_ADDR)
;    0x1f180000             read: clear the timer 1 interrupt (TIM1_ACK_ADDR)
;    0x1f200001             LED register (byte, data bits 23:16): bits 6:0 LEDs, bit 7 the
;                           3-way disable (IP5.h LED_3WAY, LED_MASK).  Read back works, 0 at
;                           power-up (Ty).  The register is active low: the PROM's set-LEDs
;                           routine (0xbfc00994) and ide (0xb004e70c) both write ~value, so a
;                           written 0 lights an LED and a 0 in bit 7 disables 3-way - Ty's
;                           "setting bit 7 disables 3-way" in software's (complemented) terms.
;                           INFERRED; ide's 3-way test (path 13) runs with 0xff written.
;    0x1f400000-0x1f4000ff  DUART2: single-CPU boards only (none of the IP7 class)
;    0x1f600000-0x1f60000f  8254 (i8254.asm)
;    0x1f800000-0x1f8000ff  DUART0: the even CPU of a board only
;    0x1fa00000-0x1fa000ff  DUART1: every CPU
;    0x1fc00000-0x1fdfffff  the boot PROM (mirrored every PROM size: GUESS)
;    0x1fe00000 / 0x1fe00010  3-way status registers 1 and 2 (IP7 class)
;
;  Anything else is "unknown": reads return 0, writes are dropped, and both are logged (with the
;  PC of the instruction in MEM) when TRACE_UNKNOWN is on.  The log is how the next missing piece
;  of hardware shows itself.
;
;  Internal handler convention.  A read handler is a Win64 function
;        u64 handler(node_t *n, u32 pa)        → value in eax, extra latency in rax[63:32],
;                                                 rax[63:32] = 0xffffffff for a bus error
;  and a write handler
;        void handler(node_t *n, u32 pa, u32 data, u32 be)
;  with the completion cycle of the write in n->wcycle.  pa is word aligned; data/be are in host
;  lanes (r3k.inc section 2).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "boards/ip7family.inc"                   ; (its BOARD_PFX: these are ps_node_bus_read ...)
%include "sys.inc"
%include "pstat.inc"
%include "hostcpu.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern r3k_set_pins, r3k_wgrant, r3k_wrevoke, r3k_wrevoke_all
extern r3k_be_mask
extern log_hex64, SetEvent
extern io_vme_read, io_vme_write, io_berr
extern mpg_read_t, mpg_write_t, mpg_3way_t        ; (sys/mpg.asm: counted, one in PS_CALLS timed)
extern ps_timed                                   ; (its sampling)
extern g_ps                                       ; (gfx/pstat.asm)
extern l2_init, l2_read, l2_write, l2_fetch, l2_peek, l2_data

global node_bus_read_t, node_bus_write_t
global node_bus_read, node_bus_write, node_init, node_update_pins, node_tick
global node_log_access, node_now, node_log_finish, node_bus_error, mt_pins
extern g_node, g_ram, g_ram_size, g_prom, g_prom_mask, g_trace, g_quit, g_watch
extern g_dev_host, g_dev_now, g_fx_ctx, g_mt, g_board

UNK_LOG_LIMIT           equ 100000      ; distinct unknown-access lines before the log goes quiet

section .bss
alignb 64
; the last logged access, for repeat suppression
last_node:   resq 1
last_kind:   resd 1
last_pa:     resd 1
last_data:   resd 1
last_pc:     resd 1
last_rep:    resq 1
log_lines:   resq 1

section .text

; ════════════════════════════════════════
;  small helpers
; ════════════════════════════════════════

; u64 node_now(node_t *rcx): the CPU's current cycle (valid inside a bus callback, where the core
; has stored it, and between runs)
node_now:
  mov rax, [rcx + node_t.cpu]
  mov rax, [rax + r3k_t.now]
  ret

; void node_update_pins(node_t *rcx): fold the interrupt sources onto the pins; tell the core
; only when they change.  Callable from bus callbacks (r3k_set_pins is).
;   With the CPUs on threads (g_mt, b2r -M, docs/cpu-threads.md) only the CPU's own thread may
; call r3k_set_pins: it writes Cause, which the core writes too.  From any other thread (the
; system's ticks, another CPU's SBCC message, the IO board) the pins are posted: .pins_dirty is
; set and the CPU's thread is signalled; it gives them to the core before its next quantum
; (mt_pins).  Clobbers rax, rcx, rdx, r8 (and keeps r9-r11, as before).
node_update_pins:
  mov eax, [rcx + node_t.isrc]
  mov r8d, eax
  and r8d, 7                                      ; pins 0 to 2: SBCC levels 0 to 2 ...
  lea edx, [rax + rax]                            ; pins 4, 5: SBCC levels 3, 4 ...
  shr eax, 5
  or edx, eax                                     ; ... or timer 1, or the bus error
  and edx, 1 << 4 | 1 << 5
  or r8d, edx
  test al, (ISRC_DUART0 | ISRC_DUART1 | ISRC_DUART2) >> 5
  setnz dl                                        ; (the rest of edx is 0)
  add edx, edx                                    ; ... pin 1: or a DUART
  or r8d, edx
  shr eax, 1
  and eax, 1 << 2                                 ; ... pin 2: or timer 0
  or r8d, eax
%if PIN0_SRC != 1 || PIN1_SRC != 0xe2 || PIN2_SRC != 0x104 || PIN3_SRC || PIN4_SRC != 0x208 || PIN5_SRC != 0x410
  %error "node_update_pins: the interrupt sources' bits have moved (sys.inc PINn_SRC)"
%endif
  cmp r8d, [rcx + node_t.pins]
  je .same
  mov [rcx + node_t.pins], r8d
  cmp dword [g_mt], 0
  je .direct
  mov eax, [gs:0x48]                              ; (the TEB's ClientId.UniqueThread)
  cmp eax, [rcx + node_t.tid]
  jne .post
.direct:
  mov rcx, [rcx + node_t.cpu]
  mov edx, r8d
  xor r8d, r8d                                    ; CpCond pins: none driven (WB2 empty flag: unknown)
  jmp r3k_set_pins                                ; (tail call)
.same:
  ret
.post:
  mov dword [rcx + node_t.pins_dirty], 1          ; (after .pins: the owner reads it after)
  push r9
  push r10
  push r11
  push rbp                                        ; (callers' stacks aren't all aligned)
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32
  mov rcx, [rcx + node_t.event]
  call SetEvent
  mov rsp, rbp
  pop rbp
  pop r11
  pop r10
  pop r9
  ret

; void mt_pins(node_t *rcx): on the CPU's own thread, the pins another thread posted (above) go to
; the core.  Clobbers rax, rcx, rdx, r8.
mt_pins:
  xor eax, eax
  xchg eax, [rcx + node_t.pins_dirty]
  test eax, eax
  jz .none
  mov edx, [rcx + node_t.pins]
  mov rcx, [rcx + node_t.cpu]
  xor r8d, r8d
  jmp r3k_set_pins                                ; (tail call)
.none:
  ret

; void node_init(node_t *rcx, u32 id edx, r3k_t *r8).  The node is zeroed; l2tag and
; l2data are set by the host.
node_init:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov [rbx + node_t.cpu], r8
  mov [rbx + node_t.id], edx
  mov dword [rbx + node_t.pins], -1
  call pit_init
  mov rcx, rbx
  call sbcc_init
  mov rcx, rbx
  call l2_init
  ; DUART0 on the even CPU of the board, DUART1 everywhere (DUART2: single-CPU boards only)
  test byte [rbx + node_t.id], 1
  jnz .no0
  mov rcx, rbx
  xor edx, edx
  call duart_init
.no0:
  mov rcx, rbx
  mov edx, 1
  call duart_init
  jmp pins_out

; void node_tick(node_t *rcx): bring the time-driven devices up to the CPU's current cycle
node_tick:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call pit_tick
  cmp byte [rbx + node_t.duart + duart_t.present], 0
  je .no0
  mov rcx, rbx
  xor edx, edx
  call duart_tick
.no0:
  mov rcx, rbx
  mov edx, 1
  call duart_tick
pins_out:
  mov rcx, rbx
  call node_update_pins
  add rsp, 32
  pop rbx
  ret

; ════════════════════════════════════════
;  the access log
; ════════════════════════════════════════

section .rdata
s_unk:       db "?", 0
s_dev:       db " ", 0
s_rd:        db " R ", 0
s_wr:        db " W ", 0

section .text

; void node_log_finish(): print the pending "(repeated n more times)" line, if any (at the end of a
; run, and before another line)
node_log_finish:
  sub rsp, 40
  mov rax, [last_rep]
  test rax, rax
  jz .none
  LOG "    (repeated ", DEC qword [last_rep], " more times)", NL
  mov qword [last_rep], 0
.none:
  add rsp, 40
  ret

; void node_log_access(node_t *rcx, u32 kind edx, u32 pa r8d, u32 data r9d)
;   kind: bit 0 = write (LOGK_WRITE), bit 1 = a modelled device (LOGK_DEV), bits 11:8 = be
;   "?cpu0 R 17fffff0 = 00000000  pc bfc00c30  @123456"  ('?' = unknown, ' ' = device trace)
;   Identical consecutive lines are counted, not printed.
node_log_access:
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
  mov rax, [rbx + node_t.cpu]
  mov r13d, [rax + r3k_t.mem_pc]
  ; a repeat of the previous line?
  cmp rbx, [last_node]
  jne .new
  cmp esi, [last_kind]
  jne .new
  cmp edi, [last_pa]
  jne .new
  cmp r12d, [last_data]
  jne .new
  cmp r13d, [last_pc]
  jne .new
  inc qword [last_rep]
  jmp .done
.new:
  call node_log_finish
  mov [last_node], rbx
  mov [last_kind], esi
  mov [last_pa], edi
  mov [last_data], r12d
  mov [last_pc], r13d
  cmp edi, [g_watch]
  je .print                                       ; the watchpoint is never silenced
  mov rax, [log_lines]
  cmp rax, UNK_LOG_LIMIT
  ja .done
  jb .print
  inc qword [log_lines]
  LOG "*** access log limit reached (unknown accesses and traces); further accesses are not ", \
      "logged", NL
  jmp .done
.print:
  inc qword [log_lines]
  lea rcx, [s_unk]
  test esi, LOGK_DEV
  jz .k
  lea rcx, [s_dev]
.k:
  call log_str
  LOG "cpu", DEC dword [rbx + node_t.id]
  lea rcx, [s_rd]
  test esi, LOGK_WRITE
  jz .rw
  lea rcx, [s_wr]
.rw:
  call log_str
  LOG HEX32 edi, " = ", HEX32 r12d
  test esi, LOGK_WRITE
  jz .nobe
  mov ecx, esi
  shr ecx, 8
  and ecx, 15
  LOG " be ", HEX8 ecx
.nobe:
  mov rax, [rbx + node_t.cpu]
  LOG "  pc ", HEX32 r13d, "  @", DEC qword [rax + r3k_t.now], NL
.done:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; log_rd(rcx = node, edx = pa, eax = the value, r8d = the kind): a read is logged.  Preserves rax,
; rcx, rdx.  Called from a handler (whose own rsp is 8 below a multiple of 16), as is log_wr.
log_rd:
  push rax
  push rcx
  push rdx
  sub rsp, 40
  mov r9d, eax
  xchg edx, r8d
  call node_log_access
  add rsp, 40
  pop rdx
  pop rcx
  pop rax
  ret

; tr_wr(rcx = node, edx = pa, r8d = data, r9d = be): the write is logged if g_trace has one of the
; bits in r10b, with the kind r11d.  tr_wr_dev2: a modelled device's; tr_wr_dev: ... and TRACE_DEV;
; tr_wr_unk: an unknown one.  Preserve all but r10 and r11.
tr_wr_unk:
  mov r10d, TRACE_UNKNOWN
  mov r11d, LOGK_WRITE
  jmp tr_wr
tr_wr_dev:
  mov r10d, TRACE_DEV
tr_wr_dev2:
  mov r11d, LOGK_WRITE | LOGK_DEV
tr_wr:
  test [g_trace], r10b
  jz log_wr.no
log_wr:
  push rax
  push rcx
  push rdx
  push r8
  push r9
  sub rsp, 40
  shl r9d, 8
  or r11d, r9d
  mov r9d, r8d
  mov r8d, edx
  mov edx, r11d
  call node_log_access
  add rsp, 40
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
.no:
  ret

; merge(rcx, r8d = data, r9d = be): the bytes that be names of dword [rcx] = the data's.  Only those
; bytes are written: with the CPUs on threads another may store to the others at that moment.
; Clobbers eax, xmm0, k1.
merge:
  V4
  mov eax, r9d
  and eax, 15
  kmovd k1, eax
  vmovd xmm0, r8d
  vmovdqu8 [rcx]{k1}, xmm0
  V4_ELSE
  mov eax, r8d
  V3_LANES rcx, r9d
  V4_END
  ret

; tw_fx(rcx = node): the fast core keeps partial RAM stores to itself unless r3k_t.fx_partial
; says the system wants them (r3k.inc section 14) - while a 3-way transfer is armed (tw2 bit 2
; start, bit 1 end; node_bus_write's .threeway).  Every write to tw2 is followed by this.
; Clobbers r10, r11.
tw_fx:
  mov r10, [rcx + node_t.cpu]
  xor r11d, r11d
  test byte [rcx + node_t.tw2], 6
  setnz r11b
  mov [r10 + r3k_t.fx_partial], r11d
  ret

; ════════════════════════════════════════
;  the bus callbacks
; ════════════════════════════════════════

; dev_of(edx = pa): r11d = what answers there: a device's number, D_* (its handlers: rd_tab,
; wr_tab), | 16 * its class in the statistics (sys/pstat.inc PS_DEV: 0 RAM, 1 the MPGs, 2 the IO
; board, 3 the SBCC, 4 the CPU board's registers, 5 the 8254, 6 the DUARTs, 7 the rest).  Changes
; rax too.
dev_of:
  xor r11d, r11d
  cmp edx, [g_ram_size]
  jb .ret
  mov r11d, edx
  shr r11d, 20
  sub r11d, DEV_FIRST
  cmp r11d, DEV_UNITS
  jae .far
  lea rax, [dev_tab]
  movzx r11d, byte [rax + r11]
.ret:
  ret
.far:                                             ; beside dev_tab's part: seldom
  mov eax, edx
  shr eax, 24
  mov r11d, 7 << 4 | D_ABSENT
  cmp al, PA_TOPMEM >> 24
  jae .alias
  cmp al, 0x12
  jb .alias                                       ; (and memory space without RAM: read_word sees it)
  cmp al, 0x14
  jb .vme                                         ; VME A24 (loopback)
  cmp al, 0x20
  jb .ret
  cmp al, 0x40
  jae .ret                                        ; VME A32 (loopback)
.vme:
  dec r11d
.alias:
  dec r11d
  ret
D_UNKNOWN     equ 0                               ; CPU-local, nothing known there
D_VME         equ 1
D_ALIAS       equ 2                               ; RAM again: DIRECT_MEM, TOPMEM
D_ABSENT      equ 3                               ; a place on the MP Bus, no device
D_MPG         equ 4
D_IO          equ 5
D_L2DATA      equ 6
D_L2TAG       equ 7
D_SBCC        equ 8
D_MPSR        equ 9
D_TACK        equ 10
D_LED         equ 11
D_PIT         equ 12
D_DUART       equ 13
D_PROM        equ 14
D_3WAY        equ 15

; COUNT RW: (pstat) the access's class counted: RW 0 a read, 8 a write.  r11d = dev_of's.  Clobbers
; rax, r10.
%macro COUNT 1
  call dev_of
  mov eax, r11d
  and eax, 7 << 4
  lea r10, [g_ps + PS_DEV + %1]
  inc qword [r10 + rax]
%endmacro

; int node_bus_read(node_t *rcx, u32 pa edx, u32 nwords r8d, u32 *dst r9)
;   Word by word through the decode; the extra latency is the largest any word asked for.  A
;   refill of one whole 16-byte line of memory space (BOARD_IREFILL = BOARD_DREFILL = 4 words)
;   asks the L2 once: read_word would ask it the same thing four times over (the first word
;   makes the line present, the rest hit, at no extra latency).
;   A boot PROM runs from its chip, a word at a time: of the 620 million accesses that a 4D/480's
;   makes 565 million are that.  So one word has a short way (.general), and the PROM a compare of
;   its own in front of read_word's jump through the table.  Without the two that PROM took 7%
;   longer (MEASURED 2026-12-29; docs/tuning.md "Branches that can't be foreseen").
node_bus_read:
  COUNT 0
  inc dword [rcx + node_t.q_rd]                   ; (idle.asm)
  cmp r8d, 4
  jne .general
  test dl, 15
  jnz .general
  cmp edx, PA_DIRECT_MEM
  jae .general
  call ram_line
  test rax, rax
  jz .general                                     ; no RAM: the decode reports it, per word
  movups xmm0, [rax]
  movups [r9], xmm0
  mov eax, [rcx + node_t.q_rd]                    ; (idle.asm: which lines a polling loop reads)
  and eax, 3
  mov r10, [rcx + node_t.cpu]
  movzx r10d, byte [r10 + r3k_t.bus_ifetch]
  or r10d, edx
  mov [rcx + node_t.rd_ring + rax*4], r10d
  xor eax, eax
  ret
.general:
  inc dword [rcx + node_t.rd_bad]                 ; (idle.asm)
  cmp r8d, 1
  jne .words
  push r9                                         ; one word: most reads, a PROM's code
  sub rsp, 32
  call read_word
  add rsp, 32
  pop r9
  mov [r9], eax
  shr rax, 32
  ret
.words:
  push rbx
  push rsi
  push rdi
  push rbp
  push r12
  push r13
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov ebp, r11d
  mov r12, r9
  xor r13d, r13d
.word:
  mov rcx, rbx
  mov edx, esi
  mov r11d, ebp                                   ; (its words are one device's)
  call read_word
  mov rdx, rax
  shr rdx, 32
  cmp edx, r13d
  cmova r13d, edx
  inc edx
  jz .out                                         ; a bus error (r13d = -1)
  mov [r12], eax
  add r12, 4
  add esi, 4
  dec edi
  jnz .word
.out:
  mov eax, r13d
  add rsp, 40
  pop r13
  pop r12
  pop rbp
  pop rdi
  pop rsi
  pop rbx
  ret

; ram_line(rcx = node, edx = pa in memory space): where the CPU reads the 16 bytes that hold it:
; rax, 0: there is no RAM.  Changes only rax, r10, r11 and xmm0.
ram_line:
  mov rax, [rcx + node_t.cpu]
  cmp byte [rax + r3k_t.bus_ifetch], 0
  je l2_read                                      ; through this CPU's L2 (l2.asm)
  jmp l2_fetch                                    ; instructions: the L2 holds data only

; int node_bus_read_t(...) / node_bus_write_t(...): node_bus_read and node_bus_write as the cores'
; bus callbacks (host/b2r.asm build_cpu; sys/mt.asm's under the device lock).  Each counts the
; call (CS_BUSN) and times one in PS_CALLS whole (CS_BUST), so the reports can say what share of
; the CPU side's time the bus path takes from here on: the decode, the device's work (a FIFO
; store into the ring, a 3-way transfer's words), the idle bookkeeping.  Leaving translated code
; to get here is the core's, and isn't in it.  (pstat, gfx/pstat.asm.)
node_bus_read_t:
  PS_TIMED node_bus_read, CS_BUSN
node_bus_write_t:
  PS_TIMED node_bus_write, CS_BUSN

; int node_bus_write(node_t *rcx, u32 pa edx, u32 data r8d, u32 be r9d, u64 cycle [rsp + 40])
node_bus_write:
  COUNT 8
  ; idle.asm counts the writes that can change what the CPU will see: every device write, and
  ; every RAM write except one storing what the word already holds (a "silent" store, like
  ; IRIX's console CPU saving the same registers on its stack on every pass of the idle loop)
  cmp dword [rcx + node_t.q_wr], 0
  jne .count                                      ; (already one this quantum: no need to look)
  cmp edx, [g_ram_size]
  jae .count
  call l2_peek                                    ; eax = the word now (clobbers r10, r11)
  xor eax, r8d
  lea r10, [r3k_be_mask]
  mov r11d, r9d                                   ; (be, zero-extended)
  and eax, [r10 + r11*4]
  jz .silent
.count:
  inc dword [rcx + node_t.q_wr]
.silent:
  mov rax, [rsp + 40]
  mov [rcx + node_t.wcycle], rax
  test byte [rcx + node_t.tw2], 6
  jnz .threeway
.write:
  sub rsp, 40
  call write_word
  add rsp, 40
  xor eax, eax
  ret
.threeway:                                        ; a 3-way transfer is armed (lw_3way)
  cmp r9d, 15
  je .write                                       ; only partial-word writes are special
  ; The special writes don't reach memory (the patent: "inhibited from modifying the L2 and
  ; memory"); each moves its 16-byte line to the graphics board with the halfword written (word
  ; count and graphics command), which sys/mpg.asm mpg_3way turns into FIFO words.
  mov eax, r8d                                    ; the halfword: host lanes 1:0 or 3:2
  shr eax, 16
  test r9b, 3
  cmovnz eax, r8d
  movzx r8d, ax
  xor r9d, r9d                                    ; (a start)
  mov eax, edx                                    ; its A4
  shr eax, 4
  and eax, 1
  test byte [rcx + node_t.tw2], 4
  jz .end
  or eax, 2                                       ; the start write: end armed, A4 saved
  mov [rcx + node_t.tw2], eax
  jmp .graphics
.end:
  and dword [rcx + node_t.tw2], ~2                ; the end write
  call tw_fx
  xor eax, [rcx + node_t.tw2]                     ; its A4 against the saved tag
  test al, 1
  jz .tw_done                                     ; the same line as the start: nothing more
  inc r9d                                         ; (the end)
.graphics:
  sub rsp, 40
  call mpg_3way_t
  add rsp, 40
.tw_done:
  xor eax, eax
  ret

; ── top-level decode ────────────────────────────────

; u64 read_word(node_t *rcx, u32 pa edx, r11d = dev_of's)
read_word:
  cmp edx, PA_DIRECT_MEM
  jae .device
  call ram_line                                   ; memory space: the L2 answers, RAM or not
  test rax, rax
  jz rd_nomem                                     ; a miss with no RAM behind it
  mov ecx, edx
  and ecx, 12
  mov eax, [rax + rcx]
  ret
.device:
  and r11d, 15
  cmp r11d, D_PROM
  je lr_prom                                      ; (foreseen, as the table's jump isn't: above)
  lea r10, [handlers]
  movzx eax, word [r10 + r11*2 + rd_tab - handlers]
  add rax, r10
  jmp rax

; void write_word(node_t *rcx, u32 pa edx, u32 data r8d, u32 be r9d, r11d = dev_of's)
write_word:
  cmp edx, [g_watch]
  je .watched
.go:
  cmp edx, PA_DIRECT_MEM
  jae .device
  call l2_write                                   ; through this CPU's L2 (l2.asm)
  test rax, rax
  jz wr_unknown                                   ; no RAM at this address
  call wg_offer
  mov ecx, edx
  and ecx, 12
  add rcx, rax
  jmp merge
.device:
  lea r10, [handlers]
  and r11d, 15
  movzx eax, word [r10 + r11*2 + wr_tab - handlers]
  add rax, r10
  jmp rax
.watched:
  push r11
  sub rsp, 8
  mov r11d, LOGK_WRITE | LOGK_DEV
  call log_wr
  add rsp, 8
  pop r11
  jmp .go

; wg_offer(rcx = node, edx = pa, rax = the L2 line, now M): let the R3000 store into the line
; itself (r3k.inc section 12, write grants) when a write to it through here would do nothing but
; merge into the line - write_word's only caller is node_bus_write, so this is the CPU's own
; store.  Not while a 3-way transfer is armed (its partial writes step tw2) and not for the
; watched word's line (it is logged).  The L2 takes the grant back before the line stops being
; M here (l2.asm wg_drop), the 3-way trigger and the tag window take back all of them, and
; idle.asm counts the granted stores that changed memory (r3k_t.wg_changed) with q_wr.
; Preserves every register but r10 and the flags.
wg_offer:
  test byte [rcx + node_t.tw2], 6
  jnz .no
  mov r10d, edx
  xor r10d, [g_watch]
  and r10d, ~15
  jz .no
  mov r10d, [rcx + node_t.wg_n]                   ; remembered for wg_none
  inc dword [rcx + node_t.wg_n]
  cmp r10d, WG_LIST
  jae .many
  mov [rcx + node_t.wg_pa + r10*4], edx
.many:
  push rcx
  push r8
  push rax
  mov r8, rax
  mov rcx, [rcx + node_t.cpu]
  call r3k_wgrant                                 ; (changes only rax)
  pop rax
  pop r8
  pop rcx
.no:
  ret

; wg_none(rcx = node): no grants for this node's CPU.  Clobbers rax, r10, r11.
; The grants made since the last wg_none are the only ones there can be (the L2 only ever takes
; them back), so it revokes those (node_t.wg_pa) one by one - a few, usually: IRIS GL triggers a
; 3-way transfer for every vertex block, and revoking all 256 entries each time was 7% of a GL
; load's host time - or, past WG_LIST of them, all.
wg_none:
  push rcx
  push rdx
  lea r10, [rcx + node_t.wg_pa]
  mov r11d, [rcx + node_t.wg_n]
  mov dword [rcx + node_t.wg_n], 0
  mov rcx, [rcx + node_t.cpu]
  cmp r11d, WG_LIST
  ja .all
.one:
  dec r11d
  js .done
  mov edx, [r10 + r11*4]
  call r3k_wrevoke                                ; (changes only rax)
  jmp .one
.all:
  call r3k_wrevoke_all
.done:
  pop rdx
  pop rcx
  ret

; ════════════════════════════════════════
;  the handlers: rcx = node, edx = pa; a write's r8d = data, r9d = be.  rd_tab and wr_tab at their
;  end have 16-bit offsets from here.  Most reads end in a jump to rd_dev or rd_back.
; ════════════════════════════════════════
handlers:

; rd_back: after the call of a device's own read, made with rcx, rdx and 40 bytes pushed; rd_dev: a
; device was read, its value in eax (rax's high half 0): traced (-t), and the extra latency of the
; CPU's own devices; rd_tr: ... traced if g_trace has one of the bits in r9b
rd_back:
  add rsp, 40
  pop rdx
  pop rcx
rd_dev:
  mov r9d, TRACE_DEV
rd_tr:
  mov r8d, LOGK_READ | LOGK_DEV
rd_log:
  test [g_trace], r9b
  jz .quiet
  call log_rd
.quiet:
  or rax, [g_io_lat]
  ret

rd_unknown:                                       ; CPU-local, nothing known: 0
  xor eax, eax
  mov r9d, TRACE_UNKNOWN
  mov r8d, LOGK_READ
  jmp rd_log

; ── nothing there ─────────────────────────────────
; An access nobody answers doesn't take a bus error exception: it completes (a read returns
; garbage, 0 here) and the CPU board latches an MP Bus error - BEI pending (MPSR bit 19 low,
; Int5) and the error type in MPSR bits 18:16.  The PROM's badaddr() (0xbfc03380) depends on it:
; it clears BEI, probes, and calls the address bad iff BEI is pending with type 5 (IOEACK, "MPIO
; EACK").  Error types used here:
;     read of an absent MP Bus device / VME / beyond     5 IOEACK  (from badaddr)
;     write to one                                        4 IOWACK  (GUESS: the write's
;                                                                     counterpart)
;     read of a memory address with no RAM               0 NBREAD  (GUESS)
;     write to one                                        (nothing latched: GUESS)
BET_NBREAD              equ 0
BET_IOWACK              equ 4
BET_IOEACK              equ 5


; void node_bus_error(node_t *rcx, u32 type edx, u32 pa r8d): for other modules (an IO board that
; finds no VME card): latch an MP Bus error of that type
node_bus_error:
  mov eax, edx
  mov edx, r8d

; bus_error(rcx = node, edx = pa, eax = error type): latch an MP Bus error.  Preserves rcx, rdx,
; r9-r11.
bus_error:
  mov [rcx + node_t.bet], eax
  or dword [rcx + node_t.isrc], ISRC_BUSERR
  mov r8d, eax
  call io_berr                                    ; the IO board's MPBERR capture (ioboard.asm)

; pins(rcx = node): node_update_pins.  Preserves rcx, rdx, r9-r11.
pins:
  push rcx
  push rdx
  call node_update_pins
  pop rdx
  pop rcx
  ret

rd_nomem:                                         ; no RAM at this address
  mov eax, BET_NBREAD
  jmp rd_berr
rd_absent:                                        ; no device
  mov eax, BET_IOEACK
rd_berr:
  call bus_error
  jmp rd_unknown

wr_absent:
  call tr_wr_unk
  mov eax, BET_IOWACK
  jmp bus_error
wr_unknown:                                       ; (memory space without RAM too)
  call tr_wr_unk
  ret

; ── RAM's aliases: DIRECT_MEM and TOPMEM, past the L2s ───────────────────────
rd_alias:
  call alias
  jae rd_nomem
  mov eax, [rax]
  ret
wr_alias:
  call alias
  jae wr_unknown
  mov rcx, rax
  jmp merge
alias:                                            ; edx = pa: below: rax = where its RAM is
  mov eax, edx
  and eax, 0x0fffffff
  cmp eax, [g_ram_size]
  jae .no
  add rax, [g_ram]
  stc
.no:
  ret

; ── PROM ────────────────────────────────────
lr_prom:
  mov eax, edx
  and eax, [g_prom_mask]
  add rax, [g_prom]
  mov eax, [rax]
  or rax, [g_board + board_t.prom_lat]
  ret

; ── MPSR and the bus error acknowledge (0x1f0xxxxx) ──────────────────────
lr_mpsr:
  mov r8d, [rcx + node_t.isrc]
  cmp edx, 0x1f000000
  jne .sbe
  mov eax, r8d                                    ; the timers' interrupts
  shr eax, ISRC_TIM0_BIT - MPSR_T0_BIT
  and eax, 1 << MPSR_T0_BIT | 1 << MPSR_T1_BIT
  or eax, MPSR_STATIC
  or eax, [rcx + node_t.id]
  not r8d                                         ; BEI is active low
  and r8d, ISRC_BUSERR
  shl r8d, MPSR_BEI_BIT - ISRC_BUSERR_BIT
  or eax, r8d
  mov r8d, [rcx + node_t.bet]                     ; (a BET_*: 3 bits)
  shl r8d, MPSR_BET_SHIFT
  or eax, r8d
  jmp rd_dev
.sbe:                                             ; lw $zero from SBE_ADDR: clear BEI (BET stays)
  cmp edx, 0x1f080000
  jne rd_unknown
  and dword [rcx + node_t.isrc], ~ISRC_BUSERR
  jmp ack_done
ISRC_TIM0_BIT   equ 8
ISRC_BUSERR_BIT equ 10
%if ISRC_TIM0 != 1 << ISRC_TIM0_BIT || ISRC_TIM1 != 2 * ISRC_TIM0 || MPSR_T1_BIT != MPSR_T0_BIT + 1 || ISRC_BUSERR != 1 << ISRC_BUSERR_BIT
  %error "lr_mpsr: the interrupt sources' bits have moved (sys.inc ISRC_*)"
%endif

; ── timer interrupt acknowledges (0x1f1xxxxx) ────────────────────────
; The chip is caught up before the pending bit clears (i8254.asm pit_ack0/1).  Timer 0's acknowledge
; puts this CPU's 8254 on host time (pit_t0_ack, "The two times") - unless the CPU is in the boot
; PROM, Status.BEV set: a PROM's timer test acknowledges before any clock runs, and its polls are
; counted in cycles (as the IP17's, sys/ip17.asm t0_ack; on these boards since 2026-12-13).
lr_tack:
  cmp edx, 0x1f100000
  je .t0
  cmp edx, 0x1f180000
  jne rd_unknown
  call pit_ack1
  jmp ack_done
.t0:
  call pit_ack0
  mov rax, [rcx + node_t.cpu]
  test byte [rax + r3k_t.cop0 + R3K_C0_STATUS*4 + 2], R3K_STATUS_BEV >> 16
  jnz ack_done                                    ; (the PROM: the chip stays on its clock)
  call pit_t0_ack                                 ; (i8254.asm: the chip is now this CPU's clock)
ack_done:                                         ; the value read is unknown: 0
  call pins
  xor eax, eax
  jmp rd_dev

; ── LED register (0x1f200001: guest byte 1 = host lane 2 = data bits 23:16) ──────────────
lr_led:
  cmp edx, 0x1f200000
  jne rd_unknown
  mov eax, [rcx + node_t.led]
  shl eax, 16
  jmp rd_dev

lw_led:
  cmp edx, 0x1f200000
  jne wr_unknown
  test r9b, 4
  jz wr_unknown                                   ; not the register's byte
  shr r8d, 16
  movzx eax, r8b
  mov [rcx + node_t.led], eax
  test byte [g_trace], TRACE_LED
  jz .quiet
  push rsi
  push rdi
  sub rsp, 40
  mov esi, [rcx + node_t.id]
  mov edi, eax
  LOG "LED cpu", DEC esi, " = ", HEX8 edi, NL
  add rsp, 40
  pop rdi
  pop rsi
.quiet:
  ret

; ── 8254 ────────────────────────────────────
lr_pit:
  cmp edx, 0x1f600010
  jae rd_unknown
  push rcx
  push rdx
  sub rsp, 40
  call pit_read
  jmp rd_back

lw_pit:
  cmp edx, 0x1f600010
  jae wr_unknown
  call tr_wr_dev
  jmp pit_write

; ── DUARTs: DUART0 at 0x1f800000, DUART1 at 0x1fa00000, 0x100 bytes each ────────────────
; duart_at(rcx = node, edx = pa): eax = the DUART's index; below: none of this CPU's is there.
; Clobbers r10.
duart_at:
  mov eax, edx
  shr eax, 21
  and eax, 1
  test edx, 0xfff00
  jnz .none
  imul r10d, eax, duart_t_size
  cmp byte [rcx + r10 + node_t.duart + duart_t.present], 1
  ret
.none:
  stc
  ret

lr_duart:
  call duart_at
  jb rd_unknown
  push rcx
  push rdx
  sub rsp, 40
  mov r8d, edx
  mov edx, eax
  call duart_read
  add rsp, 40
  pop rdx
  pop rcx
  mov r8d, edx                                    ; (-U: the reads of RHRA and RHRB too)
  and r8d, 0x70
  cmp r8d, 0x30
  jne rd_dev
  mov r9d, TRACE_DEV | TRACE_DUART
  jmp rd_tr

lw_duart:
  call duart_at
  jb wr_unknown
  mov r10d, TRACE_DEV | TRACE_DUART
  call tr_wr_dev2
  sub rsp, 40
  mov [rsp + 32], r9d
  mov r9d, r8d
  mov r8d, edx
  mov edx, eax
  call duart_write
  add rsp, 40
  ret

; ── SBCC (0x1e000000-0x1effffff): sbcc.asm decodes the window itself ────────────────
lr_sbcc:
  push rcx
  push rdx
  sub rsp, 40
  call sbcc_read
  jmp rd_back

lw_sbcc:                                          ; (tr_wr_dev's test in line: every lock IRIX frees)
  test byte [g_trace], TRACE_DEV
  jz sbcc_write
  call tr_wr_dev
  jmp sbcc_write

; ── L2 windows (IP7 class) ──────────────────────────────────────────────────────────────────────
; A tag word sits at offset 4 of each 16-byte block (IP7STAG_BASE_ADDR = 0xbc800004).  One
; behaviour taken from ide (inferred from its code, not from documentation):
;  - Any word of a 16-byte tag block reaches the tag.  ide's invalidate loop (0xb0085928) writes
;    0x3000 to all four words of each block, not just offset 4.  GUESS: pa[3:2] isn't decoded.
;  These are the cache's own arrays (l2.asm): RAM reads and writes go through them, and a tag write
;  keeps only the bits the tag RAM has, which l2.asm has in another form: pa[27:18 or 20] in place
;  and the state in bits 1:0.  The board's (boards/ip*.inc): the state in bits 13:12, the pa's bits
;  shifted down by board_t.l2_shift.
; Both windows repeat every L2 size: the data window over 0x1c000000-0x1c7fffff, the tag window
; over 0x1c800000-0x1cffffff (the monitor's and ide's L2 sizing, 0xb0604430, write a counter at
; 0xbc000000 + 2^k and look for it to wrap around to 0xbc000000).
lr_l2data:
  call l2_data
  mov r8d, edx
  and r8d, 12
  mov eax, [rax + r8]
  jmp rd_dev

lw_l2data:
  call tr_wr_dev
  call l2_data
  mov ecx, edx
  and ecx, 12
  add rcx, rax
  jmp merge

; l2_tag(rcx = node, edx = pa in the tag window): r11 = the line's tag word, eax = it in the board's
; form, r10d = board_t.l2_shift
l2_tag:
  push rdx
  and edx, [g_board + board_t.l2_last]
  shr edx, 4
  mov r11, [rcx + node_t.l2tag]
  lea r11, [r11 + rdx*4]
  mov r10d, [g_board + board_t.l2_shift]
  mov edx, [r11]
  shrx eax, edx, r10d
  and edx, 3
  shl edx, 12
  or eax, edx
  pop rdx
  ret

lr_l2tag:
  call l2_tag
  jmp rd_dev

lw_l2tag:
  call tr_wr_dev
  call wg_none                                    ; (a line may stop being M: no grants)
  call l2_tag
  push rax
  mov rcx, rsp
  call merge
  pop rax
  mov ecx, eax
  shr ecx, 12
  and ecx, 3
  and eax, 0xfff
  shlx eax, eax, r10d
  mov edx, [g_board + board_t.l2_last]            ; the bits the tag RAM has: between the line's
  andn eax, edx, eax                              ; number and 256 MiB
  and eax, 0x0fffffff
  or eax, ecx
  mov [r11], eax
  ret

; ── 3-way (IP7 class): trigger at 0x18000000, status at 0x1fe00000 / 0x1fe00010 ────────────────
; The trigger arms "the next two partial-word writes are special" (Ty; US 5,261,074).  The state
; bits are bit 2 start trigger, bit 1 end trigger, bit 0 saved A4, and a 0 in LED bit 7 disables
; 3-way (the register is active low: an inference, see docs/cpu-board.md).  While armed, every
; partial-word store is diverted to node_bus_write's .threeway, whatever its address.  The live
; state is STAT2 (0x1fe00010): ide's 3-way transfer test (path 13, 0xb00630d8) reads it there
; after each step and expects
;     trigger                     start 1, end 0
;     the next partial write      start 0, end 1, A4 = that write's address bit 4
;     the one after               end 0
; (node_bus_write steps it).  The special writes don't go to memory: they move words to the
; graphics board (sys/mpg.asm mpg_3way).
;
; A write to STAT1 shifts: STAT1 takes STAT2's old value and STAT2 the data.  Inferred from ide's
; "Testing 2 3way state registers" (path 13, 0xb0062ec0): it writes STAT2 = 7, then STAT1 = i for
; i = 0..7 and expects STAT2 = i, STAT1 = 7, 0, 1, ... 6 (the previous value) after each write.
; Why the hardware does this is unknown (GUESS: STAT2 is the state saved for the OS to restore).
lr_3way:
  mov eax, [rcx + node_t.tw2]
  cmp edx, BOARD_3WAY_STAT_PA + 0x10
  je rd_dev
  mov eax, [rcx + node_t.tw]
  cmp edx, BOARD_3WAY_STAT_PA
  je rd_dev
  jmp rd_unknown

lw_3way:
  mov eax, edx
  and eax, ~0x10
  cmp eax, BOARD_3WAY_STAT_PA                     ; (the OS restores the 3 bits: S4 col. 15-16)
  je .known
  cmp edx, BOARD_3WAY_TRIG_PA
  jne wr_unknown
.known:
  mov r10d, TRACE_UNKNOWN                         ; rare and interesting: always logged
  call tr_wr_dev2
  call wg_none                                    ; it may arm a transfer: partial writes must come
  mov eax, [rcx + node_t.tw2]                     ; here then
  and eax, 7
  test dl, 0x10
  jnz .stat2
  cmp edx, BOARD_3WAY_TRIG_PA
  jne .stat1
  test byte [rcx + node_t.led], 0x80
  jz .off                                         ; LED bit 7 = 0: 3-way disabled
  and eax, 1
  or eax, 4
  mov [rcx + node_t.tw2], eax
  jmp tw_fx
.stat1:                                           ; a 2-deep shift: STAT1 <- STAT2 <- data
  mov [rcx + node_t.tw], eax
  and r8d, 7
.stat2:
  push rcx
  add rcx, node_t.tw2
  call merge
  pop rcx
  jmp tw_fx
.off:
  ret

; ── other modules' handlers, and the tables: D_*'s order ───────────────────────────
rd_vme:                                           ; the VME bus, by the primary IO board (loopback)
  jmp io_vme_read
wr_vme:
  jmp io_vme_write
rd_io:                                            ; the primary IO board
  jmp io_read
wr_io:
  jmp io_write
rd_mpg:                                           ; the RealityEngine's pipes 0 and 1 (mpg.asm)
  jmp mpg_read_t
wr_mpg:
  jmp mpg_write_t

%macro HANDLERS 1-*
  %rep %0
    dw %1 - handlers
    %rotate 1
  %endrep
%endmacro
align 2
rd_tab:
  HANDLERS rd_unknown, rd_vme, rd_alias, rd_absent, rd_mpg, rd_io, lr_l2data, lr_l2tag
  HANDLERS lr_sbcc, lr_mpsr, lr_tack, lr_led, lr_pit, lr_duart, lr_prom, lr_3way
wr_tab:                                           ; (the MPSR is "likely not writeable" (Ty))
  HANDLERS wr_unknown, wr_vme, wr_alias, wr_absent, wr_mpg, wr_io, lw_l2data, lw_l2tag
  HANDLERS lw_sbcc, wr_unknown, wr_unknown, lw_led, lw_pit, lw_duart, wr_unknown, lw_3way

; dev_tab: what is in each MiB from DEV_FIRST on, dev_of's byte: its class in the statistics, its
; D_*
DEV_FIRST     equ 0x170
DEV_UNITS     equ 0x200 - DEV_FIRST
%macro DEVS 3
  times %1 db %2 << 4 | %3
%endmacro
section .rdata
dev_tab:
  DEVS 8, 1, D_MPG                                ; 0x17000000: MP Bus IDs 12 and 13
  DEVS 4, 7, D_ABSENT                             ; ... 14
  DEVS 4, 2, D_IO                                 ; ... 15
  DEVS 1, 7, D_3WAY                               ; 0x18000000: the trigger
  DEVS 63, 7, D_UNKNOWN
  DEVS 8, 7, D_L2DATA                             ; 0x1c000000
  DEVS 8, 7, D_L2TAG                              ; 0x1c800000
  DEVS 16, 7, D_UNKNOWN
  DEVS 16, 3, D_SBCC                              ; 0x1e000000
  DEVS 1, 4, D_MPSR                               ; 0x1f000000
  DEVS 1, 4, D_TACK                               ; 0x1f100000
  DEVS 1, 4, D_LED                                ; 0x1f200000
  DEVS 1, 4, D_UNKNOWN
  DEVS 2, 6, D_UNKNOWN                            ; 0x1f400000: a DUART2's place
  DEVS 1, 5, D_PIT                                ; 0x1f600000
  DEVS 1, 5, D_UNKNOWN
  DEVS 1, 6, D_DUART                              ; 0x1f800000: DUART0
  DEVS 1, 6, D_UNKNOWN
  DEVS 1, 6, D_DUART                              ; 0x1fa00000: DUART1
  DEVS 1, 6, D_UNKNOWN
  DEVS 2, 7, D_PROM                               ; 0x1fc00000
  DEVS 1, 7, D_3WAY                               ; 0x1fe00000: the status registers
  DEVS 1, 7, D_UNKNOWN
%if $ - dev_tab != DEV_UNITS || BOARD_3WAY_TRIG_PA != 0x18000000 || BOARD_3WAY_STAT_PA != 0x1fe00000
  %error "dev_tab: a byte for each MiB"
%endif
