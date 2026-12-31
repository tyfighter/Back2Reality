;
; naptest.asm - whether an IP17's guest works (sys/ip17.asm ip17_after) without the emulator, as a DLL:
; what that module needs of the others, for test/naptest.py, which plays the R4000's runs
; (build.ps1 -Test)
;
;  nap_at: where the test finds what it writes in the CPU's state (r4k_t, r4k/r4k.inc), and that
;  state's size.  Nothing else of the module is called: its other needs are one RET and one zero.
;
%include "r4k.inc"
default rel
bits 64

; NEEDS kind, name, ...: names that ip17.asm takes from other modules
%macro NEEDS 2-*
  %rep %0 - 1
    %rotate 1
    global %1
%1:
  %endrep
%endmacro

global nap_at, g_ram, g_ram_size

section .rdata
align 4
nap_at: dd r4k_t_size, r4k_t.wrote, r4k_t.stat_exc, r4k_t.mode, r4k_t.kernel, r4k_t.pc, r4k_t.regs
        dd r4k_t.hi, r4k_t.lo, r4k_t.fpr, r4k_t.fcr31, r4k_t.now, r4k_t.post_n

section .data
align 16
NEEDS data, g_node, g_prom, g_prom_mask, g_trace, g_quit, g_watch
NEEDS data, g_board, g_dev_host, g_dev_now, g_fx_ctx, g_mt, r3k_be_mask, g_idle_active
  dq 0, 0
g_ram:      dq 0                                  ; (the kernel's code, the test's)
g_ram_size: dd 0

section .text
NEEDS code, r4k_set_pins, r4k_written, r4k_count_src
NEEDS code, pit_init, pit_read, pit_write, pit_tick, pit_t0_ack, pit_ack0, pit_ack1
NEEDS code, duart_init, duart_read, duart_write, duart_tick, sbcc_init, sbcc_read, sbcc_write
NEEDS code, io_read, io_write, io_vme_read, io_vme_write, io_berr, mpg_read, mpg_write, mpg_p3way
NEEDS code, mpg_p3way_n, mpg_there
NEEDS code, log_str, log_hex32, log_hex8, log_hex64, log_dec, log_char, log_nl, log_flush
  ret
