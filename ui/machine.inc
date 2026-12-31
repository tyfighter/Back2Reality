;
; machine.inc - a machine as the interface knows it: its settings, its folder, its process (ui/machine.asm)
;
%ifndef MACHINE_INC
%define MACHINE_INC 1

PATHS      equ 260                                ; the longest path, letters
MACHINES   equ 64
DISKS      equ 14
SHARES     equ 16
PIPES      equ 3

struc disk_t
  .unit:    resd 1                                ; its controller * 16 + its number
  .cd:      resd 1                                ; 1: a CD-ROM drive, whose .path may be empty
  .make:    resd 1                                ; (in a draft: settings.asm) so many GB: its file is still to be made
  .pad:     resd 1
  .path:    resw PATHS                            ; as the settings have it: from the machine's folder on, or whole
endstruc
struc share_t
  .ro:      resd 1                                ; 1: IRIX can only read it
  .path:    resw PATHS
endstruc
struc set_t                                       ; the settings: machine.txt
  .name:    resw 64
  .model:   resd 1                                ; MODEL_*
  .cpus:    resd 1
  .mhz:     resd 1
  .mem:     resd 1                                ; MiB
  .pipes:   resd 1                                ; RealityEngines, and what each has
  .rms:     resd PIPES
  .rmtype:  resd PIPES
  .w:       resd 1                                ; IRIX's desktop
  .h:       resd 1
  .refresh: resd 1                                ; 1: IRIX draws as often as the monitor shows a picture
  .exact:   resd 1                                ; 1: the RealityEngine's own microcode (venice JIT)
  .apart:   resd 1                                ; several displays: 0 side by side, 1 one above the other
  .ether:   resd 1                                ; ETHER_*
  .sound:   resd 1                                ; SOUND_*
  .oneth:   resd 1                                ; 1: all processors take turns on one thread of Windows'
  .forget:  resd 1                                ; 1: what a run writes on its disks is gone with it
  .bare:    resd 1                                ; 1: without its RealityEngine: only the serial console
  .raw:     resd 1                                ; 1: the mouse's own steps, without Windows' acceleration
  .disks_n: resd 1
  .shares_n: resd 1
  .adapter: resw 128
  .mac:     resw 24
  .ports:   resw 6 * 64                           ; where the serial ports 72 to 77 lead
  .nvram:   resw PATHS                            ; these four: nothing: as usual
  .prom:    resw PATHS
  .ioprom:  resw PATHS
  .geprom:  resw PATHS
  .options: resw 256                              ; more options, as on a command line
  .notes:   resw 1024
  .last:    resw 32                               ; when it was last used: YYYY-MM-DD hh:mm
  .others:  resw 1024                             ; lines of the file that we don't know: they stay in it
  .disks:   resb DISKS * disk_t_size
  .shares:  resb SHARES * share_t_size
endstruc
ETHER_NONE equ 0
ETHER_AUTO equ 1
ETHER_NAME equ 2                                  ; .adapter
SOUND_NONE equ 0
SOUND_AUTO equ 1
SOUND_ONLY equ 2                                  ; no other program's meanwhile

struc mach_t
  .set:     resb set_t_size
  .folder:  resw PATHS                            ; "": this one is free
  .state:   resd 1                                ; M_*
  .code:    resd 1                                ; how it ended last
  .pid:     resd 1
  .up:      resd 1                                ; 1: IRIX runs in it
  .proc:    resq 1
  .page:    resq 1                                ; its shared memory (host/page.inc)
  .since:   resq 1                                ; when it started (GetTickCount64)
  .bytes:   resq 1                                ; what its disks take
  .image:   resq 1                                ; its last screen, for d_image, or 0
  .iw:      resd 1                                ; that one's size
  .ih:      resd 1
  .stamp:   resq 1                                ; and its file's time
  .load:    resb 64                               ; how busy each processor is, 0 to 100
  .told_w:  resq 1                                ; where its window was told to be: in which of ours,
  .told_at: resq 1                                ;   and where there (WM_SCR_HOST's lParam),
  .told_front: resd 1                             ;   and whether that window is the active one
  .discs:   resd 1                                ; page_t.disc_n as it was last
  .asked:   resd 1                                ;   and page_t.ask_n
  .pad:     resd 1
  .dw:      resd 1                                ; its desktop as it was last (page_t.w and .h),
  .dh:      resd 1
  .was:     resd 1                                ;   its pictures a second, whether IRIX has the mouse, the full screen,
  .stop_was: resd 1                               ;   and page_t.stopping
  .shots:   resq 1                                ; its pictures' memory (host/page.inc PAGE_SCREEN), 0: not looked at yet
  .shot_at: resq 1                                ; when one was asked for last,
  .shot:    resd 1                                ;   and the last one that is in .image
  .cut:     resd 1                                ; 1: it was switched off: that isn't an error
  .kill_at: resq 1                                ; ... and if it is still there then, it is ended
  .con:     resq 1                                ; its console (console.asm con_t), 0: nobody has looked at it yet
  .con_was: resq 1                                ;   and how much it had said (page_t.con_n)
  .wanted:  resd 1                                ; the picture (page_t.shot) that is to go into a file, 0: none
  .anew:    resd 1                                ; 1: when it has ended it is switched on again
  .beat:    resd 1                                ; page_t.beat as it was last
  .acts:    resd 1                                ; the kinds of devices that did something lately: a bit each (PA_*)
  .acts_n:  resd 8                                ;   how often they have so far
  .noted:   resq 1                                ; what its status line says for a while: until then (GetTickCount64)
  .note:    resw 128
endstruc
%if set_t_size & 7 || mach_t_size & 7
  %error "machine.inc: whole quadwords are cleared"
%endif
M_OFF      equ 0
M_START    equ 1                                  ; its process runs, and hasn't said anything yet
M_RUN      equ 2

; the models: machine.asm's table, in this order
struc model_t
  .name:    resq 1                                ; as people know it
  .word:    resq 1                                ; as the settings' file has it,
  .system:  resq 1                                ;   and --system
  .cpu:     resq 1
  .pic:     resq 1                                ; PIC_*
  .cpus:    resq 1                                ; how many processors, 0: 1 or 2 to 24
  .mhz:     resq 1                                ; the usual clock
  .mem:     resq 1                                ; the usual memory, MiB
endstruc
MODEL_CRIMSON equ 10
MODEL_ONYX4   equ 11
MODEL_ONYX10  equ 12
MODELS        equ 13

CDS        equ 8                                  ; so many CDs that were used before are kept in mind

extern machs_ptr, machs_n, models, pic_of
; MACH register, number (32 bits): where that machine is.  The commonest registers have a routine
; each (mach_rbx ..: the number in the register's low half -> the place; keep every other register)
extern mach_rax, mach_rbx, mach_rcx
%define MACH_rax eax
%define MACH_rbx ebx
%define MACH_rcx ecx
%macro MACH 2
%ifdef MACH_%1
%ifnidn MACH_%1, %2
  mov MACH_%1, %2
%endif
  call mach_%1
%else
  MACH_AT %1, %2
%endif
%endmacro
%macro MACH_AT 2
  movsxd %1, %2
  imul %1, %1, mach_t_size
  add %1, [machs_ptr]
%endmacro

%endif
