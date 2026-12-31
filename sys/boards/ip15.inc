;
; ip15.inc - the IP15 CPU board (4D/420, 4D/440, 4D/480)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  2x R3000A + R3010A at 40 MHz.  Per CPU: 64 KiB I-cache, 64 KiB D-cache, 1 MiB L2 (data only).
;  (Ty, 2026-10-23.)  An IP7-class board: everything else is in ip7family.inc.
;
;  Timing constants marked GUESS have no source yet; they only shape the cycle counts, the PROM
;  doesn't depend on them (it times with the 8254).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "boards/ip7family.inc"

%define BOARD_NAME      "IP15"
%define BOARD_DESC_PFX  ip15          ; its board_t's name (sys.inc): ip15_board_desc
BOARD_MHZ               equ 40          ; --cpu-mhz: the clock it was made with, the only one
BOARD_MAC3              equ 0x15        ; the default MAC address's fourth byte (lance.asm)
BOARD_CPUS              equ 2           ; CPUs on one board (MP Bus IDs 2n and 2n+1)
BOARD_CPU_HZ            equ 40000000

BOARD_ICACHE_BYTES      equ 65536
BOARD_DCACHE_BYTES      equ 65536
BOARD_L2_BYTES          equ 1048576     ; 64K tags (IP15STAG_END_ADDR 0xbc8ffff4)
;  L2 tag word: state in bits 13:12, pa[27:20] in bits 9:2; the other bits aren't there (read 0).
;  From ide: its L2 setup (0xb001c2d0) uses mask 0x33fc for a 1 MiB L2, and its SDENDIAN test
;  expects tag 0x10 for the lines of pa 0x400000.
BOARD_L2_TAG_SHIFT      equ 18          ; the tag's pa bits are at pa >> this

; R3000 bus timing, in CPU cycles (r3k.inc section 4).  All GUESSES: the L2 / read buffer path is
; not described yet.  A 4-word refill matches the 16-byte L2 / MP Bus line.
BOARD_IREFILL           equ 4
BOARD_DREFILL           equ 4
BOARD_RD_LAT            equ 6
BOARD_RD_WORD           equ 1
BOARD_WR_LAT            equ 5
BOARD_PROM_EXTRA        equ 8           ; extra latency of an (uncached) PROM word read
BOARD_IO_EXTRA          equ 8           ; extra latency of a CPU-local device read
