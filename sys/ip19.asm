;
; ip19.asm - the IP19 and IP25 CPU boards, the MC3 memory board and the Ebus between them: the Onyx
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The cores' bus callbacks (r4k.inc section 12), the physical address decode, each CPU's CC chip
;  (Ebus interrupts, the bus clock and its comparator, the UART to the system controller), the
;  boards' configuration registers (A chip, MC3), the boot-mode PROM ("EAROM") and the run of
;  several CPUs on one host thread.  The IO4 board is sys/io4.asm, the system controller
;  sys/sysctlr.asm.  docs/ip19.md is the account of the machine and the evidence for each register;
;  "IP19.h", "everest.h", "evintr.h", "mc3.h", "everror.h" below are IRIX's (sys/EVEREST).
;
;  The IP25, with R10000s, has the same registers in the same places but for a few, which are decided
;  by g_family here (FAMILY_IP25): sys/ip25.asm lists them.  What is said of the IP19 and its R4400s
;  below is so for both unless it says otherwise.  (The CPUs' core is one for both: r4k/r4k.inc.)
;
;  Physical map (CPU view, 36 bits: IP19.h, io4.h):
;      0x0_0000_0000   RAM (the core reads and writes it itself), here up to 256 MiB
;      0x0_1000_0000   the IO4s' small windows: window << 19 | adapter << 16, 64 KiB each
;      0x0_1800_0000   the CPU's own CC chip (below), the boards' configuration registers
;      0x0_1900_0000   the EAROM, a byte a doubleword; 0x19004000 the LEDs
;      0x0_1a00_0100   the CC's sync signals, one a group (group << 20)
;      0x0_1c00_0000   the boot PROM, 128 KiB, over and over up to 0x1fffffff
;      0x4_0000_0000   the IO4s' large windows: window << 30 | adapter << 27, 128 MiB each
;
;  The CC's registers are doublewords with their value in the low half.  The core gives a sd as
;  two bus_writes, the high word first: cc_t.sd_* keeps that half until the low one comes.
;
;  Interrupts (evintr.h): a vector is level << 8 | destination; the destination is slot << 2 | cpu,
;  0x40 | group, or 0x7f for every CPU.  Each CC keeps a pending bit a level, 128 of them, and its
;  R4400's pins are:
;      pin 0 (IP2)  a pending level at or above CEL, with ILE bit 0
;      pin 1 (IP3)  the bus clock's low word reached the comparator, ILE bit 1
;      pin 2 (IP4)  the CC's UART, ILE bit 2
;      pin 3 (IP5)  an error in ERTOIP, ILE bit 3
;      pin 4 (IP6)  the write gatherer's time-out, ILE bit 4 (never here)
;      IP7          the R4400's own Count/Compare: IRIX's 10 ms clock
;
;  Time.  The bus clock (EV_RTC) counts the Ebus's 21 ns cycles from 0 at a reset, the same on
;  every CPU.  Until the operating system's clock runs (its timer interrupt unmasked on CPU 0) it
;  follows each CPU's cycles, so that the PROMs' delays and calibrations see the CPU they were
;  written for; from then on, unless -f, it follows the device clock (sys.inc: the host's time), and
;  so does Count (r4k_count_src).
;
;  Several CPUs share one decoded-page context and one set of compiled blocks (r4k.inc sections 11
;  and 14), and take turns on one host thread, a quantum each, up to the same cycle.  The core
;  keeps only the attached CPU's translation cache right when it drops decoded pages or decodes a
;  page that another CPU may write through: ip19_run gives every other CPU's afresh when that has
;  happened (run_gen).  With -M each CPU has a host thread of its own once the guest's clock runs
;  on the host's ("Threads" below).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "r4k.inc"
%include "mem.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)
%define ARRAYS onyx                               ; (its arrays': mem.inc)

default rel
bits 64

global node_bus_read, node_bus_write, node_bus_read_t, node_bus_write_t
global node_init, node_update_pins, node_tick, node_log_access, node_now, node_log_finish
global node_bus_error, mt_pins, l2_dma, l2_written
global ip19_setup, ip19_earom, ip19_run, ip19_int, ip19_rtc, ip19_due, ip19_error, ip19_reset_due
global ip19_reset, ip19_scache_log, ip19_dma_in, ip19_dma_out, ip19_dev_at, ip19_prom_fix
global ip19_to_me, ip19_gone_on, ip19_os, ip19_none
global rtc_host                                   ; (sys/io4.asm's clock chip)
global ip19_mt_start, ip19_mt_stop, ip19_mt_watch, ip19_mt_hold, ip19_mt_release
global ip19_mt_napping, mt19_napped
global ip19_mt_poll, ip19_mt_pass, ip19_mt_due, ip19_mt_away, ip19_mt_back
extern mt_kick, mt_give                           ; (sys/mt.asm)
global mt19_bus_read, mt19_bus_write, wg_hand, wg_flush ; (the test's: test/onyxtest.py)
extern g_node, g_ram, g_ram_size, g_prom, g_prom_mask, g_trace, g_quit, g_watch
extern g_dev_host, g_dev_now, g_idle_active, g_idle_off, g_skip_hold, g_mt, g_bdl
extern r4k_threads, r4k_sync, r4k_flush
extern AcquireSRWLockExclusive, ReleaseSRWLockExclusive, TryAcquireSRWLockExclusive
extern CreateThread, ResumeThread, CreateEventA
extern SetEvent, WaitForSingleObject, WaitForMultipleObjects, CloseHandle, SwitchToThread
extern GetCurrentThread, SetThreadPriority
extern mt_place, mt_place_cores, mt_place_for, place_moves ; (sys/mt.asm "placement")
extern GetTickCount64

extern r4k_set_pins, r4k_written, r4k_count_src, r4k_run, r4k_attach, r4k_stop
extern io4_cfg_read, io4_cfg_write, io4_read, io4_write, io4_write_word, io4_tick_all, io4_due
extern io4_reset, io4_dma_error, io4_setup
extern scc_tick, scc_waits
extern g_fcg, g_npipes                            ; (with three pipes a second IO4: ip19_setup)
extern fcg_store, fcg_store_n                     ; (sys/fcg.asm: the write gatherer's way out)
extern mpg_pending, mpg_service                   ; (sys/mpg.asm: what the GEs have for the CPU side)
extern sc_from_cpu, sc_next, sc_reset
extern dev_update, dev_now                        ; (host/b2r.asm: the device clock up to the host's)
extern cpu_hold, g_fl_wait                        ; (sys.inc CPU_HOLD)
extern prof_threads                               ; (host/r4kprof.asm: -z)

BERR            equ -1
UNK_LOG_LIMIT   equ 100000
PROM_LAT        equ BOARD_PROM_EXTRA

; The Ebus's slots (docs/ip19.md "The machine here"): a deskside Onyx with a RealityEngine has its
; MC3 in 1, its CPU board in 2 and its IO4 in 3 (SGI's owner's guide).  More CPU boards are for a
; rack, with its eleven slots: in 4, 6, 8, 9 and 10 (cpu_slots; a Decision, as the IO4 staying in 3,
; where a rack has it in 11: so a disk and an NVRAM do for any number of CPUs), in order, so that
; IRIX, which numbers the CPUs by their slots, has the numbers used here.  IRIX looks for graphics
; at an IO4 in slot 3, 5, 7, 9 or 11 only, and a CPU board in slot 0 doesn't work (its presence
; check uses interrupt levels 0-7, the slaves' commands: the PROM, 0xbfc04358).  The memory: an MC3
; in slot 1, and past 2 GiB one more for each 2 GiB, in 5, 7, 11, 12, 13, 14 and 15 (mc3_slots: up
; to eight, 16 GiB: SGI's owner's guide, docs/ip19.md; a Decision: slots that no CPU board takes,
; so that the number of CPUs and the memory don't move each other's boards).
;
; Three pipes take a second IO4 (IRIX takes two pipes an IO4 at most: "Too Many FCGs"), and
; IRIX looks for them only at an IO4 in 3, 5, 7, 9 or 11; the PROM makes the IO4 in the highest slot
; the master (0xbfc055dc) and IRIX numbers the pipes from the highest slot down (evio_init).
; So the master, with the disks, the console and pipes 0 and 1, goes to slot 11, as in SGI's rack,
; and the second IO4, with pipe 2, takes slot 3 (a Decision).  The MC3s then skip 11 (mc3_slots3):
; seven boards of 2 GiB, and past 14 GiB two of 8 GiB, banks of 1 GiB (256 MB SIMMs, which SGI never
; sold, though its PROM and IRIX know the size: Ty's choice, 2026-12-18; boards_reset).  All fifteen
; slots are full with 24 CPUs, three pipes and 14 GiB.
SLOT_IO4        equ 3                             ; the IO4 (with three pipes: the second one)
SLOT_IO4_MASTER equ 11                            ; with three pipes: the master IO4
MC3_MAX         equ 8                             ; MC3 boards at most (mc3_slots)
MC3_MAX3        equ 7                             ; ... with three pipes, of 2 GiB (mc3_slots3)
%macro CPU_SLOT 2                                 ; register: a CPU's number >> 2 -> its slot, and a
  lea %2, [cpu_slots]                             ; free one (64 bits both)
  movzx %1, byte [%2 + %1]
%endmacro
EV_TYPE_CPU     equ 1                             ; a board's type register (everest.h, mc3.h, io4.h)
EV_TYPE_MC3     equ 2
EV_TYPE_IO4     equ 3

; ILE and CIPL124
ILE_EBUS        equ 0x01
ILE_CMP         equ 0x02
ILE_UART        equ 0x04
ILE_ERTOIP      equ 0x08
ILE_WG          equ 0x10
; ERTOIP (everror.h)
ERT_MYREQ_TO    equ 0x020
ERTOIP_MASK     equ 0x7ff                         ; the IP19's
ERTOIP_MASK25   equ 0x1fffff                      ; the IP25's: bits 0-10 mean the same (its PROM's table)

; The turns (ip19_run), in a CPU's cycles.  A CPU that reads the bus clock waits for time to pass,
; perhaps for another CPU to do something in it: it stops for the others to catch up, first
; YIELD_FIRST cycles into its turn and then at twice the distance each time (a long wait costs a few
; stops a turn, not one a read).  One that interrupts others lets them run IPI_AHEAD past it.
YIELD_FIRST     equ 32
IPI_AHEAD       equ 500

EBUS_PS_PER_TICK equ 21000                        ; the bus clock's cycle, 21 ns

; The UART's character time in bus clock ticks: 9600 baud would be a ms; the system controller's
; messages are short, and nothing measures them, so a tenth (a Decision).
UART_CHAR       equ 4762

; The stores a CPU's write gatherer holds at most, with the CPUs on threads ("The write gatherers"): a
; quantum's, nearly always (a program that draws makes some 300).
WG_MAX          equ R4K_POST_MAX                  ; (512; fcg_store_n takes PIPE_TAKE: 1,024)
WG_FLUSH        equ 0xff << 5                     ; a store's offset: the command's low byte, all ones
                                                  ; in a flush command

; a CPU's CC chip
struc cc_t
  .ip:       resq 2     ; IP0, IP1: the pending levels 63:0 and 127:64
  .cmp_seen: resq 1     ; the bus clock the comparator has been looked at up to
  .sd_pa:    resq 1     ; a store of a doubleword's high word, waiting for the low one: its pa
  .sd_hi:    resd 1     ;   (0: none) and its data
  .spnum:    resd 1     ; EV_SPNUM: slot << 2 | cpu
  .cel:      resd 1
  .igrmask:  resd 1
  .ile:      resd 1
  .cipl:     resd 1     ; the latched causes, ILE's bits 1, 2 and 4
  .ertoip:   resd 1
  .eccsb:    resd 1
  .led:      resd 1
  .cmp:      resd 1     ; the comparator
  .wgdst:    resq 1
  .wgcntrl:  resq 1
  ; the UART, an i8251
  .u_tx_at:  resq 1     ; the bus clock at which the byte written has gone: an event (0: none)
  .u_rx_at:  resq 1     ; ... before which no further byte comes
  .u_cmd:    resb 1     ; its command register
  .u_mode1:  resb 1     ; 1: the next control write is the mode
  .u_rxrdy:  resb 1     ; a byte waits in .u_rx
  .u_rx:     resb 1
  .clock:    resd 1     ; how often the CPU has read the bus clock since nap_look's last look (its turn)
  .rtc_seen: resq 1     ; on threads: the bus clock as the CPU last read it: the next is higher
  ; the run (ip19_run)
  .gen:      resq 1     ; run_gen when its translation cache was last right
  .cfg:      resd 64    ; its configuration registers, as written (0x10-0x3f of the board's)
  ; the IP25's (IP25addrs.h): registers that keep what is written
  .scratch:  resq 1     ; 0x500: IRIX's exception handlers keep k0 in it
  .er:       resq 7     ; 0x918 ERADDR, 0x920 ERTAG, 0x928 and 0x930 ERSYSBUS's low and high words (no
                        ; error of the model's says more than its bit), 0x938-0x948 DEBUG0-2
             alignb 64
endstruc
%if cc_t_size % 64
  %error "cc_t's size must be a multiple of 64"
%endif

BOARD_DESC l2_dma, ip19_none, ip19_none

section .bss
alignb 64
cc_ptr:      array cc_t_size * MAX_CPUS
mc3_ptr:     array 256 * MC3_MAX * 4              ; the MC3s' registers, 256 a board (mc3_of)
bustag_ptr:  array 32768 * MAX_CPUS * 8           ; the CCs' duplicate tags, 0x181c0000
alignb 64
ertoip_mask: resd 1                               ; ERTOIP_MASK or ERTOIP_MASK25
slot_type:   resb 16                              ; EV_TYPE_* a slot, 0: empty
cpu_of:      resb 64                              ; spnum -> CPU number, 0xff: none
sysconfig:   resq 1                               ; EV_SYSCONFIG
abd:         resd 16 * 16                         ; the CPU boards' registers 0x00-0x0f, by slot
mc3_of:      resb 16                              ; a slot's MC3: its number
mc3_n:       resd 1                               ; MC3 boards
mc3_big:     resd 1                               ; 1: their banks are of 1 GiB (boards_reset)
io4_of:      resb 16                              ; a slot's IO4: its number (0: the master)
alignb 8
rtc_r0:      resq 1                               ; the bus clock at rtc_c0 of its source
rtc_c0:      resq 1
rtc_mul:     resq 1                               ; bus clock ticks per cycle, 32.32
rtc_last:    resq 1                               ; the last one read: the next is higher
rtc_host:    resd 1                               ; 1: it runs on the device clock
os_seen:     resd 1                               ; 1: an operating system's clock has run (ip19_os)
rtc_wait:    resd 1                               ; cycles that the read under way waits for it (CLOCK_READS)
reset_due:   resd 1                               ; 1: EV_KZRESET was written
run_at:      resq 1                               ; the cycle the CPUs run up to this round
run_gen:     resq 1                               ; counts the shared context's changes that a CPU not
run_dec:     resq 1                               ; attached must hear of; the context's ndecode and
run_flush:   resq 1                               ; nflush last seen
turn_cpu:    resd 1                               ; whose turn it is (-1: nobody's: a catch-up run)
yielded:     resd 1                               ; 1: it stopped for the others to catch up
yield_gap:   resd 1                               ; cycles from one such stop to the next
yield_by:    resd 1                               ; how far past it they may go
alignb 8
yield_at:    resq 1                               ; its cycle from which the next may come
earom:       resb 2048                            ; every CPU's the same (they are written in step)
earom_have:  resd 1
; the access log
alignb 8
last_pa:     resq 1
last_data:   resq 1
last_pc:     resq 1
last_rep:    resq 1
log_lines:   resq 1
last_kind:   resd 1
last_cpu:    resd 1

section .rdata
cpu_slots:   db 2, 4, 6, 8, 9, 10                 ; the CPU boards' slots: CPUs 0-3's, 4-7's, ...
%if ($ - cpu_slots) * 4 != MAX_CPUS
  %error "a slot for every four CPUs"
%endif
mc3_slots:   db 1, 5, 7, 11, 12, 13, 14, 15       ; the MC3s' slots, in order
%if ($ - mc3_slots) != MC3_MAX
  %error "a slot for every MC3"
%endif
mc3_slots3:  db 1, 5, 7, 12, 13, 14, 15, 0        ; ... with three pipes (11: the master IO4's)
%if ($ - mc3_slots3) != MC3_MAX
  %error "mc3_slots3 as long as mc3_slots"
%endif

section .text

; CC_OF register, node: the CPU's cc_t
%macro CC_OF 2
  mov %1, [%2 + node_t.board]
%endmacro

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The node interface (sys/sys.inc)
; ════════════════════════════════════════════════════════════════════════════════════════════════

; u64 node_now(node_t *rcx)
node_now:
  mov rax, [rcx + node_t.cpu]
  mov rax, [rax + r4k_t.now]
  ret

; void mt_pins(node_t *rcx): on the CPU's own thread (-M, "Threads" below), when another thread has
; posted that a cause has changed (node_post): the pins from the causes as they are now.  Clobbers
; rax, rcx, rdx, r8.  (Looked at first: nearly always there is nothing, and to take the line from the
; system thread, which looks at it as well, cost 0.1 us a turn.  A post just being made is seen the
; next time: a thread that parks looks again behind a fence, ct_thread .park.)
mt_pins:
  cmp dword [rcx + node_t.pins_dirty], 0
  je .none
  xor eax, eax
  xchg eax, [rcx + node_t.pins_dirty]             ; (a fence: the causes are read after it)
  test eax, eax
  jnz node_update_pins                            ; (tail call)
.none:
  ret

; (the board_t ops it has none of)
ip19_none:
  xor eax, eax
  ret

; void node_update_pins(node_t *rcx): the CC's causes onto the R4400's pins (the table above).
; Clobbers rax, rcx, rdx, r8 (keeps r9-r11).  With the CPUs on threads (g_mt) only the CPU's own
; thread works them out and gives them to the core, as it changes some causes without the device lock
; (mt19_bus_write); any other, which holds it, posts that they aren't as .pins has them any more
; (node_post).
node_update_pins:
  push r10
  CC_OF r10, rcx
  xor r8d, r8d
  mov eax, [r10 + cc_t.ile]
  test eax, ILE_EBUS
  jz .noebus
  mov rdx, [r10 + cc_t.ip + 8]                    ; the highest pending level
  test rdx, rdx
  jz .low
  bsr rdx, rdx
  add edx, 64
  jmp .level
.low:
  mov rdx, [r10 + cc_t.ip]
  test rdx, rdx
  jz .noebus
  bsr rdx, rdx
.level:
  cmp edx, [r10 + cc_t.cel]
  jb .noebus
  or r8d, 1
.noebus:
  mov edx, [r10 + cc_t.cipl]
  and edx, eax
  and edx, ILE_CMP | ILE_UART | ILE_WG            ; (ILE bit n is pin n)
  or r8d, edx
  test eax, ILE_ERTOIP
  jz .noert
  cmp dword [r10 + cc_t.ertoip], 0
  je .noert
  or r8d, ILE_ERTOIP
.noert:
  pop r10
  cmp r8d, [rcx + node_t.pins]
  je .same
  cmp dword [g_mt], 0
  je .direct
  mov eax, [gs:0x48]                              ; (the TEB's ClientId.UniqueThread)
  cmp eax, [rcx + node_t.tid]
  jne node_post
.direct:
  mov [rcx + node_t.pins], r8d
  mov rcx, [rcx + node_t.cpu]
  mov edx, r8d
  jmp r4k_set_pins                                ; (tail call; keeps r9-r11)
.same:
  ret

; void node_post(node_t *rcx): with the CPUs on threads, from another than the CPU's own, holding the
; device lock: a cause of the CPU's has changed.  Its thread works the pins out before its next
; quantum (mt_pins).  If that is parked, the system thread finds the post (mt19_find) if it is
; looking, else it wakes it: the post, then mt19_looks, as the system thread clears that, then looks
; at the posts once more (both fenced).  Keeps r9-r11.
node_post:
  mov dword [rcx + node_t.pins_dirty], 1          ; (after the cause: the owner reads that after)
  mov eax, [rcx + node_t.id]                      ; (counted: MC_PINS)
  shl eax, 6
  lea rdx, [mt19_cnt]
  lock inc qword [rdx + rax + MC_PINS]            ; (and the fence)
  cmp dword [mt19_looks], 0
  jne .same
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
.same:
  ret

; void node_init(node_t *rcx, u32 id edx, r4k_t *r8): a CPU and its CC, after ip19_setup
node_init:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  mov [rbx + node_t.cpu], r8
  mov [rbx + node_t.id], edx
  imul edx, edx, cc_t_size
  mov rax, [cc_ptr]
  add rax, rdx
  mov [rbx + node_t.board], rax
  call cc_reset                                   ; (rcx = the node)
  add rsp, 32
  pop rbx
  ret

; cc_reset(node_t *rcx): the CC as a reset leaves it (the ones nothing says: 0, GUESS)
cc_reset:
  push rdi
  mov r8, rcx
  CC_OF r10, rcx
  mov rdi, r10
  xor eax, eax
  mov ecx, cc_t_size / 8
  rep stosq
  mov byte [r10 + cc_t.u_mode1], 1
  mov eax, [r8 + node_t.id]                       ; four CPUs a board
  mov ecx, eax
  shr ecx, 2
  CPU_SLOT rcx, rdx
  shl ecx, 2
  and eax, 3
  or eax, ecx
  mov [r10 + cc_t.spnum], eax
  mov dword [r10 + cc_t.cfg + 0x19*4], 0x1f       ; (how the IO4 PROM tells a CC of revision 1:
                                                  ; docs/ip19.md "The machine here")
  cmp dword [g_family], FAMILY_IP25               ; the IP25's says its revision in 0x20's bits 31:28: 4
  jne .rev19                                      ; is E, which the PROMs and IRIX take without a
  mov dword [r10 + cc_t.cfg + 0x20*4], 4 << 28    ; workaround (IRIX panics below D: docs/ip25.md)
.rev19:
  mov dword [r8 + node_t.pins], -1
  mov dword [r8 + node_t.isrc], 0
  mov rcx, r8
  pop rdi
  jmp node_update_pins

; ip19_setup(): the machine's boards, once, before the CPUs are made (g_ncpus, g_ram_size known)
ip19_setup:
  push rbx
  push rdi
  sub rsp, 40
  mov eax, ERTOIP_MASK
  mov ecx, ERTOIP_MASK25
  cmp dword [g_family], FAMILY_IP25
  cmove eax, ecx
  mov [ertoip_mask], eax
  xor eax, eax
  mov [run_at], rax                               ; (no turn yet)
  lea rdi, [slot_type]
  mov ecx, 16 / 4
  rep stosd
  lea rdi, [cpu_of]
  mov eax, -1
  mov ecx, 64 / 4
  rep stosd
  ; the CPU boards: four CPUs each (the last one perhaps two, or the machine's only one)
  xor ebx, ebx
.cpu:
  mov eax, ebx
  shr eax, 2
  CPU_SLOT rax, rdx
  lea rdx, [slot_type]
  mov byte [rdx + rax], EV_TYPE_CPU
  shl eax, 2
  mov ecx, ebx
  and ecx, 3
  or eax, ecx
  lea rdx, [cpu_of]
  mov [rdx + rax], bl
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  ; the IO4s: one in slot 3, or with three pipes the master in 11 and the second in 3 (above)
  lea rdi, [io4_of]
  mov eax, -1
  mov ecx, 16 / 4
  rep stosd
  lea rdx, [slot_type]
  lea r8, [io4_of]
  mov byte [rdx + SLOT_IO4], EV_TYPE_IO4
  mov byte [r8 + SLOT_IO4], 0
  lea r10, [mc3_slots]
  mov r11d, MC3_MAX
  mov ecx, 1
  cmp dword [g_fcg], 0
  je .io4s
  cmp dword [g_npipes], 3
  jb .io4s
  mov byte [rdx + SLOT_IO4_MASTER], EV_TYPE_IO4
  mov byte [r8 + SLOT_IO4_MASTER], 0
  mov byte [r8 + SLOT_IO4], 1
  lea r10, [mc3_slots3]
  mov r11d, MC3_MAX3
  mov ecx, 2
.io4s:
  mov rbx, r10                                    ; (the MC3s' slots)
  mov edi, r11d                                   ; (and how many boards of 2 GiB they take)
  call io4_setup                                  ; (IO4 boards)
  lea rdx, [slot_type]
  ; the MC3s: one, and past 2 GiB one for each 2 GiB (eight banks of 256 MiB: boards_reset); if
  ; the slots don't take that many, boards of 8 GiB, eight banks of 1 GiB and the rest of 256 MiB
  xor ecx, ecx
  mov rax, [g_ram_size]
  add rax, (2 << 30) - 1
  shr rax, 31
  cmp eax, edi
  jbe .mc3n
  mov ecx, 1
  mov rax, [g_ram_size]
  mov r8, rax
  shr r8, 30                                      ; (banks of 1 GiB
  shr rax, 28
  and eax, 3                                      ;  and of 256 MiB)
  lea eax, [rax + r8 + 7]
  shr eax, 3
.mc3n:
  mov [mc3_big], ecx
  mov ecx, 1
  cmp eax, ecx
  cmovb eax, ecx
  mov [mc3_n], eax
  xor ecx, ecx
.mc3:
  movzx r8d, byte [rbx + rcx]
  mov byte [rdx + r8], EV_TYPE_MC3
  lea r9, [mc3_of]
  mov [r9 + r8], cl
  inc ecx
  cmp ecx, eax
  jb .mc3
  ; EV_SYSCONFIG: bits 15:0 the slots with a board, 31:16 a CPU board, 47:32 a memory board
  xor eax, eax
  xor ecx, ecx
.slot:
  movzx r8d, byte [rdx + rcx]
  test r8d, r8d
  jz .snext
  bts rax, rcx
  lea r9d, [rcx + 16]
  cmp r8d, EV_TYPE_CPU
  je .sclass
  lea r9d, [rcx + 32]
  cmp r8d, EV_TYPE_MC3
  jne .snext
.sclass:
  bts rax, r9
.snext:
  inc ecx
  cmp ecx, 16
  jb .slot
  mov [sysconfig], rax
  ; the bus clock's ticks per cycle of the CPUs
  mov rax, 1000000000000
  xor edx, edx
  mov ecx, EBUS_PS_PER_TICK
  div rcx                                         ; ticks a second (47,619,047)
  shl rax, 32
  xor edx, edx
  mov ecx, [g_cpu_hz]
  div rcx
  mov [rtc_mul], rax
  call boards_reset
  add rsp, 40
  pop rdi
  pop rbx
  ret

; boards_reset(): the A chips' and the MC3's registers as a reset leaves them, and the bus clock
boards_reset:
  push rdi
  lea rdi, [abd]
  xor eax, eax
  mov ecx, 16 * 16
  rep stosd
  mov rdi, [mc3_ptr]
  mov ecx, 256 * MC3_MAX
  rep stosd
  mov rdi, [loops_ptr]                            ; (no idle loop known)
  mov ecx, (loop_t_size * MAX_CPUS) / 4
  rep stosd
  mov rdi, [loop_pcs_ptr]
  mov ecx, LOOP_PCS * 2
  rep stosd
  ; a CPU board: its type, its A chip's revision, and the CPUs it has in the enable register (the
  ; PROM waits 5.6 s for each board before it writes the mask itself otherwise: docs/ip19.md)
  xor ecx, ecx
.cpu:
  mov eax, ecx
  shr eax, 2
  CPU_SLOT rax, rdx
  shl eax, 4
  lea rdx, [abd]
  lea rdx, [rdx + rax*4]
  mov dword [rdx + 4], EV_TYPE_CPU
  mov dword [rdx + 8], 3                          ; (IRIX wants 3 or more: check_chip_revs;
                                                  ; SGI's listings of real machines show 3)
  mov eax, ecx
  and eax, 3
  bts dword [rdx], eax
  inc ecx
  cmp ecx, [g_ncpus]
  jb .cpu
  ; the MC3s: their banks' sizes as the SIMMs say them (mc3.h BANK_SIZE; the codes' sizes:
  ; IRIX's mc3_type_bank_size).  Up to 512 MiB one board with a bank of 64 MiB (16 MB
  ; SIMMs, code 1) for each 64 MiB of the run's memory; past it banks of 256 MiB (64 MB SIMMs:
  ; code 3, a GUESS: 4 is the same size there), eight a board, as many boards as that takes; with
  ; mc3_big banks of 1 GiB first (256 MB SIMMs: code 5, a GUESS: 6 is the same size; ip19_setup),
  ; then the rest in banks of 256 MiB.  A board's n-th bank is bank n / 2 of leaf n % 2 (the leaves
  ; in turn); 7: no SIMMs.
  mov r8, [g_ram_size]
  xor edi, edi                                    ; edi = banks of 256 MiB after those
  mov r10d, 1                                     ; r10d = the banks' code
  mov ecx, 26                                     ; ... and their size, log2
  cmp r8, 512 << 20
  jbe .banks
  mov r10d, 3
  mov ecx, 28
  cmp dword [mc3_big], 0
  je .banks
  mov r10d, 5
  mov ecx, 30
  mov rdi, r8
  shr rdi, 28
  and edi, 3
.banks:
  shr r8, cl                                      ; r8 = the banks still to give out
  xor r11d, r11d                                  ; r11d = the board
.mc3:
  cmp r11d, [mc3_n]
  jae .mc3_done
  mov edx, r11d
  shl edx, 10                                     ; (256 registers a board)
  mov rax, [mc3_ptr]
  add rdx, rax
  mov dword [rdx + 1*4], EV_TYPE_MC3
  mov dword [rdx + 2*4], 1
  xor ecx, ecx
.bank:
  mov eax, ecx                                    ; its SIZE register: leaf * 0x40 + bank * 4 +
  and eax, 1                                      ; 0x10
  shl eax, 6
  mov r9d, ecx
  shr r9d, 1
  lea eax, [rax + r9*4 + 0x10]
  mov r9d, 7
  test r8, r8
  jz .small
  mov r9d, r10d
  dec r8
  jmp .size
.small:
  test edi, edi
  jz .size
  mov r9d, 3
  dec edi
.size:
  mov [rdx + rax*4], r9d
  inc ecx
  cmp ecx, 8
  jb .bank
  inc r11d
  jmp .mc3
.mc3_done:
  ; the bus clock: from 0, on the CPUs' cycles
  mov dword [rtc_host], 0
  mov dword [os_seen], 0
  mov qword [rtc_r0], 0
  mov qword [rtc_last], 0
  xor eax, eax
  mov rcx, [g_node]
  test rcx, rcx
  jz .c0
  mov rcx, [rcx + node_t.cpu]
  mov rax, [rcx + r4k_t.now]
.c0:
  mov [rtc_c0], rax
  pop rdi
  ret

; ── the bus clock ───────────────────────────────────────────────────────────────────────────────

; A CPU that waits by the bus clock while that follows the CPUs' cycles.  The clock is one for all: no
; CPU reads less than another has read, though the CPU whose turn comes later is behind in its
; cycles, and two reads are never the same; so a read gives one more than the last one did while
; its CPU's own cycles say less.  IRIX starts its CPUs all at once and has each look at the clock
; for a second, over and over, to measure its speed against it: until 2026-12-18 the clock went on
; by a tick a read, 2.2 times as fast as the cycles, and IRIX took CPUs 1-23 of 250 MHz for 112 MHz
; ones: 220 ticks of its 100 Hz timer a second each.  So a read from the CLOCK_READS-th of a turn on
; that finds the clock at the end of the round already waits there: it takes the rest of the turn,
; as latency.  (Fewer reads than that are a busy CPU's, which its system calls' times make: they
; aren't held up, and 24 CPUs' are a quarter of a round's ticks at most.)
CLOCK_READS     equ 16

; u64 ip19_rtc(node_t *rcx): the bus clock as this CPU sees it.  .scale: the bus clock at cycle (or
; device clock) rax.  Clobbers rdx.
;   (Both Onyxes' boot PROMs wait by reading it, over and over: what that way must not have stands
; at r4k.asm's k_ld_dev.)
ip19_rtc:
  cmp dword [rtc_host], 0
  jne .host
  mov rax, [rcx + node_t.cpu]
  mov rax, [rax + r4k_t.now]
  jmp .scale
.host:
  mov rax, [g_dev_now]
.scale:
  sub rax, [rtc_c0]
  mul qword [rtc_mul]
  shrd rax, rdx, 32
  add rax, [rtc_r0]
  ret

; u32 ip19_os(): 1 once an operating system's clock has run since the reset: CPU 0 has had the timer's
; interrupt unmasked with interrupts on, on its own vectors (Status IM7 and IE set, BEV clear).
; The PROMs never have it so (the IP19's runs with Status 0x24410080, the IO4's with 0x04000080).
; Any thread, on either clock.  Clobbers rcx.
ip19_os:
  mov eax, [os_seen]
  test eax, eax
  jnz .ret
  mov rcx, [g_node]
  mov rcx, [rcx + node_t.cpu]
  mov ecx, [rcx + r4k_t.cp0 + 8*R4K_C0_STATUS]
  and ecx, R4K_SR_BEV | 0x8001
  cmp ecx, 0x8001
  sete al                                         ; (eax was 0)
  mov [os_seen], eax
.ret:
  ret

; clock_look(): the bus clock and the CPUs' Count go over to the device clock once the operating
; system's clock runs (ip19_os).  Every round until then.
clock_look:
  cmp dword [rtc_host], 0
  jne .ret
  cmp dword [g_dev_host], 0
  je .ret
  call ip19_os
  test eax, eax
  jz .ret
  push rbx
  sub rsp, 32
  mov rcx, [g_node]
  call ip19_rtc
  mov [rtc_r0], rax
  mov rax, [g_dev_now]
  mov [rtc_c0], rax
  mov dword [rtc_host], 1
  mov rax, [g_node]                               ; (dev_wait may nap from here on: it asks the
  mov dword [rax + node_t.pit + pit_t.host], 1    ; node whether the guest's clock is the host's)
  xor ebx, ebx
.cpu:
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  mov rcx, [rax + node_t.cpu]
  lea rdx, [g_dev_now]
  call r4k_count_src
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  LOG "b2r: the guest's clock runs: the Ebus's clock and Count on the host's time", NL
  add rsp, 32
  pop rbx
.ret:
  ret

; u64 ip19_dev_at(u64 bus clock rcx): the device clock (g_dev_now) at which the bus clock gets there:
; now when it has.  Clobbers the volatile registers.
ip19_dev_at:
  push rcx
  mov rcx, [g_node]
  call ip19_rtc
  pop rcx
  sub rcx, rax
  jbe .now
  mov rax, rcx
  shl rax, 32
  xor edx, edx
  div qword [rtc_mul]                             ; (ticks << 32) / (ticks per cycle << 32)
  add rax, [g_dev_now]
  ret
.now:
  mov rax, [g_dev_now]
  ret

; An interrupt that must not overtake the CPU that sets it off (sys/io4.asm scc_empty):
;
; u32 ip19_to_me(node_t *rcx, u32 vector edx): 1 if that vector (level << 8 | destination) goes to this
; CPU and to no other.  Clobbers rcx, rdx.
ip19_to_me:
  CC_OF rcx, rcx
  and edx, 127
  xor eax, eax
  cmp edx, [rcx + cc_t.spnum]
  sete al
  ret

; u32 ip19_gone_on(node_t *rcx, u64 cycle rdx): 1 once this CPU is through with what it did at that
; cycle of its own: GONE_ON cycles past it, or parked in its idle loop.  (What another thread sees of
; a CPU's cycles is late by a quantum at most, never early.)  Clobbers rcx, rdx.
GONE_ON         equ 4000                          ; (6.2's driver takes some 800 instructions from the
                                                  ; enable to its first character)
ip19_gone_on:
  mov rax, [rcx + node_t.cpu]
  mov rax, [rax + r4k_t.now]
  sub rax, rdx
  cmp rax, GONE_ON
  setae al
  movzx eax, al
  jae .ret
  cmp dword [g_mt], 0
  je .ret
  mov ecx, [rcx + node_t.id]
  lea rdx, [park]
  cmp dword [rdx + rcx*4], PARK_IDLE
  sete al
.ret:
  ret

; u64 ip19_due(): the device clock of the next thing any CPU's clocks raise: a comparator's match,
; a Count = Compare, the IO4's (for dev_wait's naps, on host time); all ones: nothing
ip19_due:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  call io4_due
  mov rdi, rax
  xor ebx, ebx
.cpu:
  lea rax, [g_node]
  mov rsi, [rax + rbx*8]
  ; the comparator: ticks to its match, in device clock units
  CC_OF r10, rsi
  mov eax, [r10 + cc_t.cmp]
  sub eax, dword [r10 + cc_t.cmp_seen]            ; (mod 2^32, from where it was looked at; the
  mov ecx, -1                                     ; same: the next match is 2^32 away)
  cmovz eax, ecx
  shl rax, 32
  xor edx, edx
  div qword [rtc_mul]                             ; (ticks << 32) / (ticks per cycle << 32)
  add rax, [g_dev_now]
  cmp rax, rdi
  cmovb rdi, rax
  ; Count to Compare
  mov rcx, [rsi + node_t.cpu]
  mov rax, [g_dev_now]
  sub rax, [rcx + r4k_t.count_base]
  mov edx, [rcx + r4k_t.cp0 + 8*R4K_C0_COMPARE]
  sub edx, eax
  lea eax, [rdx - 1]                              ; (likewise)
  inc rax
  add rax, [g_dev_now]
  cmp rax, rdi
  cmovb rdi, rax
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  mov rax, rdi
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; void node_tick(node_t *rcx): the CC's clocks up to now (the comparator, the UART), then the pins.
; CPU 0's look also moves the bus clock to the device clock when its time has come (clock_look).
; (A register's high word that waits for its low one, cc_t.sd_*: with the CPUs on threads it is the
; CPU's own thread's, WG_OUT.  Until 2026-12-18 this, on the system thread, took it between a sd's
; two halves now and then: the register was written twice, with the high word and with the low one.)
node_tick:
  push rbx
  push rsi
  push rdi
  mov rbx, rcx
  CC_OF r10, rcx
  mov rsi, r10
  cmp qword [rsi + cc_t.sd_pa], 0
  je .nosd
  cmp dword [g_mt], 0
  jne .nosd
  sub rsp, 32
  mov rcx, rbx
  call sd_flush
  add rsp, 32
.nosd:
  cmp dword [rbx + node_t.id], 0
  jne .clock
  sub rsp, 32
  call clock_look
  add rsp, 32
.clock:
  mov rcx, rbx
  call ip19_rtc
  mov rdi, rax
  mov r10, rsi
  call cmp_look
  mov rcx, rbx
  mov rdx, rdi
  sub rsp, 32
  call uart_step
  mov rcx, rbx
  call node_update_pins
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; cmp_look(cc_t *r10, u64 clock rax): the comparator: its interrupt is pending once the clock's low
; word has been equal to it since the last look.  Returns ZF clear if it has just come up.
; Clobbers rcx, rdx.
cmp_look:
  mov rcx, rax
  sub rcx, [r10 + cc_t.cmp_seen]                  ; ticks since
  jbe .no
  mov edx, [r10 + cc_t.cmp]
  sub edx, dword [r10 + cc_t.cmp_seen]            ; ticks from then to a match (0: 2^32)
  mov [r10 + cc_t.cmp_seen], rax
  jz .no
  cmp rdx, rcx
  ja .no
  or dword [r10 + cc_t.cipl], ILE_CMP             ; (ZF clear)
  ret
.no:
  cmp eax, eax
  ret

; ── the Ebus's interrupts ───────────────────────────────────────────────────────────────────────

; void ip19_int(u32 vector ecx): an interrupt transaction: level << 8 | destination.  (The IO4's
; devices and EV_SENDINT.)  Clobbers the volatile registers.  With the CPUs on threads a CPU clears
; its levels and moves its CEL without the device lock (mt19_bus_write), so the level is set at once,
; and posted if its CEL lets it through: the CPU sets CEL, then reads the levels; this the other way
; round (both fenced), so one of the two sees the other's.
ip19_int:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov esi, ecx
  shr esi, 8
  and esi, 127                                    ; the level
  mov edi, ecx
  and edi, 127
  xor ebx, ebx
.cpu:
  imul r10d, ebx, cc_t_size
  mov rax, [cc_ptr]
  add r10, rax
  cmp edi, 127
  je .hit                                         ; everyone
  test edi, 0x40
  jnz .group
  cmp edi, [r10 + cc_t.spnum]
  jne .next
  jmp .hit
.group:
  mov eax, edi
  and eax, 15
  bt [r10 + cc_t.igrmask], eax
  jnc .next
.hit:
  mov eax, esi
  shr eax, 6
  mov ecx, esi
  mov edx, 1
  shl rdx, cl                                     ; (mod 64)
  lock or [r10 + cc_t.ip + rax*8], rdx
  lea rax, [g_node]
  mov rcx, [rax + rbx*8]
  test rcx, rcx
  jz .next
  cmp dword [g_mt], 0
  je .pins
  mov eax, [gs:0x48]                              ; (itself)
  cmp eax, [rcx + node_t.tid]
  je .pins
  cmp esi, [r10 + cc_t.cel]
  jb .next
  call node_post
  jmp .next
.pins:
  call node_update_pins
.next:
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; void ip19_error(node_t *rcx, u32 bits edx): an error this CPU's CC latches in ERTOIP; one that
; no board answered is in its A chip's error register too.  Clobbers rax, rcx, rdx, r8, r10, r11.
ip19_error:
  CC_OF r10, rcx
  or [r10 + cc_t.ertoip], edx
  test edx, ERT_ADDR_ERR
  jz node_update_pins
  mov eax, [r10 + cc_t.spnum]
  mov edx, eax
  shr eax, 2
  shl eax, 4
  and edx, 3
  add edx, 12                                     ; ADDR_HERE not asserted for CPU n (everror.h)
  lea r11, [abd]
  lea r11, [r11 + rax*4]
  bts dword [r11 + 6*4], edx
  jmp node_update_pins

; void node_bus_error(node_t *rcx, u32 type edx, u32 pa r8d): (the shared modules': none of them
; is on this machine)
node_bus_error:
  mov edx, ERT_ADDR_ERR
  jmp ip19_error

; void l2_dma(u32 pa ecx, u32 into_memory edx), void l2_written(u32 pa ecx, u32 bytes edx): as
; sys/ip17.asm's (the RealityEngine's DMA): nothing to snoop; the decoded words of what was written go
; stale.  Clobber the volatile registers.
extern g_r4k_ctx
l2_dma:
  ret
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

; ── the devices' DMA ───────────────────────────────────────────────────────────────────────────
;
; Memory is host-native words: the guest's byte a is the host's a ^ 3 (the RAM's base is aligned).

section .rdata
align 16
dma_swap:    db 3,2,1,0, 7,6,5,4, 11,10,9,8, 15,14,13,12
section .text

; void ip19_dma_in(u64 pa rcx, void *from rdx, u32 bytes r8d, u32 the IO4's adapter r9d): a device's
; bytes into memory, and the CPUs' decoded instructions there marked stale; the IO4's error instead
; when some of it is outside memory.
ip19_dma_in:
  mov rax, [g_ram_size]
  mov r8d, r8d
  lea r10, [rcx + r8]
  cmp rcx, rax
  jae .nomem
  cmp r10, rax
  ja .nomem
  push rcx
  push r8
  add rcx, [g_ram]
  movaps xmm1, [dma_swap]
.head:
  test r8d, r8d
  jz .copied
  test ecx, 3
  jz .words
  call .byte
  jmp .head
.words:
  cmp r8d, 16
  jb .word
  movups xmm0, [rdx]
  pshufb xmm0, xmm1
  movups [rcx], xmm0
  add rcx, 16
  add rdx, 16
  sub r8d, 16
  jmp .words
.word:
  cmp r8d, 4
  jb .tail
  mov eax, [rdx]
  bswap eax
  mov [rcx], eax
  add rcx, 4
  add rdx, 4
  sub r8d, 4
  jmp .word
.tail:
  test r8d, r8d
  jz .copied
  call .byte
  jmp .tail
.copied:
  pop r8
  pop rdx
  mov rcx, [g_r4k_ctx]
  jmp r4k_written                                 ; (ctx, pa, bytes)
.byte:
  mov al, [rdx]
  mov r9, rcx
  xor r9, 3
  mov [r9], al
  inc rcx
  inc rdx
  dec r8d
  ret
.nomem:
  mov edx, 1
  jmp io4_dma_error

; u32 ip19_dma_out(u64 pa rcx, void *to rdx, u32 bytes r8d, u32 the IO4's adapter r9d): memory's bytes
; to a device: 1, or 0 when some of it is outside memory, with the IO4's error
ip19_dma_out:
  mov rax, [g_ram_size]
  mov r8d, r8d
  lea r10, [rcx + r8]
  cmp rcx, rax
  jae .no
  cmp r10, rax
  ja .no
  add rcx, [g_ram]
  movaps xmm1, [dma_swap]
.head:
  test r8d, r8d
  jz .yes
  test ecx, 3
  jz .words
  call .byte
  jmp .head
.words:
  cmp r8d, 16
  jb .word
  movups xmm0, [rcx]
  pshufb xmm0, xmm1
  movups [rdx], xmm0
  add rcx, 16
  add rdx, 16
  sub r8d, 16
  jmp .words
.word:
  cmp r8d, 4
  jb .tail
  mov eax, [rcx]
  bswap eax
  mov [rdx], eax
  add rcx, 4
  add rdx, 4
  sub r8d, 4
  jmp .word
.tail:
  test r8d, r8d
  jz .yes
  call .byte
  jmp .tail
.yes:
  mov eax, 1
  ret
.no:
  sub rsp, 40
  xor edx, edx
  call io4_dma_error
  add rsp, 40
  xor eax, eax
  ret
.byte:
  mov r9, rcx
  xor r9, 3
  mov al, [r9]
  mov [rdx], al
  inc rcx
  inc rdx
  dec r8d
  ret

; ── the UART to the system controller (an i8251 in the CC) ──────────────────────────────────────
;
; Its interrupt is an event, latched in cc_t.cipl: a byte came, or the one written has gone.
; IRIX's handler (syscintr) takes one byte, writes one, then acknowledges: the written
; byte's event comes a character's time later, after the acknowledge.

; uart_step(node_t *rcx, u64 now rdx): a byte out, a byte in, when their time has come
uart_step:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rbx, rcx
  mov rdi, rdx
  CC_OF r10, rcx
  mov rsi, r10
  mov rax, [rsi + cc_t.u_tx_at]
  test rax, rax
  jz .notx
  cmp rdi, rax
  jb .notx
  mov qword [rsi + cc_t.u_tx_at], 0
  or dword [rsi + cc_t.cipl], ILE_UART
.notx:
  cmp byte [rsi + cc_t.u_rxrdy], 0
  jne .out
  test byte [rsi + cc_t.u_cmd], 4                 ; the receiver on
  jz .out
  cmp rdi, [rsi + cc_t.u_rx_at]
  jb .out
  mov ecx, [rbx + node_t.id]
  mov rdx, rdi
  call sc_next
  test eax, eax
  js .out
  mov [rsi + cc_t.u_rx], al
  mov byte [rsi + cc_t.u_rxrdy], 1
  lea rax, [rdi + UART_CHAR]
  mov [rsi + cc_t.u_rx_at], rax
  or dword [rsi + cc_t.cipl], ILE_UART
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The boot-mode PROM
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; ip19_earom(u8 *image rcx, u32 bytes edx): roms/ip19e2prom.070-1121-002.bin is the chip as a
; programmer read it, its data and address lines wired to the CC in another order.  Worked out
; from the image itself (docs/ip19.md "The EAROM"): the values it must hold - the R4400's boot-mode
; stream, the bus's and the CPU's rates, the cache size - appear, all of them, with
;     image data bits     0 1 2 3 4 5 6 7  =  logical bits  0 2 1 3 7 4 5 6
;     logical address bits 0 1 2 3 4 5     =  image offset bits 0x04 0x20 0x01 0x08 0x02 0x40
; and so that byte n reads at 0x19000000 + 8n (IP19.h).  The rest of the chip is 0.  Then the CPU's
; rate and its cache size, for a run with another --cpu-mhz (the rates are little-endian Hz).
; Without an image the same values are written.  Returns rax = the logical bytes (2048).
ip19_earom:
  push rbx
  push rsi
  push rdi
  mov rsi, rcx
  mov ebx, edx
  lea rdi, [earom]
  test rsi, rsi
  jz .default
  cmp ebx, 128
  jb .default
  xor ecx, ecx
.byte:
  xor edx, edx                                    ; the image's offset of logical byte ecx
%macro ABIT 2
  bt ecx, %1
  jnc %%n
  or edx, %2
%%n:
%endmacro
  ABIT 0, 0x04
  ABIT 1, 0x20
  ABIT 2, 0x01
  ABIT 3, 0x08
  ABIT 4, 0x02
  ABIT 5, 0x40
  movzx eax, byte [rsi + rdx]
  xor r8d, r8d
%macro DBIT 2
  bt eax, %1
  jnc %%n
  or r8d, 1 << %2
%%n:
%endmacro
  DBIT 0, 0
  DBIT 1, 2
  DBIT 2, 1
  DBIT 3, 3
  DBIT 4, 7
  DBIT 5, 4
  DBIT 6, 5
  DBIT 7, 6
  mov [rdi + rcx], r8b
  inc ecx
  cmp ecx, 64
  jb .byte
  jmp .rate
.default:
  lea rsi, [earom_default]
  mov ecx, 64
  push rdi
  rep movsb
  pop rdi
.rate:
  mov eax, [g_cpu_hz]
  mov [rdi + 0x28], eax
  mov dword [earom_have], 1
  mov rax, rdi
  pop rdi
  pop rsi
  pop rbx
  ret

; void ip19_prom_fix(u32 *prom rcx): the IP19 PROM's four helpers for the IO4's large window
; (0xbfc01d2c-0xbfc01db4: every read of the IO4's flash, its map RAM's test) make their 64-bit
; address with the 32-bit ADD, 0x00852020 twice in each.  The R4000's manual leaves an ADD of
; operands that aren't sign-extended 32-bit values undefined; the PROM worked on the boards SGI
; sold, so the R4400 must give the whole 64-bit sum (INFERRED: no document says so).  The core
; gives the low 32 bits sign-extended (r4k.inc section 9).  So in the image in memory, the file
; stays SGI's, the eight become DADD, 0x0085202c, where they are the words known: what SGI itself
; has in the same helpers of its later programs (the IO4 PROM 4.21).
ip19_prom_fix:
  lea r8, [prom_adds]
  mov edx, 8
.one:
  mov eax, [r8]
  cmp eax, [g_prom_mask]
  ja .next
  cmp dword [rcx + rax], 0x00852020
  jne .next
  mov dword [rcx + rax], 0x0085202c
.next:
  add r8, 4
  dec edx
  jnz .one
  ret

; u32 ip19_scache_log(): log2 of the secondary cache's bytes, from the EAROM's cache size byte
ip19_scache_log:
  movzx eax, byte [earom + 0x25]
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The bus callbacks
; ════════════════════════════════════════════════════════════════════════════════════════════════

; int node_bus_read(node_t *rcx, u64 pa rdx, u32 nwords r8d, u32 *dst r9).  Every register here is
; a doubleword: read once, then the word or words asked for.
node_bus_read_t:
node_bus_read:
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
  CC_OF r13, rcx
  cmp qword [r13 + cc_t.sd_pa], 0                 ; (a lone sw to a register's high word)
  je .nosd
  call sd_flush
.nosd:
  mov rax, rsi
  shr rax, 28
  cmp eax, 1                                      ; 0x1000_0000-0x1fff_ffff
  jne .not1
  mov eax, esi
  cmp eax, 0x1c000000
  jae .prom
  cmp eax, 0x18000000
  jae .local
.io:
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  call io4_read                                   ; rax = the doubleword, edx = 0, or BERR and
  test edx, edx                                   ; eax = ERTOIP's bit for it
  js .berr
  jmp .value
.not1:
  mov rax, rsi                                    ; 0x4_0000_0000-0x5_ffff_ffff
  shr rax, 33
  cmp eax, 2
  je .io
.absent:
  mov r8d, LOGK_READ
  call log_absent_rd
  mov eax, ERT_ADDR_ERR
.berr:
  mov rcx, rbx
  mov edx, eax
  call ip19_error
  mov eax, BERR
  jmp .out
.prom:
  and eax, [g_prom_mask]
  mov rdx, [g_prom]
  mov ecx, [rdx + rax]
  mov [r12], ecx
  cmp edi, 1
  jbe .prom1
  mov ecx, [rdx + rax + 4]
  mov [r12 + 4], ecx
.prom1:
  mov eax, PROM_LAT
  jmp .out
.local:
  call local_read                                 ; (rbx node, r13 cc, rsi pa) → rax, edx
  test edx, edx
  js .berr
.value:
  cmp edi, 1
  ja .both
  test esi, 4
  jnz .low
  shr rax, 32
.low:
  mov [r12], eax
  jmp .waited
.both:
  mov [r12 + 4], eax
  shr rax, 32
  mov [r12], eax
.waited:
  mov eax, BOARD_IO_EXTRA
  add eax, [rtc_wait]
  mov dword [rtc_wait], 0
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
  lea rax, [rdx - 0x18300000]                     ; the write gatherer (docs/ip19.md "The graphics
  cmp rax, 0x10000                                ; adapter"): straight into the pipe's FIFO
  jb .gather
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12d, r9d
  CC_OF r13, rcx
  ; the graphics adapters' windows and the Audio/Serial Option's GIO bus take words (io4_write_word says
  ; which they are: eax = 1 if it took it); they are in the IO4's small windows, 0x1000_0000-0x17ff_ffff,
  ; and its large ones
  mov rax, rsi
  shr rax, 27
  cmp eax, 2
  je .io4
  shr eax, 6
  cmp eax, 2
  jne .regs
.io4:
  mov rax, [r13 + cc_t.sd_pa]
  test rax, rax
  jz .io4_now
  add rax, 4                                      ; (a sd's second word: the first would be taken if
  cmp rax, rsi                                    ; it were a graphics adapter's)
  je .regs
  call sd_flush
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
.io4_now:
  mov r9d, r12d
  call io4_write_word                             ; (rcx node, rdx pa, r8d data, r9d the lanes)
  test eax, eax
  jnz .out
.regs:
  test esi, 4
  jnz .lowword
  ; a high word: kept until the next access says whether the low one follows (sd)
  cmp qword [r13 + cc_t.sd_pa], 0
  je .keep
  mov rcx, rbx
  call sd_flush
.keep:
  cmp r12d, 15
  jne .part
  mov [r13 + cc_t.sd_pa], rsi
  mov [r13 + cc_t.sd_hi], edi
  jmp .out
.part:                                            ; a byte or a halfword of it
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  mov r9d, r12d
  call write_reg
  jmp .out
.lowword:
  mov rax, [r13 + cc_t.sd_pa]
  mov r8d, edi
  test rax, rax
  jz .low
  add rax, 4
  cmp rax, rsi
  jne .other
  mov eax, [r13 + cc_t.sd_hi]                     ; a sd: the value whole
  shl rax, 32
  or r8, rax
  mov qword [r13 + cc_t.sd_pa], 0
  jmp .low
.other:
  mov rcx, rbx
  call sd_flush
  mov r8d, edi
.low:
  mov rcx, rbx
  mov rdx, rsi
  mov r9d, r12d
  call write_reg
.out:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  xor eax, eax
  ret
.gather:
  sub rsp, 40
  mov edx, r8d
  mov r10, rcx
  mov ecx, eax
  CC_OF r10, r10
  mov r8, [r10 + cc_t.wgdst]
  call fcg_store                                  ; (offset, word, WGDST)
  add rsp, 40
  xor eax, eax
  ret

; sd_flush(node_t *rcx): the high word kept wasn't a sd's: a sw to the register's own address,
; which writes its value all the same (the IP19 PROM's interrupt test writes EV_CEL and EV_ILE so,
; 0xbfc041c4; INFERRED: the CC ignores the size).  Keeps rbx, rsi, rdi, r12-r15.
sd_flush:
  CC_OF r10, rcx
  mov rdx, [r10 + cc_t.sd_pa]
  mov r8d, [r10 + cc_t.sd_hi]
  mov qword [r10 + cc_t.sd_pa], 0
  mov r9d, 15
  ; (falls into write_reg)

; write_reg(node_t *rcx, u64 pa rdx, u64 value r8, u32 be r9d): a register's write, pa either word of
; its doubleword (be: the lanes written of that word)
write_reg:
  mov rax, rdx
  shr rax, 28
  cmp eax, 1
  jne .far
  cmp edx, 0x1c000000
  jae .ret                                        ; (the PROM)
  cmp edx, 0x18000000
  jae local_write
.io4:
  push rcx
  sub rsp, 32
  call io4_write                                  ; eax = 0, or ERTOIP's bit: an error, but no
  add rsp, 32                                     ; exception (a write is posted)
  pop rcx
  test eax, eax
  jz .ret
  mov edx, eax
  jmp ip19_error
.far:
  mov rax, rdx
  shr rax, 33
  cmp eax, 2
  je .io4
  push rcx
  sub rsp, 32
  call log_absent_wr
  add rsp, 32
  pop rcx
  mov edx, ERT_ADDR_ERR
  jmp ip19_error
.ret:
  ret

; ── the CPU-local registers, 0x18000000-0x1bffffff ──────────────────────────────────────────────

; local_read (rbx node, r13 cc, rsi pa) → rax = the doubleword, edx = 0 (BERR: a bus error).
; Keeps rbx, rsi, rdi, r12, r13.
local_read:
  mov eax, esi
  and eax, ~7
  cmp eax, 0x18020000
  je .rtc
  cmp eax, 0x19000000
  jae .earom
  cmp eax, 0x18300000                             ; the write gatherer's state: empty, idle
  jae .gatherer
  cmp eax, 0x18008000
  jae .board
  sub eax, 0x18000000
  cmp eax, 0x0a00
  ja .unknown
  ; the CC's own
  cmp eax, 0x008
  je .spnum
  cmp eax, 0x200
  je .sysconfig
  cmp eax, 0x400
  je .ucmd
  cmp eax, 0x408
  je .udata
  cmp eax, 0x800
  je .ip0
  cmp eax, 0x808
  je .ip1
  cmp eax, 0x820
  je .hpil
  cmp eax, 0x828
  je .cel
  cmp eax, 0x838
  je .igrmask
  cmp eax, 0x840
  je .ile
  cmp eax, 0x900
  je .ertoip
  cmp eax, 0x910
  je .eccsb
  cmp eax, 0xa00
  je .cmp
  cmp eax, 0x300
  je .wgdst
  cmp eax, 0x308
  je .wgcntrl
  call reg25                                      ; (the IP25's: rdx = where it is kept)
  jnz .unknown
  mov rax, [rdx]
  jmp .ok64
.gatherer:
  cmp eax, 0x18310000
  jae .unknown
  xor eax, eax
  jmp .ok
.rtc:
  inc dword [r13 + cc_t.clock]
  cmp dword [rtc_host], 0                         ; On the host's time: up to now first.  The device
  je .rtc_now                                     ; clock otherwise moves at the device steps, and
.rtc_up:                                          ; with the CPUs on threads only with the system
  sub rsp, 40                                     ; thread's passes, 0.25-0.5 ms apart: until
  call dev_update                                 ; 2026-12-18 IRIX's delays of a few us (us_delay
  add rsp, 40                                     ; waits by this clock) lasted up to one
.rtc_now:
  mov rcx, rbx                                    ; Two reads are never the same (the PROM's test of
  call ip19_rtc                                   ; it, 0xbfc0348c, has three instructions between)
  cmp dword [g_mt], 0
  jne .rtc_mt
  mov rcx, [rtc_last]
  cmp rax, rcx
  ja .rtc_new
  lea rax, [rcx + 1]
  cmp dword [rtc_host], 0                         ; (on cycles: CLOCK_READS)
  jne .rtc_new
  cmp dword [r13 + cc_t.clock], CLOCK_READS
  jb .rtc_new
  mov r10, rax
  mov rax, [run_at]
  call ip19_rtc.scale
  cmp r10, rax
  mov rax, r10
  jb .rtc_new
  mov rcx, [run_at]
  mov rdx, [rbx + node_t.cpu]
  sub rcx, [rdx + r4k_t.now]
  jle .rtc_new
  mov [rtc_wait], ecx
.rtc_new:
  mov [rtc_last], rax
  jmp .rtc_look
.rtc_mt:                                          ; (on threads by waiting for it to go on: "The CC's
  cmp rax, [r13 + cc_t.rtc_seen]                  ; own registers" below)
  jbe .rtc_up
  mov [r13 + cc_t.rtc_seen], rax
.rtc_look:
  mov r10, r13                                    ; a time past the comparator's comes with its
  call cmp_look                                   ; interrupt, not a turn later: the field ide's ip7
  jz .rtc_seen                                    ; waits for the time and then expects to have had
  push rax                                        ; the interrupt
  sub rsp, 32
  mov rcx, rbx
  call node_update_pins
  add rsp, 32
  pop rax
.rtc_seen:
  cmp dword [g_ncpus], 1
  je .rtc_one
  mov rcx, [rbx + node_t.cpu]
  mov rcx, [rcx + r4k_t.now]
  cmp rcx, [yield_at]
  jb .rtc_one
  push rax
  sub rsp, 32
  xor ecx, ecx
  call yield
  add rsp, 32
  pop rax
.rtc_one:
  xor edx, edx
  ret
.spnum:
  mov eax, [r13 + cc_t.spnum]
  jmp .ok
.sysconfig:
  mov rax, [sysconfig]
  jmp .ok64
.ip0:
  mov rax, [r13 + cc_t.ip]
  jmp .ok64
.ip1:
  mov rax, [r13 + cc_t.ip + 8]
  jmp .ok64
.hpil:
  mov rax, [r13 + cc_t.ip + 8]
  test rax, rax
  jz .hpil0
  bsr rax, rax
  add eax, 64
  jmp .ok
.hpil0:
  mov rax, [r13 + cc_t.ip]
  test rax, rax
  jz .ok
  bsr rax, rax
  jmp .ok
.cel:
  mov eax, [r13 + cc_t.cel]
  jmp .ok
.igrmask:
  mov eax, [r13 + cc_t.igrmask]
  jmp .ok
.ile:
  mov eax, [r13 + cc_t.ile]
  jmp .ok
.ertoip:
  mov eax, [r13 + cc_t.ertoip]
  jmp .ok
.eccsb:
  mov eax, [r13 + cc_t.eccsb]
  jmp .ok
.cmp:
  mov eax, [r13 + cc_t.cmp]
  jmp .ok
.wgdst:
  mov rax, [r13 + cc_t.wgdst]
  jmp .ok64
.wgcntrl:
  mov rax, [r13 + cc_t.wgcntrl]
  jmp .ok64
.ucmd:                                            ; the UART's status: the transmitter always
  sub rsp, 40                                     ; ready and empty, DSR on
  mov rcx, rbx
  call ip19_rtc
  mov rdx, rax
  mov rcx, rbx
  call uart_step
  add rsp, 40
  movzx eax, byte [r13 + cc_t.u_rxrdy]
  shl eax, 1
  or eax, 0x85
  jmp .ok
.udata:
  movzx eax, byte [r13 + cc_t.u_rx]
  mov byte [r13 + cc_t.u_rxrdy], 0
  jmp .ok
.earom:
  mov ecx, eax
  sub ecx, 0x19000000
  cmp ecx, 0x4000
  jae .high
  cmp dword [g_family], FAMILY_IP25               ; (it has none: its PROM holds the boot-mode bits)
  je .unknown
  shr ecx, 3
  lea rdx, [earom]
  movzx eax, byte [rdx + rcx]
  jmp .ok
.high:
  cmp eax, 0x19004000
  je .led
  jmp .unknown
.led:
  mov eax, [r13 + cc_t.led]
  jmp .ok
.board:
  cmp eax, 0x18010000
  jb .config
  mov ecx, eax
  sub ecx, 0x181c0000
  cmp ecx, 0x40000
  jae .unknown
  shr ecx, 3                                      ; the bus tags
  mov edx, [rbx + node_t.id]
  shl edx, 15
  add ecx, edx
  mov rdx, [bustag_ptr]
  mov rax, [rdx + rcx*8]
  jmp .ok64
.config:
  sub eax, 0x18008000
  mov ecx, eax
  shr ecx, 11                                     ; the slot
  shr eax, 3
  movzx eax, al                                   ; the register, with the CPU in bits 7:6
  jmp config_read                                 ; (tail call: rax, edx)
.unknown:
  xor r8d, r8d
  call log_unknown_rd
  xor eax, eax
  xor edx, edx
  ret
.ok:
  mov eax, eax
.ok64:
  xor edx, edx
  ret

; reg25 (eax = a register's offset from 0x18000000, r13 cc) → ZF set, rdx = where it is kept, if it
; is one of those that only the IP25 has: SCRATCH, and the ones for errors and tests (cc_t.er).
; Keeps the rest.
reg25:
  cmp dword [g_family], FAMILY_IP25
  jne .ret
  lea rdx, [r13 + cc_t.scratch]
  cmp eax, 0x500
  je .ret
  cmp eax, 0x918
  jb .ret                                         ; (ZF clear)
  cmp eax, 0x948
  ja .ret
  mov edx, eax
  sub edx, 0x918
  lea rdx, [r13 + cc_t.er + rdx]
  cmp eax, eax
.ret:
  ret

; local_write(node_t *rcx, u64 pa rdx, u64 value r8, u32 be r9d)
local_write:
  push rbx
  push rsi
  push r12
  push r13
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  and esi, ~7
  mov r12, r8
  CC_OF r13, rcx
  mov eax, esi
  cmp eax, 0x19000000
  jae .earom
  cmp eax, 0x18300000                             ; (the gatherer's input: node_bus_write)
  jae .unknown
  cmp eax, 0x18008000
  jae .board
  sub eax, 0x18000000
  cmp eax, 0x100
  je .sendint
  cmp eax, 0x010
  je .kzreset
  cmp eax, 0x400
  je .ucmd
  cmp eax, 0x408
  je .udata
  cmp eax, 0x800
  je .ip0
  cmp eax, 0x808
  je .ip1
  cmp eax, 0x828
  je .cel
  cmp eax, 0x830
  je .cipl0
  cmp eax, 0x838
  je .igrmask
  cmp eax, 0x840
  je .ile
  cmp eax, 0x850
  je .cipl124
  cmp eax, 0x908
  je .certoip
  cmp eax, 0x900
  je .ertoip
  cmp eax, 0x910
  je .eccsb
  cmp eax, 0x300
  je .wgdst
  cmp eax, 0x308
  je .wgcntrl
  cmp eax, 0x340
  je .out
  call reg25
  jnz .unknown
  mov [rdx], r12
  jmp .out
.sendint:
  mov ecx, r12d
  call ip19_int
  mov ecx, IPI_AHEAD                              ; (the sender may wait for the others at once)
  call yield
  jmp .out
.kzreset:
  mov dword [reset_due], 1
  mov rcx, [rbx + node_t.cpu]
  call r4k_stop
  jmp .out
.ip0:
  mov [r13 + cc_t.ip], r12
  jmp .pins
.ip1:
  mov [r13 + cc_t.ip + 8], r12
  jmp .pins
.cel:
  and r12d, 127
  mov [r13 + cc_t.cel], r12d
  jmp .pins
.cipl0:
  mov ecx, r12d
  and ecx, 127
  mov eax, ecx
  shr eax, 6
  mov rdx, [r13 + cc_t.ip + rax*8]
  btr rdx, rcx
  mov [r13 + cc_t.ip + rax*8], rdx
  jmp .pins
.igrmask:
  movzx r12d, r12w
  mov [r13 + cc_t.igrmask], r12d
  jmp .out
.ile:
  and r12d, 0x1f
  mov [r13 + cc_t.ile], r12d
  jmp .pins
.cipl124:
  mov eax, r12d
  not eax
  and [r13 + cc_t.cipl], eax
  test r12d, ILE_UART                             ; a byte still waiting in the UART: its event again
  jz .pins                                        ; (docs/ip19.md "The CC's UART")
  cmp byte [r13 + cc_t.u_rxrdy], 0
  je .pins
  or dword [r13 + cc_t.cipl], ILE_UART
  jmp .pins
.certoip:
  mov eax, r12d
  not eax
  and [r13 + cc_t.ertoip], eax
  jmp .pins
.ertoip:                                          ; (a test aid: the errors as written)
  and r12d, [ertoip_mask]
  mov [r13 + cc_t.ertoip], r12d
  jmp .pins
.eccsb:
  mov [r13 + cc_t.eccsb], r12d
  jmp .out
.wgdst:
  mov [r13 + cc_t.wgdst], r12
  jmp .out
.wgcntrl:
  mov [r13 + cc_t.wgcntrl], r12
  jmp .out
.ucmd:                                            ; an i8251: the mode after a reset, then commands
  cmp byte [r13 + cc_t.u_mode1], 0
  je .ucmd2
  mov byte [r13 + cc_t.u_mode1], 0
  jmp .out
.ucmd2:
  test r12d, 0x40                                 ; internal reset
  jz .ucmd3
  mov byte [r13 + cc_t.u_mode1], 1
  mov byte [r13 + cc_t.u_cmd], 0
  mov byte [r13 + cc_t.u_rxrdy], 0
  jmp .out
.ucmd3:
  mov [r13 + cc_t.u_cmd], r12b
  jmp .out
.udata:
  test byte [r13 + cc_t.u_cmd], 1                 ; the transmitter on
  jz .out
  mov rcx, rbx
  call ip19_rtc
  add rax, UART_CHAR
  mov [r13 + cc_t.u_tx_at], rax
  mov ecx, [rbx + node_t.id]
  movzx edx, r12b
  call sc_from_cpu
  jmp .out
.earom:
  sub eax, 0x19000000
  cmp eax, 0x4000
  jae .high
  cmp dword [g_family], FAMILY_IP25
  je .unknown
  shr eax, 3
  lea rdx, [earom]
  mov [rdx + rax], r12b
  jmp .out
.high:
  cmp eax, 0x4000
  jne .sync
  mov [r13 + cc_t.led], r12d
  test dword [g_trace], TRACE_LED
  jz .out
  mov ecx, [rbx + node_t.id]
  mov edx, r12d
  call log_led
  jmp .out
.sync:                                            ; (the sync signals, 0x1a000100: 6.5.5's fast
  cmp dword [g_family], FAMILY_IP25               ; join: not modelled)
  jne .unknown
  cmp eax, 0x4200                                 ; the IP25 PROM's NMI handler stores the registers
  jb .out                                         ; behind the LEDs, 0x19004008-190041e8: there is
  jmp .unknown                                    ; nothing that we know of, and they are dropped
.board:
  cmp eax, 0x18010000
  jb .config
  cmp eax, 0x18020000                             ; (the bus clock: the kernel clears it? no: only
  je .out                                         ; read; ignored)
  sub eax, 0x181c0000
  cmp eax, 0x40000
  jae .unknown
  shr eax, 3
  mov edx, [rbx + node_t.id]
  shl edx, 15
  add eax, edx
  mov rdx, [bustag_ptr]
  mov [rdx + rax*8], r12
  jmp .out
.config:
  sub eax, 0x18008000
  mov ecx, eax
  shr ecx, 11
  shr eax, 3
  movzx eax, al
  mov r8, r12
  call config_write
  jmp .out
.unknown:
  mov rcx, rbx
  mov edx, esi
  mov r8, r12
  call log_unknown_wr
  jmp .out
.pins:
  mov rcx, rbx
  call node_update_pins
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rsi
  pop rbx
  ret

; ── the boards' configuration registers (everest.h EV_CONFIGREG) ────────────────────────────────

; config_read (rbx node, ecx slot, eax register | cpu << 6) → rax, edx = 0, or BERR: no board there.
config_read:
  lea rdx, [slot_type]
  movzx edx, byte [rdx + rcx]
  cmp edx, EV_TYPE_CPU
  je .cpu
  cmp edx, EV_TYPE_MC3
  je .mc3
  cmp edx, EV_TYPE_IO4
  je .io4
  mov eax, ERT_ADDR_ERR                           ; an empty slot: nobody answers
  mov edx, BERR
  ret
.cpu:
  mov edx, eax
  and edx, 63
  cmp edx, 16
  jae .proc
  shl ecx, 4                                      ; the A chip's
  add ecx, edx
  lea r8, [abd]
  mov eax, [r8 + rcx*4]
  cmp edx, 7                                      ; EV_A_ERROR_CLEAR: the errors, cleared
  jne .ok
  mov dword [r8 + rcx*4], 0
  mov dword [r8 + rcx*4 - 4], 0
  jmp .ok
.proc:                                            ; a CC's
  shl ecx, 2
  shr eax, 6
  or ecx, eax
  lea r8, [cpu_of]
  movzx ecx, byte [r8 + rcx]
  xor eax, eax
  cmp ecx, 0xff
  je .ok
  imul ecx, ecx, cc_t_size
  mov r8, [cc_ptr]
  add r8, rcx
  mov eax, [r8 + cc_t.cfg + rdx*4]
  cmp dword [g_family], FAMILY_IP25
  jne .ok
  sub edx, 0x26                                   ; the IP25's show any CPU its SCRATCH, ERTOIP and the
  cmp edx, cfg25_n                                ; error registers (cfg25)
  jae .ok
  lea r9, [cfg25]
  movzx edx, word [r9 + rdx*2]
  mov eax, [r8 + rdx]
  jmp .ok
.mc3:
  jmp mc3_read
.io4:
  sub rsp, 40
  lea rdx, [io4_of]
  movzx edx, byte [rdx + rcx]
  mov ecx, eax
  call io4_cfg_read                               ; (register, IO4)
  add rsp, 40
.ok:
  mov eax, eax
  xor edx, edx
  ret

; config_write (rbx node, ecx slot, eax register | cpu << 6, r8 value)
config_write:
  lea rdx, [slot_type]
  movzx edx, byte [rdx + rcx]
  cmp edx, EV_TYPE_CPU
  je .cpu
  cmp edx, EV_TYPE_MC3
  je mc3_write
  cmp edx, EV_TYPE_IO4
  je .io4
  ret
.io4:
  lea rdx, [io4_of]
  movzx edx, byte [rdx + rcx]
  mov ecx, eax
  xchg rdx, r8
  jmp io4_cfg_write                               ; (register, value, IO4)
.cpu:
  mov edx, eax
  and edx, 63
  cmp edx, 16
  jae .proc
  cmp edx, 1                                      ; the type and the revision: read only
  je .ret
  cmp edx, 2
  je .ret
  cmp edx, 6
  je .ret
  cmp edx, 7
  je .ret
  shl ecx, 4
  add ecx, edx
  lea r9, [abd]
  mov [r9 + rcx*4], r8d
.ret:
  ret
.proc:
  shl ecx, 2
  shr eax, 6
  or ecx, eax
  lea r9, [cpu_of]
  movzx ecx, byte [r9 + rcx]
  cmp ecx, 0xff
  je .ret
  mov eax, ecx
  imul ecx, ecx, cc_t_size
  mov r9, [cc_ptr]
  add r9, rcx
  mov [r9 + cc_t.cfg + rdx*4], r8d
  cmp edx, 0x29                                   ; the IP25's CERTOIP: that CPU's errors cleared, by
  je .certoip                                     ; any CPU (IRIX does it to every one of them when a
.set:                                             ; device it looked for isn't there)
  sub edx, 0x10                                   ; CMPREG0-3: a byte each of the comparator, low
  cmp edx, 3                                      ; one first
  ja .ret
  mov [r9 + cc_t.cmp + rdx], r8b
  push rbx                                        ; looked at from now on
  push r9
  lea rcx, [g_node]
  mov rcx, [rcx + rax*8]
  call ip19_rtc
  pop r9
  pop rbx
  mov [r9 + cc_t.cmp_seen], rax
  ret
.certoip:
  cmp dword [g_family], FAMILY_IP25
  jne .set
  not r8d
  and [r9 + cc_t.ertoip], r8d
  lea rcx, [g_node]
  mov rcx, [rcx + rax*8]
  jmp node_update_pins                            ; (tail call)

[section .rdata]
; the IP25's configuration registers 0x26-0x2f (IP25addrs.h): where in cc_t each one's 32 bits are
align 2
cfg25:
  dw cc_t.scratch + 4, cc_t.scratch               ; 26, 27  SCRATCH, high and low
  dw cc_t.ertoip                                  ; 28      ERTOIP
  dw cc_t.cfg + 0x29*4                            ; 29      CERTOIP (as written)
  dw cc_t.er + 4, cc_t.er                         ; 2a, 2b  ERADDR, high and low
  dw cc_t.er + 8                                  ; 2c      ERTAG
  dw cc_t.er + 0x18                               ; 2d      ERSYSBUS's high word
  dw cc_t.er + 0x10, cc_t.er + 0x14               ; 2e, 2f  its low word, low and high
cfg25_n equ ($ - cfg25) / 2
__?SECT?__

; ── the MC3 (mc3.h) ─────────────────────────────────────────────────────────────────────────────

; mc3_read (ecx slot, eax register) → rax, edx = 0
mc3_read:
  lea rdx, [mc3_of]
  movzx edx, byte [rdx + rcx]
  shl edx, 10
  mov r8, [mc3_ptr]
  add rdx, r8
  mov ecx, eax
  mov eax, [rdx + rcx*4]
  cmp ecx, 8                                      ; EBUSERROR: cleared by the read
  je .clear
  mov r8d, ecx
  and r8d, 0x3f
  cmp r8d, 0x21                                   ; a leaf's ERRORCLR
  jne .ok
.clear:
  mov dword [rdx + rcx*4], 0
.ok:
  xor edx, edx
  ret

; mc3_write (ecx slot, eax register, r8 value)
mc3_write:
  cmp eax, 1                                      ; the type and the revision: read only
  je .ret
  cmp eax, 2
  je .ret
  cmp eax, 6                                      ; BISTRESULT: a write starts the banks' self-test,
  je .ret                                         ; which is over at once with none failed (it reads
                                                  ; 0: no leaf busy, no bank bad, revision x.0)
  lea rdx, [mc3_of]
  movzx edx, byte [rdx + rcx]
  shl edx, 10
  mov r9, [mc3_ptr]
  add rdx, r9
  mov [rdx + rax*4], r8d
.ret:
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The CPUs' turns
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; u32 ip19_run(u32 cpu ecx, u32 quantum edx): CPU ecx's turn in this round: up to the cycle every CPU
; gets to (run_at, moved on by the quantum when CPU 0's turn comes), on the shared context.  A CPU
; that waits (yield) stops on the way for the others to come level with it: the boards' CPUs run side
; by side, and SGI's code has waits of a microsecond for what another CPU does (IRIX starting its
; CPUs: allowboot looks for a CPU 1 us after it let that one go on, and gives up).
; Returns eax = 1.
ip19_run:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov ebx, ecx
  test ecx, ecx
  jnz .at
  mov eax, edx
  add [run_at], rax
.at:
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  mov rdi, [rax + node_t.cpu]                     ; r4k_t
  mov dword [yielded], 0
  mov [turn_cpu], ebx
  mov dword [yield_gap], YIELD_FIRST
  mov rax, [rdi + r4k_t.now]
  add rax, YIELD_FIRST
  mov [yield_at], rax
.go:
  mov ecx, ebx
  mov rdx, [run_at]
  call cpu_to
  cmp dword [yielded], 0
  je .ran
  mov dword [yielded], 0
  mov dword [turn_cpu], -1
  mov esi, [g_ncpus]
.other:
  dec esi
  js .others
  cmp esi, ebx
  je .other
  mov ecx, esi
  mov edx, [yield_by]
  add rdx, [rdi + r4k_t.now]
  call cpu_to
  jmp .other
.others:
  mov [turn_cpu], ebx
  mov eax, [yield_gap]
  add eax, eax
  mov [yield_gap], eax
  add rax, [rdi + r4k_t.now]
  mov [yield_at], rax
  jmp .go
.ran:
  mov ecx, ebx
  mov rdx, rdi
  call nap_look
  mov eax, 1
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; yield(node_t *rbx, u32 ahead ecx): from a bus callback: the CPU whose turn it is stops at the end of
; its block, and the others run up to its cycle + ahead before it goes on.  Nothing with one CPU, or
; from a catch-up run.  Clobbers the volatile registers.
yield:
  cmp dword [g_ncpus], 1
  je .ret
  mov eax, [rbx + node_t.id]
  cmp eax, [turn_cpu]
  jne .ret
  mov dword [yielded], 1
  mov [yield_by], ecx
  mov rcx, [rbx + node_t.cpu]
  jmp r4k_stop
.ret:
  ret

; TURN_OVER label: after a run, to label if the CPU isn't to run on in this turn: it has stopped for the
; others to catch up (yield), or a CPU has written EV_KZRESET.  That resets the machine at once, so
; until the host does it (ip19_reset_due) nobody runs.  r4k_stop alone ends one run, and a turn may
; have many (loop_look's).  Until 2026-12-28 the CPU ran on to its turn's end then: IRIX 6.5's restart()
; writes EV_KZRESET in the delay slot of a call of panic(), and now and then panic() came as far as its
; first letters in the NVRAM, without their checksum: the PROM set its defaults and waited for a key.
%macro TURN_OVER 1
  cmp dword [yielded], 0
  jne %1
  cmp dword [reset_due], 0
  jne %1
%endmacro

; cpu_to(u32 cpu ecx, u64 cycle rdx): runs CPU ecx up to a cycle of its own clock, or until something
; stops it.  The context knows one CPU, the attached one, and what it changes it changes for that one:
;   - the arena full, every decoded page and block is dropped, and that CPU's translation cache with
;     them (k_flush_pages); another CPU's records (dtlb_rec) would point into the arena;
;   - a page decoded, that CPU's inline stores to it end (k_dtlb_keys), so that a store marks its
;     words stale; another CPU would write on without;
;   - a decoded page dropped as data (k_page_drop), likewise.
; So when ndecode, nflush or a CPU's stat_pgdrop has moved during a run, run_gen moves on, and a CPU
; whose cc_t.gen is behind gets an empty translation cache and no fetch window before it runs.
; LL's bit goes when another CPU has run since (a store of its may have hit the line; an SC may fail
; for no reason: r4k.inc section 9).
; A CPU that goes round its idle loop doesn't run, or once round: its clock moves on ("A CPU that
; only waits" below).
cpu_to:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 40
  mov r14, rdx
  mov ebx, ecx
  lea rax, [g_node]
  mov rsi, [rax + rcx*8]                          ; node
  mov rdi, [rsi + node_t.cpu]                     ; r4k_t
  cmp r14, [rdi + r4k_t.now]
  jle .ran                                        ; (past it already: its last run's end)
  cmp dword [reset_due], 0                        ; (the machine is to be reset: TURN_OVER)
  jne .ran
  imul ebx, ebx, loop_t_size
  mov rax, [loops_ptr]
  add rbx, rax                                    ; loop_t
  cmp dword [rbx + loop_t.n], 0                   ; it stands in its idle loop, and has nothing to see
  je .awake
  call loop_still
  test eax, eax
  jz .awake
  call loop_skip
  jae .ran
  mov dword [rbx + loop_t.n], 0                   ; (Count's match: on from there)
.awake:
  CC_OF r13, rsi
  mov r12, [g_r4k_ctx]
  cmp dword [g_ncpus], 1
  je .go
  cmp rdi, [r12 + r4k_ctx_t.cpu]                  ; (the one that ran last goes on as it was)
  je .go
  mov rcx, rdi
  mov rdx, r12
  call r4k_attach
  mov dword [rdi + r4k_t.llbit], 0
  mov rax, [run_gen]
  cmp rax, [r13 + cc_t.gen]
  je .go
  mov [r13 + cc_t.gen], rax
  mov qword [rdi + r4k_t.win_va], 1
  lea rdx, [rdi + r4k_t.dtlb]                     ; every key and every store key empty
  mov ecx, R4K_DTLB_N
  mov rax, -1                                     ; (slot 0's R4K_DTLB_NONE)
.empty:
  mov [rdx], rax
  mov [rdx + 16], rax
  mov [rdx + 24], rax
  sub rax, 4096
  add rdx, R4K_DTLB_ESIZE
  dec ecx
  jnz .empty
.go:
  ; The R4400 has one PTEBase for Context and XContext (bits 63:33): IRIX's 64-bit kernel for the
  ; R4000s writes Context alone, and its XTLB refill handler reads XContext
  ; (6.5.5).  The core keeps the two apart (r4k.inc section 5), so the write is carried over
  ; here, between runs: the kernel writes it once, long before its first mapped address.  (The
  ; R10000 has two, and its kernel writes XContext.)
  cmp dword [g_family], FAMILY_IP19
  jne .look
  mov rax, [rdi + r4k_t.cp0 + 8*R4K_C0_CONTEXT]
  mov rcx, [rdi + r4k_t.cp0 + 8*R4K_C0_XCONTEXT]
  mov rdx, R4K_XCONTEXT_WMASK
  and rax, rdx
  not rdx
  and rcx, rdx
  or rax, rcx
  mov [rdi + r4k_t.cp0 + 8*R4K_C0_XCONTEXT], rax
.look:
  mov rax, [rdi + r4k_t.stat_pgdrop]
  mov [rsp + 32], rax
  call loop_look
  TURN_OVER .looked
  test eax, eax
  jz .run
  call loop_skip
  jae .looked
.run:
  mov rdx, r14
  sub rdx, [rdi + r4k_t.now]
  jle .looked
  mov dword [rbx + loop_t.n], 0                   ; (a list is for where the CPU stood)
  mov rcx, rdi
  call r4k_run
.looked:
  cmp dword [g_ncpus], 1
  je .ran
  mov rax, [rsp + 32]
  cmp rax, [rdi + r4k_t.stat_pgdrop]
  jne .changed
  mov rax, [r12 + r4k_ctx_t.ndecode]
  cmp rax, [run_dec]
  jne .changed
  mov rax, [r12 + r4k_ctx_t.nflush]
  cmp rax, [run_flush]
  je .ran
.changed:
  mov rax, [r12 + r4k_ctx_t.ndecode]
  mov [run_dec], rax
  mov rax, [r12 + r4k_ctx_t.nflush]
  mov [run_flush], rax
  mov rax, [run_gen]                              ; (this CPU's is right: the core saw to it)
  inc rax
  mov [run_gen], rax
  mov [r13 + cc_t.gen], rax
.ran:
  add rsp, 40
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A CPU that only waits
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; An idle CPU of IRIX's goes round a loop: 6.5's looks at its own run queue and the CPU sets', and
; one idle CPU at a time at every other CPU's as well, over and over (6.5.5:
; wait_for_interrupt, idler and idlerunq).  It saves registers on its stack each time round,
; so "a run that stores nothing" (sys/ip17.asm ip17_after, for 6.2's loop) doesn't find it.  This
; does, for any loop.  The CPU has come back to where it was, and
;   - its registers are what they were, and
;   - so is all the memory that the time round loaded from, stored to or ran from.
; Then the next time round is the same one over again, and so are all the others, until some of that
; memory changes or an interrupt comes.  Both come from outside, from another CPU or a device, and
; none of them runs during the CPU's turn.  So the turn's rest is left out: the CPU's clock moves to
; the turn's end (on cycle time no further than Count's match, so that its interrupt is in time).
;
; The memory is in a list of the CPU's (loop_t.at, .was: LOOP_PIECE bytes a piece).  At its next
; turns the CPU doesn't run at all while the list holds and no interrupt has come: comparing some 25
; pieces costs the host 20 ns, where IRIX's 65 instructions once round, with all that is around a
; run, cost over 100; and an Onyx with 24 CPUs may have 23 of them waiting.  When a piece has changed,
; the CPU runs from where it stands, and has its whole turn unless it comes back once more.  So it
; leaves its loop in the turn in which it would have left it.
;
; What a time round must not have in it, or it isn't left out:
;   - a device's register: every look at one counts (LOOP_DEV: the CPU waits all the same, and
;     dev_wait may nap);
;   - SC: where the CPU stands between its turns, it might have a lock for good that it gives back
;     each time round;
;   - what changes by itself (Count, Random, Cause) and what else could be different next time (TLB
;     instructions, CACHE, ERET, writes to CP0 registers but Status).
;
; The list is made by loop_find, one instruction at a time through the core's trace hook
; (loop_note): some 10 ns each.  Where memory in the list changes all the time, making one anew each
; time isn't worth it: then the CPU goes round once a turn as fast as it can (loop_look: its last two
; loops are known by their cycles), and only its registers are compared, with a list now and then.
; To find a loop it doesn't know costs up to LOOP_MAX instructions.  So that is tried only after a
; turn without an exception, and after a failure not for 1, 2, 4 ... LOOP_BACK turns; but at once
; when the CPU stands at an instruction of a loop that some CPU has been found in (loop_pcs).  IRIX's
; clock interrupts every 10 ms, and 6.5 restarts its idle loop after each.  Only a loop that nobody
; knew starts those turns over (LOOP_REST).  Until 2026-12-19 every loop found did: a program that
; computes, and waits for its other processes some ten times a frame, searched after 16, 32, 64 ...
; turns behind each of its waits, for nothing: 7% of its time (docs/ip19.md "Threads").
LOOP_MAX        equ 2048                          ; a loop's instructions, at most (IRIX's longest:
                                                  ; 132, and 46 a CPU)
LOOP_SLICE      equ 128                           ; ... looked for so many at a time
LOOP_ONCE       equ 256                           ; it ends after so many without a return to its
LOOP_SEEN       equ 64                            ; first address, or this often with other values
LOOP_REST       equ 16                            ; turns from a new loop's end to the next search
LOOP_BACK       equ 4096                          ; turns between two searches, at most
LOOP_PCS        equ 1024                          ; (a power of 2)
LOOP_PIECE      equ 32                            ; a piece of memory in a list, bytes
LOOP_LIST       equ 128                           ; a list's pieces, at most
LOOP_LIFE       equ 8                             ; a list that held for fewer turns than this: the
LOOP_LBACK      equ 63                            ; next ones after 1, 3, 7 ... so many turns
LOOP_DEV        equ 1 << 31                       ; in loop_t.len: the loop isn't to be left out
struc loop_t
  .n:        resd 1     ; its list's pieces, an even number; 0: no list, so it runs
  .pins:     resd 1     ; its interrupt pins when the list was made
  .life:     resd 1     ; turns left out on the list's word
  .on:       resd 1     ; 1: it went round a loop when last looked at
  .skip:     resq 1     ; cycles left out
  .nexc:     resq 1     ; stat_exc at its last turn's end (nap_look)
  .exc:      resq 1     ; ... at the last look
  .len:      resd 2     ; its last two loops, the last one first: cycles, LOOP_DEV; 0: none
  .wait:     resd 1     ; turns to the next search
  .back:     resd 1     ; the wait after the next one that fails
  .lwait:    resd 1     ; turns to the next list
  .lback:    resd 1     ; the wait after the next one that doesn't last
  ; its searches (loop_find; mt19_report)
  .nfind:    resq 1     ; how many,
  .nfail:    resq 1     ; how many of them found nothing,
  .nins:     resq 1     ; and the instructions of them all
  ; whether it has been in the kernel (ct_thread .woke)
  .kexc:     resq 1     ; stat_exc less stat_refill at its last turn's end,
  .know:     resd 1     ; and 1 if it was in the kernel then
             resd 1
  ; a program's wait, on threads (ct_thread, SPIN_TSC)
  .wend:     resq 1     ; when the CPU parks: TSC; 0: it doesn't wait
  .wleft:    resq 1     ; how long it may still wait before it does
  ; the state before a time round (loop_keep)
  .pc:       resq 1
  .status:   resq 1
  .fcr:      resq 1
  .hilo:     resq 2
  .gpr:      resb 32 * 8
  .fpr:      resb 32 * 8
  ; the last list made, kept with the state it was made in (loop_save, loop_again)
  .ln:       resd 1     ; its pieces; 0: none kept
  .llen:     resd 1     ; its loop's cycles
  .lpc:      resq 1
  .lstatus:  resq 1
  .lhilo:    resq 2     ; (as .hilo and .gpr: one after the other)
  .lgpr:     resb 32 * 8
  ; the list
  .at:       resq LOOP_LIST                       ; a piece's host address,
  .va:       resq LOOP_LIST                       ; its guest address when the D-TLB cache gave the
                                                  ; host's (0: kseg0, kseg1, cached xkphys or code:
                                                  ; RAM's for good),
  .was:      resb LOOP_LIST * LOOP_PIECE          ; what is in it
             alignb 64
endstruc
section .bss
alignb 64
loops_ptr:   array loop_t_size * MAX_CPUS
loop_pcs_ptr: array LOOP_PCS * 8                  ; by (pc >> 2) mod LOOP_PCS: a loop's instruction
; a search (loop_find, loop_note)
step_pc_ptr: array LOOP_MAX * 8                   ; the addresses it has been at
alignb 64
step_n:      resd 1
note_len:    resd 1                               ; the CPU was back after so many cycles; 0: not yet
note_dev:    resd 1                               ; 1: something that isn't to be left out
note_miss:   resd 1                               ; 1: something isn't in the list
note_seen:   resd 1                               ; times it was back with other registers
note_loop:   resq 1                               ; loop_t
note_from:   resq 1                               ; the cycle it began at,
note_first:  resq 1                               ; and loop_note's at the first instruction (counted)
note_piece:  resq 1                               ; the guest address of the last piece of code
note_va:     resq 1                               ; the guest address of the piece going in (note_new)
note_keep:   resd 1                               ; 0: the list isn't to be kept (loop_save)
note_fresh:  resd 1                               ; 1: it began at an instruction of no known loop
section .text

; IN_PROGRAM: ZF if the CPU (r4k_t in rdi) runs a program: in user mode, not at an exception.
; Clobbers eax
%macro IN_PROGRAM 0
  mov eax, [rdi + r4k_t.cp0 + 8*R4K_C0_STATUS]
  and eax, R4K_SR_KSU | R4K_SR_EXL | R4K_SR_ERL
  cmp eax, 2 << R4K_SR_KSU_SHIFT
%endmacro

; The routines below have the CPU's r4k_t in rdi, its loop_t in rbx and, when they run it, the cycle
; that its turn goes to in r14; they change only volatile registers unless they say otherwise.

; LOOP_KNOWN [an address]: ZF when it is an instruction of a loop's; rdx is its place in loop_pcs.
; Clobbers rax, rcx
%macro LOOP_KNOWN 1
  mov rax, %1
  mov ecx, eax
  shr ecx, 2
  and ecx, LOOP_PCS - 1
  mov rdx, [loop_pcs_ptr]
  lea rdx, [rdx + rcx*8]
  cmp [rdx], rax
%endmacro

; LOOP_16 offset in r4k_t, in loop_t, bytes, 0 (copy) or 1 (compare: to .no unless the same)
%macro LOOP_16 4
  mov eax, %3 - 16
%%more:
  movups xmm0, [rdi + %1 + rax]
%if %4
  movups xmm1, [rbx + %2 + rax]
  pcmpeqd xmm0, xmm1
  pmovmskb ecx, xmm0
  cmp ecx, 0xffff
  jne .no
%else
  movups [rbx + %2 + rax], xmm0
%endif
  sub eax, 16
  jns %%more
%endmacro
; loop_keep(): the CPU's state into its loop_t.  Clobbers rax, xmm0
loop_keep:
  mov rax, [rdi + r4k_t.pc]
  mov [rbx + loop_t.pc], rax
  mov rax, [rdi + r4k_t.cp0 + 8*R4K_C0_STATUS]
  mov [rbx + loop_t.status], rax
  LOOP_16 r4k_t.regs, loop_t.gpr, 32 * 8, 0
  LOOP_16 r4k_t.hi, loop_t.hilo, 16, 0
  cmp byte [rdi + r4k_t.mode], 2                  ; (the kernel doesn't compute with the FPU)
  jne .ret
  LOOP_16 r4k_t.fpr, loop_t.fpr, 32 * 8, 0
  mov eax, [rdi + r4k_t.fcr31]
  mov [rbx + loop_t.fcr], rax
.ret:
  ret
; u32 loop_same(): 1: the CPU's state is the one kept.  loop_regs: its registers are.  Clobbers rcx,
; xmm0, xmm1
loop_same:
  cmp dword [rdi + r4k_t.ds], 0
  jne loop_regs.no
  mov rax, [rdi + r4k_t.pc]
  cmp rax, [rbx + loop_t.pc]
  jne loop_regs.no
  mov rax, [rdi + r4k_t.cp0 + 8*R4K_C0_STATUS]
  cmp rax, [rbx + loop_t.status]
  jne loop_regs.no
loop_regs:
  LOOP_16 r4k_t.regs, loop_t.gpr, 32 * 8, 1
  LOOP_16 r4k_t.hi, loop_t.hilo, 16, 1
  cmp byte [rdi + r4k_t.mode], 2
  jne .yes
  LOOP_16 r4k_t.fpr, loop_t.fpr, 32 * 8, 1
  mov eax, [rdi + r4k_t.fcr31]
  cmp rax, [rbx + loop_t.fcr]
  jne .no
.yes:
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; u32 loop_memory(): 1: the memory in the CPU's list is as the list has it
loop_memory:
  mov ecx, [rbx + loop_t.n]
  mov edx, ecx
  shl edx, 5
.two:
  mov rax, [rbx + loop_t.at + rcx*8 - 8]
  mov r8, [rbx + loop_t.at + rcx*8 - 16]
  vmovdqu ymm0, [rax]
  vmovdqu ymm1, [r8]
  vpxor ymm0, ymm0, [rbx + loop_t.was + rdx - LOOP_PIECE]
  vpxor ymm1, ymm1, [rbx + loop_t.was + rdx - 2 * LOOP_PIECE]
  vpor ymm0, ymm0, ymm1
  vptest ymm0, ymm0
  jnz .no
  sub edx, 2 * LOOP_PIECE
  sub ecx, 2
  jnz .two
  vzeroupper
  mov eax, 1
  ret
.no:
  vzeroupper
  xor eax, eax
  ret
%if LOOP_PIECE != 32 || LOOP_LIST % 2
  %error "loop_memory compares 32-byte pieces, two at a time"
%endif

; loop_save(): the list just made (loop_find), kept with the state it was made in, for loop_again;
; esi is its loop.  Not kept: a program's (its FPU registers would count too), and one that read a
; CP0 register but Status, or ran from mapped code (note_keep).  Clobbers rax, xmm0
loop_save:
  cmp dword [note_keep], 0
  je .not
  cmp byte [rdi + r4k_t.mode], 2
  je .not
  mov rax, [rbx + loop_t.pc]                      ; (loop_keep's from before the time round: the
  mov [rbx + loop_t.lpc], rax                     ; state it came back to)
  mov rax, [rbx + loop_t.status]
  mov [rbx + loop_t.lstatus], rax
  mov [rbx + loop_t.llen], esi
  mov eax, 16 + 32 * 8 - 16
.copy:
  movups xmm0, [rbx + loop_t.hilo + rax]
  movups [rbx + loop_t.lhilo + rax], xmm0
  sub eax, 16
  jns .copy
  mov eax, [rbx + loop_t.n]
  jmp .set
.not:
  xor eax, eax
.set:
  mov [rbx + loop_t.ln], eax
  ret

; u32 loop_again(): after a time round, before a search: 1 when the CPU stands where its kept list was made, and all that
; the time round then depended on is as it was: its registers, Status, the memory in the list, and
; where the D-TLB cache has each piece that came from it.  That time round would come again and
; make the same list: it is the CPU's list once more, without a search (some 2 us, a good part of an
; idle CPU's turn after each tick).  k0 and k1 are left out: the CPU takes Count's interrupt (IM7),
; which may come at any instruction and change them, so no loop can depend on them, and the tick
; that ended its last turn has changed them (INFERRED: MIPS keeps k0 and k1 for the exception
; handlers).  Clobbers rcx, rdx, r8, r10, xmm0, xmm1
loop_again:
  cmp dword [rbx + loop_t.ln], 0
  je .none
  cmp dword [rdi + r4k_t.ds], 0
  jne .no
  mov rax, [rdi + r4k_t.pc]
  cmp rax, [rbx + loop_t.lpc]
  jne .no
  mov rax, [rdi + r4k_t.cp0 + 8*R4K_C0_STATUS]
  cmp rax, [rbx + loop_t.lstatus]
  jne .no
  test eax, 0x8000                                ; (IM7: Count's)
  jz .no
  LOOP_16 r4k_t.hi, loop_t.lhilo, 16, 1
  LOOP_16 r4k_t.regs, loop_t.lgpr, 26 * 8, 1
  LOOP_16 r4k_t.regs + 28 * 8, loop_t.lgpr + 28 * 8, 4 * 8, 1
  mov ecx, [rbx + loop_t.ln]
.where:
  mov rax, [rbx + loop_t.va + rcx*8 - 8]
  test rax, rax
  jz .next
  mov r10, rax                                    ; (as loop_note found it)
  shr r10, 12
  and r10d, R4K_DTLB_N - 1
  shl r10d, R4K_DTLB_SHIFT
  mov rdx, rax
  and rdx, -4096
  or rdx, [rdi + r4k_t.dprobe]
  cmp rdx, [rdi + r4k_t.dtlb + r10]
  jne .moved
  add rax, [rdi + r4k_t.dtlb + r10 + 16]
  cmp rax, [rbx + loop_t.at + rcx*8 - 8]
  jne .moved
.next:
  dec ecx
  jnz .where
  mov eax, [rbx + loop_t.ln]
  mov [rbx + loop_t.n], eax
  call loop_memory
  test eax, eax
  jz .changed
  mov eax, [rdi + r4k_t.int_pins]
  mov [rbx + loop_t.pins], eax
  mov eax, [rbx + loop_t.llen]
  call loop_first
  mov eax, 1
  ret
.changed:
  mov dword [rbx + loop_t.n], 0
  xor eax, eax
  ret
.moved:
  xor eax, eax
  ret
.no:                                              ; (LOOP_16's too: the state isn't the same)
.none:
  xor eax, eax
  ret

; u32 loop_still(): whether the CPU, which stands where its list was made (loop_t.n isn't 0), would
; only go round once more: the list holds and no interrupt has come.  If not, it has no list.
; (Count's match on cycle time is loop_skip's.)
loop_still:
  cmp dword [g_skip_hold], 0                      ; (the pipe's work to wait for)
  jne .runs
  cmp byte [rdi + r4k_t.int_req], 0
  jne .runs
  mov eax, [rdi + r4k_t.int_pins]                 ; (masked now, perhaps not all the way round)
  cmp eax, [rbx + loop_t.pins]
  jne .runs
  mov rcx, [rdi + r4k_t.count_src]                ; Count's match on the host's time, since the CPU
  test rcx, rcx                                   ; last ran (r4k.inc section 6: the core looks when
  jz .memory                                      ; it runs)
  cmp dword [rdi + r4k_t.timer_on], 0
  je .memory
  mov rax, [rcx]
  sub rax, [rdi + r4k_t.count_base]
  mov ecx, [rdi + r4k_t.count_seen]
  sub eax, ecx                                    ; so far Count has got,
  mov edx, [rdi + r4k_t.cp0 + 8*R4K_C0_COMPARE]
  sub edx, ecx                                    ; and so far it had to go
  jz .runs
  cmp edx, eax
  jbe .runs
.memory:
  call loop_memory
  test eax, eax
  jz .changed
  inc dword [rbx + loop_t.life]
  ret
.changed:
  mov eax, [rbx + loop_t.lback]
  lea eax, [rax*2 + 1]
  and eax, LOOP_LBACK
  xor ecx, ecx
  cmp dword [rbx + loop_t.life], LOOP_LIFE
  cmovae eax, ecx
  mov [rbx + loop_t.lback], eax
  mov [rbx + loop_t.lwait], eax
  mov qword [rbx + loop_t.wend], 0                ; (what it waited for has come: ct_thread)
  mov qword [rbx + loop_t.wleft], SPIN_TSC
.runs:
  mov dword [rbx + loop_t.n], 0
  xor eax, eax
  ret

; loop_skip(): the rest of the turn is left out: the CPU's clock moves to the turn's end, or to
; Count's match if that comes first (on cycle time): it goes on from there.  AE: at the turn's end.
loop_skip:
  mov rax, [rdi + r4k_t.timer_at]
  cmp rax, r14
  cmova rax, r14
  mov rcx, rax
  sub rcx, [rdi + r4k_t.now]
  jle .ret
  add [rbx + loop_t.skip], rcx
  mov [rdi + r4k_t.now], rax
.ret:
  cmp [rdi + r4k_t.now], r14
  ret

; u32 loop_look(): before the CPU runs: 1: the rest of its turn may be left out (it may have run some
; of it, and have a list now).
loop_look:
  push rsi
  push r13
  sub rsp, 40
  cmp dword [g_idle_off], 0                       ; (-I)
  jne .no
  cmp dword [g_skip_hold], 0                      ; the pipe's work to wait for, on cycle time
  jne .off
  mov eax, [rdi + r4k_t.cp0 + 8*R4K_C0_STATUS]    ; waiting for an interrupt, or for another CPU
  and eax, R4K_SR_BEV | R4K_SR_ERL | R4K_SR_EXL | R4K_SR_IE
  cmp eax, R4K_SR_IE
  jne .off
  cmp byte [rdi + r4k_t.int_req], 0               ; (it leaves at once)
  jne .off
  cmp dword [rdi + r4k_t.ds], 0
  jne .off
  LOOP_KNOWN [rdi + r4k_t.pc]
  jne .unknown
  xor esi, esi                                    ; once round, as fast as it goes: what has changed
.try:                                             ; since the last turn may take it elsewhere
  mov edx, [rbx + loop_t.len + rsi*4]
  and edx, ~LOOP_DEV
  jz .next
  mov rax, r14
  sub rax, [rdi + r4k_t.now]
  cmp rax, rdx
  jl .no                                          ; (no room)
  mov r13, [rdi + r4k_t.stat_exc]
  call loop_keep
  mov rcx, rdi
  call r4k_run
  cmp r13, [rdi + r4k_t.stat_exc]
  jne .off
  TURN_OVER .off
  call loop_same
  test eax, eax
  jnz .back
.next:
  inc esi
  cmp esi, 2
  jae .where
  cmp dword [rbx + loop_t.lwait], 0               ; (a list is better than its other loop)
  jne .try
.where:
  LOOP_KNOWN [rdi + r4k_t.pc]
  je .find
  jmp .off
.back:
  mov [rbx + loop_t.exc], r13
  mov eax, [rbx + loop_t.len + rsi*4]
  call loop_first
  test eax, eax
  js .round
  call loop_again                                 ; its kept list, if nothing it depends on has
  test eax, eax                                   ; changed: no search.  (Only after a time round
  jnz .round                                      ; without an exception: Count's interrupt, due
  cmp dword [g_mt], 0                             ; or not, has been taken)
  jne .find                                       ; (threads: without a list nobody sees a wake-up)
  sub dword [rbx + loop_t.lwait], 1
  jnc .round
  mov dword [rbx + loop_t.lwait], 0
  jmp .find
.unknown:
  mov dword [rbx + loop_t.on], 0
  mov rax, [rdi + r4k_t.stat_exc]
  cmp rax, [rbx + loop_t.exc]
  mov [rbx + loop_t.exc], rax
  jne .no
  cmp dword [rbx + loop_t.wait], 0
  je .find
  dec dword [rbx + loop_t.wait]
  jmp .no
.find:
  mov dword [rbx + loop_t.on], 0
  call loop_find
  test eax, eax
  jz .no
.round:
  mov dword [rbx + loop_t.on], 1
  mov eax, [rbx + loop_t.len]
  shr eax, 31
  xor eax, 1
  jmp .out
.off:
  mov dword [rbx + loop_t.on], 0
  mov rax, [rdi + r4k_t.stat_exc]
  mov [rbx + loop_t.exc], rax
.no:
  xor eax, eax
.out:
  add rsp, 40
  pop r13
  pop rsi
  ret

; loop_first(u32 eax): a loop (cycles, LOOP_DEV) becomes the CPU's last one.  Clobbers rcx
loop_first:
  mov ecx, [rbx + loop_t.len]
  cmp ecx, eax
  je .ret
  mov [rbx + loop_t.len], eax
  mov [rbx + loop_t.len + 4], ecx
.ret:
  ret

; u32 loop_find(): the CPU goes round from where it stands until it is back there, or not after
; LOOP_MAX instructions: 1 when it is back, its state and the memory as they were: loop_t.len[0] then
; has the loop, and loop_t.n its list, if it has one.  (A loop it knows already counts without a
; list.)
loop_find:
  push rsi
  push r12
  push r13
  push r15
  sub rsp, 40
  xor r15d, r15d
  cmp qword [rdi + r4k_t.trace_left], 0           ; (somebody traces)
  jne .out
  cmp dword [g_mt], 0                             ; (threads: one search at a time, its scratch is
  je .alone                                       ; everyone's; while another CPU searches, this
  mov eax, 1                                      ; one doesn't, and tries again later)
  xchg eax, [search_lock]
  test eax, eax
  jnz .out
.alone:
  inc qword [rbx + loop_t.nfind]
  LOOP_KNOWN [rdi + r4k_t.pc]
  setne al
  movzx eax, al
  mov [note_fresh], eax
  mov rax, [rdi + r4k_t.trace_fn]
  mov [rsp + 32], rax
  lea rax, [loop_note]
  mov [rdi + r4k_t.trace_fn], rax
  xor eax, eax
  mov [step_n], eax
  mov [note_len], eax
  mov [note_dev], eax
  mov [note_miss], eax
  mov [note_seen], eax
  mov dword [note_keep], 1
  mov [rbx + loop_t.n], eax
  mov [rbx + loop_t.ln], eax                      ; (its pieces go where the kept list's are)
  mov [note_loop], rbx
  mov qword [note_piece], 1                       ; (none)
  mov rax, [rdi + r4k_t.now]
  mov [note_from], rax
  call loop_keep
  mov r13, [rdi + r4k_t.stat_exc]
  mov r12d, [rbx + loop_t.len]                    ; its last loop, to its end; then so many at a time
  and r12d, ~LOOP_DEV
  jnz .slice
.more:
  mov r12d, LOOP_SLICE
.slice:
  mov rax, r14
  sub rax, [rdi + r4k_t.now]
  cmp rax, r12
  jl .none                                        ; (no room in this turn)
  mov edx, r12d
  call .step
  jne .broken
  TURN_OVER .failed                               ; (it reads the bus clock, or interrupts others)
  cmp dword [note_len], 0
  jne .past
  call loop_same
  test eax, eax
  jnz .back
  cmp dword [note_seen], LOOP_SEEN
  ja .failed
  mov eax, [step_n]
  cmp eax, LOOP_MAX
  jae .failed
  cmp eax, LOOP_ONCE
  jb .more
  cmp dword [note_seen], 0
  jne .more
  jmp .failed
.past:                                            ; loop_note saw it come back, and it has gone on:
  mov rax, [rdi + r4k_t.now]                      ; round to its place again
  sub rax, [note_from]
  xor edx, edx
  div dword [note_len]
  test edx, edx
  jz .there
  mov eax, [note_len]
  sub eax, edx
  mov edx, eax
  mov rcx, r14
  sub rcx, [rdi + r4k_t.now]
  cmp rcx, rdx
  jl .none
  call .step
  jne .broken
  TURN_OVER .failed
.there:
  call loop_same
  test eax, eax
  jz .failed
  jmp .memory
.back:
  mov rax, [rdi + r4k_t.now]
  sub rax, [note_from]
  mov [note_len], eax
.memory:
  mov ecx, [rbx + loop_t.n]                       ; (an even number of pieces)
  test ecx, 1
  jz .even
  mov rax, [rbx + loop_t.va + rcx*8 - 8]
  mov [note_va], rax
  mov rax, [rbx + loop_t.at + rcx*8 - 8]
  call note_new
.even:
  cmp dword [rbx + loop_t.n], 0
  je .failed
  call loop_memory
  test eax, eax
  jz .failed
  mov esi, [note_len]
  cmp dword [note_dev], 0
  je .whole
  or esi, LOOP_DEV
.whole:
  cmp dword [note_miss], 0
  je .loop
  mov dword [rbx + loop_t.n], 0                   ; no list: a loop all the same if it was one before
  cmp esi, [rbx + loop_t.len]
  je .known
  cmp esi, [rbx + loop_t.len + 4]
  je .known
  jmp .failed
.loop:
  mov r8, [step_pc_ptr]                           ; its addresses
  mov r9, [loop_pcs_ptr]
  mov ecx, [step_n]
.pc:
  mov rax, [r8 + rcx*8 - 8]
  mov edx, eax
  shr edx, 2
  and edx, LOOP_PCS - 1
  mov [r9 + rdx*8], rax
  dec ecx
  jnz .pc
  mov eax, [rdi + r4k_t.int_pins]
  mov [rbx + loop_t.pins], eax
  mov dword [rbx + loop_t.life], 0
  test esi, esi
  js .dev
  call loop_save                                  ; (kept for later turns: loop_again)
  jmp .known
.dev:
  mov dword [rbx + loop_t.n], 0                   ; (it runs: no need for a list)
  mov dword [rbx + loop_t.lwait], LOOP_LBACK
.known:
  mov eax, esi
  call loop_first
  mov [rbx + loop_t.exc], r13
  mov r15d, 1
  cmp dword [note_fresh], 0
  je .done
  mov dword [rbx + loop_t.wait], LOOP_REST
  mov dword [rbx + loop_t.back], LOOP_REST
  jmp .done
.failed:                                          ; (if its address was known, not any more)
  inc qword [rbx + loop_t.nfail]
  LOOP_KNOWN [rbx + loop_t.pc]
  jne .fresh
  mov qword [rdx], 0
.fresh:
  cmp dword [note_len], 0                         ; back, but not the same any more
  je .wait
  mov qword [rbx + loop_t.len], 0
.wait:
  mov eax, [rbx + loop_t.back]
  mov ecx, 1
  test eax, eax
  cmovz eax, ecx
  mov [rbx + loop_t.wait], eax
  add eax, eax
  mov ecx, LOOP_BACK
  cmp eax, ecx
  cmova eax, ecx
  mov [rbx + loop_t.back], eax
.broken:
  mov rax, [rdi + r4k_t.stat_exc]
  mov [rbx + loop_t.exc], rax
.none:
  mov dword [rbx + loop_t.n], 0
.done:
  mov eax, [step_n]
  add [rbx + loop_t.nins], rax
  mov rax, [rsp + 32]
  mov [rdi + r4k_t.trace_fn], rax
  mov dword [search_lock], 0
.out:
  mov eax, r15d
  add rsp, 40
  pop r15
  pop r13
  pop r12
  pop rsi
  ret
.step:                                            ; edx cycles, one instruction at a time; ZF clear:
  sub rsp, 40                                     ; an exception came
  mov eax, edx
  mov [rdi + r4k_t.trace_left], rax
  mov rcx, rdi
  call r4k_run
  mov qword [rdi + r4k_t.trace_left], 0
  add rsp, 40
  cmp r13, [rdi + r4k_t.stat_exc]
  ret

; loop_note(r4k_t *rcx, u64 pc rdx, u32 word r8, u64 now r9): the trace hook, before each instruction
; of a search: whether the CPU is back at its first one with every register as it was; if not, the
; memory that the instruction is in, and that it will load from or store to, into the list as it is
; now.  (So a change by another of the host's threads, after this and before loop_memory, shows.)
%assign LOOP_OPS 0                                ; the loads and stores, by bits 31:26
%macro LOOP_OPS_ARE 1-*
  %rep %0
    %assign LOOP_OPS LOOP_OPS | 1 << %1
    %rotate 1
  %endrep
%endmacro
LOOP_OPS_ARE 0x1a, 0x1b                           ; LDL LDR
LOOP_OPS_ARE 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27     ; LB LH LWL LW LBU LHU LWR LWU
LOOP_OPS_ARE 0x28, 0x29, 0x2a, 0x2b, 0x2c, 0x2d, 0x2e           ; SB SH SWL SW SDL SDR SWR
LOOP_OPS_ARE 0x30, 0x31, 0x34, 0x35, 0x37         ; LL LWC1 LLD LDC1 LD
LOOP_OPS_ARE 0x38, 0x39, 0x3c, 0x3d, 0x3f         ; SC SWC1 SCD SDC1 SD
LOOP_ODD        equ 1 << 0x2f | 1 << 0x38 | 1 << 0x3c           ; CACHE SC SCD
LOOP_CP0        equ 1 << R4K_C0_RANDOM | 1 << R4K_C0_COUNT | 1 << R4K_C0_CAUSE
loop_note:
  push rbx
  push rdi
  mov rdi, rcx
  mov rbx, [note_loop]
  cmp dword [note_len], 0                         ; (back: on to its place, loop_find .past)
  jne .ret
  mov r10d, [step_n]
  test r10d, r10d
  jz .first
  cmp rdx, [rbx + loop_t.pc]
  jne .new
  call loop_regs
  test eax, eax
  jz .others
  sub r9, [note_first]
  mov [note_len], r9d
  jmp .ret
.first:
  mov [note_first], r9
  jmp .new
.others:
  inc dword [note_seen]
.new:
  cmp r10d, LOOP_MAX
  jae .ret
  mov r11, [step_pc_ptr]
  mov [r11 + r10*8], rdx
  inc r10d
  mov [step_n], r10d
  mov rax, rdx                                    ; its own piece
  and rax, -LOOP_PIECE
  cmp rax, [note_piece]
  je .op
  mov [note_piece], rax
  mov qword [note_va], 0                          ; (code: kept only from kseg0, kseg1 or xkphys,
  mov r10, rax                                    ; where it is RAM's for good)
  sar r10, 29
  add r10, 4
  cmp r10, 1
  jbe .fixed
  mov r10, rax
  shr r10, 62
  cmp r10d, 2
  je .fixed
  mov dword [note_keep], 0
.fixed:
  and rdx, -4096
  cmp rdx, [rdi + r4k_t.win_va]                   ; (the page the core fetches from; a decoded page
  jne .odd                                        ; begins with its physical address)
  mov rdx, [rdi + r4k_t.win_rec]
  and eax, 4096 - LOOP_PIECE
  add rax, [rdx - R4K_PG_REC]
  cmp rax, [rdi + r4k_t.ram_size]
  jae .odd
  add rax, [rdi + r4k_t.ram]
  call note_add
.op:
  mov r11d, r8d
  shr r11d, 26
  mov rdx, LOOP_OPS
  bt rdx, r11
  jnc .other
  mov edx, r8d                                    ; base + offset
  shr edx, 21
  and edx, 31
  movsx rax, r8w
  add rax, [rdi + r4k_t.regs + rdx*8]
.at:
  cmp byte [rdi + r4k_t.xmode], 0
  jne .va
  cdqe
.va:
  mov rdx, rax
  sar rdx, 29
  add rdx, 4
  cmp rdx, 1
  ja .mapped
  and eax, 0x1fffffff                             ; kseg0, kseg1: RAM below ram_kseg (above,
  cmp rax, [rdi + r4k_t.ram_kseg]                 ; kseg1 is the devices': r4k.inc 4)
  jae .odd
  add rax, [rdi + r4k_t.ram]
  mov qword [note_va], 0
  jmp .add
.mapped:
  mov rdx, rax                                    ; xkphys, cached (C = 3, 4, 5): RAM's for good as well,
  shr rdx, 59                                     ; at its physical address (2026-12-22).  The core's
  sub edx, 0x13                                   ; D-TLB cache need not have it: IRIX's data for each CPU
  cmp edx, 2                                      ; are 1 MiB apart on the IP25, so three of 24 CPUs' go
  ja .cached                                      ; into one slot, and IRIX's idler, which looks at all of
  mov r10, rax                                    ; them, never got a list: an idle machine took a host
  shl r10, 5                                      ; core
  shr r10, 5
  cmp r10, [rdi + r4k_t.ram_size]
  jae .cached
  mov rax, r10
  add rax, [rdi + r4k_t.ram]
  mov qword [note_va], 0
  jmp .add
.cached:                                          ; the rest: where the core's loads and stores look
  mov r10, rax                                    ; (r4k.inc section 11)
  shr r10, 12
  and r10d, R4K_DTLB_N - 1
  shl r10d, R4K_DTLB_SHIFT
  mov rdx, rax
  and rdx, -4096
  or rdx, [rdi + r4k_t.dprobe]
  cmp rdx, [rdi + r4k_t.dtlb + r10]
  je .ram
  or rdx, 1                                       ; (a device's page: its key in host)
  cmp rdx, [rdi + r4k_t.dtlb + r10 + 16]
  je .odd
  jmp .miss
.ram:
  mov rdx, [rdi + r4k_t.dtlb + r10 + 16]
  mov r10, rax                                    ; (looked up again by loop_again)
  and r10, -LOOP_PIECE
  mov [note_va], r10
  add rax, rdx
.add:
  call note_add
.other:
  mov rdx, LOOP_ODD
  bt rdx, r11
  jc .odd
  cmp r11d, 0x13
  je .indexed
  cmp r11d, 0x10                                  ; CP0
  jne .ret
  mov eax, r8d
  shr eax, 21
  and eax, 31
  shr r8d, 11
  and r8d, 31                                     ; the register
  cmp eax, 1
  ja .write
  mov edx, LOOP_CP0                               ; MFC0, DMFC0
  bt edx, r8d
  jc .odd
  cmp r8d, R4K_C0_STATUS                          ; (others than Status: the list isn't kept, as
  je .ret                                         ; loop_again doesn't compare them)
  mov dword [note_keep], 0
  jmp .ret
.write:
  and eax, ~1
  cmp eax, 4                                      ; MTC0, DMTC0
  jne .odd
  cmp r8d, R4K_C0_STATUS
  je .ret
.odd:
  mov dword [note_dev], 1
  jmp .ret
.indexed:                                         ; COP1X: LWXC1, LDXC1, SWXC1, SDXC1 (functions 0, 1,
  mov eax, r8d                                    ; 8, 9): base + index
  and eax, 0x3f & ~9
  jnz .ret
  mov edx, r8d
  shr edx, 21
  and edx, 31
  mov eax, r8d
  shr eax, 16
  and eax, 31
  mov rax, [rdi + r4k_t.regs + rax*8]
  add rax, [rdi + r4k_t.regs + rdx*8]
  mov r11d, 0x31                                  ; (.other: as LWC1)
  jmp .at
.miss:
  mov dword [note_miss], 1                        ; (it is there once the instruction has run)
.ret:
  pop rdi
  pop rbx
  ret

; note_add(void *rax): the piece with this host address into the list, unless it is in it
note_add:
  and rax, -LOOP_PIECE
  mov edx, [rbx + loop_t.n]
.look:
  dec edx
  js note_new
  cmp rax, [rbx + loop_t.at + rdx*8]
  jne .look
  ret
; note_new(void *rax): a piece into the list, its guest address note_va.  Clobbers rcx
note_new:
  mov edx, [rbx + loop_t.n]
  cmp edx, LOOP_LIST
  jae .full
  mov [rbx + loop_t.at + rdx*8], rax
  mov rcx, [note_va]
  mov [rbx + loop_t.va + rdx*8], rcx
  inc dword [rbx + loop_t.n]
  shl edx, 5
  movups xmm0, [rax]
  movups [rbx + loop_t.was + rdx], xmm0
  movups xmm0, [rax + 16]
  movups [rbx + loop_t.was + rdx + 16], xmm0
  ret
.full:
  mov dword [note_miss], 1
  ret

; nap_look(u32 cpu ecx, r4k_t *rdx): after a CPU's turn: g_idle_active, unless the CPU only waited in
; it, for dev_wait's naps (host/b2r.asm).  It did when it went round a loop, or when the kernel
; neither stored nor took an exception but looked at the bus clock (us_delay).  What computes or
; searches without a store is busy (sys/ip17.asm ip17_after), the kernel too: until 2026-12-18 it
; wasn't, and 6.5.22's venice_texActivate, which goes through lists of textures, was slept through:
; 63% of the time that a game with many textures took for its frames (docs/ip19.md "Several CPUs").
; Clobbers rax, rcx, r8, r9.
nap_look:
  imul eax, ecx, cc_t_size
  mov r9, [cc_ptr]
  add rax, r9
  mov r8d, [rax + cc_t.clock]
  mov dword [rax + cc_t.clock], 0
  imul ecx, ecx, loop_t_size
  mov r9, [loops_ptr]
  add r9, rcx
  movzx eax, byte [rdx + r4k_t.wrote]
  mov byte [rdx + r4k_t.wrote], 0
  mov rcx, [rdx + r4k_t.stat_exc]
  cmp rcx, [r9 + loop_t.nexc]
  mov [r9 + loop_t.nexc], rcx
  jne .works
  cmp dword [r9 + loop_t.on], 0
  jne .ret
  test eax, eax
  jnz .works
  cmp byte [rdx + r4k_t.mode], 2
  je .works
  test r8d, r8d
  jnz .ret
.works:
  mov dword [g_idle_active], 1
.ret:
  ret

; u32 ip19_reset_due(): 1: a CPU has written EV_KZRESET: the machine is to be reset (ip19_reset),
; between rounds
ip19_reset_due:
  mov eax, [reset_due]
  ret

; ip19_reset(): the board's part of a reset of the machine: the host has reset the cores
; (r4k_reset).  Every CC, the boards' registers, the bus clock from 0, the IO4, the system
; controller's talk.  On the IP25 the PROM's stack too: until it has memory it uses the page below in
; a data cache, whose lines it fills with zeroes by CACHE.  Here memory is under them (r10kcache.asm),
; and what IRIX left there would be read: "CPU 02/00 has a downrev PROM!" (docs/ip25.md "The PROM").
PROM_STACK25 equ 0xfe000
ip19_reset:
  push rbx
  push rdi
  sub rsp, 40
  mov dword [reset_due], 0
  cmp dword [g_family], FAMILY_IP25
  jne .boards
  mov rdi, [g_ram]
  add rdi, PROM_STACK25
  mov ecx, 4096 / 8
  xor eax, eax
  rep stosq
.boards:
  call boards_reset
  mov rax, [g_node]
  mov dword [rax + node_t.pit + pit_t.host], 0
  mov rax, [rax + node_t.cpu]
  mov rax, [rax + r4k_t.now]
  mov [run_at], rax
  inc qword [run_gen]
  xor ebx, ebx
.cpu:
  lea rax, [g_node]
  mov rcx, [rax + rbx*8]
  call cc_reset
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  call sc_reset
  call io4_reset
  add rsp, 40
  pop rdi
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Threads (-M): a host thread per CPU
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
; With -M (docs/cpu-threads.md, docs/ip19.md "Threads") the CPUs go onto host threads of their own
; once the guest's clock runs on the host's (clock_look; host/b2r.asm switches between rounds).
; Before that the PROMs' delays and calibrations count the CPUs' cycles, and the one thread keeps
; the CPUs level.  From then on the host's time keeps them together: the bus clock, Count and every
; device follow it, and nothing counts a CPU's cycles, so none of the R3000 threads' time keeping
; (sys/mt.asm: own[], the skew) is needed.  The core's rules for threads: r4k.inc section 15.
;
;   the devices  the device lock (g_bdl, sys/mt.asm) around every bus access of a CPU's
;                (mt19_bus_read, mt19_bus_write) and the system thread's ticks and host side
;   pins         node_update_pins posts them from any thread but the CPU's own, and wakes it
;   idle         a CPU that "only waits" (below: loop_look, loop_still) parks: its thread waits on
;                its event, and the system thread looks at it ("Wake-ups" below): its Count reached
;                Compare (ip19_mt_watch, every SYS_WAIT), the memory in its list changed, or pins
;                were posted (ip19_mt_poll).  A CPU that waits without a list runs every PARK_PASSES
;                passes.  A parked CPU's clock moves on a quantum a pass, as an idle CPU's turn does
;                on one thread (loop_skip): CPU 0's is the SCSI's (sys/s1scsi.asm: its commands and
;                bytes take CPU 0's cycles), which with it standing still never finished a command
;                (the first -M boot, 2026-12-17)
;   flushes      the core asks (r4k_ctx_t.flush_req); the system thread holds every CPU at the end
;                of its quantum (ip19_mt_hold) and flushes (r4k_flush)
;   a reset      EV_KZRESET (reset_due): the CPU that wrote it runs no further, the others hold at the
;                end of their quanta (as one thread ends the round), the threads end, and the machine
;                goes on on one thread (host/b2r.asm)
;   the loops    one search at a time (search_lock): loop_find's scratch is everyone's
;
; A thread's park word (park) says where it is; only it moves it, but for PARK_WATCHED: the system
; thread takes a parked CPU's loop_t and r4k_t to run it (lock cmpxchg from PARK_IDLE or
; PARK_POLL), and gives them back; the CPU's thread, woken meanwhile, says so (here19) and waits
; for that before it changes them.
;
; Wake-ups.  IRIX wakes an idle CPU by writing memory that its idle loop looks at, or by an
; interrupt; until 2026-12-18 the one was seen by the system thread's next pass, up to 0.25 ms later,
; and the other woke the CPU's thread.  Whatever waited for another process was 10 to 35 times slower
; than on one thread: two processes and their pipes 215-540 us a round trip instead of 25-40, an X
; round trip some 1,100 instead of 35 (docs/ip19.md "Threads").  Now the system thread is the one
; that runs what is short, at once, and the CPUs' threads run what is long:
;   - between its passes it goes round the parked CPUs' pins and lists without a wait
;     (ip19_mt_poll, some 0.2 us a round), as long as that pays: after a wake-up for watch_len, which
;     grows while the next one comes within WATCH_MAX and shrinks when it doesn't; and only while
;     some CPU runs on its thread, as nobody else writes memory;
;   - it runs a CPU it finds itself, there and then (mt19_stand_in): most wake-ups are over within
;     some thousands of instructions, and a chain of them (a pipe's two ends) needs no other thread;
;   - one that goes on for CALL_SLICES has its thread called, and runs on here until that is there:
;     nothing waits for the host to wake a thread;
;   - meanwhile it looks at the others between slices: one with something of its own to do gets
;     its thread at once.
; A poster of pins leaves them to the system thread while it looks (mt19_looks), else it wakes the
; CPU's thread.
;
; While the system thread doesn't look, whoever writes the memory finds the CPU it wakes (2026-12-19):
; that is IRIX's kernel on another CPU, so a CPU's thread looks itself, after every turn in which its
; CPU was in the kernel, whether what wakes the parked CPUs has changed (mt19_woke), and ends the
; system thread's wait if it has (mt_kick).  Until then such a wake-up was seen with the system
; thread's next pass, and Windows makes 0.5 ms of SYS_WAIT's 0.25: a process that had slept for more
; than 1 ms came 260 us late at the median, 370 to 550 in one case of ten (tools/cputest/arrive.c),
; a game's workers in every frame.
PARK_RUN        equ 0                             ; running, or about to: the system waits for it
PARK_IDLE       equ 1                             ; parked, its list watched
PARK_POLL       equ 2                             ; parked without a list: woken every PARK_POLL passes
PARK_HELD       equ 3                             ; held for the system thread (mt19_hold)
PARK_DONE       equ 4                             ; ended
PARK_WATCHED    equ 5                             ; parked, the system thread looking at it
PARK_GIVEN      equ 6                             ; the system thread stood in, then gave it back:
                                                  ; its thread, woken, takes it (mt19_stand_in)
PARK_MS         equ 1000                          ; a parked thread's longest wait (the system
                                                  ; thread wakes it when there is something)
PARK_PASSES     equ 4                             ; PARK_POLL's wake-up, in the system's passes (1 ms)
WOKEN_SLICE     equ 512                           ; a woken CPU's runs, cycles, until it parks again
WOKEN_SLICES    equ 8                             ; or has run so many of them: then quanta (-q)
CALL_SLICES     equ 16                            ; the system thread, standing in, calls the CPU's
                                                  ; thread after so many,
GIVE_SLICES     equ 512                           ; and gives it the CPU, there or not, after these
; TSC ticks, of some 4 a ns (how long looking goes on: nothing depends on the exact rate)
PASS_TSC        equ 1000000                       ; a pass to the next while it looks (SYS_WAIT),
SOON_TSC        equ 12000                         ; and while a device is at work (3 us)
WATCH_MIN       equ 200000                        ; watch_len's least but 0 (50 us),
WATCH_MAX       equ 4000000                       ; its most, and the gap that makes it grow (1 ms)
THREAD_STACK19  equ 4 << 20                       ; (a reservation)
; a CPU's counts while on threads (mt19_cnt, a line each; logged when they end: ip19_mt_stop)
MC_RUNS         equ 0                             ; quanta run
MC_TMO          equ 8                             ; waits that ended at PARK_MS
MC_TIMER        equ 16                            ; woken: its Count reached Compare,
MC_MEM          equ 24                            ;   its list's memory changed,
MC_POLL         equ 32                            ;   a poll (no list),
MC_PINS         equ 40                            ;   pins posted
MC_GIVE         equ 48                            ; stood in for, then given back to its thread

section .bss
alignb 64
; (read by every CPU's thread at each turn: nothing that is written often shares their lines)
mt19_hold:   resd 1                               ; 1: every CPU thread holds at its quantum's end
mt19_stop:   resd 1                               ; 1: the CPU threads end
mt19_quantum: resd 1                              ; -q's cycles: a thread's run between looks
             alignb 64
mt19_looks:  resd 1                               ; 1: the system thread is looking at the parked CPUs'
                                                  ; pins, or will before it waits
mt19_kicked: resd 1                               ; 1: mt19_woke has ended its wait
             alignb 64
watch_pass:  resd 1                               ; the system thread's passes (ip19_mt_watch)
search_lock: resd 1                               ; loop_find's
             alignb 64
park:        resd MAX_CPUS                        ; PARK_*, by CPU
             alignb 8
threads19:   resq MAX_CPUS                        ; the CPU threads' handles
exitops_ptr: array 256 * MAX_CPUS * 8             ; each CPU's exits by operation (r4k_t.exitop),
                                                  ; added to the context's at the end
             alignb 64
mt19_cnt:    resb 64 * MAX_CPUS                   ; each CPU's MC_* counts
mt19_t0:     resq 1                               ; GetTickCount64 when the threads began
             alignb 64
mt19_napping: resd 1                              ; 1: the system thread naps (ip19_mt_napping)
mt19_napped: resd 1                               ; 1: its last wait was a nap (host/b2r.asm)
mt19_kicks:  resq 1                               ; how often mt19_woke ended its wait (mt19_report)
mt19_whole:  resq 1                               ; how often it looked at the lists whole (cues)
watch_len:   resd 1                               ; how long it looks after a wake-up (ip19_mt_poll)
watch_last:  resq 1                               ; when the last one was,
watch_end:   resq 1                               ; and when it stops looking
pass_due:    resq 1                               ; when its next pass is due, while it looks
pass_soon:   resd 1                               ; 1: a device is at work: it looks until then
             alignb 64
here19:      resd MAX_CPUS                        ; 1: a CPU's thread is awake and waits for the CPU
; what wakes a CPU ("Cues" above mt19_woke)
CUES            equ 64                            ; the shared ones, at most
CUE_VAIN        equ 64                            ; one that changed so often and woke nobody goes
struc cue_t                                       ; a CPU's own:
  .at:       resq 1     ; where it is while the CPU is parked (no_piece: none known),
  .known:    resq 1     ; where the one is that woke it last; 0: none has
             resq 2
  .was:      resb LOOP_PIECE                      ; and what the CPU's list has there
endstruc
             alignb 64
cues:        resb cue_t_size * MAX_CPUS           ; (a line each)
cue_n:       resd 1                               ; the shared ones: how many,
             alignb 64
cue_at:      resq CUES                            ; where they are,
cue_was:     resb CUES * LOOP_PIECE               ; what was there at the last look at the lists,
cue_vain:    resb CUES                            ; and how often one changed and woke nobody
no_piece:    resb LOOP_PIECE                      ; (zeros, and they stay)
%if cue_t_size != 64 || LOOP_PIECE != 32
  %error "cues are 32-byte pieces, a CPU's in a line of its own"
%endif
section .rdata
section .text

; The write gatherers.  On one thread a store to the CPU's write gatherer goes into the pipe's FIFO as
; it is made.  On threads that took the device lock, and handed the pipe's thread one word, for each
; store, some 80,000 in a frame of a game's: 22 ns each more than on one thread, and all that draws
; took twice as long (2026-12-18, docs/ip19.md "Threads").  So here the gatherer gathers: the CPU's
; own thread keeps its stores in r4k_t.post_data, without the lock, and gives them to the FIFO together
; (wg_out):
;   - at a flush command (the command's low byte 0xff, "send what you have"), as the hardware does; but a
;     program's only once WG_MAX / 2 are in it (wg_flush, below);
;   - when WG_MAX are in it;
;   - when the CPU goes from a program to the kernel (the core: r4k.inc 12);
;   - before every other bus access of the CPU's: so they go with the WGDST they were made with, and
;     come before what the CPU tells the adapter itself, or asks it;
;   - when the CPU's thread comes out of the core: at each quantum's end, and before it parks, holds
;     or ends (WG_OUT).
; The hardware's holds less, 128 bytes, but for as long as it likes: what must have come out by some
; point the software flushes, and IRIX does before a process that draws may leave the CPU
; (VENICEunmapgfx, gfx_flow_flush_my_wg, venice_deact_pcx: the command 0xff, then EV_WGCOUNT read
; until it is 0).  So no word is later here, by the guest's order of things, than it may be there;
; and none waits longer than a quantum, 16 us.
;
; Since 2026-12-19 the core's blocks put a program's stores in there themselves (posted stores, r4k.inc
; 12: the CPU's r4k_t.post_*, set in ip19_mt_start).  Until then each was a call through the core to
; mt19_bus_write, 2 ms of a game's 12 in a frame (350,000 words).
;
; A program's flush (wg_flush).  OpenGL ends each run of vertices with one: a game's gave what it had
; 3,860 times in a frame, 90 words each, and each time costs both threads the cache lines they share.
; The word that says "send" promises nothing by itself: the program can't see the pipe without asking a
; register (the gatherer goes out first) or the kernel (so it does there), nor can another process have
; the pipe before this CPU has been in the kernel.  So the flush of a program waits for WG_MAX / 2 words,
; for the end of the quantum at most; the kernel's own go at once.  And it waits for nobody: while
; somebody else has the device lock, the words stay for the next flush, as long as there is room.

; int wg_flush(node_t *rcx): r4k_t.post_fn, and what a flush command does: the CPU's write gatherer goes to
; the pipe (wg_hand), but for a few words of a program's.  0.  Clobbers the volatile registers.
wg_flush:
  mov r8, [rcx + node_t.cpu]
  mov edx, [r8 + r4k_t.post_n]
  cmp edx, WG_MAX
  jae wg_hand
  mov eax, [r8 + r4k_t.cp0 + 8*R4K_C0_STATUS]
  and eax, R4K_SR_KSU | R4K_SR_ERL | R4K_SR_EXL
  cmp eax, 2 << R4K_SR_KSU_SHIFT                  ; user mode
  jne wg_hand
  cmp edx, WG_MAX / 2
  jb .later
  push rbx
  push rbp
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32
  mov rbx, rcx
  lea rcx, [g_bdl]
  call TryAcquireSRWLockExclusive
  test al, al
  jnz wg_hand.locked
  mov rsp, rbp
  pop rbp
  pop rbx
.later:
  xor eax, eax
  ret

; void wg_hand(node_t *rcx): what is in the CPU's write gatherer goes to the pipe, and a lone store to a
; register's high word to the register (cc_t.sd_*).  From the CPU's own thread, or the system thread's
; standing in for it, not holding the device lock.  0.  (The core's stack isn't always aligned at a
; callback: this aligns it.)
wg_hand:
  push rbx
  push rbp
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32
  mov rbx, rcx
  lea rcx, [g_bdl]
  call AcquireSRWLockExclusive
.locked:                                          ; (wg_flush)
  call wg_out
  CC_OF rax, rbx
  cmp qword [rax + cc_t.sd_pa], 0
  je .nosd
  mov rcx, rbx
  call sd_flush
.nosd:
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  xor eax, eax
  mov rsp, rbp
  pop rbp
  pop rbx
  ret

; wg_out(node_t *rbx): holding the lock: what is in the gatherer goes to the pipe.  (A lone store to a
; register's high word that waits then is older than all of it: first.)  Clobbers the volatile
; registers.
wg_out:
  CC_OF rcx, rbx
  mov rax, [rbx + node_t.cpu]
  mov edx, [rax + r4k_t.post_n]
  test edx, edx
  jz .ret
  cmp qword [rcx + cc_t.sd_pa], 0
  jne .lone
.go:
  mov dword [rax + r4k_t.post_n], 0
  mov r8, [rcx + cc_t.wgdst]
  lea rcx, [rax + r4k_t.post_data]
  jmp fcg_store_n                                 ; (tail call: the stores, n, WGDST)
.lone:
  sub rsp, 40
  mov rcx, rbx
  call sd_flush
  add rsp, 40
  CC_OF rcx, rbx
  mov rax, [rbx + node_t.cpu]
  mov edx, [rax + r4k_t.post_n]
  jmp .go
.ret:
  ret

; WG_OUT [node in rsi]: the CPU's thread is out of the core: nothing stays in its gatherer, and no
; register's high word waits
%macro WG_OUT 0
  CC_OF rax, rsi
  mov rcx, [rsi + node_t.cpu]
  mov ecx, [rcx + r4k_t.post_n]
  or rcx, [rax + cc_t.sd_pa]
  jz %%none
  mov rcx, rsi
  call wg_hand
%%none:
%endmacro

; The CC's own registers.  IRIX reads the bus clock twice in every system call (its accounts of each
; thread's time: ktimer_switch), and moves CEL in many; each CPU does it at its own CC, so on the
; machine no CPU waits for another.  Here each took the device lock until 2026-12-18, and whoever
; found it taken slept some 16 us on the host: with 22 processes making system calls a call took 20
; times as long as with one (docs/ip19.md "Threads").  So those that IRIX uses all the time go without
; it (mt19_bus_read, mt19_bus_write):
;   - the bus clock, from the host's clock (dev_now).  On the machine it is one clock for all the CPUs,
;     and IRIX takes it so: a time that another CPU has noted must not be ahead of what this one reads.
;     So what is read is the time, never more: a CPU that reads it twice within a tick of the host's
;     clock (0.1 us) waits for the next (cc_t.rtc_seen), where the one thread adds 1.  When the
;     comparator's time has come, or the device clock is far behind (dev_update moves it a step at a
;     time), the device lock's way takes over;
;   - EV_SPNUM, EV_CEL, EV_HPIL, and EV_CEL's and EV_CIPL0's writes: the CPU's own.  Others only set
;     levels (ip19_int), and post that (node_post);
;   - the first half of a sd to any of the CC's registers, which is only kept (cc_t.sd_*), if the write
;     gatherer is empty.
; None of these registers is the graphics adapter's, so what is in the write gatherer may stay there.
EV_SPNUM        equ 0x008                         ; (offsets from 0x18000000)
EV_HPIL         equ 0x820
EV_CEL          equ 0x828
EV_CIPL0        equ 0x830
EV_RTC          equ 0x20000

; int mt19_bus_read(node_t *rcx, u64 pa rdx, u32 nwords r8d, u32 *dst r9) and
; int mt19_bus_write(node_t *rcx, u64 pa rdx, u32 data r8d, u32 be r9d, u64 cycle): the core's bus
; callbacks with -M: node_bus_read and node_bus_write under the device lock, what is in the CPU's
; write gatherer first; a store to the gatherer goes into it, and the registers above go without the
; lock.  (The core's stack isn't always aligned at a callback: these align it.)
mt19_bus_read:
  lea rax, [rdx - 0x18000000]
  cmp rax, EV_RTC + 8
  jae .bus
  CC_OF r10, rcx
  cmp qword [r10 + cc_t.sd_pa], 0                 ; (a register's high word waits: that first)
  jne .bus
  and eax, ~7
  cmp eax, EV_RTC
  je .rtc
  cmp eax, EV_CEL
  je .cel
  cmp eax, EV_HPIL
  je .hpil
  cmp eax, EV_SPNUM
  jne .bus
  mov eax, [r10 + cc_t.spnum]
  jmp .value
.cel:
  mov eax, [r10 + cc_t.cel]
  jmp .value
.hpil:
  mov r11, [r10 + cc_t.ip + 8]
  test r11, r11
  jz .hpil0
  bsr rax, r11
  add eax, 64
  jmp .value
.hpil0:
  mov r11, [r10 + cc_t.ip]
  xor eax, eax
  test r11, r11
  jz .value
  bsr rax, r11
.value:                                           ; rax: the doubleword
  cmp r8d, 1
  ja .both
  test edx, 4
  jnz .low
  shr rax, 32
.low:
  mov [r9], eax
  mov eax, BOARD_IO_EXTRA
  ret
.both:
  mov [r9 + 4], eax
  shr rax, 32
  mov [r9], eax
  mov eax, BOARD_IO_EXTRA
  ret
.rtc:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push rbp
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12, r9
.again:
  call dev_now
  cmp rax, -1
  je .lock
  sub rax, [rtc_c0]                               ; (ip19_rtc)
  mul qword [rtc_mul]
  shrd rax, rdx, 32
  add rax, [rtc_r0]
  CC_OF r10, rbx
  cmp rax, [r10 + cc_t.rtc_seen]
  jbe .wait
  mov rcx, [r10 + cc_t.cmp_seen]                  ; the comparator (cmp_look): ticks from its last look
  mov edx, [r10 + cc_t.cmp]                       ; to a match (0: 2^32), and since
  sub edx, ecx
  jz .have
  mov r8, rax
  sub r8, rcx
  jbe .have
  cmp rdx, r8
  jbe .lock
.have:
  mov [r10 + cc_t.rtc_seen], rax
  mov rdx, rsi
  mov r8d, edi
  mov r9, r12
  mov rsp, rbp
  pop rbp
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  jmp .value
.wait:
  pause
  jmp .again
.bus:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push rbp
  mov rbp, rsp
  and rsp, -16
  sub rsp, 32
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12, r9
.lock:
  lea rcx, [g_bdl]
  call AcquireSRWLockExclusive
  call wg_out
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  mov r9, r12
  call node_bus_read
  mov r13, rax
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  mov rax, r13
  mov rsp, rbp
  pop rbp
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
mt19_bus_write:
  lea rax, [rdx - 0x18300000]
  cmp rax, 0x10000
  jae .own
  mov r9, [rcx + node_t.cpu]                      ; (the interpreter's, behind a block's)
  mov r11d, [r9 + r4k_t.post_n]
  mov [r9 + r11*8 + r4k_t.post_data], eax
  mov [r9 + r11*8 + r4k_t.post_data + 4], r8d
  inc r11d
  mov [r9 + r4k_t.post_n], r11d
  and eax, WG_FLUSH
  cmp eax, WG_FLUSH
  je wg_flush
  cmp r11d, WG_MAX
  jae wg_hand
  xor eax, eax
  ret
.own:
  lea rax, [rdx - 0x18000000]                     ; the CC's own registers
  cmp rax, 0x1000
  jae .bus
  cmp r9d, 15
  jne .bus
  CC_OF r10, rcx
  test edx, 4
  jnz .second
  cmp qword [r10 + cc_t.sd_pa], 0
  jne .bus
  mov r11, [rcx + node_t.cpu]
  cmp dword [r11 + r4k_t.post_n], 0               ; (wg_out takes a half that waits for older than the
  je .keep                                        ; gatherer's stores: they go out first, with the
  cmp eax, EV_CEL                                 ; WGDST they have)
  je .keep
  cmp eax, EV_CIPL0
  jne .bus
.keep:
  mov [r10 + cc_t.sd_hi], r8d                     ; a sd's first half
  mov [r10 + cc_t.sd_pa], rdx
  xor eax, eax
  ret
.second:
  lea r11, [rdx - 4]
  cmp r11, [r10 + cc_t.sd_pa]
  jne .bus
  cmp eax, EV_CEL + 4
  je .cel
  cmp eax, EV_CIPL0 + 4
  jne .bus
  mov qword [r10 + cc_t.sd_pa], 0                 ; EV_CIPL0: a level cleared
  mov eax, r8d
  shr eax, 6
  and eax, 1
  mov r9, rcx
  mov ecx, r8d
  mov edx, 1
  shl rdx, cl                                     ; (mod 64)
  not rdx
  lock and [r10 + cc_t.ip + rax*8], rdx
  mov rcx, r9
  jmp .pins
.cel:
  mov qword [r10 + cc_t.sd_pa], 0
  and r8d, 127
  xchg [r10 + cc_t.cel], r8d                      ; (a fence: then the levels, ip19_int)
.pins:
  call node_update_pins                           ; (this is the CPU's own thread: to the core)
  xor eax, eax
  ret
.bus:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push rbp
  mov rbp, rsp
  mov r14, [rbp + 7*8 + 8 + 32]                   ; the 5th argument: past the pushes, the return
  and rsp, -16                                    ; address and the caller's 32 bytes
  sub rsp, 48
  mov rbx, rcx
  mov rsi, rdx
  mov edi, r8d
  mov r12d, r9d
  lea rcx, [g_bdl]
  call AcquireSRWLockExclusive
  call wg_out
  mov rcx, rbx
  mov rdx, rsi
  mov r8d, edi
  mov r9d, r12d
  mov [rsp + 32], r14
  call node_bus_write
  mov r13, rax
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  mov rax, r13
  mov rsp, rbp
  pop rbp
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; DWORD ct_thread(u64 cpu rcx): a CPU's thread.  Each pass: the stop, the hold, the context's news
; (r4k_sync), posted pins (mt_pins); then, as cpu_to on one thread, whether the CPU only waits -
; parked if so - or a quantum's run.  rdi, rbx and r14 as "A CPU that only waits" has them: the
; CPU's r4k_t, its loop_t, the quantum's end.
;
; A CPU woken from its park runs WOKEN_SLICE cycles at a time, looked at after each, for its first
; WOKEN_SLICES runs: most wake-ups are its timer's, IRIX's clock (counter_intr, clock()) runs, and
; the CPU is back in its idle loop well inside a quantum; the rest of a quantum would only go round
; that loop.  An idle 24-CPU Onyx ran 5,600 instructions a tick with whole quanta (2026-12-17).
; A host with fewer processors than the guest keeps busy (2026-12-18).  Windows lets a thread that
; computes have its processor for some 15 to 30 ms when others wait for one, so whatever a CPU that
; computes doesn't need itself waited that long: with 24 CPUs busy on 16 of the host's processors a
; disk read took 19 ms instead of 0.3, and the clock's CPU missed 6% of its ticks.  So the system
; thread, which has the devices and wakes the CPUs, goes before every CPU's thread (its priority:
; ip19_mt_start), and a CPU's thread gives way about once a millisecond (GIVE_WAY quanta) to
; whoever waits for this processor: some 0.2 us when nobody does; less often while that is another
; program (sys/mt.asm mt_give).
;
; A program that waits for another CPU (2026-12-19): its CPU doesn't park at once, its thread looks at
; the list itself, for SPIN_TSC of waiting at most since memory last ended a wait.  The processes
; of a parallel program spin on a word at the end of each loop until the last of them is there
; (MIPSpro's -mp, usset's locks).  A parked CPU sees that word with the system thread's next pass
; if that doesn't look just then ("Wake-ups": not when the last one was over 1 ms ago): with pieces
; of 1 ms between two such ends 4 to 12 CPUs waited 240 to 530 us more at each than with a loop
; that counts, which the emulator lets go round.  A CPU that has parked after all gets its thread when
; that memory changes (ip19_mt_poll).  IRIX's own loops park at once, above all the idle ones: the
; system thread runs their short wake-ups itself.
GIVE_WAY        equ 32                            ; (a quantum takes some 30 us)
SPIN_TSC        equ 16000000                      ; TSC ticks, of some 4 a ns: 4 ms
ct_thread:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov r15d, ecx
  mov dword [rsp + 40], 0                         ; slices left (.woken)
  mov dword [rsp + 44], GIVE_WAY                  ; quanta until it gives way
  mov qword [rsp + 32], 0                         ; from when it may (mt_give)
  lea rax, [g_node]
  mov rsi, [rax + r15*8]                          ; node
  mov rdi, [rsi + node_t.cpu]                     ; r4k_t
  imul ebx, r15d, loop_t_size
  mov rax, [loops_ptr]
  add rbx, rax                                    ; loop_t
  lea r12, [park]
  lea r12, [r12 + r15*4]                          ; its park word
  mov qword [rbx + loop_t.wend], 0
  mov qword [rbx + loop_t.wleft], SPIN_TSC
.loop:
  WG_OUT
  cmp dword [mt19_stop], 0
  jne .end
  mov eax, [mt19_hold]
  or eax, [reset_due]
  jnz .hold
  mov rcx, rdi
  call r4k_sync
  mov rcx, rsi
  call mt_pins
  mov eax, [mt19_quantum]
  mov r14, [rdi + r4k_t.now]
  add r14, rax
  cmp dword [rbx + loop_t.n], 0                   ; it stands in its idle loop: anything new?
  je .look
  call loop_still
  test eax, eax
  jnz .idle
.look:
  call loop_look
  test eax, eax
  jz .run
  mov r13d, PARK_POLL
  cmp dword [rbx + loop_t.n], 0
  je .park
.idle:
  mov r13d, PARK_IDLE
  IN_PROGRAM                                      ; a program waits: not yet
  jne .park
  rdtsc
  shl rdx, 32
  or rax, rdx
  mov rcx, [rbx + loop_t.wend]
  test rcx, rcx
  jnz .waits
  mov rcx, [rbx + loop_t.wleft]
  add rcx, rax
  mov [rbx + loop_t.wend], rcx
.waits:
  cmp rax, rcx
  jae .waited
  pause
  dec dword [rsp + 44]                            ; (each time round counts: it gives way every few
  jnz .loop                                       ; us)
  jmp .give
.waited:
  mov qword [rbx + loop_t.wend], 0
  mov qword [rbx + loop_t.wleft], 0
.park:
  WG_OUT
  cmp r13d, PARK_IDLE
  jne .parks
  call cue_park
.parks:
  mov [r12], r13d
  mfence                                          ; (then the stop, the hold and the pins: a post
  cmp dword [mt19_stop], 0                        ; or a hold from now on sets the event, or sees
  jne .unpark                                     ; this; ip19_mt_hold sets the hold, then looks)
  mov eax, [mt19_hold]
  or eax, [reset_due]
  jnz .unpark
  cmp dword [rsi + node_t.pins_dirty], 0
  jne .unpark
  mov rcx, [rsi + node_t.event]
  mov edx, PARK_MS
  call WaitForSingleObject
  cmp eax, 0x102                                  ; (WAIT_TIMEOUT: counted)
  jne .unpark
  mov eax, r15d
  shl eax, 6
  lea rcx, [mt19_cnt]
  inc qword [rcx + rax + MC_TMO]
.unpark:
  mov eax, [r12]                                  ; (IDLE, POLL or GIVEN: the system thread, standing
  cmp eax, PARK_WATCHED                           ; in, may have parked it again as the other kind,
  je .busy                                        ; or given it back)
  mov ecx, PARK_RUN
  lock cmpxchg [r12], ecx
  je .woken
.busy:
  lea rax, [here19]                               ; (PARK_WATCHED: the system thread has it, and
  mov dword [rax + r15*4], 1                      ; gives it when it sees this)
  pause
  jmp .unpark
.woken:
  lea rax, [here19]
  mov dword [rax + r15*4], 0
  mov dword [rsp + 40], WOKEN_SLICES
  cmp dword [mt19_napping], 0                     ; (the system thread naps: it goes round at once,
  je .loop                                        ; the device clock with it; one kick a nap)
  xor eax, eax
  xchg eax, [mt19_napping]
  test eax, eax
  jz .loop
  mov rcx, [mt_kick]
  call SetEvent
  jmp .loop
.run:
  mov rcx, [rbx + loop_t.wend]                    ; (an interrupt came into a program's wait: what is
  test rcx, rcx                                   ; left of it)
  jz .runs
  rdtsc
  shl rdx, 32
  or rax, rdx
  xor edx, edx
  sub rcx, rax
  cmovs rcx, rdx
  mov [rbx + loop_t.wleft], rcx
  mov [rbx + loop_t.wend], rdx
.runs:
  cmp dword [reset_due], 0                        ; (EV_KZRESET written in one of loop_look's runs:
  jne .loop                                       ; TURN_OVER)
  mov rdx, r14
  sub rdx, [rdi + r4k_t.now]
  jle .loop
  cmp dword [rsp + 40], 0                         ; (just woken: a slice)
  je .quantum
  dec dword [rsp + 40]
  mov eax, WOKEN_SLICE
  cmp rdx, rax
  cmova rdx, rax
.quantum:
  mov dword [rbx + loop_t.n], 0                   ; (a list is for where the CPU stood)
  mov eax, r15d
  shl eax, 6
  lea rcx, [mt19_cnt]
  inc qword [rcx + rax + MC_RUNS]
  mov rcx, rdi
  call r4k_run
  cmp rsi, [scc_waits]                            ; (a serial port's interrupt waits until this CPU has
  je .scc                                         ; gone on)
.scc_seen:
  IN_PROGRAM                                      ; has it been in the kernel?  (An exception, or it
  setne cl                                        ; was there when the turn began, or is now)
  movzx ecx, cl
  mov eax, [rbx + loop_t.know]
  mov [rbx + loop_t.know], ecx
  or eax, ecx
  mov rcx, [rdi + r4k_t.stat_exc]
  sub rcx, [rdi + r4k_t.stat_refill]              ; (a refill done natively runs none of the kernel)
  mov rdx, [rbx + loop_t.kexc]
  mov [rbx + loop_t.kexc], rcx
  sub rcx, rdx
  or rcx, rax
  jz .ran
  cmp dword [mt19_looks], 0
  jne .ran
  call mt19_woke
.ran:
  CPU_HOLD
  dec dword [rsp + 44]
  jnz .loop
.give:
  mov dword [rsp + 44], GIVE_WAY
  mov rcx, [rsp + 32]
  call mt_give
  mov [rsp + 32], rax
  jmp .loop
.scc:
  lea rcx, [g_bdl]
  call AcquireSRWLockExclusive
  mov rcx, [g_node]
  call ip19_rtc
  mov rcx, rax
  call scc_tick
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  jmp .scc_seen
.hold:
  mov dword [r12], PARK_HELD
  mfence
.held:
  cmp dword [mt19_stop], 0
  jne .end
  mov eax, [mt19_hold]
  or eax, [reset_due]
  jz .unheld
  mov rcx, [rsi + node_t.event]
  mov edx, PARK_MS
  call WaitForSingleObject
  jmp .held
.unheld:
  mov dword [r12], PARK_RUN
  mfence
  jmp .loop
.end:
  mov dword [r12], PARK_DONE
  xor eax, eax
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; int ip19_mt_start(u32 quantum ecx): from the main thread, between rounds: every CPU onto a thread
; of its own; the main thread is the system thread from here on (host/b2r.asm).  0, or -1 if a
; thread couldn't be made (those made never ran).  Every decoded page and block goes first
; (r4k_flush, 2026-12-18: the one thread's blocks have forms that threads may not run, r4kjit.asm
; KJ_MT); the flush moves pgen, which the context's mt (r4k_threads) needs anyway: the one thread
; kept only the attached CPU's translation cache right (cpu_to), so every CPU's starts empty
; (r4k_sync).  Each CPU counts its exits in an array of its own.
ip19_mt_start:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov [mt19_quantum], ecx
  mov dword [mt19_stop], 0
  mov dword [mt19_hold], 0
  mov dword [search_lock], 0
  mov dword [turn_cpu], -1                        ; (yield: nobody's turn)
  mov dword [yielded], 0
  call cues_none
  mov rcx, [g_r4k_ctx]
  call r4k_flush
  mov rcx, [g_r4k_ctx]
  mov edx, 1
  call r4k_threads
  xor ebx, ebx
.prep:
  lea rax, [g_node]
  mov rsi, [rax + rbx*8]
  xor ecx, ecx
  xor edx, edx                                    ; auto-reset
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [rsi + node_t.event], rax
  mov rdi, [rsi + node_t.cpu]
  lea rax, [mt19_bus_read]
  mov [rdi + r4k_t.bus_read], rax
  lea rax, [mt19_bus_write]
  mov [rdi + r4k_t.bus_write], rax
  mov rax, rbx
  shl rax, 11                                     ; (256 qwords)
  mov rcx, [exitops_ptr]
  add rax, rcx
  mov [rdi + r4k_t.exitop], rax
  lea rax, [park]
  mov dword [rax + rbx*4], PARK_RUN
  lea rax, [here19]
  mov dword [rax + rbx*4], 0
  CC_OF rcx, rsi
  mov rax, [rtc_last]
  mov [rcx + cc_t.rtc_seen], rax
  lea rax, [wg_flush]                             ; its blocks' stores into the gatherer ("The write
  mov [rdi + r4k_t.post_fn], rax                  ; gatherers")
  mov dword [rdi + r4k_t.post_n], 0
  mov dword [rdi + r4k_t.post_max], WG_MAX
  mov dword [rdi + r4k_t.post_mask], WG_FLUSH
  mov dword [rdi + r4k_t.post_key], WG_FLUSH
  mov qword [rdi + r4k_t.post_pa], 0x18300000
  inc ebx
  cmp ebx, [g_ncpus]
  jb .prep
  push rdi                                        ; (the counts afresh; the time)
  lea rdi, [mt19_cnt]
  xor eax, eax
  mov ecx, 64 * MAX_CPUS / 8
  rep stosq
  pop rdi
  mov dword [watch_pass], 0
  mov dword [mt19_napping], 0
  mov dword [mt19_napped], 0
  mov dword [mt19_looks], 0
  mov dword [watch_len], 0
  xor ecx, ecx
  xor edx, edx                                    ; auto-reset
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  mov [mt_kick], rax
  call GetTickCount64
  mov [mt19_t0], rax
  mov dword [g_mt], 1                             ; node_update_pins posts from now on
  call mt_place_cores                             ; (and then ip19_mt_watch)
  call GetCurrentThread                           ; (before the CPUs' threads: ct_thread)
  mov rcx, rax
  mov edx, 2                                      ; THREAD_PRIORITY_HIGHEST
  call SetThreadPriority
  xor ebx, ebx
.make:
  lea rax, [g_node]
  mov rsi, [rax + rbx*8]
  xor ecx, ecx
  mov edx, THREAD_STACK19
  lea r8, [ct_thread]
  mov r9, rbx
  mov dword [rsp + 32], 0x10004                   ; CREATE_SUSPENDED | STACK_SIZE_PARAM_IS_A_RESERVATION
  lea rax, [rsi + node_t.tid]
  mov [rsp + 40], rax
  call CreateThread
  test rax, rax
  jz .fail
  lea rcx, [threads19]
  mov [rcx + rbx*8], rax
  inc ebx
  cmp ebx, [g_ncpus]
  jb .make
  xor ebx, ebx
.go:
  lea rax, [threads19]
  mov rcx, [rax + rbx*8]
  call ResumeThread
  inc ebx
  cmp ebx, [g_ncpus]
  jb .go
  lea rcx, [threads19]                            ; (-z samples each of them from here on)
  lea rdx, [park]
  mov r8d, ebx
  call prof_threads
  xor eax, eax
.out:
  add rsp, 64
  pop rdi
  pop rsi
  pop rbx
  ret
.fail:
  mov eax, -1
  jmp .out

; void ip19_mt_stop(): from the system thread, not holding the device lock: the CPU threads end and
; are waited for; every CPU is the one thread's again (the board's bus callbacks, the context's
; exit counts, pins posted at the end, its translation cache afresh, run_gen moved for cpu_to).
; Their clocks are level again, at the latest of them, and so is run_at: the one thread runs each
; CPU up to the same cycle (cpu_to), and one far ahead doesn't run until the others get there -
; threads leave them far apart (a running CPU's clock races, a parked one's moves a quantum a
; pass).  The first reset from threads (2026-12-17) had a PROM that found 2 CPUs of 4, made CPU 1
; the boot master, and timed out on every SCSI target: CPU 0, far ahead, stood still, and the SCSI
; counts its cycles.  Nothing without threads.
ip19_mt_stop:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  cmp dword [g_mt], 0
  je .out
  xor r8d, r8d                                    ; (-z: none of them any more)
  call prof_threads
  mov dword [mt19_stop], 1
  mfence
  xor ebx, ebx
.kick:
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  mov rcx, [rax + node_t.event]
  call SetEvent
  inc ebx
  cmp ebx, [g_ncpus]
  jb .kick
  mov ecx, [g_ncpus]
  lea rdx, [threads19]
  mov r8d, 1                                      ; all of them
  mov r9d, 30000                                  ; (ms)
  call WaitForMultipleObjects
  call GetCurrentThread                           ; (as ever on one thread)
  mov rcx, rax
  xor edx, edx
  call SetThreadPriority
  call mt_place
  lea rcx, [g_bdl]                                ; (no pipe's thread is at the devices then:
  call AcquireSRWLockExclusive                    ; mt_pipe_msgs)
  mov dword [g_mt], 0
  lea rcx, [g_bdl]
  call ReleaseSRWLockExclusive
  mov rcx, [g_r4k_ctx]
  xor edx, edx
  call r4k_threads
  mov rax, [g_r4k_ctx]
  inc qword [rax + r4k_ctx_t.pgen]
  xor r12d, r12d                                  ; the latest clock
  xor ebx, ebx
.max:
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  mov rax, [rax + node_t.cpu]
  mov rax, [rax + r4k_t.now]
  cmp rax, r12
  cmova r12, rax
  inc ebx
  cmp ebx, [g_ncpus]
  jb .max
  mov [run_at], r12
  xor ebx, ebx
.cpu:
  lea rax, [threads19]
  mov rcx, [rax + rbx*8]
  call CloseHandle
  lea rax, [g_node]
  mov rsi, [rax + rbx*8]
  mov rdi, [rsi + node_t.cpu]
  mov [rdi + r4k_t.now], r12
  lea rax, [node_bus_read]
  mov [rdi + r4k_t.bus_read], rax
  lea rax, [node_bus_write]
  mov [rdi + r4k_t.bus_write], rax
  mov rax, R4K_POST_NONE                          ; (its thread has emptied the gatherer: WG_OUT; what
  mov [rdi + r4k_t.post_pa], rax                  ; its translation cache says of the window goes, as
  mov rcx, rdi                                    ; pgen has moved)
  call r4k_sync
  mov rcx, [g_r4k_ctx]                            ; its exits into the context's
  mov rdx, rbx
  shl rdx, 11
  mov r8, [exitops_ptr]
  add rdx, r8
  xor eax, eax
.op:
  mov r8, [rdx + rax*8]
  add [rcx + r4k_ctx_t.jit_exitop + rax*8], r8
  mov qword [rdx + rax*8], 0
  inc eax
  cmp eax, 256
  jb .op
  lea rax, [rcx + r4k_ctx_t.jit_exitop]
  mov [rdi + r4k_t.exitop], rax
  mov rcx, rdi
  call r4k_sync                                   ; (mt off; its translation cache empty)
  mov rcx, rsi
  call mt_pins
  mov dword [rsi + node_t.tid], 0
  mov rcx, [rsi + node_t.event]
  call CloseHandle
  mov qword [rsi + node_t.event], 0
  CC_OF rcx, rsi
  mov rax, [rcx + cc_t.rtc_seen]
  cmp rax, [rtc_last]
  jbe .clock
  mov [rtc_last], rax
.clock:
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  inc qword [run_gen]
  mov dword [mt19_napping], 0
  mov rcx, [mt_kick]
  call CloseHandle
  mov qword [mt_kick], 0
  call mt19_report
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; mt19_report(): ip19_mt_stop's line in the log: the time on threads, the system thread's passes, the
; CPUs' wake-ups by what woke them (mt19_cnt, all CPUs'), the waits that timed out, the quanta run,
; the searches for a loop that a CPU waits in (loop_find)
mt19_report:
  push rbx
  push rsi
  sub rsp, 88                                     ; (the seven sums at 32)
  xor eax, eax
  xor ecx, ecx
.zero:
  mov [rsp + 32 + rcx*8], rax
  inc ecx
  cmp ecx, 7
  jb .zero
  xor ebx, ebx
.cpu:
  mov eax, ebx
  shl eax, 6
  lea rsi, [mt19_cnt]
  add rsi, rax
  xor ecx, ecx
.field:
  mov rax, [rsi + rcx*8]
  add [rsp + 32 + rcx*8], rax
  inc ecx
  cmp ecx, 7
  jb .field
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  LOG "b2r: -M: back on one thread after "
  call GetTickCount64
  sub rax, [mt19_t0]
  LOG DEC rax, " ms: the system thread's passes ", DEC dword [watch_pass], \
      "; CPUs woken by their timers ", DEC qword [rsp + 32 + MC_TIMER], ", by memory ", \
      DEC qword [rsp + 32 + MC_MEM], " (for which its wait ended ", DEC qword [mt19_kicks], \
      ", the lists looked at whole ", DEC qword [mt19_whole], "), by polls ", \
      DEC qword [rsp + 32 + MC_POLL], ", by pins ", DEC qword [rsp + 32 + MC_PINS], \
      "; given to their threads ", DEC qword [rsp + 32 + MC_GIVE], "; waits that timed out ", \
      DEC qword [rsp + 32 + MC_TMO], "; quanta run ", DEC qword [rsp + 32 + MC_RUNS], \
      "; placed anew ", DEC dword [place_moves]
  xor eax, eax                                    ; the searches, all CPUs' (the one thread's too)
  mov [rsp + 32], rax
  mov [rsp + 40], rax
  mov [rsp + 48], rax
  mov rcx, [loops_ptr]
  mov edx, [g_ncpus]
.find:
  mov rax, [rcx + loop_t.nfind]
  add [rsp + 32], rax
  mov rax, [rcx + loop_t.nfail]
  add [rsp + 40], rax
  mov rax, [rcx + loop_t.nins]
  add [rsp + 48], rax
  add rcx, loop_t_size
  dec edx
  jnz .find
  LOG "; searches for loops ", DEC qword [rsp + 32], " (none found ", DEC qword [rsp + 40], \
      ", instructions ", DEC qword [rsp + 48], ")", NL
  add rsp, 88
  pop rsi
  pop rbx
  ret

; void ip19_mt_hold(): from the system thread, not holding the device lock (a CPU may be waiting for
; it in a bus access): every CPU thread out of the core - held at the end of its quantum, parked or
; ended.  ip19_mt_release lets them go on.
ip19_mt_hold:
  push rbx
  sub rsp, 32
  mov dword [mt19_hold], 1
  mfence                                          ; (then the park words: ct_thread .park)
.again:
  xor ebx, ebx
.cpu:
  lea rax, [park]
  cmp dword [rax + rbx*4], PARK_RUN
  je .wait
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  add rsp, 32
  pop rbx
  ret
.wait:
  call SwitchToThread
  jmp .again

ip19_mt_release:
  push rbx
  sub rsp, 32
  mov dword [mt19_hold], 0
  mfence
  xor ebx, ebx
.cpu:
  lea rax, [park]
  cmp dword [rax + rbx*4], PARK_HELD
  jne .next
  lea rax, [g_node]
  mov rax, [rax + rbx*8]
  mov rcx, [rax + node_t.event]
  call SetEvent
.next:
  inc ebx
  cmp ebx, [g_ncpus]
  jb .cpu
  add rsp, 32
  pop rbx
  ret

; u32 ip19_mt_napping(): from the system thread before it waits: 1 if every CPU is parked (none
; runs or is held), and then mt19_napping is set: a CPU thread that wakes from now on sets
; mt_kick (ct_thread .woken).  The napping word is set before the park words are read, as a CPU
; thread sets its park word before it reads the napping word (both fenced): either this sees it
; run, or it sees the nap.
ip19_mt_napping:
  mov dword [mt19_napping], 1
  mfence
  xor ecx, ecx
  lea rdx, [park]
.cpu:
  mov eax, [rdx + rcx*4]
  cmp eax, PARK_IDLE
  je .next
  cmp eax, PARK_POLL
  jne .no
.next:
  inc ecx
  cmp ecx, [g_ncpus]
  jb .cpu
  mov eax, 1
  ret
.no:
  mov dword [mt19_napping], 0
  xor eax, eax
  ret

; u32 mt19_stand_in(u32 cpu ecx): the system thread runs a parked CPU (PARK_WATCHED, its thread
; asleep) as its own thread would after a wake-up: WOKEN_SLICE cycles at a time, looked at after
; each.  1: it parked again (the park word IDLE or POLL as it now has a list or not; its thread
; sleeps on); 0: its thread has it (the park word PARK_GIVEN): called after CALL_SLICES, it came
; (here19), or didn't within GIVE_SLICES, or the machine resets or stops.  Between slices the other
; parked CPUs are looked at: one with pins or a change of its own gets its thread (mt19_give).
;
; Why: nearly every wake-up of an idle Onyx's CPU is its timer's, 100 a second each, IRIX's clock
; (counter_intr, clock()) runs some 2,000 instructions and the CPU is back in its idle loop; waking
; its thread for that costs more on the host than the run (2026-12-17).  While it stands in, the
; node's thread id is this thread's, so the CPU's own pin changes go to the core at once, as on
; its thread (node_update_pins); pins posted by others are given between slices (mt_pins).
mt19_stand_in:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 48
  mov r15d, ecx
  lea rax, [g_node]
  mov rsi, [rax + r15*8]                          ; node
  mov rdi, [rsi + node_t.cpu]                     ; r4k_t
  imul ebx, r15d, loop_t_size
  mov rax, [loops_ptr]
  add rbx, rax                                    ; loop_t
  lea r12, [park]
  lea r12, [r12 + r15*4]                          ; its park word
  mov r13d, [rsi + node_t.tid]
  mov eax, [gs:0x48]                              ; (the TEB's ClientId.UniqueThread)
  mov [rsi + node_t.tid], eax
  mov dword [rsp + 40], 0                         ; (slices run)
.loop:
  WG_OUT
  mov eax, [mt19_stop]
  or eax, [reset_due]
  jnz .give
  mov rcx, rdi
  call r4k_sync
  mov rcx, rsi
  call mt_pins
  mov eax, [mt19_quantum]
  mov r14, [rdi + r4k_t.now]
  add r14, rax
  cmp dword [rbx + loop_t.n], 0
  je .look
  call loop_still
  test eax, eax
  jnz .idle
.look:
  call loop_look
  test eax, eax
  jz .run
  mov eax, PARK_POLL
  cmp dword [rbx + loop_t.n], 0
  je .parked
.idle:
  call cue_park
  mov eax, PARK_IDLE
.parked:
  mov r14d, eax
  WG_OUT
  mov [rsi + node_t.tid], r13d
  mov [r12], r14d
  mov eax, 1
  jmp .out
.run:
  lea rcx, [here19]                               ; its thread is there: it has it
  cmp dword [rcx + r15*4], 0
  jne .there
  mov eax, [rsp + 40]
  inc eax
  mov [rsp + 40], eax
  cmp eax, CALL_SLICES                            ; it goes on: its thread is called
  je .call
  cmp eax, GIVE_SLICES
  jae .give
  test eax, 1                                     ; (every other slice)
  jnz .slice
  mov ecx, 1
  call mt19_find
  test eax, eax
  js .slice
  mov ecx, eax
  call mt19_give
.slice:
  cmp dword [reset_due], 0                        ; (as for its thread)
  jne .loop
  mov rdx, r14
  sub rdx, [rdi + r4k_t.now]
  jle .loop
  mov eax, WOKEN_SLICE
  cmp rdx, rax
  cmova rdx, rax
  mov dword [rbx + loop_t.n], 0                   ; (a list is for where the CPU stood)
  mov eax, r15d
  shl eax, 6
  lea rcx, [mt19_cnt]
  inc qword [rcx + rax + MC_RUNS]
  mov rcx, rdi
  call r4k_run
  jmp .loop
.call:
  mov rcx, [rsi + node_t.event]
  call SetEvent
  jmp .slice
.there:
  WG_OUT
  mov [rsi + node_t.tid], r13d
  mov eax, r15d
  shl eax, 6
  lea rcx, [mt19_cnt]
  inc qword [rcx + rax + MC_GIVE]
  mov dword [r12], PARK_GIVEN                     ; (it looks at this word)
  xor eax, eax
  jmp .out
.give:
  WG_OUT
  mov [rsi + node_t.tid], r13d
  mov ecx, r15d
  call mt19_give
  xor eax, eax
.out:
  add rsp, 48
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; mt19_give(u32 cpu ecx): a CPU the system thread has (PARK_WATCHED) goes to its thread, which is
; woken.  (PARK_GIVEN isn't one that the system thread takes: its loop_t is the thread's from here,
; list or not.)
mt19_give:
  sub rsp, 40
  mov eax, ecx
  shl eax, 6
  lea rdx, [mt19_cnt]
  inc qword [rdx + rax + MC_GIVE]
  lea rdx, [g_node]
  mov rdx, [rdx + rcx*8]
  lea rax, [park]
  mov dword [rax + rcx*4], PARK_GIVEN
  mfence
  mov rcx, [rdx + node_t.event]
  call SetEvent
  add rsp, 40
  ret

; u32 loop_changed(): whether the memory in a list is as the list has it: 0: it is; 1: not; 2: not,
; and the piece is one that the CPU reaches through its TLB, its own (mt19_find).  (Not one in xkphys,
; where the 64-bit kernel has its data: every CPU finds the same memory there.  Counted as own until
; 2026-12-19.)  The CPU's own
; thread may wake and change the list meanwhile: what comes out is then only wrong (its pieces are
; there before .n counts them: every address is one in the RAM).  r9d: the piece.  Clobbers rax, rcx,
; rdx, r8, ymm0
loop_changed:
  mov ecx, [rbx + loop_t.n]
  xor eax, eax
  dec ecx
  js .ret
  mov edx, ecx
  shl edx, 5
.piece:
  mov r8, [rbx + loop_t.at + rcx*8]
  vmovdqu ymm0, [r8]
  vpxor ymm0, ymm0, [rbx + loop_t.was + rdx]
  vptest ymm0, ymm0
  jnz .other
.next:
  sub edx, LOOP_PIECE
  dec ecx
  jns .piece
  vzeroupper
.ret:
  ret
.other:
  mov eax, 1
  mov r9d, ecx
  mov r8, [rbx + loop_t.va + rcx*8]
  test r8, r8
  jz .next
  shr r8, 62
  cmp r8d, 2                                      ; (xkphys)
  je .next
  vzeroupper
  inc eax
  ret

; s32 mt19_find(u32 own ecx): the system thread looks at every parked CPU once, at its posted pins
; and at the memory in its list: the number of one that has something to do, claimed
; (PARK_WATCHED), or -1; edx: how many CPUs their threads have.  Pins and a CPU's own memory come
; first: what it reaches through its TLB, IRIX's pda, where a thread is put in its run queue.  All
; idle CPUs look at some words together (IRIX's "idler", which one of them is: whenever that one finds
; work, the other 23 go round for its place), and those wait; with own = 1 they aren't looked for.
; The piece that has changed is a cue from then on (mt19_woke).
mt19_find:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 16
  mov r13d, ecx
.again:
  mov r14d, -1                                    ; the first whose change isn't its own
  xor r15d, r15d                                  ; the CPUs that run
  xor r12d, r12d
  lea rdi, [park]
  mov rbx, [loops_ptr]
  lea rsi, [g_node]
.cpu:
  mov eax, [rdi + r12*4]
  cmp eax, PARK_IDLE
  je .idle
  cmp eax, PARK_POLL
  je .pins
  cmp eax, PARK_RUN
  je .runs
  cmp eax, PARK_GIVEN
  jne .next
.runs:
  inc r15d
  jmp .next
.pins:
  mov rax, [rsi + r12*8]
  cmp dword [rax + node_t.pins_dirty], 0
  jne .take
  jmp .next
.idle:
  mov rax, [rsi + r12*8]
  cmp dword [rax + node_t.pins_dirty], 0
  jne .take
  call loop_changed
  cmp eax, 1
  jb .next
  ja .its_own
  test r14d, r14d
  jns .next
  mov r14d, r12d
  mov [rsp], r9d
.next:
  add rbx, loop_t_size
  inc r12d
  cmp r12d, [g_ncpus]
  jb .cpu
  mov eax, -1
  test r13d, r13d
  jnz .out
  test r14d, r14d
  js .out
  mov r12d, r14d
  imul ebx, r12d, loop_t_size
  mov rax, [loops_ptr]
  add rbx, rax
  mov r9d, [rsp]
  call cue_share
  jmp .take
.its_own:
  mov rax, [rbx + loop_t.at + r9*8]
  mov ecx, r12d
  shl ecx, 6
  lea rdx, [cues]
  mov [rdx + rcx + cue_t.known], rax
.take:
  mov eax, [rdi + r12*4]
  cmp eax, PARK_IDLE
  je .claim
  cmp eax, PARK_POLL
  jne .again                                      ; (it has woken meanwhile)
.claim:
  mov ecx, PARK_WATCHED
  lock cmpxchg [rdi + r12*4], ecx
  jne .again
  mov eax, r12d
.out:
  mov edx, r15d
  add rsp, 16
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 ip19_mt_poll(): the system thread, after its pass: what the parked CPUs have to do, one after
; another, and then further rounds while looking pays ("Wake-ups" above).  A program whose memory
; has changed gets its CPU's thread at once (ct_thread's comment).  1: the next pass is due;
; 0: it may wait (the posters wake the CPUs' threads from here on: mt19_looks is clear).
ip19_mt_poll:
  push rbx
  push rdi
  sub rsp, 40
.round:
  xor ecx, ecx
  call mt19_find
  test eax, eax
  js .none
  mov ebx, eax
  lea rcx, [g_node]                               ; (counted: pins are by their posters)
  mov rcx, [rcx + rbx*8]
  cmp dword [rcx + node_t.pins_dirty], 0
  jne .stand
  mov ecx, ebx
  shl ecx, 6
  lea rdx, [mt19_cnt]
  inc qword [rdx + rcx + MC_MEM]
  lea rdi, [g_node]
  mov rdi, [rdi + rbx*8]
  mov rdi, [rdi + node_t.cpu]
  IN_PROGRAM
  jne .stand
  mov ecx, ebx
  call mt19_give
  jmp .stood
.stand:
  mov ecx, ebx
  call mt19_stand_in
.stood:
  rdtsc
  shl rdx, 32
  or rax, rdx
  mov rcx, rax                                    ; since the last one
  sub rcx, [watch_last]
  mov [watch_last], rax
  mov edx, [watch_len]
  cmp rcx, WATCH_MAX
  ja .rare
  add edx, edx
  mov ecx, WATCH_MIN
  cmp edx, ecx
  cmovb edx, ecx
  mov ecx, WATCH_MAX
  cmp edx, ecx
  cmova edx, ecx
  jmp .len
.rare:
  shr edx, 1
  xor ecx, ecx
  cmp edx, WATCH_MIN
  cmovb edx, ecx
.len:
  mov [watch_len], edx
  add rdx, rax
  mov [watch_end], rdx
  cmp rax, [pass_due]
  jb .round
.due:
  mov eax, 1
.out:
  add rsp, 40
  pop rdi
  pop rbx
  ret
.none:
  mov ecx, edx
  rdtsc
  shl rdx, 32
  or rax, rdx
  cmp rax, [pass_due]
  jae .due
  cmp dword [pass_soon], 0
  je .pays
  test ecx, ecx                                   ; (nobody runs who could want the device lock: now)
  jz .due
.more:
  pause
  jmp .round
.pays:
  test ecx, ecx                                   ; (nobody runs)
  jz .wait
  cmp rax, [watch_end]
  jb .more
.wait:
  mov dword [mt19_looks], 0                       ; then once more (node_update_pins)
  mfence
  xor ecx, ecx
  call mt19_find
  test eax, eax
  js .idle
  mov dword [mt19_looks], 1
  mov ebx, eax
  jmp .stand
.idle:
  xor eax, eax
  jmp .out

; Cues: what wakes a parked CPU.  Its list under IRIX 6.5 is 24 pieces of memory (78 for the one that
; looks for work in all the run queues), 13 of them the idle loop's own code, and few ever change: the
; piece of its pda where threads are queued for it; the words that all idle CPUs look at, "idler"
; before all; and for the one that looks into every queue, any CPU's.  So a CPU's thread, 400 times a
; frame with a game, looks only at those that have woken a CPU before: with 24 CPUs some 50 pieces
; instead of 580.  (Looking at the lists whole was 0.7 us each time, 3% of the game's; 2026-12-20.)
; The system thread looks at the lists whole, and what it finds changed there is a cue from then on
; (mt19_find); a change that isn't one is seen at its next pass.
;   its own   a CPU's piece that it reaches through its TLB: the one that woke it last (cues), looked
;             at while it is parked, against what its list has
;   shared    the others, at one place for every CPU (cue_at): against what was there when somebody
;             looked last (cue_was).  Whoever sees a change there notes it, then looks at the lists
;             whole: a CPU that has the piece in its list is found.  One that keeps changing and
;             wakes nobody is dropped (CUE_VAIN), until it wakes somebody again.

; cues_none(): no cue is known.  Clobbers rax, rcx, rdx
cues_none:
  mov dword [cue_n], 0
  lea rdx, [cues]
  lea rax, [no_piece]
  mov ecx, MAX_CPUS
.cpu:
  mov [rdx + cue_t.at], rax
  mov qword [rdx + cue_t.known], 0
  mov qword [rdx + cue_t.was], 0
  mov qword [rdx + cue_t.was + 8], 0
  mov qword [rdx + cue_t.was + 16], 0
  mov qword [rdx + cue_t.was + 24], 0
  add rdx, cue_t_size
  dec ecx
  jnz .cpu
  ret

; cue_park(): the CPU r15d (loop_t rbx) is about to park with its list: its own cue, if the list has
; it.  Clobbers rax, rcx, rdx, r8, ymm0
cue_park:
  mov eax, r15d
  shl eax, 6
  lea r8, [cues]
  add r8, rax
  lea rdx, [no_piece]
  vpxor xmm0, xmm0, xmm0
  mov rax, [r8 + cue_t.known]
  test rax, rax
  jz .set
  mov ecx, [rbx + loop_t.n]
.find:
  dec ecx
  js .set
  cmp [rbx + loop_t.at + rcx*8], rax
  jne .find
  mov rdx, rax
  shl ecx, 5
  vmovdqu ymm0, [rbx + loop_t.was + rcx]
.set:
  vmovdqa [r8 + cue_t.was], ymm0
  mov [r8 + cue_t.at], rdx
  vzeroupper
  ret

; cue_share(u32 r9d): the memory in this piece of a list (loop_t rbx) has changed, and it isn't the
; CPU's own: a shared cue, if it isn't one yet.  The system thread's.  Clobbers rax, rcx, rdx, r8,
; r10, ymm0
cue_share:
  mov rax, [rbx + loop_t.at + r9*8]
  lea r8, [cue_at]
  mov ecx, [cue_n]
  mov edx, ecx
.look:
  dec edx
  js .new
  cmp [r8 + rdx*8], rax
  jne .look
  ret
.new:
  cmp ecx, CUES
  jb .add
  xor ecx, ecx                                    ; (full: from the first again)
.add:
  mov edx, ecx
  shl edx, 5
  lea r10, [cue_was]
  vmovdqu ymm0, [rax]
  vmovdqa [r10 + rdx], ymm0
  vzeroupper
  lea r10, [cue_vain]
  mov byte [r10 + rcx], 0
  mov [r8 + rcx*8], rax
  inc ecx
  mov [cue_n], ecx                                ; (last: the CPUs' threads read them meanwhile)
  ret

; void mt19_woke(): a CPU's thread, whose CPU was in the kernel just now, while the system thread
; doesn't look: the cues; if one has changed, the parked CPUs' lists; and if the memory in one of
; those has, the system thread's wait ends, and it runs that CPU (ip19_mt_poll).
mt19_woke:
  cmp dword [mt19_kicked], 0                      ; (it is about to look)
  jne .same
  vpxor xmm1, xmm1, xmm1                          ; what has changed
  lea r8, [cues]
  lea r9, [park]
  mov ecx, [g_ncpus]
.own:
  cmp dword [r9], PARK_IDLE
  jne .past
  mov rax, [r8 + cue_t.at]
  vmovdqu ymm0, [rax]
  vpxor ymm0, ymm0, [r8 + cue_t.was]
  vpor ymm1, ymm1, ymm0
.past:
  add r9, 4
  add r8, cue_t_size
  dec ecx
  jnz .own
  mov ecx, [cue_n]
  lea r8, [cue_at]
  lea r9, [cue_was]
  test ecx, ecx
  jz .seen
.shared:
  mov rax, [r8]
  vmovdqu ymm0, [rax]
  vpxor ymm0, ymm0, [r9]
  vpor ymm1, ymm1, ymm0
  add r8, 8
  add r9, LOOP_PIECE
  dec ecx
  jnz .shared
.seen:
  vptest ymm1, ymm1
  vzeroupper
  jnz .lists
.same:
  ret
.lists:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  lock inc qword [mt19_whole]
  mov dword [rsp + 24], -1                        ; the shared cues that have changed, noted before
  mov ecx, [cue_n]                                ; the lists are looked at: a later change shows
  lea r8, [cue_at]                                ; again
  lea r9, [cue_was]
.note:
  dec ecx
  js .noted
  mov edx, ecx
  shl edx, 5
  mov rax, [r8 + rcx*8]
  vmovdqu ymm0, [rax]
  vpxor ymm1, ymm0, [r9 + rdx]
  vptest ymm1, ymm1
  jz .note
  vmovdqa [r9 + rdx], ymm0
  mov [rsp + 24], ecx
  jmp .note
.noted:
  vzeroupper
  mov rbx, [loops_ptr]
  lea rsi, [park]
  xor edi, edi
.cpu:
  cmp dword [rsi + rdi*4], PARK_IDLE
  jne .next
  call loop_changed
  test eax, eax
  jnz .kick
.next:
  add rbx, loop_t_size
  inc edi
  cmp edi, [g_ncpus]
  jb .cpu
  mov ecx, [rsp + 24]                             ; nobody's
  test ecx, ecx
  js .out
  lea rdx, [cue_vain]
  inc byte [rdx + rcx]
  cmp byte [rdx + rcx], CUE_VAIN
  jb .out
  lea rax, [no_piece]
  lea rdx, [cue_at]
  mov [rdx + rcx*8], rax
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret
.kick:
  mov ecx, [rsp + 24]
  test ecx, ecx
  js .told
  lea rdx, [cue_vain]
  mov byte [rdx + rcx], 0
.told:
  mov eax, 1                                      ; (once: until its next pass begins)
  xchg eax, [mt19_kicked]
  test eax, eax
  jnz .out
  lock inc qword [mt19_kicks]
  mov rcx, [mt_kick]
  call SetEvent
  jmp .out

%ifdef ONYXTEST                                   ; (test/onyxtest.py's t_cues, which makes the lists)
global mt19_woke, mt19_find, cues_none, park_cue, g_parked
; void park_cue(u32 cpu ecx): the CPU parks with the list it has
park_cue:
  push rbx
  push r15
  mov r15d, ecx
  imul ebx, ecx, loop_t_size
  add rbx, [loops_ptr]
  call cue_park
  pop r15
  pop rbx
  ret
section .rdata
align 8
g_parked:    dq loops_ptr, park, mt19_kicked, mt19_whole, loop_t_size, loop_t.n, loop_t.at
             dq loop_t.va, loop_t.was, LOOP_LIST, LOOP_PIECE, CUES, CUE_VAIN
section .text
%endif

; void ip19_mt_pass(): the system thread, at a pass's start: from here on posted pins are its to
; find.  ip19_mt_due(): its next pass is due soon (a device at work), the device lock free until then
; for the CPUs that run.  ip19_mt_away(): it doesn't look (its host side), and posted pins wake the
; CPUs' threads; ip19_mt_back(): it does again.
ip19_mt_pass:
  rdtsc
  shl rdx, 32
  or rax, rdx
  add rax, PASS_TSC
  mov [pass_due], rax
  mov dword [pass_soon], 0
  mov dword [mt19_kicked], 0
ip19_mt_back:
  mov dword [mt19_looks], 1
  ret
ip19_mt_due:
  rdtsc
  shl rdx, 32
  or rax, rdx
  add rax, SOON_TSC
  mov [pass_due], rax
  mov dword [pass_soon], 1
  ret
ip19_mt_away:
  mov dword [mt19_looks], 0
  mfence
  ret

; void ip19_mt_watch(u32 others ecx): the system thread, each pass: every parked CPU's clock moves
; on a quantum (as loop_skip's on one thread); one whose Count has reached Compare (as loop_still
; sees it), or one parked without a list every PARK_PASSES passes, runs here (mt19_stand_in) until it
; parks again, or is given to its thread.  Its loop_t and r4k_t are the system thread's while it
; looks (PARK_WATCHED).  (Pins and memory: ip19_mt_poll, after it.)  The CPUs that run on their
; threads are noted: where the threads may run on the host goes by those and by how many are busy
; besides (others: mt_place_for).
ip19_mt_watch:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48
  mov [rsp + 32], ecx
  inc dword [watch_pass]
  xor r12d, r12d
  xor ebx, ebx                                    ; ebx = the CPUs that run, a bit each
.cpu:
  lea r13, [park]
  lea r13, [r13 + r12*4]
  mov eax, [r13]
  mov esi, eax
  cmp eax, PARK_IDLE
  je .claim
  cmp eax, PARK_POLL
  je .claim
  cmp eax, PARK_RUN
  je .runs
  cmp eax, PARK_GIVEN
  jne .next
.runs:
  bts ebx, r12d
  jmp .next
.claim:
  mov ecx, PARK_WATCHED
  lock cmpxchg [r13], ecx
  jne .next                                       ; (it has woken meanwhile)
  lea rax, [g_node]
  mov rax, [rax + r12*8]
  mov rdi, [rax + node_t.cpu]
  mov eax, [mt19_quantum]                         ; its clock: a quantum on
  add [rdi + r4k_t.now], rax
  mov rcx, [rdi + r4k_t.count_src]                ; Count's match on the host's time
  test rcx, rcx
  jz .memory
  cmp dword [rdi + r4k_t.timer_on], 0
  je .memory
  mov rax, [rcx]
  sub rax, [rdi + r4k_t.count_base]
  mov ecx, [rdi + r4k_t.count_seen]
  sub eax, ecx                                    ; so far Count has got,
  mov edx, [rdi + r4k_t.cp0 + 8*R4K_C0_COMPARE]
  sub edx, ecx                                    ; and so far it had to go
  jz .wake_timer
  cmp edx, eax
  jbe .wake_timer
.memory:
  cmp esi, PARK_POLL
  je .poll
  mov [r13], esi
  jmp .next
.poll:
  cmp dword [mt19_napped], 0                      ; (after a nap, every pass)
  jne .wake_poll
  test dword [watch_pass], PARK_PASSES - 1
  jz .wake_poll
  mov [r13], esi
  jmp .next
.wake_timer:
  mov eax, MC_TIMER
  jmp .wake
.wake_poll:
  mov eax, MC_POLL
.wake:
  mov ecx, r12d
  shl ecx, 6
  lea rdx, [mt19_cnt]
  add rdx, rcx
  inc qword [rdx + rax]
  mov ecx, r12d                                   ; (it parks it again, or gives it to its thread)
  call mt19_stand_in
.next:
  inc r12d
  cmp r12d, [g_ncpus]
  jb .cpu
  mov ecx, ebx
  lea rdx, [threads19]
  mov r8d, [rsp + 32]
  call mt_place_for
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The access log
; ════════════════════════════════════════════════════════════════════════════════════════════════
section .rdata
earom_default:                                    ; roms\ip19e2prom.070-1121-002.bin, in order
  db 0x0c, 0x06, 0x50, 0xaa, 0x84, 0x00, 0x68, 0
  times 24 db 0
  db 0xe8, 0x9b, 0xd6, 0x02, 0, 0x14, 0, 0        ; 20: the bus's rate, 25: log2 of the cache
  db 0x80, 0xf0, 0xfa, 0x02, 0xe8, 0x9b, 0xd6, 0x02 ; 28: the CPU's rate, 2c: the bus clock's
  db 1, 0, 1, 0, 0, 0, 0, 0                       ; 30: written once, 32: ECC checking on
  times 8 db 0
align 4
prom_adds:   dd 0x1d34, 0x1d44, 0x1d58, 0x1d68, 0x1d7c, 0x1d8c, 0x1da0, 0x1db0  ; (ip19_prom_fix)
s_unk:       db "?", 0
s_dev:       db " ", 0
s_rd:        db " R ", 0
s_wr:        db " W ", 0
section .text

; log_led(ecx = CPU, edx = value)
log_led:
  push rbx
  sub rsp, 32
  mov ebx, edx
  mov [rsp + 24], ecx
  LOG " cpu", DEC dword [rsp + 24], " LEDs ", HEX8 ebx, NL
  add rsp, 32
  pop rbx
  ret

; The reads and writes nothing models (TRACE_UNKNOWN), from local_read's and node_bus_read's
; registers (rbx node, rsi pa): rax = the data is what they answer, 0
log_absent_rd:
log_unknown_rd:
  test dword [g_trace], TRACE_UNKNOWN
  jz .ret
  sub rsp, 40
  mov rcx, rbx
  mov edx, LOGK_READ
  mov r8, rsi
  xor r9d, r9d
  call log_access64
  add rsp, 40
.ret:
  ret
; (rcx node, rdx pa, r8 value)
log_absent_wr:
log_unknown_wr:
  test dword [g_trace], TRACE_UNKNOWN
  jz .ret
  mov r9, r8
  mov r8, rdx
  mov edx, LOGK_WRITE
  jmp log_access64
.ret:
  ret

; log_hex64(rcx): pa or data: the high part only when it isn't 0
log_hex64:
  push rbx
  sub rsp, 32
  mov rbx, rcx
  shr rcx, 32
  jz .low
  call log_hex32
  LOG "_"
.low:
  mov ecx, ebx
  call log_hex32
  add rsp, 32
  pop rbx
  ret

log_repeats:
  cmp qword [last_rep], 0
  je .ret
  sub rsp, 40
  LOG "    (repeated ", DEC qword [last_rep], " more times)", NL
  mov qword [last_rep], 0
  add rsp, 40
.ret:
  ret

node_log_finish:
  jmp log_repeats

; void node_log_access(node_t *rcx, u32 kind edx, u32 pa r8d, u32 data r9d): (the shared modules')
node_log_access:
  mov r8d, r8d
  mov r9d, r9d
; log_access64(node_t *rcx, u32 kind edx, u64 pa r8, u64 data r9): a line, unless it is the last one
; again
log_access64:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov esi, edx
  mov rdi, r8
  mov r12, r9
  mov rax, [rbx + node_t.cpu]
  mov r13, [rax + r4k_t.pc]                       ; (the core stores its pc before a callback)
  mov eax, [rbx + node_t.id]
  cmp eax, [last_cpu]
  jne .new
  cmp esi, [last_kind]
  jne .new
  cmp rdi, [last_pa]
  jne .new
  cmp r12, [last_data]
  jne .new
  cmp r13, [last_pc]
  jne .new
  inc qword [last_rep]
  jmp .done
.new:
  call log_repeats
  mov eax, [rbx + node_t.id]
  mov [last_cpu], eax
  mov [last_kind], esi
  mov [last_pa], rdi
  mov [last_data], r12
  mov [last_pc], r13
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
  lea rax, [s_dev]
  test esi, LOGK_DEV
  cmovnz rcx, rax
  LOG STR rcx, "cpu", DEC dword [rbx + node_t.id]
  lea rcx, [s_rd]
  lea rax, [s_wr]
  test esi, LOGK_WRITE
  cmovnz rcx, rax
  LOG STR rcx, HEX64 rdi, " = ", HEX64 r12, "  pc ", HEX32 r13d, "  @"
  mov rax, [rbx + node_t.cpu]
  LOG DEC qword [rax + r4k_t.now], NL
.done:
  add rsp, 32
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret
