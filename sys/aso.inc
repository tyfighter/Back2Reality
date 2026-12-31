;
; aso.inc - what the two halves of the Audio/Serial Option share (sys/aso.asm, sys/asoser.asm)
;
; A DMA channel of the HPC3, one of the eight for the PBus or one of the two for SCSI.  Both kinds
; follow the same descriptors in memory, four words each: where the bytes are, how many with two bits
; about its end, the next descriptor, nothing.

%ifndef ASO_INC
%define ASO_INC

; a descriptor's second word
DS_EOX          equ 0x80000000                    ; the last one
DS_XIE          equ 0x20000000                    ; an interrupt at its end
DS_COUNT        equ 0x3fff

struc ach_t
  .bp:      resd 1                                ; the buffer pointer, the next descriptor
  .dp:      resd 1
  .ctl:     resd 1                                ; the control register as written
  .left:    resd 1                                ; the descriptor's bytes left, its second word
  .flags:   resd 1
  .on:      resd 1                                ; it runs
  .int:     resd 1                                ; an interrupt waits
  .wpf:     resd 1                                ; the PBus': words a frame; 0: no device asks for it
  .gen:     resd 1                                ;   its device's clock generator, and the device
  .dev:     resd 1                                ;   (aso.asm DEV_*)
  .seen:    resq 1                                ;   the generator's frames it has done
  .looked:  resq 1                                ;   the generator's when a driver last looked at its
  .from:    resq 1                                ;   pointer, those it had done then, 1: one does look
  .looks:   resd 1                                ;   (aso.asm chan_run)
            resd 1
  .desc:    resq 1                                ; the descriptor's place in memory
endstruc

%ifndef ASO_ASM
extern g_aso                    ; its adapter on the IO4, 5 (--aso); -1: no board
extern aso_now                  ; u64  aso_now(): the bus clock
extern aso_lines                ; void aso_lines(): the interrupts, after an .int has changed
extern aso_fetch                ; u32  aso_fetch(ach_t *): its next descriptor: 1, or 0 where none is
extern aso_dma_pa               ; rdx = aso_dma_pa(edx): the physical address of a GIO device's
%endif

%endif
