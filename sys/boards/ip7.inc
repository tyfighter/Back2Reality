;
; ip7.inc - the IP7 CPU board (4D/220, 4D/240, 4D/280)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  2x R3000 + R3010 at 25 MHz.  Per CPU: 64 KiB I-cache, 64 KiB D-cache, 256 KiB L2 (Ty,
;  2026-10-23).  An IP7-class board: everything else is in ip7family.inc.  Timing: see ip15.inc.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "boards/ip7family.inc"

%define BOARD_NAME      "IP7"
%define BOARD_DESC_PFX  ip7           ; its board_t's name (sys.inc): ip7_board_desc
BOARD_MHZ               equ 25          ; --cpu-mhz: the clock it was made with, the only one
BOARD_MAC3              equ 0x07        ; the default MAC address's fourth byte (lance.asm)
BOARD_CPUS              equ 2
BOARD_CPU_HZ            equ 25000000

BOARD_ICACHE_BYTES      equ 65536
BOARD_DCACHE_BYTES      equ 65536
BOARD_L2_BYTES          equ 262144      ; 16K tags (IP7STAG_END_ADDR 0xbc83fff4)
;  L2 tag word: ide (0xb001c6b8) knows two 256 KiB tag RAMs, told apart by writing -1 to a tag
;  and reading bits 1:0 back: 0 -> pa[27:18] in bits 11:2 (mask 0x3ffc), 3 -> pa[27:18] in bits
;  9:0 (mask 0x33ff).  GUESS: IP7 has the first (the same layout as IP15's, shifted), IP13 the
;  second.  State is in bits 13:12 either way.
BOARD_L2_TAG_SHIFT      equ 16

BOARD_IREFILL           equ 4           ; GUESSES, as in ip15.inc
BOARD_DREFILL           equ 4
BOARD_RD_LAT            equ 4
BOARD_RD_WORD           equ 1
BOARD_WR_LAT            equ 4
BOARD_PROM_EXTRA        equ 5
BOARD_IO_EXTRA          equ 5
