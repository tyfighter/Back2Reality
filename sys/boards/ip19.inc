;
; ip19.inc - the IP19 CPU board: the Onyx's and the Challenge's (Ty, 2026-12-16)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Two or four R4400SCs (r4k/ - the R4000 core) on the Everest bus, the "Ebus": each with a CC chip
;  (its Ebus interface, interrupt controller, bus clock and UART), one A chip and four D chips a
;  board; the memory is on an MC3 board and the IO on an IO4 board.  The model is sys/ip19.asm (the
;  CPU board, the MC3 and the Ebus) and sys/io4.asm (the IO4); docs/ip19.md has the whole account
;  and its evidence.
;
;  Sources: the IP19 PROM (roms/ip19prom.070-1122-011.bin), the boot-mode PROM
;  (roms/ip19e2prom.070-1121-002.bin), the IO4 PROM (roms/io4prom.bin); IRIX 6.5.5's kernel
;  and IRIX's headers (sys/EVEREST).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%define BOARD_NAME      "IP19"
%define BOARD_PFX       ip19            ; its own modules' names (sys.inc): ip19_node_tick
BOARD_MAC3              equ 0x19        ; the default MAC address's fourth byte (lance.asm)
BOARD_FAMILY            equ 19
BOARD_CPUS              equ 1           ; --num-cpus' default

; The CPU.  BOARD_CPU_HZ is the R4400's MasterClock, half its pipeline clock: the core's cycle
; (r4k.inc section 3).  The default is the 100 MHz part with a 1 MiB secondary cache that
; roms/ip19e2prom.070-1121-002.bin was made for (its rate bytes say 50,000,000 and its cache size
; byte 2^20: CONFIRMED in the image); the faster ones are in BOARD_CLOCKS.
BOARD_MHZ               equ 100
BOARD_CPU_HZ            equ 50000000
BOARD_PRID              equ 0x0450      ; R4400 revision 5.0 (a GUESS for this part: SGI's sample of a
                                        ; 100 MHz board's listing has 3.0)
BOARD_PCACHE_LOG        equ 2           ; Config.IC/DC: 16 KiB primaries (2^(12+2))
; --cpu-mhz's other clocks: MHz, the MasterClock, PRId, the primaries (sys.inc clk_t).  150, 200 and
; 250 MHz IP19s were sold (SGI's upgrade guide 108-0126-003, real machines' listings); the 200's
; and the 250's R4400s are revision 6.0 (CONFIRMED: those listings), the 150's PRId is a GUESS.
; Theirs had 4 MiB secondary caches; here every one has the EAROM image's 1 MiB.
%define BOARD_CLOCKS    150,75000000,0x0450,2, 200,100000000,0x0460,2, 250,125000000,0x0460,2
BOARD_FCR0              equ 0x0500      ; the FPU's implementation (CONFIRMED for the 250 MHz part, from
                                        ; what hinv prints of it)
BOARD_SCACHE_BYTES      equ 1 << 20     ; the secondary cache: what the EAROM's cache size byte says
%define BOARD_CORE      R4K_CORE_R4000   ; (r4k.inc)

; No 8254 on this board: the ratio is never used.
%define BOARD_PIT_HZ    DEV_XTAL_HZ

; The EPC has an Ethernet of its own (sys/io4.asm): no IO3 board, no LANCE.
%define BOARD_LANCE     1

; Latencies (GUESSES, cycles of the MasterClock): a CC register or an IO4 read, a PROM word.
BOARD_IO_EXTRA          equ 12
BOARD_PROM_EXTRA        equ 12

; Not on this board: the SBCC, the DUARTs, the R3000 boards' L2 model, the IP7 3-way.
BOARD_SBCC_SPLIT        equ 0
BOARD_HAS_DUART2        equ 0
BOARD_HAS_IB            equ 0
