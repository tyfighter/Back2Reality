;
; ip17.inc - the IP17 CPU board: the IRIS Crimson's (Ty, 2026-10-23 and 2026-11-13)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  One R4000SC at 100 MHz or R4400SC at 150 MHz (r4k/ - the R4000 core), its own memory on the board
;  behind the RMI (R4000 Memory Interface) and four DCCs (DRAM Controller Chips, one per bank), the
;  MP Bus reached through the RMP (R4000 to MP Bus chip), and the MPMI (MP Bus Memory Interface)
;  through which the IO and graphics boards read and write that memory.  The Sync Bus and the
;  CPU-local chips (SBCC, 8254, three DUARTs, LED register) are the Power Series' (IP17.h).  The
;  model is sys/ip17.asm; docs/ip17.md has the whole account and its evidence.
;
;  Sources: Ty (the chips, the CPU options, the 10 MHz 8254 clock, the interrupt wiring of their
;  2018 notes); IRIX 5.3's IP17.h, IP17addrs.h, i8254clock.h; the IP17 PROM (070-081x-005, Ty's
;  crimson_venice.idb) and IRIX 5.3's IP17 kernel objects (usr/cpu/sysgen/IP17boot, from the CD).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%define BOARD_NAME      "IP17"
%define BOARD_PFX       ip17            ; its own modules' names (sys.inc): ip17_node_tick
BOARD_MAC3              equ 0x17        ; the default MAC address's fourth byte (lance.asm)
BOARD_FAMILY            equ 17
BOARD_CPUS              equ 1           ; Crimson: one CPU (MP Bus ID 0)

; The CPU.  BOARD_CPU_HZ is the R4000's MasterClock, half its pipeline clock: the core's cycle
; (r4k.inc section 3).  The default is the 150 MHz R4400SC, the one
; roms/ip17e2prom.070-1200-001.bin was made for (its boot-mode stream divides the pipeline clock by
; 3 for the system interface: 150 / 3 = 50 MHz, IRIX cpu.h's "50 Mhz R4000"; INFERRED - a 100 MHz
; part divides by 2); --cpu-mhz 100 makes it the 100 MHz R4000SC, BOARD_CLOCKS (sys/machine.asm).
BOARD_MHZ               equ 150
BOARD_CPU_HZ            equ 75000000
BOARD_PRID              equ 0x0450      ; R4400 revision 5.0 (GUESS: any R4400 revision)
BOARD_PCACHE_LOG        equ 2           ; Config.IC/DC: 16 KiB primaries (2^(12+2))
; the other clock (sys.inc clk_t): the 100 MHz R4000SC, revision 2.2 (GUESS: any R4000 revision),
; with 8 KiB primaries
%define BOARD_CLOCKS    100,50000000,0x0422,1
BOARD_FCR0              equ 0x0500      ; the FPU's implementation (GUESS for the R4400's revision)
%define BOARD_CORE      R4K_CORE_R4000   ; (r4k.inc)
BOARD_SCACHE_BYTES      equ 1 << 20     ; the board's secondary cache: 1 MiB, or 4 MiB when the
                                        ; E2PROM's byte 32 is 0xba (IP17.h E2SCSIZE_4MB)

; The 8254's CLK2 (Ty; i8254clock.h MASTER_FREQ 10000000 "#if defined(IP17)")
%define BOARD_PIT_HZ    10000000

; The IO3 board's Ethernet (sys/lance.asm): IRIX 6.2 panics without it ("in_pcbsetaddr primary
; is loopback" in its network setup), and ide's io 11-13 test it.
%define BOARD_LANCE     1

; Latencies (GUESSES, cycles of the MasterClock): a CPU-local or MP Bus read, a PROM word.
BOARD_IO_EXTRA          equ 12
BOARD_PROM_EXTRA        equ 12

; The SBCC's 16 bits are on d[15:0], as on IP5 (IRIX's IP17 kernel: mlreset clears `splitregs`,
; intr and sendintr then read 0xbe4000d8 and 0xbe4000fe as IP5 does; IP5.h's IP517_TO_IP79).
BOARD_SBCC_SPLIT        equ 0
; DUART2 at pa 0x1f400000: single-CPU boards (IP17.h's "IP9 only" is out of date: the IP17
; kernel's localpending reads its ISR when the CPU board is IP9 or IP17).
BOARD_HAS_DUART2        equ 1

; Not on this board: the R3000 boards' L2 model, its tag and data windows, the IP7 3-way.
BOARD_HAS_IB            equ 0
