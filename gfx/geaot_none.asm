;
; geaot_none.asm - no profiling image of the GE code: what every ordinary build links
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A profiling build links the image tools/re/geaot.py makes from a run's translations (b2r -j)
;  in this module's place: every translated block of ge.u with a symbol, a source line per i860
;  instruction and an execution counter, so a profiler sees the GE code by name.  gfx/i860jit.asm
;  takes a block from it when its words still match DRAM (aot_find).  The layout of the table is
;  in i860jit.asm; here it is empty, and ge_run's only cost is the test of g_aot_n.
;  docs/re-ge.md "Profiling the GEs".
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

default rel
bits 64

global g_aot_n, g_aot_tab, g_aot_lo, g_aot_hi, g_aot_cnt

section .rdata
align 8
g_aot_n:    dd 0                                  ; blocks in the image
            dd 0
g_aot_tab:                                        ; (none)
g_aot_cnt:

section .text
g_aot_lo:                                         ; the image's code: [g_aot_lo, g_aot_hi)
g_aot_hi:
