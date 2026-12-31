;
; ip25.inc - the IP25 CPU board: the Onyx's and the Challenge's R10000 board (Ty, 2026-12-22)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Two or four R10000s (r10k/r10k.inc: the R10000 core) on the Ebus, in the IP19's place, beside the
;  same MC3 and IO4 boards.  The model is the IP19's (sys/ip19.asm, sys/io4.asm and what is behind
;  it), which asks g_family where the two boards differ; sys/ip25.asm lists those places and has
;  this board's own code.  docs/ip25.md has the account and its evidence.
;
;  Sources: the IP25 PROM (roms/ip25prom.070-1466-001.bin) and the IO4 PROM (roms/io4prom.bin); the
;  R10000 user's manual, version 2.0 ("um"); IRIX's headers (sys/EVEREST/IP25.h,
;  IP25addrs.h), IRIX 6.5.5's kernel and the IP25 kernel of 6.5.22.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%define BOARD_NAME      "IP25"
%define BOARD_PFX       ip19            ; its bus callbacks and the rest are the IP19's module's ...
%define BOARD_DESC_PFX  ip25            ; ... its constants are its own (sys.inc board_desc)
BOARD_MAC3              equ 0x25        ; the default MAC address's fourth byte (lance.asm)
BOARD_FAMILY            equ 25
BOARD_CPUS              equ 1           ; --num-cpus' default

; The CPU: an R10000 at 195 MHz.  BOARD_CPU_HZ is what the core counts in, a step of Count: every other
; processor clock (um 244).  It is a ten-thousandth below 97.5 MHz, as a crystal may be: IRIX measures each
; CPU for a second and rounds to whole MHz, of which hinv prints the double, and real boards say "194 MHZ
; IP25" (CONFIRMED: SPEChpc96's report on a machine with 16 of them, March 1997), so theirs measured below.
; At 97.5 MHz some CPUs said 194 and others 196.  The PROM prints 194 too, rounding down.
BOARD_MHZ               equ 195
BOARD_CPU_HZ            equ 97490000
BOARD_PRID              equ 0x0925      ; R10000 revision 2.5, as an Onyx with two of these boards says
                                        ; (CONFIRMED: its hinv, archive.irixnet.org); others had 2.3 and
                                        ; 2.4.  The kernel panics below 2.3 and at 3.0 (CONFIRMED in it)
BOARD_FCR0              equ 0x0900      ; the FPU: implementation 9 (um 308), revision 0.0 (CONFIRMED: that
                                        ; Onyx's hinv and SPEC CPU95 reports).  IRIX 6.5.22's hinv prints
                                        ; the CPU's revision in its place (CONFIRMED in its kernel)
BOARD_PCACHE_LOG        equ 3           ; 32 KiB primaries (um 47)
BOARD_SCACHE_BYTES      equ 2 << 20     ; the secondary: what BOARD_CONFIG says
%define BOARD_CORE      R4K_CORE_R10000  ; (r4k.inc)

; Config after a reset: the PROM's boot-mode word at 0x400, 0x1012a885, in the register's places (um
; 185, 270; INFERRED): 32 KiB primaries, a secondary of 2 MiB with lines of 128 bytes, big-endian.
BOARD_CONFIG            equ 0x6c12a885

; No 8254 on this board: the ratio is never used.
%define BOARD_PIT_HZ    DEV_XTAL_HZ

; The EPC has an Ethernet of its own (sys/io4.asm): no IO3 board, no LANCE.
%define BOARD_LANCE     1

; Latencies (GUESSES, in the core's cycles): a CC register or an IO4 read, a PROM word.  The module's
; own are the IP19's, the same.
BOARD_IO_EXTRA          equ 12
BOARD_PROM_EXTRA        equ 12

; Not on this board: the SBCC, the DUARTs, the R3000 boards' L2 model, the IP7 3-way.
BOARD_SBCC_SPLIT        equ 0
BOARD_HAS_DUART2        equ 0
BOARD_HAS_IB            equ 0
