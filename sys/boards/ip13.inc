;
; ip13.inc - the IP13 CPU board (4D/310, 4D/320, 4D/340, 4D/380)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  1 or 2x R3000A + R3010A at 33.333 MHz.  Per CPU: 64 KiB I-cache, 64 KiB D-cache, 256 KiB L2
;  (Ty, 2026-10-23).  An IP7-class board: everything else is in ip7family.inc.  The 4D/310 has a
;  single CPU and (Ty believes) no DUART2: b2r --system 4D/310 has the one CPU (the DUART2 is
;  there all the same).  Timing: see ip15.inc.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "boards/ip7family.inc"

%define BOARD_NAME      "IP13"
%define BOARD_DESC_PFX  ip13          ; its board_t's name (sys.inc): ip13_board_desc
BOARD_MHZ               equ 33          ; --cpu-mhz: the clock it was made with, the only one
BOARD_MAC3              equ 0x13        ; the default MAC address's fourth byte (lance.asm)
BOARD_CPUS              equ 2
BOARD_CPU_HZ            equ 33333333

BOARD_ICACHE_BYTES      equ 65536
BOARD_DCACHE_BYTES      equ 65536
BOARD_L2_BYTES          equ 262144
;  L2 tag word: pa[27:18] in bits 9:0, state in 13:12.  GUESS: see ip7.inc for the two variants
;  ide knows.
BOARD_L2_TAG_SHIFT      equ 18

BOARD_IREFILL           equ 4           ; GUESSES, as in ip15.inc
BOARD_DREFILL           equ 4
BOARD_RD_LAT            equ 5
BOARD_RD_WORD           equ 1
BOARD_WR_LAT            equ 5
BOARD_PROM_EXTRA        equ 7
BOARD_IO_EXTRA          equ 7
