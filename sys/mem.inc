;
; mem.inc - the emulator's memory (sys/mem.asm): what its callers need
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Three kinds of memory come from sys/mem.asm's range:
;
;    a region       MEM_GET: what lasts a run, with a name
;    a block        mem_take, mem_give: what comes and goes (sys/osutil.asm os_valloc and os_reserve
;                   are the usual way to it)
;    an array       a module's variables of more than a page or so.  In its .bss:
;
;      hash_ptr:  array HASH_N * 4       ; the names, by their hash
;
;    is a pointer to that many bytes, zeros at first: mov rdx, [hash_ptr], then [rdx + rcx*4].
;    array BYTES [, ALIGNMENT (64)].  The name is the pointer's and ends in _ptr; without that, in a
;    comment, it is the array's (hash).  gfx/pipe.inc has the same for what each pipe has.
;
;  The arrays are there from the program's first instructions on: mem_start makes them, all in one
;  region.  Those that only some runs need are in a group of their own, which the module names
;  before its first array (%define ARRAYS onyx) and which something makes in time (MEM_ARRAYS):
;
;    all            everything else's: mem_start
;    ui             the interface's: ui/main.asm ui_main
;    onyx, mpbus    the Onyx's boards', the older machines': host/b2r.asm main, once it knows which
;    r4k            the CPUs' core's: r4k/r4kjit.asm r4k_jit, in the memory it is given
;
;  Between a module's variables is only the pointer.  So what has to be aligned says so itself; what
;  one thread keeps writing gets a cache line apart from the pointers that others read; and where
;  the variables from one to another are cleared in one go, there can't be an array among them.
;
;  A test library (-dMEM_STATIC) has no start: there the arrays are in its own data and the pointers
;  ready made, in a section of theirs; between the module's variables is the room of a pointer, so
;  that they lie as they do in the program.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%ifndef MEM_INC
%define MEM_INC 1

; a region's flags (none: read-write memory, zeroed)
MEM_CODE     equ 1                                ; executable too: translated code
MEM_RAM      equ 2                                ; the guest's RAM: at the range's start (once)
MEM_LARGE    equ 4                                ; on 2 MiB pages, where the process may have them

extern mem_get, mem_take, mem_give, mem_commit, mem_arrays

; MEM_GET bytes, flags, "name" -> rax = a new region, edx = 1 when it is on 2 MiB pages.  bytes:
; a constant, or rcx.  Clobbers the volatile registers, as any call
%macro MEM_GET 3.nolist
  [section .rdata]
%%name: db %3, 0
  __?SECT?__
  %ifnidni %1, rcx
  mov ecx, %1
  %endif
  mov edx, %2
  lea r8, [%%name]
  call mem_get
%endmacro

; an array's record: the linker joins a group's, .marray$GROUP_m, between its .marray$GROUP_a and
; .marray$GROUP_z
struc marray_t
  .ptr:    resd 1                                 ; its pointer's distance to __ImageBase, and in the
  .bytes:  resd 1                                 ;   upper bits which power of two its alignment is
endstruc
MARRAY_PTR   equ 27                               ; (how many bits the distance has)
extern __ImageBase                                ; (link.exe's)

%macro array 1-2.nolist 64
  %ifdef PS_OPEN                                  ; (between PIPE_STATE and PIPE_STATE_END)
    PS_ARRAY %00, %1, %2
  %else
    MEM_ARRAY %00, %1, %2
  %endif
%endmacro
%macro MEM_ARRAY 3.nolist
  %ifdef MEM_STATIC
  alignb 8
  resq 1
  [section .data]
  align 8, db 0
%1:
  dq %%room
  [section .bss$arrays bss align=16]
  alignb %3
%%room:
  resb %2
  __?SECT?__
  %else
  %ifndef ARRAYS
    %define ARRAYS all
  %endif
  alignb 8
%1:
  resq 1
  [section .marray$%[ARRAYS]_m rdata align=4]
  dd %1 + (__ilog2e__(%3) << MARRAY_PTR) wrt ..imagebase
  dd %2
  __?SECT?__
  %endif
%endmacro

; ARRAY_GROUP group: FIRST_ARRAY and LAST_ARRAY are where its records begin and end
%macro ARRAY_GROUP 1.nolist
  [section .marray$%1_a rdata align=4]
%%first:
  [section .marray$%1_z rdata align=4]
%%last:
  __?SECT?__
  %xdefine FIRST_ARRAY %%first
  %xdefine LAST_ARRAY  %%last
%endmacro

; MEM_ARRAYS group, flags, "name": the group's arrays, in a region of that name.  Clobbers the
; volatile registers, as any call
%macro MEM_ARRAYS 3.nolist
  %ifndef MEM_STATIC
  ARRAY_GROUP %1
  [section .rdata]
%%name: db %3, 0
  __?SECT?__
  lea rcx, [FIRST_ARRAY]
  lea rdx, [LAST_ARRAY]
  lea r8, [%%name]
  mov r9d, %2
  call mem_arrays
  %endif
%endmacro

%endif
