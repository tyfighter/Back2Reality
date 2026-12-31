;
; osutil.inc - memory that grows (sys/osutil.asm os_reserve, os_grow)
;

%ifndef OSUTIL_INC
%define OSUTIL_INC 1

; addresses reserved, and pages with memory behind them as they are needed.  What was given out never
; moves.  .used can be set back to 0 to give the same memory out again (it isn't zeros then)
struc ar_t
  .base:    resq 1
  .used:    resq 1                                ; bytes given out
  .ok:      resq 1                                ; bytes with memory
  .max:     resq 1                                ; bytes reserved
endstruc

%endif
