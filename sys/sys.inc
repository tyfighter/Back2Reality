;
; sys.inc - the Power Series system model: configuration, shared structures, module interfaces
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The system around the R3000 and R4000 cores.  One executable holds every board (Decision (Ty,
;  2026-12-14)); the run picks one with --system, and its size with --num-cpus, --cpu-mhz and
;  --mem (sys/machine.asm).  Two kinds of module:
;
;    - a family's own: node.asm and l2.asm for the POWER Series (IP7, IP13, IP15), ip17.asm for the
;      Crimson, ip19.asm and those behind it for the Onyxes (IP19, IP25), assembled once each with
;      -dBOARD_<name>.  The board file's constants are immediates there, on the paths every bus
;      access takes ("duplicate for the performance paths", Ty).  What differs between the boards
;      of one family, node.asm and l2.asm read from g_board: a few numbers, on a path that is no
;      slower for it (docs/l2.md, docs/cpu-board.md).  sys/psboard.asm, once per board, and
;      ip25.asm only describe one (its board_t).  Their interface's names are the family's own
;      (BOARD_PFX below: ps_node_tick), so the copies don't clash; what the shared modules call goes
;      through sys/machine.asm's thunks to the board the run chose (bops_t below);
;    - shared (every other module), assembled once with no board: what depends on the board is
;      read at run time (g_family, g_ncpus, g_cpu_hz, g_tick_mul, ...: below).
;
;  Modules (one .asm each, all Win64 ABI):
;
;    sys/node.asm      the per-CPU "node": the R3000's bus callbacks, the physical address decode,
;                      the CPU-local registers (MPSR, LED, interrupt acknowledges, L2 windows,
;                      3-way), RAM and PROM, interrupt pin computation, unknown-access logging
;    sys/i8254.asm     the per-CPU Intel 8254 timer
;    sys/scn2681.asm   the Signetics SCN2681 DUARTs (up to 3 per CPU)
;    sys/sbcc.asm      the Sync Bus Controller Chip: 64K locks, inter-CPU interrupts
;    sys/l2.asm        the second-level cache: MESI between CPUs, the diagnostic windows, write
;                      grants to the core
;    sys/ioboard.asm   the IO3 board on the MP Bus: interrupt fabric, error capture, SCSI DMA,
;                      VME loopback
;    sys/ds1216.asm    the DS1216 SmartWatch clock and the IO board NVRAM
;    sys/wd33c93.asm   the WD33C93 SCSI controllers
;    sys/scsidev.asm   the SCSI targets: disks and CD-ROMs on host image files
;    sys/kbd.asm       the IRIS keyboard on DUART0 channel A (from the RealityEngine window)
;    sys/mouse.asm     the IRIS serial mouse on DUART0 channel B (from the RealityEngine window)
;    sys/idle.asm      idle-CPU skipping
;    sys/log.asm       diagnostic log (stderr) and the host console (stdout / stdin)
;    sys/mpg.asm       the RealityEngine's MPG front end in MP Bus slot 12 (host -G): registers,
;                      the GE8 EEPROM, DMA, the GEF interrupt; the FIFO goes to gfx/pipe.asm
;    gfx/*.asm         the RealityEngine behind it: the guest's CP and GE microcode translated
;                      (cp.asm, i860jit.asm), the GEF conversion (gef.asm), the raster stream and
;                      the DG2's VC bus (raster.asm) drawn with Vulkan (vk.asm); gfx/gfx.inc
;    host/media.asm    the CD-ROM drives' discs, in and out while the machine runs: CD images, and
;                      folders, of which host/iso9660.asm makes CDs
;    host/b2r.asm      the executable: loads the PROM, builds the machine, runs it
;
;  Time.  Devices work on the device clock (DEVCLOCK below: their own CPU's cycles, r3k_t.now, on
;  cycle time; the host's time with the window, --ether or --sound), the SCSI controllers always on
;  CPU 0's cycles (docs/timing.md).  CPUs run in short quanta one after the other (host/b2r.asm),
;  so two CPUs' clocks differ by about a quantum (a little more: a run overshoots by a stall, and an
;  idle probe steps up to PROBE_CYCLES further).  Device state is mostly computed lazily from time
;  when it is accessed; what must happen without an access (a timer interrupt) is caught up by the
;  per-round tick, so interrupts are seen up to a quantum late on cycle time (a deliberate
;  simplification), and on host time up to a device step more: the device clock moves every
;  DEV_CYCLES of CPU 0.
;
;  Interrupt sources.  Each node keeps its 11 local interrupt sources in node_t.isrc, using the
;  bit assignment of Ty's 2018 notes; node_update_pins ORs them onto the 6 interrupt pins of the
;  board family (project memory "CPU interrupt wiring").
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%ifndef SYS_INC
%define SYS_INC 1

%include "r3k.inc"
%include "x86.inc"                                ; (FIELD)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

; ── board selection: a board's own module, or none (a shared one) ──────────────────────────────
%ifdef BOARD_IP15
  %include "boards/ip15.inc"
%elifdef BOARD_IP13
  %include "boards/ip13.inc"
%elifdef BOARD_IP7
  %include "boards/ip7.inc"
%elifdef BOARD_IP17
  %include "boards/ip17.inc"
%elifdef BOARD_IP19
  %include "boards/ip19.inc"
%elifdef BOARD_IP25
  %include "boards/ip25.inc"
%endif

; A family's own module: its interface by the family's names (BOARD_PFX, the board file's: ps ->
; ps_node_tick), definitions and uses alike.  The shared modules call the plain names, which are
; sys/machine.asm's thunks (bops_t).  The list is every name node.asm, l2.asm, ip17.asm and
; ip19.asm define for others; ip17.asm and ip19.asm define the ones that apply to them.
%ifdef BOARD_PFX
  %define node_bus_read       BOARD_PFX %+ _node_bus_read
  %define node_bus_write      BOARD_PFX %+ _node_bus_write
  %define node_bus_read_t     BOARD_PFX %+ _node_bus_read_t
  %define node_bus_write_t    BOARD_PFX %+ _node_bus_write_t
  %define node_init           BOARD_PFX %+ _node_init
  %define node_update_pins    BOARD_PFX %+ _node_update_pins
  %define node_tick           BOARD_PFX %+ _node_tick
  %define node_log_access     BOARD_PFX %+ _node_log_access
  %define node_now            BOARD_PFX %+ _node_now
  %define node_log_finish     BOARD_PFX %+ _node_log_finish
  %define node_bus_error      BOARD_PFX %+ _node_bus_error
  %define mt_pins             BOARD_PFX %+ _mt_pins
  %define l2_init             BOARD_PFX %+ _l2_init
  %define l2_read             BOARD_PFX %+ _l2_read
  %define l2_write            BOARD_PFX %+ _l2_write
  %define l2_data             BOARD_PFX %+ _l2_data
  %define l2_fetch            BOARD_PFX %+ _l2_fetch
  %define l2_dma              BOARD_PFX %+ _l2_dma
  %define l2_written          BOARD_PFX %+ _l2_written
  %define l2_peek             BOARD_PFX %+ _l2_peek
  %define l2_holds            BOARD_PFX %+ _l2_holds
  %define l2_flush            BOARD_PFX %+ _l2_flush
%ifndef BOARD_DESC_PFX                            ; (the IP25's constants with the IP19's module:
  %define BOARD_DESC_PFX BOARD_PFX                ; sys/ip25.asm)
%endif
  %define board_desc          BOARD_DESC_PFX %+ _board_desc
%endif

; The IO board and the RealityEngine's MPG tell the memory side about their DMA.  Before they touch a
; line, void l2_dma(u32 pa ecx, u32 into_memory edx): the L2s snoop it (l2.asm; the boards without an L2
; model have nothing to do).  Once their data is there, void l2_written(u32 pa ecx, u32 bytes edx): the
; CPUs' decoded words are marked stale and the watchers of a line woken (the fast core's r3k_fx_written,
; the R4000 core's r4k_written).  Both clobber the volatile registers.  (Until 2026-12-19 l2_dma did the
; second too, before the data: with the CPUs on threads a woken one could look too soon.)
BOARD_DMA_SNOOP         equ 1

; ── the machine the run chose (sys/machine.asm: --system, --num-cpus, --cpu-mhz, --mem) ──────────
MAX_CPUS                equ 24          ; an Onyx's six IP19s (Ty): arrays of CPUs are this long
PS_CPUS                 equ 8           ; the Power Series': MP Bus IDs 0-7 are the CPUs (arrays of
                                        ; the modules that only its boards have are this long)
FAMILY_PS               equ 7           ; g_family: the Power Series' IP7 / IP13 / IP15 (R3000)
FAMILY_IP17             equ 17          ; the IP17 (R4000), and every family from here up: a test
                                        ; for "an R4000 core" (or an R10000) is g_family >= FAMILY_IP17
FAMILY_IP19             equ 19          ; the IP19 (R4400s on the Ebus; the IO4 board), and every
                                        ; family from here up: g_family >= FAMILY_IP19 is "an Onyx"
FAMILY_IP25             equ 25          ; the IP25 (R10000s on the same Ebus: sys/ip25.asm)

; Bits of a CC's error register, ERTOIP (everror.h 286-296), that the IP19 model sets
ERT_DROPPED             equ 0x040       ; a board has the address, nothing answers on it
ERT_ADDR_ERR            equ 0x100       ; no board has it
extern g_family                 ; u32: a FAMILY_* (the board files' BOARD_FAMILY)
extern g_ncpus                  ; u32: CPUs, 1..MAX_CPUS
extern g_cpu_hz                 ; u32: the cores' cycles a second (the IP17's: the MasterClock)
extern g_tick_mul               ; u64: DEV_XTAL_HZ ticks per cycle, 32.32 (scn2681.asm)
extern g_pit_tick_mul           ; u64: the 8254's CLK2 ticks per cycle, 32.32 (i8254.asm)
extern g_io_lat                 ; u64: a CPU-local or MP Bus device read's extra latency << 32
extern g_board                  ; board_t: the board's constants as the run has them (a copy of
                                ; its board_desc with --cpu-mhz applied: below)

; ── physical addresses ──────────────────────────────────────────────────────────────────────────
PA_DIRECT_MEM           equ 0x10000000  ; DIRECT_MEM, "32Mb of phys mem" (see node.asm)
PA_DIRECT_MEM_SIZE      equ 0x02000000
PA_MPDEV                equ 0x14000000  ; MP Bus device n at PA_MPDEV + n * PA_MPDEV_SIZE
PA_MPDEV_SIZE           equ 0x00400000
PA_MPG                  equ PA_MPDEV + 12 * PA_MPDEV_SIZE ; the RealityEngine's MPG, pipe 0's; pipe 1's
                                        ; is in the next slot (mpg.asm)
MPG_FIFO                equ 0x2000      ; its FIFO's addresses in there, up to
MPG_FIFO_END            equ 0x4000
PA_P3WAY                equ 0x18000000  ; the IP17's pseudo-3way page (sys/ip17.asm p3way_store)
PA_3WAY_TRIG            equ 0x18000000  ; the Power Series boards' 3-way trigger (ip7family.inc)
PA_IOTIMER              equ 0x17f44000  ; the IO3's free-running counter (IOTIMER_ADDR: ioboard.asm)
IOTIMER_HZ              equ 16000000    ; its rate (clover2.h IOTIMER_FREQ)
PA_SBCC_LOCKS           equ 0x1e000000  ; the SBCC's locks, normal operation (sbcc.asm)
SBCC_LOCKS_SIZE         equ 0x00400000
PA_LOCAL                equ 0x18000000  ; CPU-local devices, 0x18000000-0x1fffffff
PA_PROM                 equ 0x1fc00000
PA_PROM_WINDOW          equ 0x00200000
PA_TOPMEM               equ 0xf0000000  ; TOPMEM, "back door memory": RAM aliased from pa 0

; ── clocks ──────────────────────────────────────────────────────────────────────────────────────
; The 8254's CLK2 and the 2681's X1 are both 3.6864 MHz on IP5-IP15 (Ty).  Device ticks are
; derived from the device clock with a 32.32 fixed-point ratio: ticks = (clock * g_tick_mul) >> 32,
; g_tick_mul = (DEV_XTAL_HZ << 32) / g_cpu_hz (sys/machine.asm, when the run's clock is known).
DEV_XTAL_HZ             equ 3686400
; The 8254's CLK2: the same crystal on IP5-IP15, 10 MHz on IP17 (Ty; IRIX i8254clock.h MASTER_FREQ
; 10000000 for IP17): board_t.pit_hz, g_pit_tick_mul = (pit_hz << 32) / g_cpu_hz.  The DUARTs' X1
; stays 3.6864 MHz on every board.
%ifdef BOARD_NAME
%ifndef BOARD_PIT_HZ                             ; (a %define in the board file)
  %define BOARD_PIT_HZ  DEV_XTAL_HZ
%endif
%endif

; The IO3 board's Ethernet (sys/lance.asm; on the host's network with b2r --ether, host/net.asm):
; every board has it unless its board file sets BOARD_LANCE 0.  (The Power Series builds left it
; out until 2026-12-14, while there was no wire: Ty's call.)
%ifndef BOARD_LANCE
  %define BOARD_LANCE 1
%endif

; The device clock: what the guest's clocks run on, the 8254, the DUARTs' X1, the retrace and the
; SmartWatch, in units of g_cpu_hz a second.  Two sources (host/b2r.asm dev_update):
;   - Cycle time (g_dev_host = 0: no window and no --ether, or -f): the node's CPU's cycle, valid
;     mid-quantum in a bus callback.  Repeatable: a run's interrupts land on the same cycles.  Guest
;     time follows emulated cycles, so it runs ahead of the wall when the guest idles.
;   - Host time (g_dev_host = 1: the window or --ether, unless -f): g_dev_now, the host's time since
;     the run started, every CPU the same, moving between quanta.  The crystal keeps real time, so
;     timer 0 and 1's interrupts come so many times a second of the host's, the guest's clock stays on
;     the wall, and the CPUs run as fast as the host can between them.  (Ty's idea.)  An 8254 joins in
;     only once its CPU is using it as a clock: until then it times that CPU's instructions (i8254.asm,
;     section on the two times).
; The SCSI controllers' delays stay on CPU 0's cycles either way: the guest doesn't read them as a
; clock, they only say how soon a transfer is done, so they make a disk faster than real, as it was.
extern g_dev_host               ; u32: 1 = the device clock is host time
extern g_dev_now                ; u64: host time, in g_cpu_hz units
; rax = the device clock of the node in register %1 (which may be rax).  Clobbers the flags.
%macro DEVCLOCK 1.nolist                          ; (.nolist: x86.inc)
  cmp dword [g_dev_host], 0
  je %%cycle
  mov rax, [g_dev_now]
  jmp %%done
%%cycle:
  mov rax, [%1 + node_t.cpu]
  mov rax, [rax + r3k_t.now]
%%done:
%endmacro

; ── local interrupt sources (node_t.isrc), Ty's 2018 bit assignment ─────────────────────────────
ISRC_SBCC0              equ 0x001       ; SBCC level 0..4 = bits 0..4 (sbcc_t.out, as is)
ISRC_SBCC1              equ 0x002
ISRC_SBCC2              equ 0x004
ISRC_SBCC3              equ 0x008
ISRC_SBCC4              equ 0x010
ISRC_SBCC_MASK          equ 0x01f
ISRC_DUART0             equ 0x020
ISRC_DUART1             equ 0x040
ISRC_DUART2             equ 0x080
ISRC_TIM0               equ 0x100       ; latched; cleared by a read of pa 0x1f100000
ISRC_TIM1               equ 0x200       ; latched; cleared by a read of pa 0x1f180000
ISRC_BUSERR             equ 0x400       ; latched; cleared by a read of pa 0x1f080000

; Interrupt pin n (Int n = Cause.IP[n+2] = SGI's CAUSE_IP(n+3)) = OR of these sources.
; Before IP17; Int3 is the R3010's own (the core ORs FpInt in), so it has no system sources.
PIN0_SRC                equ ISRC_SBCC0
PIN1_SRC                equ ISRC_SBCC1 | ISRC_DUART0 | ISRC_DUART1 | ISRC_DUART2
PIN2_SRC                equ ISRC_SBCC2 | ISRC_TIM0
PIN3_SRC                equ 0
PIN4_SRC                equ ISRC_SBCC3 | ISRC_TIM1
PIN5_SRC                equ ISRC_SBCC4 | ISRC_BUSERR

; ── trace flags (g_trace) ───────────────────────────────────────────────────────────────────────
TRACE_UNKNOWN           equ 1           ; accesses nothing models (default on)
TRACE_DEV               equ 2           ; every device access (-t)
TRACE_LED               equ 4           ; LED register writes (-v)
TRACE_SBCC              equ 8           ; inter-CPU interrupts and lock traffic (-t)
TRACE_SCSI              equ 16          ; every SCSI select-and-transfer: CDB, count, result (-S)
TRACE_DUART             equ 32          ; DUART register writes (-U)

; ── the mouse (sys/mouse.asm, sys/irixptr.asm) ───────────────────────────────────────────────────
MS_COUNT_MAX            equ 120         ; the most counts a block may have on an axis, either way: a
                                        ; count of -128..-121 is a byte 0x80..0x87, which the
                                        ; guest's drivers take for a block's first (mouse.asm)

; ── the GE8's flash (sys/mpg.asm mpg_ee_write; host/b2r.asm cpu_hold) ────────────────────────────
FL_WAIT                 equ 16384       ; g_fl_wait as a wait for the chip begins: at most so many
                                        ; quanta of the CPUs are held, some 4 s
%macro CPU_HOLD 0                       ; after a CPU's quantum, in each of the run loops.  Clobbers
  cmp dword [g_fl_wait], 0              ; rax, rcx, rdx
  je %%on
  call cpu_hold
%%on:
%endmacro

; ── a CD-ROM drive's medium (sys/scsidev.asm's sdev_medium, for host/media.asm) ─────────────────
SDM_OUT                 equ 1           ; none in it
SDM_LOCK                equ 2           ; the guest keeps it in (PREVENT ALLOW MEDIUM REMOVAL)
SDM_NEW                 equ 4           ; just put in: the next command gets a UNIT ATTENTION
SDM_SEEN                equ 8           ; empty, and a TEST UNIT READY has been told so

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Intel 8254 (one per CPU).  Counter 2 is clocked by CLK2; counters 0 and 1 by NOT OUT2, i.e.
;  they count once per period of counter 2 (Ty).  The gates are assumed tied high (GUESS).
; ════════════════════════════════════════════════════════════════════════════════════════════════
struc pitc_t
  .mode:     resb 1     ; 0..5
  .rw:       resb 1     ; 1 = LSB only, 2 = MSB only, 3 = LSB then MSB
  .bcd:      resb 1     ; stored; counting is binary (BCD is not modelled)
  .wmsb:     resb 1     ; rw = 3: the next write is the MSB
  .rmsb:     resb 1     ; rw = 3: the next read is the MSB (of the latch or the live count)
  .latched:  resb 1     ; an output latch is held (counter latch / read-back)
  .slatched: resb 1     ; a status byte is latched (read-back)
  .status:   resb 1     ; the latched status byte
  .out:      resb 1     ; OUT level
  .null:     resb 1     ; null count: a count was written and hasn't been loaded yet
  .armed:    resb 1     ; a complete count has been written: the counter runs
  .wlsb:     resb 1     ; rw = 3: the LSB written so far
             resb 4
  .reload:   resd 1     ; count register (1..65536; 0 written = 65536)
  .count:    resd 1     ; counting element
  .latch:    resd 1     ; output latch
  .phase:    resd 1     ; mode 3: input clocks into the current period
endstruc

struc pit_t
  .c:        resb 3 * pitc_t_size
  .t:        resq 1     ; CLK2 ticks accounted for (counter 2's input clocks)
  .host:     resd 1     ; 1 = CLK2 runs on host time (i8254.asm: from the first timer 0 acknowledge)
             resd 1
endstruc

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  SCN2681 DUART.  Registers are bytes at a 16-byte stride (IRIX struct cn_reg), each in the byte
;  at offset 0 of its block = data bits 31:24.
; ════════════════════════════════════════════════════════════════════════════════════════════════
struc dch_t
  .mr1:      resb 1
  .mr2:      resb 1
  .mrp:      resb 1     ; 0: the next mode register access is MR1, 1: MR2
  .csr:      resb 1
  .err:      resb 1     ; SR bits 7:4 (break, framing, parity, overrun)
  .rxen:     resb 1
  .txen:     resb 1
  .rxn:      resb 1     ; characters in the receive FIFO (0..3)
  .rx:       resb 4     ; receive FIFO, rx[0] oldest
  .port:     resb 1     ; what the line is connected to: 0 nothing, 1 the host console,
                        ; 2 the keyboard (sys/kbd.asm: what the CPU sends goes to kbd_tx)
             resb 3
endstruc

struc duart_t
  .a:        resb dch_t_size
  .b:        resb dch_t_size
  .isrx:     resb 1     ; ISR bits not derived from channel state: 2, 3 (C/T ready), 6, 7
  .imr:      resb 1
  .acr:      resb 1
  .ipdelta:  resb 1     ; IPCR[7:4]
  .ip:       resb 1     ; input port pins IP5..IP0 (GUESS: pulled up, all 1)
  .opcr:     resb 1
  .op:       resb 1     ; output port register
  .ctrun:    resb 1     ; counter mode: running
  .ctur:     resb 1
  .ctlr:     resb 1
  .index:    resb 1     ; 0, 1, 2 (DUART0/1/2), for messages
  .present:  resb 1
             resb 4
  .ct_t0:    resq 1     ; X1 tick at which the C/T was started
  .ct_seen:  resq 1     ; timer mode: full square-wave periods already reported in ISR[3]
endstruc

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  SBCC.  Register values are kept in their 16-bit logical form (lanes are applied at access).
; ════════════════════════════════════════════════════════════════════════════════════════════════
struc sbcc_t
  .level:    resd 16    ; [0..13] level[id]; [14] = elevel (id E), [15] = flevel (id F)
  .status:   resd 16    ; [0..13] status[id]
  .overrun:  resd 1
  .id:       resd 1
  .eint_en:  resd 1
  .eint_pend: resd 1
  .fint_en:  resd 1
  .fint_pend: resd 1
  .id_en:    resd 1
  .id_pend:  resd 1
  .intxmit:  resd 1
  .out:      resd 1     ; the 5 level outputs (bit k = level k)
endstruc

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The node: one CPU and everything that is local to it.  bus_ctx of the core = the node.
; ════════════════════════════════════════════════════════════════════════════════════════════════
WG_LIST equ 32          ; node_t.wg_pa: grants wg_none can revoke one by one (more: all 256)
struc node_t
  .cpu:      resq 1     ; r3k_t *
  .id:       resd 1     ; MP Bus ID = CPU number (0..7)
  .isrc:     resd 1     ; ISRC_* bits
  .pins:     resd 1     ; pins last given to the core (-1: never)
  .bet:      resd 1     ; MP Bus error type latched in the MPSR (survives the clear, Ty's guess)
  .led:      resd 1     ; LED / 3-way disable register (pa 0x1f200001), 0 at power-up
  .tw:       resd 1     ; THREEWAY_STAT1: the previous STAT2 (a write to STAT1 shifts)
  .tw2:      resd 1     ; THREEWAY_STAT2, the live 3-way state: bit 2 start trigger, 1 end
                        ; trigger, 0 saved A4
  .tid:      resd 1     ; -M: the host thread id of the CPU's thread (docs/cpu-threads.md)
  .pins_dirty: resd 1   ; -M: 1 = .pins changed on another thread; the CPU's thread gives them
                        ; to the core (mt_pins)
             resd 1
  .event:    resq 1     ; -M: the CPU thread's event (set: look again)
  .board:    resq 1     ; the board module's own state of this CPU (sys/ip19.asm: its cc_t); 0 none
  .l2tag:    resq 1     ; L2 tag words, one per 16-byte line
  .l2data:   resq 1     ; L2 data RAM
  .wcycle:   resq 1     ; for write handlers: the cycle the write completes on the bus
  .q_wr:     resd 1     ; bus writes by the CPU since idle.asm last cleared it
  .q_rd:     resd 1     ; bus reads (refills, uncached and device reads), likewise
  .snooped:  resd 1     ; 1: l1_inval cleared a valid D-cache entry since idle.asm cleared it
  .snoop_pa: resd 1     ; the line of the last one (idle_report)
  .rd_ring:  resd 4     ; the pas of the last 4 whole-line memory refills, by q_rd & 3 (bit 0: a
                        ; fetch): idle.asm accepts a polling loop whose reads are only these
  .rd_bad:   resd 1     ; bus reads that weren't whole-line memory refills (uncached, devices)
  .iw:       resd 4     ; lines an idle CPU's loop refills every pass (-1: none): l1_inval wakes
                        ; it when one is taken away from its L2, like a D-cache word (idle.asm)
  .wg_n:     resd 1     ; write grants made since wg_none last took them all back (node.asm)
  .wg_pa:    resd WG_LIST ; their pas, the first WG_LIST of them: wg_none revokes just these
                        alignb 64
  .pit:      resb pit_t_size
                        alignb 8
  .duart:    resb 3 * duart_t_size
                        alignb 8
  .sbcc:     resb sbcc_t_size
                        alignb 64
endstruc

; -M on the Power Series: a CPU's stores to the graphics that its pipe doesn't have yet (sys/mt.asm
; "Gathered stores")
GAT_MAX                 equ 512
struc gat_t
  .n:        resd 1     ; stores in .w
  .pipe:     resd 1     ; the pipe they are for: 0 or 1
  .direct:   resd 1     ; (pstat: those made to the FIFO's addresses, and the 3-way lines, since the
  .lines:    resd 1     ; counters last had them)
             resd 12
  .w:        resd 2 * GAT_MAX ; {FIFO offset, word} each, in order: pipe_fifo_n's pairs
endstruc

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The board the run chose: its constants (board_t: the board file's, as a board's own module
;  writes them in board_desc) and its entry points for the shared modules (bops_t, board_t.ops:
;  sys/machine.asm copies the whole of board_desc to g_board, and its thunks jump through
;  g_board.ops)
; ════════════════════════════════════════════════════════════════════════════════════════════════
struc bops_t
  .bus_read:    resq 1  ; node_bus_read      the core's bus callbacks (IP17's take these)
  .bus_write:   resq 1  ; node_bus_write
  .bus_read_t:  resq 1  ; node_bus_read_t    ... counted, one in PS_CALLS timed (the R3000's)
  .bus_write_t: resq 1  ; node_bus_write_t
  .init:        resq 1  ; node_init
  .update_pins: resq 1  ; node_update_pins
  .tick:        resq 1  ; node_tick
  .log_access:  resq 1  ; node_log_access
  .now:         resq 1  ; node_now
  .log_finish:  resq 1  ; node_log_finish
  .bus_error:   resq 1  ; node_bus_error
  .mt_pins:     resq 1  ; mt_pins
  .l2_dma:      resq 1  ; l2_dma
  .l2_written:  resq 1  ; l2_written
  .l2_flush:    resq 1  ; l2_flush           (the R3000 boards')
  .l2_holds:    resq 1  ; l2_holds           (likewise)
endstruc

struc board_t
  .name:        resq 1  ; char *: "IP15" (BOARD_NAME)
  .family:      resq 1  ; BOARD_FAMILY: a FAMILY_*
  .cpus:        resq 1  ; BOARD_CPUS: CPUs on one board
  .mhz:         resq 1  ; BOARD_MHZ: --cpu-mhz's default (the R3000 boards': the only one)
  .cpu_hz:      resq 1  ; BOARD_CPU_HZ, the core's cycles a second at that clock
  .pit_hz:      resq 1  ; BOARD_PIT_HZ
  .l2_shift:    resq 1  ; the R3000 boards': BOARD_L2_TAG_SHIFT
  .io_lat:      resq 1  ; BOARD_IO_EXTRA << 32: a read handler's extra latency for a device (board_desc:
                        ;   not shifted yet)
  .prom_lat:    resq 1  ; BOARD_PROM_EXTRA << 32: ... for the boot PROM
  .icache:      resq 1  ; the R3000 boards': BOARD_ICACHE_BYTES
  .dcache:      resq 1  ;   BOARD_DCACHE_BYTES
  .l2_last:     resq 1  ;   BOARD_L2_BYTES - 1
  .irefill:     resq 1  ;   BOARD_IREFILL
  .drefill:     resq 1  ;   BOARD_DREFILL
  .rd_lat:      resq 1  ;   BOARD_RD_LAT
  .rd_word:     resq 1  ;   BOARD_RD_WORD
  .wr_lat:      resq 1  ;   BOARD_WR_LAT
  .prid:        resq 1  ; the R4000 boards': BOARD_PRID (--cpu-mhz's other clocks: theirs)
  .fcr0:        resq 1  ;   BOARD_FCR0
  .pcache_log:  resq 1  ;   BOARD_PCACHE_LOG
  .scache:      resq 1  ;   BOARD_SCACHE_BYTES
  .clocks:      resq 1  ; clk_t *: --cpu-mhz's other clocks, up to one with mhz 0 (BOARD_CLOCKS:
                        ;   the IP17's R4000SC, the IP19's faster R4400s); 0: none
  .mac3:        resq 1  ; the default MAC address's fourth byte (lance.asm): 0x07, 0x13, 0x15, 0x17,
                        ;   0x19, 0x25
  .sbcc_split:  resq 1  ; BOARD_SBCC_SPLIT
  .core:        resq 1  ; the R4000 boards': BOARD_CORE (r4k.inc R4K_CORE_*)
  .ops:         resb bops_t_size
endstruc
struc clk_t             ; a clock of --cpu-mhz's: what it puts in board_t's
  .mhz:         resd 1  ;   mhz
  .cpu_hz:      resd 1  ;   cpu_hz
  .prid:        resd 1  ;   prid
  .pcache_log:  resd 1  ;   pcache_log
endstruc
%if (board_t.ops % 8) || (board_t.clocks % 8) || (board_t_size % 8)
  %error "board_t: ops and clocks must be 8-byte aligned, and the size a multiple of 8 (sys/machine.asm copies it)"
%endif
PCACHE_MAX              equ 16384       ; the IP17's primaries at most (the R4400's 16 KiB)
SCACHE_MAX              equ 4 << 20     ; its secondary at most (E2SCSIZE_4MB)

; BOARD_DESC: a board's own module (node.asm, ip17.asm, ip19.asm) writes its board_t, board_desc (the
; board's name for it: ip15_board_desc), from the board file.  %1-%3: the ops' L2 entries (0: none).
%macro BOARD_DESC 3
  global board_desc
  [section .rdata]
%%name: db BOARD_NAME, 0
%ifdef BOARD_CLOCKS
  align 4
%%clocks: dd BOARD_CLOCKS
  times clk_t_size db 0
%endif
board_desc: ADDRS                                 ; board_t's fields in their order
  ADDRS %%name
  NUMS BOARD_FAMILY, BOARD_CPUS, BOARD_MHZ, BOARD_CPU_HZ, BOARD_PIT_HZ
%if BOARD_FAMILY == FAMILY_PS
  NUMS BOARD_L2_TAG_SHIFT, BOARD_IO_EXTRA, BOARD_PROM_EXTRA
  NUMS BOARD_ICACHE_BYTES, BOARD_DCACHE_BYTES, BOARD_L2_BYTES - 1, BOARD_IREFILL, BOARD_DREFILL
  NUMS BOARD_RD_LAT, BOARD_RD_WORD, BOARD_WR_LAT, 0, 0, 0, 0, 0
%else
  NUMS 0, BOARD_IO_EXTRA, BOARD_PROM_EXTRA, 0, 0, 0, 0, 0, 0, 0, 0
  NUMS BOARD_PRID, BOARD_FCR0, BOARD_PCACHE_LOG, BOARD_SCACHE_BYTES
%ifdef BOARD_CLOCKS
  ADDRS %%clocks
%else
  NUMS 0
%endif
%endif
  NUMS BOARD_MAC3, BOARD_SBCC_SPLIT
%if BOARD_FAMILY != FAMILY_PS
  NUMS BOARD_CORE
%else
  NUMS 0
%endif
  ADDRS node_bus_read, node_bus_write, node_bus_read_t, node_bus_write_t, node_init, node_update_pins, node_tick
  ADDRS node_log_access, node_now, node_log_finish, node_bus_error, mt_pins, %1, l2_written, %2, %3
  FITS board_desc, board_t_size
  __?SECT?__
%endmacro

; ── shared state (sys/machine.asm) ──────────────────────────────────────────────────────────────
extern g_node                   ; node_t *[MAX_CPUS]: the first g_ncpus are the CPUs' nodes
extern g_ram                    ; host pointer to RAM (host-native words)
extern g_ram_size               ; bytes
extern g_prom                   ; host pointer to the PROM image (host-native words)
extern g_prom_mask              ; PROM size - 1 (power of 2)
extern g_trace                  ; TRACE_* bits
extern g_quit                   ; nonzero: the host loop stops

; ── module entry points ─────────────────────────────────────────────────────────────────────────
extern node_bus_read            ; int  node_bus_read(node_t *, u32 pa, u32 nwords, u32 *dst)
extern node_bus_write           ; int  node_bus_write(node_t *, u32 pa, u32 data, u32 be, u64 cycle)
extern node_bus_read_t          ; the two above, counted and one in PS_CALLS timed (pstat): the
extern node_bus_write_t         ; cores' bus callbacks
extern node_init                ; void node_init(node_t *, u32 id, r3k_t *)
extern node_update_pins         ; void node_update_pins(node_t *)
extern node_tick                ; void node_tick(node_t *): catch time-driven devices up
extern node_log_access          ; void node_log_access(node_t *, u32 kind, u32 pa, u32 data)
extern node_now                 ; u64  node_now(node_t *)
extern node_bus_error           ; void node_bus_error(node_t *, u32 type, u32 pa): latch an MP Bus error
extern r3k_fx_ctx, r3k_fx_jit, r3k_fx_soft, r3k_fx_rom, r3k_fx_settle, r3k_fx_init, r3k_fx_run
extern r3k_fx_tlb, r3k_fx_written, r3k_fx_watched, r3k_fx_threads, r3k_fx_flush, r3k_fx_stats
extern r3k_fx_core              ; the R3000s' fast core (r3k.inc 14)
extern idle_skip                ; u32  idle_skip(u32 cpu): 1 = idle, don't run it this round (idle.asm)
extern idle_after               ; void idle_after(u32 cpu): it ran a quantum: is it polling?
extern g_idle_off               ; nonzero: never skip (-I)
extern idle_report              ; void idle_report(): -P, its statistics

extern pit_init                 ; void pit_init(node_t *)
extern pit_read                 ; u32  pit_read(node_t *, u32 pa)   → data in bits 31:24
extern pit_write                ; void pit_write(node_t *, u32 pa, u32 data, u32 be)
extern pit_tick                 ; void pit_tick(node_t *)
extern pit_t0_ack               ; void pit_t0_ack(node_t *): timer 0 acknowledged; preserves every register
extern pit_prom                 ; void pit_prom(node_t *): the CPU is in the boot PROM
extern pit_ack0, pit_ack1       ; void pit_ackN(node_t *): caught up, timer N's bit cleared; preserve every register
extern pit_due                  ; u64  pit_due(node_t *): the device clock of its next timer edge on host time

extern duart_init               ; void duart_init(node_t *, u32 index)
extern duart_read               ; u32  duart_read(node_t *, u32 index, u32 pa)
extern duart_write              ; void duart_write(node_t *, u32 index, u32 pa, u32 data, u32 be)
extern duart_tick               ; void duart_tick(node_t *, u32 index)
extern duart_rx                 ; u32  duart_rx(node_t *, u32 index, u32 channel, u32 ch): 1 = taken
extern duart_rx_pending         ; u32  duart_rx_pending(node_t *, u32 index, u32 channel): unread
extern kbd_tx                   ; void kbd_tx(u32 byte): a control byte the CPU sent the keyboard

extern sbcc_init                ; void sbcc_init(node_t *)
extern sbcc_read                ; u32  sbcc_read(node_t *, u32 pa)
extern sbcc_write               ; void sbcc_write(node_t *, u32 pa, u32 data, u32 be)
extern sbcc_send                ; void sbcc_send(u32 source id, u32 cpu, u32 status): a device's interrupt

extern io_read                  ; u64  io_read(node_t *, u32 pa): value | latency << 32 (-1 = bus error)
extern io_write                 ; void io_write(node_t *, u32 pa, u32 data, u32 be)

extern log_char, log_str, log_hex32, log_hex8, log_dec, log_nl, log_flush
extern con_putc, con_flush

; node_log_access kinds
LOGK_READ               equ 0
LOGK_WRITE              equ 1
LOGK_DEV                equ 2           ; flag: a modelled device access (TRACE_DEV), not unknown

; ── lane helpers ────────────────────────────────────────────────────────────────────────────────
; Byte-wide devices answer in the byte at offset 0 of the word: data bits 31:24, host lane 3
; (be bit 3).  r3k.inc section 2: be bit i = host byte i = guest byte (3 - i).
BE_LANE3                equ 8

%endif
