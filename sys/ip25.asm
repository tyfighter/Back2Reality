;
; ip25.asm - the IP25 CPU board: the Onyx's and the Challenge's R10000s, in the IP19's place
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The board's description (sys.inc board_t; boards/ip25.inc has its constants), what its R10000s are
;  set to at a reset (ip25_config), and nothing else: an IP25 is an IP19 with other processors, on the
;  same Ebus beside the same MC3 and IO4 boards, and the modules that are the IP19's serve it too, one
;  build for both (Ty's request, 2026-12-22).  They ask g_family where the two differ:
;
;    sys/ip19.asm    ERTOIP has 21 bits, not 11 (ertoip_mask).  Registers that the IP19's CC hasn't:
;                    SCRATCH (0x18000500), in which IRIX's exception handlers keep a register, and
;                    ERADDR, ERTAG, ERSYSBUS and DEBUG0-2, which keep what is written (reg25).  The
;                    configuration registers: 0x20 says the chip's revision (cc_reset), 0x26-0x2f show
;                    any CPU this one's SCRATCH and error registers (cfg25), and 0x29 clears its errors.
;                    No boot-mode PROM at 0x19000000: the modes are in the PROM itself, at 0x400.
;                    XContext has a page table base of its own, which its kernel writes (cpu_to).
;    sys/fcg.asm     A program's stores into the write gatherer have a graphics command's number in a
;                    data word of its own, not in the address (run_in25).  The gatherer is in the
;                    R10000 (uncached accelerated stores: um 55, 91), and what flushes it is any
;                    uncached load, not a store of the command 0xff.
;    sys/irixfix.asm the IP25's kernel has its own code where IRIX is mended.
;    host/b2r.asm Which PROM it has, how the CPUs start (Config, their caches), when the tag and data
;                    arrays of the caches go (onyx_mode) and which refills are done natively.
;
;  What is behind that: the core is told that its CPUs are R10000s (board_t.core; r10k/r10k.inc).
;  Up to 24 CPUs, -M's threads, their parking, the cues, the clocks, the IO4s, the pipes and the
;  memory are the IP19's, unchanged.  docs/ip25.md has the account of the board and where each fact
;  is from.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "r4k.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global ip25_config
extern g_prom
extern mt_pins, l2_dma, l2_written, ip19_none     ; (sys/ip19.asm, as its other entry points)
extern node_log_finish

BOARD_DESC l2_dma, ip19_none, ip19_none

section .text

;
; void ip25_config(r4k_t *rcx): an R10000's configuration at reset, which its PROM holds: the hardware shifts
; the word at 0x400 into the chip, and Config shows it in the same places, bits 24:0 (um 185, 270;
; INFERRED from the two and what the PROM's banner makes of it), under the primaries' sizes.  Sets Config,
; the caches' sizes and lines by it (r10k.inc 6), and the timer.  A PROM image without such a word - its
; bytes little-endian by it, or a secondary larger than the 4 MiB there is room for (host/b2r.asm
; cpu4_t) - has BOARD_CONFIG instead.  Clobbers rax, rcx, rdx, r8.
;
CFG_BE       equ 1 << 15
CFG_SS       equ 7 << 16                          ; the secondary: 512 KiB << SS
CFG_32K      equ 3 << 29 | 3 << 26                ; IC, DC: 4 KiB << 3
ip25_config:
  mov r8, rcx
  mov rax, [g_prom]
  mov eax, [rax + 0x400]
  and eax, 0x01ffffff
  or eax, CFG_32K
  test eax, CFG_BE
  jz .own
  mov ecx, eax
  and ecx, CFG_SS
  cmp ecx, 3 << 16
  jbe .have
.own:
  mov eax, BOARD_CONFIG
.have:
  mov [r8 + r4k_t.config], eax
  mov dword [r8 + r4k_t.timer_on], 1              ; (the R10000 has no mode bit that turns it off)
  mov dword [r8 + r4k_t.size_i], 32 << 10
  mov dword [r8 + r4k_t.size_d], 32 << 10
  mov dword [r8 + r4k_t.line_i], 64
  mov dword [r8 + r4k_t.line_d], 32
  mov ecx, eax
  shr ecx, 16
  and ecx, 7
  mov edx, 512 << 10
  shl edx, cl
  mov [r8 + r4k_t.size_s], edx
  mov ecx, eax
  shr ecx, 13                                     ; its line: 64 or 128
  and ecx, 1
  mov edx, 64
  shl edx, cl
  mov [r8 + r4k_t.line_s], edx
  ret
