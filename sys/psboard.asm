;
; psboard.asm - the description of a Power Series CPU board: the IP7, the IP13 or the IP15
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Assembled once for each of them (build.ps1, -dBOARD_IP7 ...): the board's constants
;  (boards/ip7.inc, ip13.inc, ip15.inc) as the board_t that sys/machine.asm takes when the run
;  has that board.  Its functions are the same for the three: sys/node.asm and sys/l2.asm, which
;  read what differs in g_board.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

extern mt_pins, l2_dma, l2_written, l2_flush, l2_holds, node_log_finish

BOARD_DESC l2_dma, l2_flush, l2_holds
