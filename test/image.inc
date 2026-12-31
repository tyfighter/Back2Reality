;
; image.inc - the R3000 test image format (.r3kt) and the macros that build one from a NASM file
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  A test image is a self-describing binary: machine configuration, initial state, memory
;  contents, and the expected final state.  The same format is produced by NASM (directed tests,
;  test/cases/*.s, using the macros below) and by Python (test/gen/fuzz.py), and consumed by the
;  NASM runner (test/runner.asm) and the Python reference model (test/gen/refmodel.py).
;
;  All fields are little-endian u32.  Memory contents (segments, memory checks) are in the guest
;  memory representation (host-native words, r3k.inc section 2).
;
;  ┌───────┬──────────────────┬─────────────────────────────────────────────────────────────────┐
;  │ off   │ field            │                                                                 │
;  ├───────┼──────────────────┼─────────────────────────────────────────────────────────────────┤
;  │   0   │ magic            │ 'R3KT'                                                          │
;  │   4   │ version          │ 2                                                               │
;  │   8   │ name[56]         │ NUL padded                                                      │
;  │  64   │ ram_size         │ bytes of RAM at pa 0                                            │
;  │  68   │ icache_size      │ bytes of I-cache data (4K..256K, power of 2)                    │
;  │  72   │ dcache_size      │ bytes of D-cache data                                           │
;  │  76   │ irefill          │ words per I-cache refill (1..32, power of 2)                    │
;  │  80   │ drefill          │ words per D-cache refill                                        │
;  │  84   │ rd_lat           │ r3k.inc section 4                                               │
;  │  88   │ rd_word          │                                                                 │
;  │  92   │ wr_lat           │                                                                 │
;  │  96   │ mult_cycles      │                                                                 │
;  │ 100   │ div_cycles       │                                                                 │
;  │ 104   │ max_cycles       │ the run fails if the program hasn't halted by then              │
;  │ 108   │ init_pc          │ first fetch address                                             │
;  │ 112   │ init_status      │ COP0 Status after reset                                         │
;  │ 116   │ init_pins        │ interrupt pins [5:0], CpCond [11:8]                             │
;  │ 120   │ nseg             │ number of segments                                              │
;  │ 124   │ seg_off          │ file offset of the segment table                                │
;  │ 128   │ init_regs[32]    │ r0 ignored                                                      │
;  │ 256   │ init_hi          │                                                                 │
;  │ 260   │ init_lo          │                                                                 │
;  │ 264   │ exp_flags        │ IMG_EXP_* : what to check                                       │
;  │ 268   │ exp_reg_mask     │ bit n: check rn                                                 │
;  │ 272   │ exp_regs[32]     │                                                                 │
;  │ 400   │ exp_hi           │                                                                 │
;  │ 404   │ exp_lo           │                                                                 │
;  │ 408   │ exp_cycles       │ the cycle at which the halting write completes on the bus       │
;  │ 412   │ exp_instret      │ instructions retired at the end of the run                      │
;  │ 416   │ exp_cop0_mask    │ bit n: check COP0 register n (0..15)                            │
;  │ 420   │ exp_cop0[16]     │                                                                 │
;  │ 484   │ exp_halt         │ the value written to the halt register                          │
;  │ 488   │ nmem             │ number of memory checks                                         │
;  │ 492   │ mem_off          │ file offset of the memory check table                           │
;  │ 496   │ prid             │ COP0 PRId                                                       │
;  │ 500   │ flags            │ bit 0: instruction streaming (r3k.inc section 4)                │
;  │       │                  │ bits 2:1: the partial store build the expectations are for:     │
;  │       │                  │   0 either (no cached partial stores), 1 invalidate, 2 RMW      │
;  │ 504   │ fcr0             │ R3010 implementation/revision (FCR0)                            │
;  │ 508   │ fpint            │ the interrupt pin (0..5) the R3010's FpInt drives               │
;  │ 512   │ init_fgr[32]     │ R3010 FGRs                                                      │
;  │ 640   │ init_fcr31       │ (Cause is ignored: the initial state never asserts FpInt)       │
;  │ 644   │ exp_fgr_mask     │ bit n: check FGR n                                              │
;  │ 648   │ exp_fgr[32]      │                                                                 │
;  │ 776   │ exp_fcr31        │                                                                 │
;  │ 1024  │                  │ end of header                                                   │
;  └───────┴──────────────────┴─────────────────────────────────────────────────────────────────┘
;
;  Segment table entry / memory check entry (12 bytes): paddr, size (bytes, multiple of 4),
;  file offset of the data.  Segments with paddr in [0x1FC00000, 0x20000000) go to the PROM, the
;  rest to RAM.  A memory check compares RAM [paddr, paddr + size) with the data.
;
;  The test machine (sys/testbus.asm):
;      RAM          pa [0, ram_size)
;      halt         pa 0x1F000000   a write ends the test; the data is the halt code
;      putc         pa 0x1F000004   a write prints the low byte (debugging aid)
;      clock        pa 0x1F000008   a write records its completion cycle (start); a read returns
;                                   latch - start
;      latch        pa 0x1F00000C   a write records its completion cycle (t_calib)
;      PROM        pa 0x1FC00000   512 KB, read only
;      anything else: bus error
;
;  The run ends at the end of the cycle in which the halting store does MEM.
;

%ifndef IMAGE_INC
%define IMAGE_INC 1

IMG_MAGIC           equ 'R3KT'
IMG_VERSION         equ 2
IMG_HDR_SIZE        equ 1024

IMG_NAME            equ 8
IMG_RAM_SIZE        equ 64
IMG_ICACHE_SIZE     equ 68
IMG_DCACHE_SIZE     equ 72
IMG_IREFILL         equ 76
IMG_DREFILL         equ 80
IMG_RD_LAT          equ 84
IMG_RD_WORD         equ 88
IMG_WR_LAT          equ 92
IMG_MULT_CYCLES     equ 96
IMG_DIV_CYCLES      equ 100
IMG_MAX_CYCLES      equ 104
IMG_INIT_PC         equ 108
IMG_INIT_STATUS     equ 112
IMG_INIT_PINS       equ 116
IMG_NSEG            equ 120
IMG_SEG_OFF         equ 124
IMG_INIT_REGS       equ 128
IMG_INIT_HI         equ 256
IMG_INIT_LO         equ 260
IMG_EXP_FLAGS       equ 264
IMG_EXP_REG_MASK    equ 268
IMG_EXP_REGS        equ 272
IMG_EXP_HI          equ 400
IMG_EXP_LO          equ 404
IMG_EXP_CYCLES      equ 408
IMG_EXP_INSTRET     equ 412
IMG_EXP_COP0_MASK   equ 416
IMG_EXP_COP0        equ 420
IMG_EXP_HALT        equ 484
IMG_NMEM            equ 488
IMG_MEM_OFF         equ 492
IMG_PRID            equ 496
IMG_FLAGS           equ 500
IMG_FLAG_ISTREAM    equ 1
IMG_FLAG_PSTORE_SHIFT equ 1           ; bits 2:1, values R3K_PSTORE_INVAL / R3K_PSTORE_RMW_MODE
IMG_FLAG_PSTORE     equ 6
IMG_FCR0            equ 504
IMG_FPINT           equ 508
IMG_INIT_FGR        equ 512
IMG_INIT_FCR31      equ 640
IMG_EXP_FGR_MASK    equ 644
IMG_EXP_FGR         equ 648
IMG_EXP_FCR31       equ 776

IMG_EXP_REGS_F      equ 1         ; exp_regs under exp_reg_mask
IMG_EXP_HILO_F      equ 2         ; exp_hi, exp_lo
IMG_EXP_CYCLES_F    equ 4         ; exp_cycles
IMG_EXP_INSTRET_F   equ 8         ; exp_instret
IMG_EXP_COP0_F      equ 16        ; exp_cop0 under exp_cop0_mask
IMG_EXP_HALT_F      equ 32        ; exp_halt
IMG_EXP_FGR_F       equ 64        ; exp_fgr under exp_fgr_mask
IMG_EXP_FCR31_F     equ 128       ; exp_fcr31

TEST_HALT_PA        equ 0x1F000000
TEST_PUTC_PA        equ 0x1F000004
TEST_CLOCK_PA       equ 0x1F000008
TEST_LATCH_PA       equ 0x1F00000C
TEST_PROM_PA        equ 0x1FC00000
TEST_PROM_SIZE      equ 0x00080000
TEST_HALT_VA        equ 0xBF000000          ; through kseg1

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Building an image in NASM
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;      %include "test.inc"
;      TEST "alu_basic"
;      CONFIG rd_lat, 6                      ; optional overrides of the defaults below
;      SEGMENT code, 0x80001000              ; vaddr (pa = vaddr & 0x1FFFFFFF unless given)
;        ADDIU t0, zero, 5
;        HALT
;      ENDSEGMENT
;      EXPECT_REG t0, 5
;      EXPECT_CYCLES 42
;      TEST_END
;
;  init_pc defaults to the start of the first segment.
;

%assign __cfg_ram_size     0x00800000
%assign __cfg_icache_size  0x00010000
%assign __cfg_dcache_size  0x00010000
%assign __cfg_irefill      4
%assign __cfg_drefill      1
%assign __cfg_rd_lat       8
%assign __cfg_rd_word      1
%assign __cfg_wr_lat       4
%assign __cfg_mult_cycles  12
%assign __cfg_div_cycles   35
%assign __cfg_max_cycles   1000000
%assign __cfg_init_status  0x00400000      ; BEV, kernel mode, interrupts off
%assign __cfg_init_pins    0
%assign __cfg_prid         0x00000230
%assign __cfg_istream      0
%assign __cfg_pstore       0                 ; 0 either, 1 invalidate, 2 read-modify-write
%assign __cfg_fcr0         0x00000330
%assign __cfg_fpint        3
%assign __nseg             0
%assign __nmem             0
%assign __exp_flags        0
%assign __exp_reg_mask     0
%assign __exp_cop0_mask    0
%assign __init_set         0
%assign __init_hi          0
%assign __init_lo          0
%assign __exp_hi           0
%assign __exp_lo           0
%assign __exp_cycles       0
%assign __exp_instret      0
%assign __exp_halt         0
%assign __exp_fgr_mask     0
%assign __exp_fcr31        0
%assign __init_fcr31       0

%macro TEST 1
  %define __test_name %1
%endmacro

%macro CONFIG 2
  %assign __cfg_%1 %2
%endmacro

%macro INIT_PC 1
  %assign __init_pc %1
  %assign __init_set 1
%endmacro

%macro INIT_REG 2
  %assign __n %1
  %assign __init_reg_%[__n] %2
%endmacro

%macro INIT_HILO 2
  %assign __init_hi %1
  %assign __init_lo %2
%endmacro

; INIT_FGR n, word / INIT_FGR_D n, qword (n even: FGR n = low word, n + 1 = high word)
%macro INIT_FGR 2
  %assign __n %1
  %assign __init_fgr_%[__n] %2
%endmacro
%macro INIT_FGR_D 2
  INIT_FGR %1, (%2) & 0xFFFFFFFF
  INIT_FGR (%1) + 1, ((%2) >> 32) & 0xFFFFFFFF
%endmacro
%macro INIT_FCR31 1
  %assign __init_fcr31 %1
%endmacro

; Sections are chained in file order with follows=; __last_section names the previous one.
%define __last_section .hdr

; SEGMENT name, vaddr [, paddr]
%macro SEGMENT 2-3
  %assign __nseg __nseg + 1
  %if %0 == 3
    %assign __seg_pa_%[__nseg] %3
  %else
    %assign __seg_pa_%[__nseg] (%2) & 0x1FFFFFFF
  %endif
  section %1 follows=__last_section vstart=%2 align=16
  %xdefine __last_section %1
  %assign __cur_vstart %2
  %if __init_set == 0
    %assign __init_pc %2
    %assign __init_set 1
  %endif
  __seg%[__nseg]_foff equ section.%1.start
  __seg%[__nseg]_start:
%endmacro
%macro ENDSEGMENT 0
  __seg%[__nseg]_end:
%endmacro

; MEMCHECK name, paddr ... ENDMEMCHECK: the RAM at paddr must equal the data in between
%macro MEMCHECK 2
  %assign __nmem __nmem + 1
  %assign __mem_pa_%[__nmem] %2
  section %1 follows=__last_section vstart=0 align=16
  %xdefine __last_section %1
  __mem%[__nmem]_foff equ section.%1.start
  __mem%[__nmem]_start:
%endmacro
%macro ENDMEMCHECK 0
  __mem%[__nmem]_end:
%endmacro

%macro EXPECT_REG 2
  %assign __n %1
  %assign __exp_reg_%[__n] %2
  %assign __exp_reg_mask __exp_reg_mask | (1 << __n)
  %assign __exp_flags __exp_flags | IMG_EXP_REGS_F
%endmacro
%macro EXPECT_HILO 2
  %assign __exp_hi %1
  %assign __exp_lo %2
  %assign __exp_flags __exp_flags | IMG_EXP_HILO_F
%endmacro
%macro EXPECT_CYCLES 1
  %assign __exp_cycles %1
  %assign __exp_flags __exp_flags | IMG_EXP_CYCLES_F
%endmacro
%macro EXPECT_INSTRET 1
  %assign __exp_instret %1
  %assign __exp_flags __exp_flags | IMG_EXP_INSTRET_F
%endmacro
%macro EXPECT_COP0 2
  %assign __n %1
  %assign __exp_cop0_%[__n] %2
  %assign __exp_cop0_mask __exp_cop0_mask | (1 << __n)
  %assign __exp_flags __exp_flags | IMG_EXP_COP0_F
%endmacro
%macro EXPECT_HALT 1
  %assign __exp_halt %1
  %assign __exp_flags __exp_flags | IMG_EXP_HALT_F
%endmacro
%macro EXPECT_FGR 2
  %assign __n %1
  %assign __exp_fgr_%[__n] %2
  %assign __exp_fgr_mask __exp_fgr_mask | (1 << __n)
  %assign __exp_flags __exp_flags | IMG_EXP_FGR_F
%endmacro
%macro EXPECT_FGR_D 2
  EXPECT_FGR %1, (%2) & 0xFFFFFFFF
  EXPECT_FGR (%1) + 1, ((%2) >> 32) & 0xFFFFFFFF
%endmacro
%macro EXPECT_FCR31 1
  %assign __exp_fcr31 %1
  %assign __exp_flags __exp_flags | IMG_EXP_FCR31_F
%endmacro

; HALT [reg]: write reg (default zero) to the halt register and spin.  Clobbers k1.
%macro HALT 0-1 0
  LUI k1, (TEST_HALT_VA >> 16)
  SW %1, k1, 0
%%spin:
  B %%spin
  NOP
%endmacro

; PUTC reg: print the low byte of reg.  Clobbers k1.
%macro PUTC 1
  LUI k1, (TEST_HALT_VA >> 16)
  SW %1, k1, 4
%endmacro

; __DD_OR_0 prefix, index: dd the value of the single-line macro prefix<index>, or 0 if it was
; never assigned.  (The name is built here: passing it whole would expand it before %ifdef.)
%macro __DD_OR_0 2
  %ifdef %1%[%2]
    dd (%1%[%2]) & 0xFFFFFFFF
  %else
    dd 0
  %endif
%endmacro


%macro TEST_END 0
  section .hdr start=0
  __hdr:
  dd IMG_MAGIC
  dd IMG_VERSION
  %strlen __len __test_name
  db __test_name
  times 56 - __len db 0
  dd __cfg_ram_size, __cfg_icache_size, __cfg_dcache_size, __cfg_irefill, __cfg_drefill
  dd __cfg_rd_lat, __cfg_rd_word, __cfg_wr_lat, __cfg_mult_cycles, __cfg_div_cycles
  dd __cfg_max_cycles
  dd (__init_pc) & 0xFFFFFFFF
  dd __cfg_init_status
  dd __cfg_init_pins
  dd __nseg
  dd __seg_table
  %assign __i 0
  %rep 32
    __DD_OR_0 __init_reg_, __i
    %assign __i __i + 1
  %endrep
  dd (__init_hi) & 0xFFFFFFFF
  dd (__init_lo) & 0xFFFFFFFF
  dd __exp_flags
  dd __exp_reg_mask
  %assign __i 0
  %rep 32
    __DD_OR_0 __exp_reg_, __i
    %assign __i __i + 1
  %endrep
  dd (__exp_hi) & 0xFFFFFFFF
  dd (__exp_lo) & 0xFFFFFFFF
  dd (__exp_cycles) & 0xFFFFFFFF
  dd (__exp_instret) & 0xFFFFFFFF
  dd __exp_cop0_mask
  %assign __i 0
  %rep 16
    __DD_OR_0 __exp_cop0_, __i
    %assign __i __i + 1
  %endrep
  dd (__exp_halt) & 0xFFFFFFFF
  dd __nmem
  dd __mem_table
  dd __cfg_prid
  dd ((__cfg_istream) & 1) | (((__cfg_pstore) & 3) << 1)
  dd __cfg_fcr0
  dd __cfg_fpint
  %assign __i 0
  %rep 32
    __DD_OR_0 __init_fgr_, __i
    %assign __i __i + 1
  %endrep
  dd (__init_fcr31) & 0xFFFFFFFF
  dd __exp_fgr_mask & 0xFFFFFFFF
  %assign __i 0
  %rep 32
    __DD_OR_0 __exp_fgr_, __i
    %assign __i __i + 1
  %endrep
  dd (__exp_fcr31) & 0xFFFFFFFF
  times IMG_HDR_SIZE - ($ - __hdr) db 0
  ; The segment and memory check tables go in a trailing section (the header section is fixed
  ; at IMG_HDR_SIZE bytes because everything else follows it).  Its vstart is its file offset, so its
  ; labels are file offsets.
  section .tables follows=__last_section align=16
  __seg_table:
  %assign __i 1
  %rep __nseg
    dd __seg_pa_%[__i]
    dd __seg%[__i]_end - __seg%[__i]_start
    dd __seg%[__i]_foff
    %assign __i __i + 1
  %endrep
  __mem_table:
  %assign __i 1
  %rep __nmem
    dd __mem_pa_%[__i]
    dd __mem%[__i]_end - __mem%[__i]_start
    dd __mem%[__i]_foff
    %assign __i __i + 1
  %endrep
%endmacro

%endif
