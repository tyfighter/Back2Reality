;
; ip17.asm - the IP17 CPU board: the node of an IP17 build (sys/node.asm's role on the IP7 family)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The R4000 core's bus callbacks (r4k.inc section 12), the physical address decode, the board's own
;  registers, the interrupt wiring, and the hooks the shared device modules call (sys/sys.inc's
;  node interface: g_node, node_update_pins, node_bus_error, node_log_access, node_now, l2_written...).
;  docs/ip17.md is the account of the board and the evidence for each register.
;
;  The board (Ty, 2026-11-13): one R4000SC / R4400SC; the RMP (R4000 to MP Bus chip) between it
;  and the MP Bus; the RMI (R4000 Memory Interface) and four DCCs (DRAM Controller Chips, one per
;  bank, run by the RMI) giving the CPU its own path to the board's memory; the MPMI (MP Bus Memory
;  Interface) through which the IO and graphics boards reach that memory.  The CPU's RAM accesses
;  never come here (the core reads and writes RAM itself); the MPMI is the IO board's and MPG's
;  DMA, and what it has written l2_written hears about.
;
;  Physical map (CPU view; 32-bit addresses, the RMP raises RANGE above 4 GiB - IP17.h):
;      0x00000000-0x0fffffff  the board's memory (the core); above the installed RAM: unknown
;      0x10000000-0x11ffffff  unknown (IP5-15's DIRECT_MEM; nothing seen on IP17 yet)
;      0x12000000-0x13ffffff  VME A24 through the primary IO board (as IP15)
;      0x14000000-0x17ffffff  MP Bus device n = pa[25:22]: 15 the IO board, 12 and 13 the
;                             RealityEngine's pipes 0 and 1
;      0x18000000-0x1fffffff  CPU-local (below)
;      0x20000000-0x3fffffff  VME A32 through the primary IO board
;      anything else          absent: an MP Bus error (IOEACK reading, IOWACK writing)
;
;  CPU-local (IP17.h unless said otherwise):
;      0x18000000-0x18ffffff  RMP_P3WAY_BASE (IRIX get_trigger_addr 0xb8000000): the pseudo-3way
;                             page, 8 KiB mapped into graphics processes (p3way_store: stores
;                             latch A-D below and send them to the RealityEngine; with pa[22]
;                             set, to its second pipe: our own rule).  The first pipe's come
;                             through the CPU's queue ("Posted stores")
;      0x19000000/4           RMP_P3WAY_C / D     ┐ the pseudo-3way latches ("RMP 3WAY DW 1 / DW 0
;      0x1a000000/4           RMP_P3WAY_A / B     │ Even / Odd" in ide) and its count (16 bits),
;      0x1b000004             RMP_P3WAY_CNTCMD    ┘ which the kernel saves and restores per context
;      0x1c000000/4           RMPERR_ADDRHI / LO: the last bus-errored address
;      0x1d000000             RMPBERR_CLEAR: a read clears the RMP's bus error bits (level 4)
;      0x1d800000             RMPINTR_STATUS: bits 4:0 the five interrupt levels pending, 8:5 the
;                             bus error bits (DMA 0x100, IOEACK 0x80, IOWACK 0x40, RANGE 0x20)
;      0x1d800004             the RMP's endian register (byte 7: RMPEND_EL): stored, big-endian kept
;      0x1e000000-0x1effffff  the SBCC and its locks (sbcc.asm), IP5 lanes
;      0x1f000000             MPSR (IP17 layout: memory size 4:0, ID 6:5, ECCON 7, T0 8, T1 9)
;      0x1f080000             RMI_CONTROL: RMI_READECC 0x80 (0 = ECC checking on), RMI_REFRESH 0x40
;      0x1f100000 / 0x1f180000 a read acknowledges timer 0 / timer 1
;      0x1f200001             LED / 3-way disable register (byte, d[23:16])
;      0x1f400000 / 0x1f600000 / 0x1f800000 / 0x1fa00000   DUART2 / 8254 / DUART0 / DUART1
;      0x1fc00000-0x1fdfffff  the boot PROM
;      0x1fe00000-            the E2PROM: byte n at 0x1fe00000 + 4n in d[31:24] (the PROM reads
;                             the secondary cache size byte, n = 32, with lbu 128(base))
;
;  Interrupts (Ty's 2018 notes, "IP17 shifts down"; the IP17 kernel's localpending agrees): the
;  RMP writes the R4000's interrupt register (the R4400SC has one Int pin; manual chapter 15):
;      pin 0 (IP2)  SBCC level 0
;      pin 1 (IP3)  SBCC level 1, DUART 0, 1, 2
;      pin 2 (IP4)  SBCC level 2, timer 0
;      pin 3 (IP5)  SBCC level 3, timer 1
;      pin 4 (IP6)  SBCC level 4, the RMP's bus errors
;      IP7          the R4000's own timer (Count/Compare), not the board's
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "r4k.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

; (the node interface is the board's: ip17_node_tick, sys.inc BOARD_PFX; the state every module
; shares is sys/machine.asm's)
global node_bus_read, node_bus_write, node_bus_read_t, node_bus_write_t
global node_init, node_update_pins, node_tick, node_log_access, node_now, node_log_finish
global node_bus_error, mt_pins, l2_dma, l2_written
global g_e2prom, g_e2prom_size, g_r4k_ctx, ip17_config, ip17_count, ip17_after
global p3way_pick, ip17_posts
%ifdef CRIMSONTEST                                ; (test/crimsontest.asm)
global p3way, p3way_sel
%endif
extern g_node, g_ram, g_ram_size, g_prom, g_prom_mask, g_trace, g_quit, g_watch
extern g_dev_host, g_dev_now, g_fx_ctx, g_mt
extern r3k_be_mask                                ; (r3k/r3k.asm: a store's byte lanes' bits)

extern r4k_set_pins, r4k_written, r4k_count_src
extern pit_init, pit_read, pit_write, pit_tick, pit_t0_ack, pit_ack0, pit_ack1
extern duart_init, duart_read, duart_write, duart_tick
extern sbcc_init, sbcc_read, sbcc_write
extern io_read, io_write, io_vme_read, io_vme_write, io_berr
extern mpg_read, mpg_write, mpg_p3way, mpg_p3way_n, mpg_there
extern g_idle_active                              ; (sys/idle.asm: dev_wait's, ip17_after)

IO_LAT          equ BOARD_IO_EXTRA << 32
BERR            equ 0xffffffff00000000
UNK_LOG_LIMIT   equ 100000

; the pseudo-3way latches ("The pseudo-3way's latches", below)
P3W_PIPE        equ 22                            ; the page's pa bit that means pipe 1
P3W_KERNEL      equ 2                             ; p3way: the set the kernel writes
P3W_PLAIN       equ 1 << 31                       ; a posted store into the FIFO itself ("Posted stores")
P3W_PLAIN_END   equ 0x3fd << 3                    ; ... below the IDMA's commands (sys/mpg.asm idma_take)

; RMPINTR_STATUS bus error bits (IP17.h)
RMPBERR_DMA     equ 0x100
RMPBERR_IOEACK  equ 0x80
RMPBERR_IOWACK  equ 0x40
RMPBERR_RANGE   equ 0x20

; The MPSR's memory size field (IP17.h; the PROM's get_memory_size 0xbfc03e38 and the kernel's
; szmem decode it): bit 4 clear: 16 MiB x bits 3:0; bit 4 set: 256 MiB + 64 MiB x bits 3:0.  The
; run's memory is 64, 128, 192 or 256 MiB (sys/machine.asm --mem): 4, 8, 12, or 0x10 for 256 -
; the memory's size >> 24 in every case.
MPSR_MEM_256    equ 0x10

; the board's constants and entry points (sys.inc board_t; sys/machine.asm takes the run's board's):
; no L2 to flush or ask (the R3000 boards' l2_flush, l2_holds: never called for this board)
BOARD_DESC l2_dma, ip17_none, ip17_none

section .bss
alignb 64
g_r4k_ctx:   resq 1                               ; the R4000 core's decoded pages (r4k_written)
g_e2prom:    resq 1                               ; the E2PROM image (raw bytes), 0 = none
g_e2prom_size: resd 1
             alignb 8
after_exc:   resq 1                               ; CPU 0's stat_exc at ip17_after's last look
alignb 16
circ_gpr:    resb 32 * 8                          ; the state ip17_after keeps of a CPU that stores
circ_fpr:    resb 32 * 8                          ; nothing: r0-r31, f0-f31, HI and LO, the pc, FCR31
circ_hilo:   resq 2
circ_pc:     resq 1
circ_fcr:    resd 1
circ_n:      resd 1                               ; runs since it was kept or seen again; CIRC_RUNS: none
circ_on:     resd 1                               ; 1: it has been seen again, the CPU goes in circles
; the board's registers
rmp_berr:    resd 1                               ; RMPINTR_STATUS bits 8:5
rmp_err_hi:  resd 1                               ; RMPERR_ADDRHI
rmp_err_lo:  resd 1                               ; RMPERR_ADDRLO
rmp_endian:  resd 1                               ; the endian register's word
rmi_control: resd 1
p3way_sel:   resd 1                               ; which of p3way's sets 0x19000000-0x1b000004 are
alignb 16
p3way:       resd 8 * 3                           ; pipe 0's latches, pipe 1's, the kernel's, each:
                                                  ; (unused), A, B, C, D, CNTCMD (as written), and
                                                  ; the pa of the odd word a go's send at its even
                                                  ; word passes over (p3way_store; 0 none)
; the access log
last_kind:   resd 1
last_pa:     resd 1
last_data:   resd 1
last_pc:     resd 1
last_rep:    resq 1
log_lines:   resq 1

section .text

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The node interface (sys/sys.inc)
; ════════════════════════════════════════════════════════════════════════════════════════════════

; u64 node_now(node_t *rcx)
node_now:
  mov rax, [rcx + node_t.cpu]
  mov rax, [rax + r4k_t.now]
  ret

; void node_update_pins(node_t *rcx): the interrupt sources onto the five pins (the table above);
; the core hears only of changes.  Clobbers rax, rcx, rdx, r8 (keeps r9-r11, as node.asm).
node_update_pins:
  mov eax, [rcx + node_t.isrc]
  and eax, ~ISRC_BUSERR
  cmp dword [rmp_berr], 0
  je .nb
  or eax, ISRC_BUSERR
.nb:
  mov [rcx + node_t.isrc], eax
  xor r8d, r8d
%macro PIN 2                                      ; sources, pin
  xor edx, edx
  test eax, %1
  setnz dl
  shl edx, %2
  or r8d, edx
%endmacro
  PIN ISRC_SBCC0, 0
  PIN ISRC_SBCC1 | ISRC_DUART0 | ISRC_DUART1 | ISRC_DUART2, 1
  PIN ISRC_SBCC2 | ISRC_TIM0, 2
  PIN ISRC_SBCC3 | ISRC_TIM1, 3
  PIN ISRC_SBCC4 | ISRC_BUSERR, 4
  cmp r8d, [rcx + node_t.pins]
  je .same
  mov [rcx + node_t.pins], r8d
  mov rcx, [rcx + node_t.cpu]
  mov edx, r8d
  jmp r4k_set_pins                                ; (tail call; keeps r9-r11)
.same:
  ret

; (sys/mt.asm's: no CPU threads here)
mt_pins:
  ret

; void node_init(node_t *rcx, u32 id edx, r4k_t *r8).  The node is zeroed.
node_init:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov [rbx + node_t.cpu], r8
  mov [rbx + node_t.id], edx
  mov dword [rbx + node_t.pins], -1
  mov rcx, rbx
  call pit_init
  mov rcx, rbx
  call sbcc_init
  mov rcx, rbx
  xor edx, edx
  call duart_init
  mov rcx, rbx
  mov edx, 1
  call duart_init
  mov rcx, rbx
  mov edx, 2
  call duart_init
  mov dword [rmi_control], 0                      ; (GUESS: reset value 0, ECC checking on)
  mov rcx, rbx
  call node_update_pins
  add rsp, 32
  pop rbx
  ret

; void node_tick(node_t *rcx): the time-driven devices up to the CPU's cycle, then the pins
node_tick:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  call pit_tick
%assign i 0
%rep 3
  mov rcx, rbx
  mov edx, i
  call duart_tick
%assign i i + 1
%endrep
  mov rcx, rbx
  call node_update_pins
  add rsp, 32
  pop rbx
  ret

; void node_bus_error(node_t *rcx, u32 type edx, u32 pa r8d): another module's MP Bus error, by
; the IP7-family MPSR type (sys.inc): 5 IOEACK (a read), 4 IOWACK (a write); a DMA's otherwise
; (GUESS).  A read of the VME windows that nobody answers is IOWACK on IP17: ide's cpu 21
; (0xa0112dc0, lw 0xb3800000: VME A24 supervisor, nothing at 0x800000) wants RMP status 0x40.
; INFERRED: the IO board decodes the window and its VME cycle times out (IP5.h "MPIO WACK error
; response"); an address no board decodes is IOEACK.
node_bus_error:
  xor r9d, r9d                                    ; (berr_latch's direction: a read)
  mov eax, RMPBERR_IOEACK
  cmp edx, 5
  jne .notread
  mov edx, r8d
  sub edx, 0x12000000                             ; VME A24 (0x12000000-0x13ffffff)
  cmp edx, 0x02000000
  jb .wack
  mov edx, r8d
  sub edx, 0x20000000                             ; VME A32 (0x20000000-0x3fffffff)
  cmp edx, 0x20000000
  jb .wack
  mov edx, r8d
  sub edx, 0x17c00000                             ; VME A16 (0x17c00000-0x17c1ffff)
  cmp edx, 0x20000
  jae .t
.wack:
  mov eax, RMPBERR_IOWACK
  jmp .t
.notread:
  mov eax, RMPBERR_IOWACK
  mov r9d, 1                                      ; (a write)
  cmp edx, 4
  je .t
  xor r9d, r9d
  mov eax, RMPBERR_DMA
.t:
  mov edx, r8d                                    ; (zero-extends: pa[35:32] = 0)
  jmp berr_latch

;
; berr_latch - the RMP latches a bus error: rcx = node, eax = RMPBERR bit, rdx = pa (all 36
; bits), with the R4000 command kind in r9d bit 0 (1 = a write).  RMPERR_ADDRHI/LO keep the address
; of the first one until RMPBERR_CLEAR (GUESS: first wins): ADDRLO = pa[31:0], ADDRHI bits 3:0 =
; pa[35:32] (IP17.h struct rmperr_addr, rmp_eaddr:4; ide's cpu 21 RANGE cases want 1, 2, 4, 8 for
; pa 0x1_0000_0000 ... 0x8_0000_0000, 0xa0112fd4).  The IO board's MPBERR capture hears of it too,
; except a RANGE error (INFERRED: it never reaches the MP Bus).
; Clobbers rax, rdx, r8.  Keeps rcx, r9-r11.
;
berr_latch:
  cmp dword [rmp_berr], 0
  jne .have
  mov [rmp_err_lo], edx
  mov r8, rdx
  shr r8, 32
  and r8d, 15                                     ; pa[35:32]; r4kcmd (bits 11:4): GUESS
  test r9d, 1
  jz .rd
  or r8d, 0x40 << 4                               ; (a write's SysCmd)
.rd:
  mov [rmp_err_hi], r8d
.have:
  or [rmp_berr], eax
  push rcx
  push r9
  push r10
  push r11
  sub rsp, 40
  cmp eax, RMPBERR_RANGE
  je .noio
  mov r8d, 1                                      ; (the IO board's capture: a DMA-class read,
  cmp eax, RMPBERR_DMA                            ; io_berr's type 1; else the IP7 types, by
  je .ty                                          ; direction: 5 a read, 4 a write)
  mov r8d, 5
  test r9d, 1
  jz .ty
  mov r8d, 4
.ty:
  call io_berr                                    ; (rcx node, edx pa, r8d type)
.noio:
  mov rcx, [rsp + 64]
  call node_update_pins
  add rsp, 40
  pop r11
  pop r10
  pop r9
  pop rcx
  ret

; void l2_dma(u32 pa ecx, u32 into_memory edx): the IO board or the MPG is about to read (0) or
; write (1) the 16-byte line at pa through the MPMI: there is no L2 to snoop it.
l2_dma:
  ret

; void l2_written(u32 pa ecx, u32 bytes edx): it has written these bytes: the CPU's decoded words of them
; go stale (what lies beyond the RAM the core leaves out).  Clobbers the volatile registers.
l2_written:
  mov rax, [g_r4k_ctx]
  test rax, rax
  jz .done
  mov r8d, edx
  mov edx, ecx
  mov rcx, rax
  jmp r4k_written
.done:
  ret

; (the board_t ops it has none of)
ip17_none:
  xor eax, eax
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The R4400's Count on the device clock (2026-11-30, Ty: "Yes, do it")
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; void ip17_count(r4k_t *cpu rcx): before each run, Count on the device clock (sys.inc: the host's
; time in BOARD_CPU_HZ units, the MasterClock's rate) while CPU 0's 8254 is on it, else on the
; CPU's cycles (r4k.inc section 6, r4k_count_src).  The 8254 joins host time at IRIX's first
; acknowledged tick of timer 0 (not at the boot PROM's: t0_ack, below) and goes back to cycles
; whenever counter 2 is programmed (i8254.asm "The two times"), so the PROM's timer test, which
; wants a tick of the 8254's timer 0 within 10000 polls, and any calibration see cycles, and the
; running system sees a crystal.  IRIX 6.2's UST
; is Count summed (unix62: get_r4k_counter, update_ust, get_ust_nano = ust x 1000 / cpufreq;
; syssgi(SGI_GET_UST), which is all libdmedia's dmGetUST does, SGIQuake's only clock: CONFIRMED in
; the code).  On the CPU's cycles, flat out between the devices' ticks or napping, it ran fast or
; slow with the load: SGIQuake's jumps floated in one place and fell short in another (Ty).  The
; 6.2 kernel reads Count nowhere else but _get_timestamp, and only ever clears Compare (no caller
; of set_r4k_compare found: INFERRED).  Preserves rbx, rsi, rdi, rbp, r12-r15.
ip17_count:
  xor edx, edx
  cmp dword [g_dev_host], 0
  je .want
  mov rax, [g_node]                               ; (CPU 0's node: its 8254)
  cmp dword [rax + node_t.pit + pit_t.host], 0
  je .want
  lea rdx, [g_dev_now]
.want:
  cmp rdx, [rcx + r4k_t.count_src]
  je .same
  sub rsp, 40
  call r4k_count_src
  add rsp, 40
.same:
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A guest that works isn't made to nap (2026-12-12, Ty: "Yes, fix it here")
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; void ip17_after(r4k_t *cpu rcx): after each run, whether the guest worked in it, for
; host/b2r.asm's dev_wait, which naps only after DEV_QUIET device steps in which it didn't
; (g_idle_active, which an MPG write sets too: sys/mpg.asm).
;   - A run with a store (r4k_t.wrote, cleared here) or an exception taken (stat_exc moved) is work.
;     The R3000 boards' rule (sys/idle.asm idle_after), except that any store counts, not only one
;     that changes memory: IRIX 6.2's idle loop stores nothing.  It is two loads and two branches,
;     polling a word of the PDA (0xffffa0c4, which idle sets to 1 on entry) and the console
;     buffer's count; the one call in it, conbuf_flush, runs only while that count isn't 0, and
;     clears it (unix62 idle, conbuf_flush: CONFIRMED in the code).  Until 2026-12-12 only MPG
;     writes counted, and a guest computing without drawing - ironwail's texture conversion and
;     particles, IRIX's own venice_texturebind searches - napped 0.5 ms every 32,000 cycles:
;     57-72% of its time in the sgironwail port's profiles (docs/ip17.md "What held shad").
;   - A run with neither is work too, unless the CPU goes in circles: its state is what it was
;     some runs ago, so it polls a word that something else must change.  IRIX's idle loop does.
;     (A program's since 2026-12-16.  Until then such a program napped like an idle kernel: a
;     search through memory that stores nothing ran at 64 M cycles a second, 1/80 of the host's
;     speed, and 6.2's desktopManager needed minutes to find free places for the icons of 1,200
;     files: docs/ip17.md "A program that only looks".  The kernel's since 2026-12-18: it
;     searches too, the RealityEngine driver its lists of textures (6.5.22's venice_texActivate:
;     docs/ip19.md "Several CPUs"), and napped through half of some programs' time.)
;   - The kernel's us_delay isn't: two instructions, a branch to itself that counts r3 down in its
;     delay slot (0x800092dc: CONFIRMED in the code).  It means to wait, and counts cycles, so
;     only the naps give it about its length.  Any such loop of the kernel's counts as one.
;
; Finding a circle.  The first such run's state is kept, and each later one's compared with it:
; the pc, the registers of both units, HI and LO.  A loop's runs end at any of its blocks, so the
; state may come back only after a few runs: between two sightings, up to CIRC_RUNS apart, the
; CPU counts as polling, and after CIRC_RUNS runs without one the state is kept afresh.  A run
; that is work lets it go.  What isn't compared (CP0, a delay slot's branch) can make this wrong only
; for code that changes nothing else, and that costs a nap of 0.5 ms.
; Clobbers rax, rdx, r8, xmm0, xmm1.
CIRC_RUNS equ 8                                   ; DEV_QUIET device steps of runs (host/b2r.asm)

; CIRC_LOOK offset in r4k_t, the copy, bytes: to .differs unless both hold the same
%macro CIRC_LOOK 3
  mov eax, %3 - 16
  lea r8, [%2]
%%more:
  movups xmm0, [rcx + %1 + rax]
  pcmpeqd xmm0, [r8 + rax]
  pmovmskb edx, xmm0
  cmp edx, 0xffff
  jne .differs
  sub eax, 16
  jns %%more
%endmacro
; CIRC_KEEP offset in r4k_t, the copy, bytes
%macro CIRC_KEEP 3
  mov eax, %3 - 16
  lea r8, [%2]
%%more:
  movups xmm0, [rcx + %1 + rax]
  movaps [r8 + rax], xmm0
  sub eax, 16
  jns %%more
%endmacro

ip17_after:
  cmp dword [rcx + r4k_t.post_n], 0               ; what the CPU has posted goes to the pipe first
  je .posted
  push rcx
  sub rsp, 32
  mov rcx, [rcx + r4k_t.bus_ctx]
  call p3way_post
  add rsp, 32
  pop rcx
.posted:
  movzx eax, byte [rcx + r4k_t.wrote]
  mov byte [rcx + r4k_t.wrote], 0
  mov rdx, [rcx + r4k_t.stat_exc]
  cmp rdx, [after_exc]
  je .exc_same
  mov [after_exc], rdx
  mov eax, 1
.exc_same:
  test eax, eax
  jnz .worked
  cmp byte [rcx + r4k_t.mode], 2                  ; the kernel's, at a branch to itself?
  je .circle
  mov edx, [rcx + r4k_t.pc]
  mov eax, edx
  shr eax, 29
  cmp eax, 4                                      ; (KSEG0, where the kernel's code is)
  jne .circle
  and edx, 0x1ffffffc
  lea eax, [rdx + 8]
  cmp eax, [g_ram_size]
  ja .circle
  mov rax, [g_ram]
  mov r8d, [rax + rdx]
  mov edx, [rax + rdx + 4]
  shr edx, 26                                     ; its delay slot's opcode: no load (from 0x1a
  cmp edx, 0x1a                                   ; on), which would look at something
  jae .circle
  cmp r8w, -1
  jne .circle
  shr r8d, 16
  mov eax, r8d
  and eax, 0xfc1c
  cmp eax, 0x0400                                 ; BLTZ, BGEZ and their likely forms
  je .ret
  and eax, 0xb000
  cmp eax, 0x1000                                 ; BEQ, BNE, BLEZ, BGTZ and theirs
  je .ret
.circle:
  cmp dword [circ_n], CIRC_RUNS
  jae .keep
  inc dword [circ_n]
  mov rax, [rcx + r4k_t.pc]
  cmp rax, [circ_pc]
  jne .differs
  mov eax, [rcx + r4k_t.fcr31]
  cmp eax, [circ_fcr]
  jne .differs
  CIRC_LOOK r4k_t.regs, circ_gpr, 32 * 8
  CIRC_LOOK r4k_t.hi, circ_hilo, 16
  CIRC_LOOK r4k_t.fpr, circ_fpr, 32 * 8
  mov dword [circ_n], 0
  mov dword [circ_on], 1
.ret:
  ret
.differs:
  cmp dword [circ_on], 0                          ; (on the way round: it polls)
  jne .ret
  mov dword [g_idle_active], 1
  ret
.keep:
  mov rax, [rcx + r4k_t.pc]
  mov [circ_pc], rax
  mov eax, [rcx + r4k_t.fcr31]
  mov [circ_fcr], eax
  CIRC_KEEP r4k_t.regs, circ_gpr, 32 * 8
  CIRC_KEEP r4k_t.hi, circ_hilo, 16
  CIRC_KEEP r4k_t.fpr, circ_fpr, 32 * 8
  mov dword [circ_n], 0
  mov dword [circ_on], 0
  mov dword [g_idle_active], 1
  ret
.worked:
  mov dword [g_idle_active], 1
  mov dword [circ_n], CIRC_RUNS                   ; (nothing kept)
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Timer 0's acknowledgements, and the boot PROM's (2026-12-12)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; void t0_ack(node_t *rcx): an acknowledgement of timer 0 (a read or a write of pa 0x1f100000) puts
; the node's 8254 on host time, the guest's clock having started (i8254.asm pit_t0_ack, "The two
; times") - unless the CPU is in the boot PROM, Status.BEV set: the PROM's acknowledgements leave
; the chip on the clock it is on.  The PROM's power-on test_timers (0xbfc06f60) programs counter 2
; to 2000 and counters 0 and 1 to 50 and 5 (CLK2 is 10 MHz here, BOARD_PIT_HZ: timer 0 every 10
; ms, timer 1 every 1 ms), clears timer 0 with a byte write, then polls Cause for timer 0's pin at
; most 10000 times, the count on the stack; 50 ticks of timer 0 and 500 of timer 1 so, each
; acknowledged, and both acknowledged again after it sets the counters' modes at the end
; (CONFIRMED in the PROM's code).  Its first acknowledgement put the chip on host time, and the
; test passed only because dev_wait napped through its polls: once the poll's store kept the guest
; from napping (ip17_after), the PROM said "Time out waiting for Timer0" (2026-12-12, the first
; run with ip17_after).  On cycles a poll is 17 instructions from the ROM at 13 cycles each
; (BOARD_PROM_EXTRA), so 10000 polls are 2.21 million cycles, 29.5 ms of the MasterClock, for a
; tick every 10 ms (the first 10.2 ms after the counters are programmed: computed), which the
; chip's latch shows within a round (node_tick).  IRIX's first acknowledgement comes from its
; clock interrupt, on its own vectors
; (BEV clear), so the chip joins host time where i8254.asm meant it to, and dev_wait doesn't nap
; before (host/b2r.asm "Only once CPU 0's 8254 is on host time").  Preserves every register.
t0_ack:
  push rax
  mov rax, [rcx + node_t.cpu]
  test dword [rax + r4k_t.cp0 + 8*R4K_C0_STATUS], R4K_SR_BEV
  pop rax
  jnz .prom
  jmp pit_t0_ack                                  ; (its ret is ours)
.prom:
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Config from the E2PROM's boot-mode stream (r4k.inc section 6; manual table 9-1)
; ════════════════════════════════════════════════════════════════════════════════════════════════

;
; u32 ip17_config(u32 *timer_on rcx): the R4000's Config at reset from g_e2prom's 256-bit
; boot-mode stream (stream bit n = byte n / 8, bit n % 8), and whether the timer interrupt is on
; (TimIntDis, bit 19, clear).  Without an E2PROM: the stream of roms\ip17e2prom.070-1200-001.bin.
;   eax = Config: EC 30:28 (SysCkRatio, bits 17:15), EP 27:24 (XmitDatPat, 14:11), SB 23:22
;   (SCBlkSz, 10:9), SS 21 (EISpltMd, 8), SW 20 (SC64BitMd, 7), EW 19:18 (SysPort, 6:5), SC 17
;   (NoSCMode, 4), SM 16 (DShMdDis, 3), BE 15 (EndBit, 2), EM 14 (EIBParMode, 1), EB 13
;   (BlkOrder, 0), IC 11:9 and DC 8:6 (the CPU's own: BOARD_PCACHE_LOG), 5:0 zero (software's)
;
ip17_config:
  push rbx
  mov rbx, [g_e2prom]
  test rbx, rbx
  jnz .have
  lea rbx, [e2_default]
.have:
  mov edx, [rbx]                                  ; stream bits 31:0 (little-endian bytes)
  ; bit 19: TimIntDis
  bt edx, 19
  setnc al
  movzx eax, al
  mov [rcx], eax
  xor eax, eax
  mov r8d, edx
  shr r8d, 15
  and r8d, 7
  shl r8d, 28
  or eax, r8d                                     ; EC
  mov r8d, edx
  shr r8d, 11
  and r8d, 15
  shl r8d, 24
  or eax, r8d                                     ; EP
  mov r8d, edx
  shr r8d, 9
  and r8d, 3
  shl r8d, 22
  or eax, r8d                                     ; SB
  bt edx, 8
  jnc .ss
  or eax, 1 << 21
.ss:
  bt edx, 7
  jnc .sw
  or eax, 1 << 20
.sw:
  mov r8d, edx
  shr r8d, 5
  and r8d, 3
  shl r8d, 18
  or eax, r8d                                     ; EW
  bt edx, 4
  jnc .sc
  or eax, 1 << 17
.sc:
  bt edx, 3
  jnc .sm
  or eax, 1 << 16
.sm:
  bt edx, 2
  jnc .be
  or eax, 1 << 15
.be:
  bt edx, 1
  jnc .em
  or eax, 1 << 14
.em:
  bt edx, 0
  jnc .eb
  or eax, 1 << 13
.eb:
  mov ecx, [g_board + board_t.pcache_log]          ; (the run's CPU: --cpu-mhz)
  mov edx, ecx
  shl ecx, 9
  shl edx, 6
  or eax, ecx
  or eax, edx
  pop rbx
  ret

section .rdata
e2_default:                                       ; roms\ip17e2prom.070-1200-001.bin's first 8 bytes
  db 0x04, 0x86, 0x90, 0xaa, 0xc4, 0x00, 0x60, 0x18
section .text

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The bus callbacks
; ════════════════════════════════════════════════════════════════════════════════════════════════

; POST_OUT: what the CPU has posted goes to the pipe ("Posted stores"), before its next access of a device.
; Keeps rcx (the node), rdx, r8, r9.
%macro POST_OUT 0
  push rcx
  push rdx
  push r8
  push r9
  sub rsp, 40
  call p3way_post
  add rsp, 40
  pop r9
  pop r8
  pop rdx
  pop rcx
%endmacro

; int node_bus_read(node_t *rcx, u64 pa rdx, u32 nwords r8d, u32 *dst r9): word by word through the
; decode; the largest latency, or -1 (no read here is a bus error exception: errors are latched)
node_bus_read_t:
node_bus_read:
  mov rax, [rcx + node_t.cpu]
  cmp dword [rax + r4k_t.post_n], 0
  je .posted
  POST_OUT
.posted:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12, r9
  xor r13d, r13d
.word:
  test edi, edi
  jz .done
  mov rcx, rbx
  mov rdx, rsi
  call read_word
  mov rdx, rax
  shr rdx, 32
  cmp edx, -1
  je .berr
  mov [r12], eax
  cmp edx, r13d
  cmova r13d, edx
  add r12, 4
  add rsi, 4
  dec edi
  jmp .word
.done:
  mov eax, r13d
  jmp .out
.berr:
  mov eax, -1
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; int node_bus_write(node_t *rcx, u64 pa rdx, u32 data r8d, u32 be r9d, u64 cycle [rsp + 40])
node_bus_write_t:
node_bus_write:
  mov rax, [rsp + 40]
  mov [rcx + node_t.wcycle], rax
  mov r10, [rcx + node_t.cpu]
  cmp qword [r10 + r4k_t.post_fn], 0              ; with a queue (ip17_posts) a word for the first pipe's
  je .now                                         ; FIFO or 3-way page goes behind those in it, ...
  lea rax, [rdx - PA_MPG - MPG_FIFO]
  cmp rax, P3W_PLAIN_END
  jb .plain
  lea rax, [rdx - PA_P3WAY]
  cmp rax, R4K_POST_SPAN
  jb .behind
.first:
  cmp dword [r10 + r4k_t.post_n], 0               ; ... and those go before anything else
  je .now
  POST_OUT
  jmp .now
.plain:
  or eax, P3W_PLAIN
.behind:
  cmp r9d, 15
  jne .first
  mov r11d, [r10 + r4k_t.post_n]
  mov [r10 + r11*8 + r4k_t.post_data], eax
  mov [r10 + r11*8 + r4k_t.post_data + 4], r8d
  inc r11d
  mov [r10 + r4k_t.post_n], r11d
  cmp r11d, [r10 + r4k_t.post_max]
  jae p3way_post                                  ; (tail call)
  xor eax, eax
  ret
.now:
  cmp edx, [g_watch]
  jne .nw
  push rcx
  push rdx
  push r8
  push r9
  sub rsp, 40
  mov eax, r9d
  shl eax, 8
  or eax, LOGK_WRITE | LOGK_DEV
  mov r9d, r8d
  mov r8d, edx
  mov edx, eax
  call log_force
  add rsp, 40
  pop r9
  pop r8
  pop rdx
  pop rcx
.nw:
  sub rsp, 40
  call write_word
  add rsp, 40
  xor eax, eax
  ret

; ── logging ─────────────────────────────────────────────────────────────────────────────────────
; LOGRD flags, kind / LOGWR flags, kind: log the access when g_trace has a flag (rcx node, rdx pa,
; eax the data read, or r8d/r9d the data and byte enables written).  Keep every register.
%macro LOGRD 2
  test dword [g_trace], %1
  jz %%n
  push rax
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  sub rsp, 32
  mov r9d, eax
  mov r8d, edx
  mov edx, %2
  call node_log_access
  add rsp, 32
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
%%n:
%endmacro
%macro LOGWR 2
  test dword [g_trace], %1
  jz %%n
  push rax
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  sub rsp, 32
  mov eax, r9d
  shl eax, 8
  or eax, LOGK_WRITE | %2
  mov r9d, r8d
  mov r8d, edx
  mov edx, eax
  call node_log_access
  add rsp, 32
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
%%n:
%endmacro

; ── the decode ──────────────────────────────────────────────────────────────────────────────────
;
; read_word(node_t *rcx, u64 pa rdx) → rax = the word | latency << 32 (BERR: an exception; unused)
; write_word(node_t *rcx, u64 pa rdx, u32 data r8d, u32 be r9d)
; The callees (io_read, mpg_read, sbcc_read, pit_read, duart_read) take a u32 pa in edx.
;
read_word:
  mov rax, rdx
  shr rax, 32
  jnz rd_range
  mov eax, edx
  shr eax, 24
  cmp eax, 0x10
  jb rd_nomem
  cmp eax, 0x12
  jb rd_unknown
  cmp eax, 0x14
  jb io_vme_read                                  ; VME A24
  cmp eax, 0x18
  jb .mpdev
  cmp eax, 0x20
  jb rd_local
  cmp eax, 0x40
  jb io_vme_read                                  ; VME A32
  cmp eax, 0x80
  jb rd_absent
  jmp rd_dma                                      ; (above 2 GB: a DMA-class error, below)
.mpdev:
  mov eax, edx
  shr eax, 22
  and eax, 15
  cmp eax, 15
  je io_read                                      ; the primary IO board
  sub eax, 12                                     ; 12 and 13: the RealityEngine's pipes 0 and 1
  cmp eax, 2                                      ; (absent without -G; pipe 1 without --pipes 2)
  jb mpg_read
  jmp rd_absent

write_word:
  mov rax, rdx
  shr rax, 32
  jnz wr_range
  mov eax, edx
  shr eax, 24
  cmp eax, 0x10
  jb wr_unknown                                   ; (memory above the installed RAM)
  cmp eax, 0x12
  jb wr_unknown
  cmp eax, 0x14
  jb io_vme_write
  cmp eax, 0x18
  jb .mpdev
  cmp eax, 0x20
  jb wr_local
  cmp eax, 0x40
  jb io_vme_write
  jmp wr_absent
.mpdev:
  mov eax, edx
  shr eax, 22
  and eax, 15
  cmp eax, 15
  je io_write
  sub eax, 12
  cmp eax, 2
  jb mpg_write
  jmp wr_absent

rd_unknown:                                       ; 0x10000000-0x11ffffff: 0 (unknown)
  xor eax, eax
  LOGRD TRACE_UNKNOWN, LOGK_READ
  mov rax, IO_LAT
  ret
; An uncached read of memory above the installed RAM, or of pa 0x80000000 and up: the RMP's DMA
; bus error (RMPBERR_DMA, Int4, ADDRLO = pa) and the IO board's capture of a DMA-class read
; (ide's io 9 reads pa 0x0ffffffc with 128 MiB and checks both, 0xa0124ae0-0xa0124b6c; cpu 21's
; DMA case maps pa 0x80000000, 0xa0112c1c).  GUESS: the whole 0x80000000-0xffffffff range;
; INFERRED: on IP17 an uncached memory read is a DMA-class MP Bus cycle.  It returns 0.
rd_nomem:
rd_dma:
  xor eax, eax
  LOGRD TRACE_UNKNOWN, LOGK_READ
  mov eax, RMPBERR_DMA
  jmp rd_berr
rd_absent:
  xor eax, eax
  LOGRD TRACE_UNKNOWN, LOGK_READ
  mov eax, RMPBERR_IOEACK
  jmp rd_berr
rd_range:
  xor eax, eax
  LOGRD TRACE_UNKNOWN, LOGK_READ
  mov eax, RMPBERR_RANGE
rd_berr:
  push r9                                         ; (rsp 16-aligned for berr_latch's calls)
  xor r9d, r9d                                    ; (a read)
  call berr_latch
  pop r9
  mov rax, IO_LAT
  ret
wr_absent:
  LOGWR TRACE_UNKNOWN, 0
  mov eax, RMPBERR_IOWACK
  jmp wr_berr
wr_range:
  LOGWR TRACE_UNKNOWN, 0
  mov eax, RMPBERR_RANGE
wr_berr:
  push r9
  mov r9d, 1                                      ; (a write)
  call berr_latch
  pop r9
  ret
wr_unknown:
  LOGWR TRACE_UNKNOWN, 0
  ret

; ── CPU-local reads ─────────────────────────────────────────────────────────────────────────────
rd_local:
  mov eax, edx
  cmp eax, 0x1c000000
  jb .p3way
  cmp eax, 0x1c000000
  je .errhi
  cmp eax, 0x1c000004
  je .errlo
  cmp eax, 0x1d000000
  je .bclear
  cmp eax, 0x1d800000
  je .istat
  cmp eax, 0x1d800004
  je .endian
  mov r8d, eax
  shr r8d, 24
  cmp r8d, 0x1e
  je .sbcc
  cmp eax, 0x1f000000
  je .mpsr
  cmp eax, 0x1f080000
  je .rmi
  cmp eax, 0x1f100000
  je .t0
  cmp eax, 0x1f180000
  je .t1
  cmp eax, 0x1f200000
  je .led
  mov r8d, eax
  and r8d, ~0xff
  cmp r8d, 0x1f400000
  je .duart2
  cmp r8d, 0x1f800000
  je .duart0
  cmp r8d, 0x1fa00000
  je .duart1
  cmp eax, 0x1f600010
  jae .np
  cmp eax, 0x1f600000
  jae .pit
.np:
  cmp eax, 0x1fc00000
  jb rd_unknown
  cmp eax, 0x1fe00000
  jb .prom
  cmp eax, 0x1ff00000
  jb .e2prom
  jmp rd_unknown
.p3way:                                           ; the pseudo-3way registers: read back (logged)
  call p3way_slot
  test r8d, r8d
  js rd_unknown
  mov eax, [p3way_sel]
  lea r10d, [r8 + rax*8]
  lea rax, [p3way]
  mov eax, [rax + r10*4]
  cmp r8d, 5                                      ; CNTCMD keeps 16 bits (IP17.h; venice.h "only
  jne .p3w                                        ; 16 bits are valid"): ide's THREE_WAYB (path
  movzx eax, ax                                   ; 19) reads back v & 0xffff
.p3w:
  LOGRD TRACE_UNKNOWN, LOGK_READ | LOGK_DEV
  mov rdx, IO_LAT
  or rax, rdx
  ret
.errhi:
  mov eax, [rmp_err_hi]
  jmp .dev
.errlo:
  mov eax, [rmp_err_lo]
  jmp .dev
.bclear:                                          ; RMPBERR_CLEAR: the bus error bits go
  mov dword [rmp_berr], 0
  push rcx
  sub rsp, 32
  call node_update_pins
  add rsp, 32
  pop rcx
  xor eax, eax
  jmp .dev
.istat:                                           ; levels 4:0 pending | bus error bits 8:5
  mov eax, [rcx + node_t.pins]
  and eax, 0x1f
  or eax, [rmp_berr]
  jmp .dev
.endian:
  mov eax, [rmp_endian]
  jmp .dev
.sbcc:
  push rcx
  push rdx
  sub rsp, 40
  call sbcc_read
  add rsp, 40
  pop rdx
  pop rcx
  jmp .dev
.mpsr:
  mov eax, [g_ram_size]                           ; the memory size field: 16 MiB units, 4, 8
  shr eax, 24                                     ; or 12; 256 MiB's MPSR_MEM_256 is the same
  mov r8d, [rcx + node_t.id]
  and r8d, 3
  shl r8d, 5
  or eax, r8d                                     ; ID
  test dword [rmi_control], 0x80                  ; RMI_READECC clear: ECC checking on = ECCON
  jnz .noecc                                      ; (GUESS: the MPSR's "RMI read ECC ON" mirrors it)
  or eax, 0x80
.noecc:
  mov r8d, [rcx + node_t.isrc]
  test r8d, ISRC_TIM0
  jz .mt1
  or eax, 0x100
.mt1:
  test r8d, ISRC_TIM1
  jz .dev
  or eax, 0x200
  jmp .dev
.rmi:
  mov eax, [rmi_control]
  jmp .dev
.t0:
  call pit_ack0                                   ; (caught up first, then cleared: i8254.asm)
  push rcx
  push rdx
  sub rsp, 40
  call t0_ack                                     ; (i8254.asm: the chip is now the CPU's clock,
  mov rcx, [rsp + 48]                             ; unless the PROM acknowledges: t0_ack)
  call node_update_pins
  add rsp, 40
  pop rdx
  pop rcx
  xor eax, eax
  jmp .dev
.t1:
  call pit_ack1
  push rcx
  push rdx
  sub rsp, 40
  call node_update_pins
  add rsp, 40
  pop rdx
  pop rcx
  xor eax, eax
  jmp .dev
.led:
  mov eax, [rcx + node_t.led]
  shl eax, 16
  jmp .dev
.duart0:
  xor r8d, r8d
  jmp .duart
.duart1:
  mov r8d, 1
  jmp .duart
.duart2:
  mov r8d, 2
.duart:
  push rcx
  push rdx
  sub rsp, 40
  mov r9d, edx                                    ; duart_read(node, index, pa)
  mov edx, r8d
  mov r8d, r9d
  call duart_read
  add rsp, 40
  pop rdx
  pop rcx
  jmp .dev
.pit:
  push rcx
  push rdx
  sub rsp, 40
  call pit_read
  add rsp, 40
  pop rdx
  pop rcx
  jmp .dev
.prom:
  and eax, [g_prom_mask]
  mov r8, [g_prom]
  mov eax, [r8 + rax]
  mov rdx, BOARD_PROM_EXTRA << 32
  or rax, rdx
  ret
.e2prom:                                          ; byte n at 0x1fe00000 + 4n, in d[31:24]
  sub eax, 0x1fe00000
  shr eax, 2
  cmp eax, [g_e2prom_size]
  jae .e2ff
  mov r8, [g_e2prom]
  movzx eax, byte [r8 + rax]
  shl eax, 24
  or eax, 0x00ffffff                              ; (GUESS: the other lanes float high)
  jmp .dev
.e2ff:
  mov eax, -1
.dev:
  LOGRD TRACE_DEV, LOGK_READ | LOGK_DEV
  mov edx, eax
  mov rax, IO_LAT
  or rax, rdx
  ret

; ── CPU-local writes ────────────────────────────────────────────────────────────────────────────
wr_local:
  mov eax, edx
  cmp eax, 0x19000000
  jb p3way_store                                  ; the pseudo-3way page
  cmp eax, 0x1c000000
  jb .p3way
  cmp eax, 0x1d800004
  je .endian
  mov r10d, eax
  shr r10d, 24
  cmp r10d, 0x1e
  je .sbcc
  cmp eax, 0x1f080000
  je .rmi
  cmp eax, 0x1f100000
  je .t0
  cmp eax, 0x1f180000
  je .t1
  cmp eax, 0x1f200000
  je .led
  mov r10d, eax
  and r10d, ~0xff
  cmp r10d, 0x1f400000
  je .duart2
  cmp r10d, 0x1f800000
  je .duart0
  cmp r10d, 0x1fa00000
  je .duart1
  cmp eax, 0x1f600010
  jae wr_unknown
  cmp eax, 0x1f600000
  jae .pit
  jmp wr_unknown
.p3way:                                           ; the latches and count, as the kernel restores
  push r8
  call p3way_slot
  mov eax, r8d
  pop r8
  test eax, eax
  js wr_unknown
  push rcx
  lea rcx, [p3way]
  mov r10d, [p3way_sel]                           ; into the kernel's set, which starts as the
  cmp r10d, P3W_KERNEL                            ; one it would have read
  je .p3k
  shl r10d, 5
  vmovdqu xmm0, [rcx + r10]
  vmovdqu xmm1, [rcx + r10 + 16]
  vmovdqu [rcx + P3W_KERNEL*32], xmm0
  vmovdqu [rcx + P3W_KERNEL*32 + 16], xmm1
  mov dword [p3way_sel], P3W_KERNEL
.p3k:
  add rcx, P3W_KERNEL*32
  mov dword [rcx + 6*4], 0                        ; (no store's odd word comes after a restore)
  mov r10d, r8d
  lea r11, [r3k_be_mask]
  mov r11d, [r11 + r9*4]
  and r10d, r11d
  not r11d
  and r11d, [rcx + rax*4]
  or r10d, r11d
  mov [rcx + rax*4], r10d
  pop rcx
  LOGWR TRACE_UNKNOWN, LOGK_DEV
  ret
.t0:                                              ; the IP17 PROM acknowledges with a byte write
  LOGWR TRACE_DEV, LOGK_DEV                       ; (test_timers 0xbfc07000: sb $zero); reads ack
  call pit_ack0                                   ; too (as IP15) - GUESS: either does
  push rcx
  sub rsp, 32
  call t0_ack                                     ; (on host time unless the PROM: t0_ack)
  mov rcx, [rsp + 32]
  call node_update_pins
  add rsp, 32
  pop rcx
  ret
.t1:
  LOGWR TRACE_DEV, LOGK_DEV
  call pit_ack1
  push rcx
  sub rsp, 32
  call node_update_pins
  add rsp, 32
  pop rcx
  ret
.endian:                                          ; RMPEND_EL (byte 7, bit 0): big-endian kept
  mov [rmp_endian], r8d
  LOGWR TRACE_UNKNOWN, LOGK_DEV
  ret
.sbcc:
  LOGWR TRACE_DEV, LOGK_DEV
  jmp sbcc_write
.rmi:
  test r9d, 1                                     ; (the low byte, RMI_READECC / RMI_REFRESH)
  jz .rmi_n
  mov [rmi_control], r8d
.rmi_n:
  LOGWR TRACE_DEV, LOGK_DEV
  ret
.led:                                             ; the byte at offset 1: d[23:16], host lane 2
  test r9d, 4
  jz .led_n
  mov eax, r8d
  shr eax, 16
  movzx eax, al
  mov [rcx + node_t.led], eax
  LOGWR TRACE_LED, LOGK_DEV
.led_n:
  ret
.duart0:
  xor r10d, r10d
  jmp .duart
.duart1:
  mov r10d, 1
  jmp .duart
.duart2:
  mov r10d, 2
.duart:
  LOGWR TRACE_DEV, LOGK_DEV
  ; duart_write(node, index, pa, data, be): be goes to the stack
  sub rsp, 56
  mov [rsp + 32], r9d
  mov r9d, r8d
  mov r8d, edx
  mov edx, r10d
  call duart_write
  add rsp, 56
  ret
.pit:
  LOGWR TRACE_DEV, LOGK_DEV
  jmp pit_write

;
; p3way_store(node_t *rcx, u32 pa edx, u32 data r8d, u32 be r9d): a store to the pseudo-3way page
; (0x18000000-0x18ffffff, pa[12:0] decoded: GUESS, the bits above ignored).  IRIX 6.2's RE code
; for the IP17 (rec.so venSeqData*_ip17 / venLoadGC_ip17; IDA, build/ip17/ida62) sends its data
; four words at a time as two doubleword stores (the core sends each as two word stores, the even
; word first):
;   a set, pa[12] = 0, at offset (command << 3): A = the even word, B = the odd
;   a go,  pa[12] = 1, at offset 0x1800 + (count byte << 3): C, D; the count byte is the IP7
;          3-way halfword's low byte (bit 7 continuation, bit 6 the pipe, 5:0 word count - 1:
;          venSeqData3 0x10, venSeqData32 0xf8 then 0x400 for each later go, venLoadGC 0xd0 after a
;          set at 0x600 = command 0xc0, the window context's; + 0x200 in all of them for pipe 1)
; Here every store latches its word: pa[11] picks the doubleword (A/B 0, C/D 1, so a set or a go
; may fill either), pa[2] the odd word, and pa[10:3] goes to CNTCMD: a set's as the command
; (15:8), a go's as the count byte (7:0).  A go's odd word then sends A, B, C, D with CNTCMD as the
; halfword (sys/mpg.asm mpg_p3way).
;
; A go's even word alone.  OpenGL sends a vertex with a 32-bit go: libGLcore's array paths
; (__glvenDrawArraysV3f ...: sdc1 x, y to 0x2078, then sw z to 0x3810, the page being at va 0x2000
; there: a set at 0x78, then the even word of a go at 0x1810, a block of 3 words from command 0x0f)
; make 186 such stores and one swc1, every one of them count byte 0x02, in both the o32 and n32
; builds of IRIX 6.2 + patch 2739 (CONFIRMED in IDA; IRIS GL's libgl and rec.so's senders make
; doubleword goes only, and every go of them all is into C/D).  So a go's even word in C/D sends at
; once when the block starts there and has 3 words or fewer (count byte bit 7 clear, bits 5:0 <= 2),
; and the store's odd word, if it comes next (the other half of a doubleword store), sends nothing
; more: one send a store (INFERRED from the senders; until 2026-12-11 the even word sent nothing,
; and every vertex of an OpenGL vertex array drawn without an unsigned-byte colour array was lost).
; Other goes wait for their odd word, as every sender of a longer block or a continuation stores
; the whole doubleword.  The decode beyond these senders' stores, a go into A/B and partial stores
; (their bytes merged) are GUESSES.
;
; The second pipe.  pa[22] set (0x18400000...) is the emulator's own rule, no hardware's: a go there
; is pipe 1's even without its count byte's bit 6, which of IRIX 6.2's senders only X's sets.  IRIX
; uses that page for pipe 1 once sys/irixfix.asm has changed the address its driver gives out
; ("pipe1-3way", docs/re-pipes.md "GL on a Crimson's second pipe").
;
; The pseudo-3way's latches.  A-D and CNTCMD are the registers the kernel saves and restores at
; 0x19000000-0x1b000004 as it gives a pipe from one process to another (8017ba2c / 8017c228 in the
; 6.2 IP17 kernel), so that a process switched out between its set and its go keeps its words.
; Two processes on two pipes have no such switch between them, and what one has set would be lost
; to the other's.  So there is a set of latches a pipe here (GUESS: the RMP has one), and which of
; them the registers are, p3way_sel, follows what the kernel does around them:
;   - it saves a pipe's right after it reads that pipe's 3WAY_COUNT (sys/mpg.asm): reads are of
;     the set of the pipe whose count or page was touched last;
;   - it restores a pipe's, then writes that pipe's 3WAY_COUNT: writes go to a set of their own
;     (P3W_KERNEL), which the next pipe picked takes (p3way_pick).
;
p3way_store:
  LOGWR TRACE_DEV, LOGK_DEV
  lea r11, [r3k_be_mask]                          ; the store's bytes
  mov r11d, [r11 + r9*4]
  and r8d, r11d
  not r11d
  FIELD r9d, edx, P3W_PIPE, 1                     ; the pipe whose page it is
  cmp r9d, [p3way_sel]
  je .picked
  call p3way_pick
.picked:
  shl r9d, 5
  lea rax, [p3way]
  add rax, r9                                     ; rax = its latches
  FIELD r10d, edx, 11, 1                          ; the doubleword: A/B 0, C/D 1
  lea r10d, [r10 + r10 + 1]                       ; its even word's slot: A 1, C 3
  FIELD r9d, edx, 2, 1
  add r10d, r9d                                   ; the odd word's: B 2, D 4
  and r11d, [rax + r10*4]                         ; the bytes into the latch
  or r8d, r11d
  mov [rax + r10*4], r8d
  mov r11d, edx                                   ; the byte pa[10:3] into CNTCMD
  shr r11d, 3
  movzx r11d, r11b
  mov r8d, [rax + 5*4]
  test edx, 0x1000
  jnz .go
  shl r11d, 8                                     ; a set: the command, 15:8
  movzx r8d, r8b
  or r8d, r11d
  mov [rax + 5*4], r8d
  mov dword [rax + 6*4], 0                        ; (no odd word to pass over after it)
  ret
.go:
  and r8d, 0xff00                                 ; a go: the count byte, 7:0
  or r8d, r11d
  mov [rax + 5*4], r8d
  mov r9d, [rax + 6*4]                            ; the odd word a send at the even word passes
  mov dword [rax + 6*4], 0                        ; over (only the store's next word)
  test edx, 4
  jnz .odd
  test edx, 0x800                                 ; (into A/B, which the senders never go: its
  jz .ret                                         ; B comes with its odd word)
  and r11d, 0xbf                                  ; its even word sends at once if the block
  cmp r11d, 2                                     ; starts here with 3 words or fewer, needing no
  ja .ret                                         ; D (bit 7 clear, 5:0 <= 2; bit 6 the pipe's)
  lea r9d, [rdx + 4]
  mov [rax + 6*4], r9d
  jmp .send
.odd:
  cmp r9d, edx
  je .ret                                         ; the rest of a doubleword store already sent
.send:
  FIELD r10d, edx, P3W_PIPE, 1                    ; the page's pipe
  shl r10d, 6
  or r8d, r10d
  lea r9, [rax + 4]                               ; A, B, C, D
  sub rsp, 40
  call mpg_p3way                                  ; (rcx the node, edx the pa, r8d the halfword)
  add rsp, 40
.ret:
  ret

; Posted stores (2026-12-20).  Nearly all that draws on this machine are stores to that page, two doublewords
; to a send, and plain ones into the FIFO: 631 M words in 484 frames of a game and what it loads.  Each was a
; call through the core (kj_bus_write2), the decode and p3way_store: 9 of the 21 ms of a heavy frame.
; So they go through the CPU's own queue (r4k.inc 12 "Posted stores"): its window is the first pipe's page,
; which a program's blocks then store into themselves, and node_bus_write puts the FIFO's behind them
; (P3W_PLAIN).  p3way_post gives them to the pipe together: whole sends in runs (sys/mpg.asm mpg_p3way_n),
; the others as before, one by one.  The order of things is the guest's:
;   - before any other access of the CPU's to a device the queue is emptied (node_bus_read, node_bus_write):
;     the latches, the count and the FIFO's registers are read and written with all its words sent;
;   - so it is when the CPU takes an exception (the core), and at the end of each run (ip17_after), so a
;     word is here a run late at most, which the program can't see.
; There is no queue (ip17_posts) without a RealityEngine, and with -w or the device trace, which log each
; store as it is made.  With -g, a trace of the pipe's words, each goes by itself, into the same trace.

; void ip17_posts(r4k_t *rcx): the CPU has the queue from here on (host/b2r.asm, as its blocks begin)
ip17_posts:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  cmp dword [g_watch], -1
  jne .ret
  test dword [g_trace], TRACE_DEV
  jnz .ret
  call mpg_there
  test eax, eax
  jz .ret
  lea rax, [p3way_post]
  mov [rbx + r4k_t.post_fn], rax
  mov dword [rbx + r4k_t.post_n], 0
  mov dword [rbx + r4k_t.post_max], R4K_POST_MAX
  mov dword [rbx + r4k_t.post_mask], 0            ; (no store here says "send what you have")
  mov dword [rbx + r4k_t.post_key], 1
  mov qword [rbx + r4k_t.post_pa], PA_P3WAY
.ret:
  add rsp, 32
  pop rbx
  ret

; int p3way_post(node_t *rcx): r4k_t.post_fn: the CPU's posted stores go to the pipe.  0.  (The core's stack
; isn't always aligned at a callback: this aligns it.)
p3way_post:
  push rbx
  push rsi
  push rdi
  push rbp
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32
  mov rbx, rcx
  mov rax, [rcx + node_t.cpu]
  mov edi, [rax + r4k_t.post_n]
  mov dword [rax + r4k_t.post_n], 0
  lea rsi, [rax + r4k_t.post_data]
  jmp .look
.more:
  xor eax, eax
  lea r8, [p3way]
  cmp [p3way_sel], eax
  cmovne r8, rax                                  ; (the first one to the page picks its latches)
  mov rcx, rsi
  mov edx, edi
  call mpg_p3way_n
  lea rsi, [rsi + rax*8]
  sub edi, eax
  jz .out
  mov edx, [rsi]                                  ; one that is no whole send
  mov r8d, [rsi + 4]
  add rsi, 8
  dec edi
  mov r9d, 15
  mov rcx, rbx
  btr edx, 31
  jc .plain
  add edx, PA_P3WAY
  call p3way_store
  jmp .look
.plain:
  add edx, PA_MPG + MPG_FIFO
  call mpg_write
.look:
  test edi, edi
  jnz .more
.out:
  xor eax, eax
  mov rsp, rbp
  pop rbp
  pop rdi
  pop rsi
  pop rbx
  ret

; p3way_pick: r9d = a pipe, 0 or 1.  Its latches are the ones in use from here on, with what the
; kernel has written since the last, if anything.  Clobbers rax, r10, xmm0, xmm1.
p3way_pick:
  cmp dword [p3way_sel], P3W_KERNEL
  jne .set
  lea rax, [p3way]
  mov r10d, r9d
  shl r10d, 5
  vmovdqu xmm0, [rax + P3W_KERNEL*32]
  vmovdqu xmm1, [rax + P3W_KERNEL*32 + 16]
  vmovdqu [rax + r10], xmm0
  vmovdqu [rax + r10 + 16], xmm1
.set:
  mov [p3way_sel], r9d
  ret

; p3way_slot: edx = pa → r8d = the register's slot (1 A, 2 B, 3 C, 4 D, 5 CNTCMD), -1 none
p3way_slot:
  mov r8d, 1
  cmp edx, 0x1a000000
  je .ok
  mov r8d, 2
  cmp edx, 0x1a000004
  je .ok
  mov r8d, 3
  cmp edx, 0x19000000
  je .ok
  mov r8d, 4
  cmp edx, 0x19000004
  je .ok
  mov r8d, 5
  cmp edx, 0x1b000004
  je .ok
  mov r8d, -1
.ok:
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The access log (as node.asm's)
; ════════════════════════════════════════════════════════════════════════════════════════════════
section .rdata
s_unk:       db "?", 0
s_dev:       db " ", 0
s_rd:        db " R ", 0
s_wr:        db " W ", 0
section .text

log_repeats:
  sub rsp, 40
  mov rax, [last_rep]
  test rax, rax
  jz .none
  LOG "    (repeated ", DEC qword [last_rep], " more times)", NL
  mov qword [last_rep], 0
.none:
  add rsp, 40
  ret

node_log_finish:
  jmp log_repeats

; void node_log_access(node_t *rcx, u32 kind edx, u32 pa r8d, u32 data r9d)
node_log_access:
  xor eax, eax
  jmp log_common
; log_force: the same, never silenced (the -w watched word)
log_force:
  mov eax, 1
log_common:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov r14d, eax
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  mov rax, [rbx + node_t.cpu]
  mov r13d, [rax + r4k_t.pc]                      ; (the core stores its pc before a callback)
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
  call log_repeats
  mov [last_kind], esi
  mov [last_pa], edi
  mov [last_data], r12d
  mov [last_pc], r13d
  test r14d, r14d
  jnz .print
  mov rax, [log_lines]
  cmp rax, UNK_LOG_LIMIT
  ja .done
  jb .print
  inc qword [log_lines]
  LOG "*** access log limit reached; further accesses are not logged", NL
  jmp .done
.print:
  inc qword [log_lines]
  lea rcx, [s_unk]
  test esi, LOGK_DEV
  jz .k
  lea rcx, [s_dev]
.k:
  call log_str
  LOG "cpu0"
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
  LOG "  pc ", HEX32 r13d, "  @", DEC qword [rax + r4k_t.now], NL
.done:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
