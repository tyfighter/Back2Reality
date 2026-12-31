;
; pipe.inc - a RealityEngine pipe's state: pipe_t, reached through rbp
;
; ═════════════════════════════════════════════════════════════════════════════════════════════════
;  Everything the emulator keeps for one RealityEngine pipe is one block of memory, pipe_t, which
;  pipe_new (gfx/pipes.asm) allocates and fills in.  rbp holds its address wherever the pipe's
;  modules run: on the pipe thread, the GEs' workers and Vulkan's thread from their starts, on the
;  host's thread from pipe_new on, and on a CPU's thread inside sys/mpg.asm's entry points
;  (PIPE_ENTER).  So a second pipe is a second block, and the same code
;  (docs/re.md "A pipe's state").  What is done for each pipe in turn on one thread goes through
;  EACH_PIPE.
;
;  pipe_t is small: the modules' variables and small tables, and the addresses of the pipe's large
;  arrays, which are outside it (array, below).  So every name is at most 64 KB from rbp (an error
;  below otherwise), and what runs together is together in the cache and in the TLB.  x86-64 has
;  offsets of one byte and of four: the first 128 bytes go to the part whose names the code uses
;  most.
;
;  rbp is callee-saved in the Win64 ABI, so Windows, Vulkan and the translated GE and CP code give
;  it back.  The pipe's modules never write it, but for a thread's start, PIPE_ENTER, and
;  gfx/gework.asm's calls of gefw.obj (gef.asm's GEF_W), which touch no state of a pipe's.
;
;  A module declares its state as it would in .data and .bss, between PIPE_STATE and
;  PIPE_STATE_END:
;
;    PIPE_STATE raster                 the module's part of pipe_t (below)
;    g_draw_n:  resd 1                 [g_draw_n] is then [rbp + its offset]: the label is an
;    p418e:     dd 2                   offset into pipe_t, and a macro of its name adds rbp.  A
;    g_texw_ptr: array TEXM_WMAX * 4   value (db, dw, dd, dq, times) is there when pipe_new
;    PIPE_STATE_END                    returns.  array BYTES [, ALIGNMENT (64)] is the address
;                                      of an array outside pipe_t, its bytes zero at first.
;
;  What is larger than a KB or so is an array: mov rdx, [g_texw_ptr], then [rdx + rcx*4].  The name
;  is the pointer's and ends in _ptr; without that, in a comment, it is the array's (g_texw).  A
;  table used at fixed offsets stays in pipe_t, as the MPG's registers do: there it needs no
;  pointer.
;
;  What one thread writes goes on other cache lines than what another reads all the time: alignb 64
;  between the two, since no array lies between them any more.  (One line that changed hands at each
;  entry to kept window code made replays up to 9% longer: docs/perf-ledger.md section 25.)
;
;  A name must be declared before the code that uses it: above it there is no macro yet, and the
;  bare offset isn't an address.  A label alone on its line gets no macro either (a range's ends
;  are such labels: rst_0 - rst_1 and the like), so its data goes on the same line.
;
;    PIPE_EXTERN g_draw_n, ...         another module's state, as extern (and the module that has
;                                      it lists it in a plain global)
;    PIPE_OFS(g_draw_n)                the offset alone, for a table in .rdata
;    [rax + PIPE_OFS(g_draw_n)]        the same in the pipe at rax
;
;  What the pipes share is the modules' own: the options, the hooks, the Vulkan device, the windows
;  (gfx/screen.asm), the host's input, the log.  Its large arrays are arrays too (sys/mem.inc).
; ═════════════════════════════════════════════════════════════════════════════════════════════════
;

%ifndef PIPE_INC
%define PIPE_INC 1

%include "mem.inc"                                ; (array)

PIPES_MAX       equ 3                             ; pipes a machine can have (gfx/pipes.asm)
PIPE_TAKE       equ 1024                          ; FIFO stores at once, at most (gfx/pipe.asm
                                                  ; pipe_take)

; a module's part of pipe_t, in bytes: what it uses, rounded up (too small a part is an error at
; the module's end: PIPE_STATE_FITS).  Each is a multiple of 64, a cache line: what the threads
; write is apart, as far as a module keeps it apart
PS_HLEGL        equ 0x2200
PS_VOF          equ 0x80
PS_IRIXCUR      equ 0x80
PS_RASTER       equ 0x2400
PS_HLE          equ 0x800
PS_HLEX         equ 0x700
PS_PIPE         equ 0x400
PS_CP           equ 0x200
PS_GEF          equ 0x200
PS_GEWORK       equ 0x180
PS_JIT          equ 0x400
PS_CAPTURE      equ 0x80
PS_VK           equ 0x1800
PS_VKTHREAD     equ 0x200
PS_MPG          equ 0x2300
PS_FCG          equ 0x400
PS_PSTAT        equ 0xB00
PS_PIPES        equ 0x240
PS_HOST_PIPE    equ 0x300
PS_SCREEN       equ 0x80

struc pipe_t
  .hlegl:       resb PS_HLEGL                     ; gfx/hlegl.asm: venice HLE's GL (the first 128
                                                  ; bytes: its most used names)
  .hle:         resb PS_HLE                       ; gfx/hle.asm, hlex.asm: its commands, X's
  .hlex:        resb PS_HLEX
  .vof:         resb PS_VOF                       ; gfx/vof.asm: the configuration, the video format
  .raster:      resb PS_RASTER                    ; gfx/raster.asm: the raster's registers, the
                                                  ; primitive and the texture in hand, the DG2's
  .pipe:        resb PS_PIPE                      ; gfx/pipe.asm: the FIFO, the output bus
  .cp:          resb PS_CP                        ; gfx/cp.asm: the CP's translator
  .gef:         resb PS_GEF                       ; gfx/gef.asm: the GEF
  .gework:      resb PS_GEWORK                    ; gfx/gework.asm: the GEs' threads
  .jit:         resb PS_JIT                       ; gfx/i860jit.asm: the GEs' translator
  .capture:     resb PS_CAPTURE                   ; gfx/capture.asm: a capture
  .vk:          resb PS_VK                        ; gfx/vk.asm: its objects, frame slots
  .vkthread:    resb PS_VKTHREAD                  ; gfx/vkthread.asm: Vulkan's thread
  .mpg:         resb PS_MPG                       ; sys/mpg.asm: the MPG and its registers
  .fcg:         resb PS_FCG                       ; sys/fcg.asm: the Onyx's FCG in front of it
  .irixcur:     resb PS_IRIXCUR                   ; sys/irixcur.asm: where IRIX keeps its cursor
  .pstat:       resb PS_PSTAT                     ; gfx/pstat.asm: its counters
  .pipes:       resb PS_PIPES                     ; gfx/pipes.asm: which pipe it is
  .host:        resb PS_HOST_PIPE                 ; host/b2r.asm: its presents, its files' names
  .screen:      resb PS_SCREEN                    ; gfx/screen.asm: where its display is
endstruc
%if pipe_t_size > 0x10000
  %error "pipe_t: a name's offset must fit 16 bits (an array's place is behind it: array)"
%endif

extern pipe_new, g_pipes, g_npipes                ; (gfx/pipes.asm)

; PIPE_OFS(name): a state name's offset in pipe_t
%define PIPE_OFS(x) ((x) - rbp)

; the macro of a state name: its label behind rbp.  The label is written with NASM's $ (an
; identifier, whatever its name), as $name isn't the macro's name: an argument of a %macro is
; expanded when the macro is called and again in its body, and has to come out the same
%macro PS_NAME 1.nolist
  %define %1 (rbp + $ %+ %1)
%endmacro

; PIPE_EXTERN name, ...: another module's state
%macro PIPE_EXTERN 1-*.nolist
  %rep %0
    extern %1
    PS_NAME %1
    %rotate 1
  %endrep
%endmacro

; a line of state: PS_RES label, the reservation; PS_DATA label, the data; PS_ARRAY label, an
; array's bytes, its alignment.  Data goes into a record of .pinit (u16 the offset, u16 the bytes,
; the bytes), an array into one of .parray (u16 its pointer's offset, u16 which power of two its
; alignment is, u32 the bytes), for pipe_new.  PS_LABEL: the label, its macro, and its offset and
; name in .psym, which stays in the object file, for the tools (tools/livestate.py: the labels are
; absolute symbols, which the debug information leaves out).  A block's first record there is -1 and
; the part's name
%macro PS_LABEL 1.nolist
%%at:
  %defstr PS_STR %1
  [section .psym]
  DD %%at
  DB PS_STR, 0
  [absolute %%at]
%1:
  PS_NAME %1
%endmacro
%macro PS_RES 2+.nolist
  %ifnempty %1
    PS_LABEL %1
  %endif
  %2
%endmacro
%macro PS_DATA 2+.nolist
  %ifnempty %1
    PS_LABEL %1
  %endif
%%at:
  [section .pinit$m]
  DW %%at, %%end - %%bytes
%%bytes:
  %2
%%end:
  [absolute %%at]
  RESB %%end - %%bytes
%endmacro
%macro PS_ARRAY 3.nolist
  alignb 8
  PS_LABEL %1
%%at:
  [section .parray$m]
  DW %%at, __ilog2e__(%3)
  DD %2
  [absolute %%at]
  RESQ 1
%endmacro

; PIPE_ENTER [n], PIPE_LEAVE: around a function a thread calls that has no pipe's block in rbp (a
; CPU's, in sys/mpg.asm): its rbp kept on the stack, and pipe n's block in it (n: a register, of 64
; bits; none: pipe 0).  0 in rbp: there is no such pipe
%macro PIPE_ENTER 0-1.nolist
  push rbp
  %if %0
  lea rbp, [g_pipes]
  mov rbp, [rbp + %1*8]
  %else
  mov rbp, [g_pipes]
  %endif
%endmacro
%macro PIPE_LEAVE 0.nolist
  pop rbp
%endmacro

; EACH_PIPE function: called for each pipe in turn, with its block in rbp; pipe 0's is in it after.
; The function takes no arguments and returns nothing.  (With one pipe, a compare and a load more
; than the call.)
%macro EACH_PIPE 1.nolist
  call %1
  %assign PS_I 1
  %rep PIPES_MAX - 1
  cmp dword [g_npipes], PS_I
  jbe %%done
  mov rbp, [g_pipes + PS_I * 8]
  call %1
  %assign PS_I PS_I + 1
  %endrep
%%done:
  mov rbp, [g_pipes]
%endmacro

; PIPE_STATE part: the lines up to PIPE_STATE_END are state of the pipe's.  A module can have
; several such blocks: they follow one another in its part
%macro PIPE_STATE 1.nolist
  section .pinit$m rdata align=1
  section .parray$m rdata align=4
  section .psym info align=1                      ; (the linker leaves it out of the program)
  %defstr PS_STR %1
  DD -1
  DB PS_STR, 0
  %ifndef PS_AT
    %define PS_PART %1
    %define PS_AT pipe_t.%1
  %endif
  absolute PS_AT
  %macro resb 1+.nolist
    PS_RES %00, RESB %1
  %endmacro
  %macro resw 1+.nolist
    PS_RES %00, RESW %1
  %endmacro
  %macro resd 1+.nolist
    PS_RES %00, RESD %1
  %endmacro
  %macro resq 1+.nolist
    PS_RES %00, RESQ %1
  %endmacro
  %macro db 1+.nolist
    PS_DATA %00, DB %1
  %endmacro
  %macro dw 1+.nolist
    PS_DATA %00, DW %1
  %endmacro
  %macro dd 1+.nolist
    PS_DATA %00, DD %1
  %endmacro
  %macro dq 1+.nolist
    PS_DATA %00, DQ %1
  %endmacro
  %macro times 1+.nolist
    PS_DATA %00, TIMES %1
  %endmacro
  %define PS_OPEN                                 ; (array: PS_ARRAY)
%endmacro
%macro PIPE_STATE_END 0.nolist
%%end:
  %xdefine PS_AT %%end
  %unmacro resb 1+
  %unmacro resw 1+
  %unmacro resd 1+
  %unmacro resq 1+
  %unmacro db 1+
  %unmacro dw 1+
  %unmacro dd 1+
  %unmacro dq 1+
  %unmacro times 1+
  %undef PS_OPEN
  section .text
%endmacro

; PIPE_STATE_FITS bytes: at a module's end, an error unless its state fits its part
%macro PIPE_STATE_FITS 1.nolist
  section .pinit$m
  times -(PS_AT - pipe_t.%[PS_PART] > %1) db 0    ; its state doesn't fit its part of pipe_t
  section .text
%endmacro

%endif
