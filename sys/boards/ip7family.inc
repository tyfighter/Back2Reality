;
; ip7family.inc - what IP7, IP13 and IP15 have in common (software calls all three "IP7")
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The R3000 Power Series boards after IP5 differ, as far as software can tell, only in CPU clock,
;  cache sizes and CPU count.  Everything here is shared by every board of the family; the board
;  file (ip7.inc, ip13.inc, ip15.inc) includes this first and then defines what differs.
;
;  Sources (Ty, 2026-10-23..25, and the IRIX headers Ty pasted):
;    - MPSR layout: IP7/9 defines.  Board bits 7:3 = 0x08 (bit 7 = 0, bit 3 = 1), bits 23:20 = 0;
;      IP13 and IP15 read exactly the same value as IP7 (Ty).
;    - SBCC registers: 16 significant bits split over data bits 23:16 (high byte) and 7:0 (low
;      byte) on every IP7-class board (Ty: applies to all registers).
;    - L2 tag window: IP7STAG_BASE_ADDR 0xbc800004, one tag word per 16-byte line at a 16-byte
;      stride.  L2 data window: IP7SDATA_ADDR 0xbc000000.
;    - 3-way trigger: THREEWAY_TADDR 0xb8000000 (pa 0x18000000); status registers THREEWAY_STAT1/2
;      at pa 0x1fe00000 / 0x1fe00010 (bits: 2 start trigger, 1 end trigger, 0 saved A4).
;    - Interrupt wiring (Ty's 2018 notes): Int0 = SBCC level 0; Int1 = SBCC level 1 | DUARTs;
;      Int2 = SBCC level 2 | timer 0; Int3 = the R3010; Int4 = SBCC level 3 | timer 1;
;      Int5 = SBCC level 4 | MP Bus error.
;    - No DUART2: every IP7-class board has two CPUs (the half-populated 4D/310 IP13 is the
;      oddball, and Ty believes it had no DUART2 either).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%define BOARD_PFX       ps            ; their one module's names (sys.inc): ps_node_tick
BOARD_FAMILY            equ 7           ; 5 = IP5, 7 = IP7/IP13/IP15, 9 = IP9, 17 = IP17

; ── MPSR (pa 0x1f000000) ────────────────────────────────────────────────────────────────────────
; The bits that don't depend on the CPU's state: the board type bits (0x08 = IP7 class), FP chip
; present = 0 (bit 4 clear: every board has an R3010).  BEI is active low: bit 19 = 1 means no bus
; error interrupt is pending.  T0/T1 pending (bits 5/6) and the MP Bus ID (bits 2:0) are filled
; in per CPU when the register is read.
MPSR_STATIC             equ 0x00000008
MPSR_BEI_BIT            equ 19          ; 0 = MP Bus error interrupt pending
MPSR_BET_SHIFT          equ 16          ; MP Bus error type, bits 18:16
MPSR_T1_BIT             equ 6
MPSR_T0_BIT             equ 5

; ── SBCC data lanes ─────────────────────────────────────────────────────────────────────────────
; 1 = the 16-bit register value is {d[23:16], d[7:0]} (IP7 class); 0 = d[15:0] (IP5, IP9, IP17).
BOARD_SBCC_SPLIT        equ 1

; ── L2 diagnostic windows ───────────────────────────────────────────────────────────────────────
BOARD_L2TAG_PA          equ 0x1c800004  ; tag word of line n at BOARD_L2TAG_PA + 16 n
BOARD_L2DATA_PA         equ 0x1c000000  ; the data RAM, byte for byte
BOARD_HAS_IB            equ 0           ; IP5's instruction read buffer windows: IP5 only

; ── 3-way transfer ──────────────────────────────────────────────────────────────────────────────
%define BOARD_3WAY_TRIG_PA PA_3WAY_TRIG   ; (sys.inc) a store here is the trigger
BOARD_3WAY_STAT_PA      equ 0x1fe00000  ; THREEWAY_STAT1 (and STAT2 at +0x10)

; ── devices present ─────────────────────────────────────────────────────────────────────────────
BOARD_HAS_DUART2        equ 0           ; DUART2 at pa 0x1f400000: single-CPU boards (IP9, IP17)
