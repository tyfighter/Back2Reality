;
; r4kdec.asm - the R4000 core's decoder and decoded pages (r4k.inc sections 10 and 11)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  r4k_decode turns an instruction word into its 8-byte record (r4k.inc section 10).  It is table
;  driven: the main opcode, SPECIAL's funct, REGIMM's rt and the COP0/COP1 fields each pick an
;  operation id and a *class*, and the class says which fields go where.  The decoder knows
;  nothing about modes: what an instruction may do in the current mode (CU bits, 64-bit operations
;  in 32-bit user mode) is checked when it runs.
;
;  The decoded pages: the CPU runs from copies of 4 KiB physical pages, each 1024 records, a
;  PAGEEND sentinel and the 1024 raw words (r4k.inc R4K_PG_*).  RAM pages are decoded the first
;  time something is fetched from them and found again through pages[pa >> 12]; code[] says which
;  RAM pages have a copy, so that stores (r4k.asm) and r4k_written mark the words they change
;  stale (the record's op becomes R4K_OP_STALE: decoded again when it next runs).  The system's
;  read-only window (the boot PROM, r4k_rom) is decoded the same way into rom_pages[] and never
;  goes stale.  When the arena is full every page is dropped and decoding starts again.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global r4k_decode, r4k_ctx_init, r4k_attach, r4k_rom, r4k_written
global r4k_threads, r4k_sync, r4k_flush            ; (2026-12-17: host threads, r4k.inc 15)
global k_page, k_flush_pages, k_page_drop        ; (r4k.asm: the fetch path; r4kjit.asm)
global k_dec_core
extern k_core
extern kj_kill_page, k_cm_page_view, k_dtlb_flush, k_dtlb_keys

; ── classes ─────────────────────────────────────────────────────────────────────────────────────
; A table's entry is an operation id and a class: how the word's fields go into the record.
CL_S        equ 0x01  ; rs = the word's rs (else 0)
CL_T        equ 0x02  ; rt = the word's rt (else 0)
CL_DD       equ 0x04  ; dst = rd, ...
CL_DT       equ 0x08  ; ... = rt, ...
CL_D31      equ 0x0c  ; ... = r31 (none of them, or r0: the sink)
CL_SA       equ 0x10  ; imm = sa, ...
CL_SA32     equ 0x20  ; ... sa + 32, ...
CL_SX       equ 0x30  ; ... the low 16 bits, signed, ...
CL_BR       equ 0x40  ; ... those << 2, ...
CL_LUI      equ 0x50  ; ... << 16, ...
CL_ZX       equ 0x60  ; ... the low 16 bits, unsigned, ...
CL_J        equ 0x70  ; ... the low 26 bits << 2 (else 0)

CL_NONE     equ 0                                 ; (SYSCALL, BREAK, SYNC, ERET, TLB*, RI)
CL_RRR      equ CL_S | CL_T | CL_DD
CL_SHI      equ CL_T | CL_DD | CL_SA
CL_SHI32    equ CL_T | CL_DD | CL_SA32
CL_RR       equ CL_S | CL_T
CL_BR1      equ CL_S | CL_BR
CL_BR1AL    equ CL_S | CL_D31 | CL_BR
CL_BR2      equ CL_S | CL_T | CL_BR
CL_IMMS     equ CL_S | CL_DT | CL_SX              ; (the loads too)
CL_IMMZ     equ CL_S | CL_DT | CL_ZX
CL_LOADM    equ CL_S | CL_T | CL_DT | CL_SX       ; (loads that merge into rt, SC and SCD)
CL_STORE    equ CL_S | CL_T | CL_SX               ; (CACHE: rt = its op; LWC1 ...: rt = ft)

; ... or, with bit 7, what else is to be done first: dc_ways' routine.
%assign _way 0
%macro WAY 1
CL_%1       equ 0x80 + _way
%assign _way _way + 1
%endmacro
WAY SPECIAL           ; look at funct (dec_special), ...
WAY REGIMM            ; ... at rt (dec_regimm), ...
WAY COP0              ; ... at rs (dec_cop0), ...
WAY COP1              ; ... (dec_cop1), ...
WAY CO0               ; ... at funct (dec_co0)
WAY COPZ              ; rt = the coprocessor (2 or 3, from opcode bits 1:0)
WAY MFC0              ; as MFC, but the R10000's performance counters are registers 32 + bits 1:0
WAY MFC               ; dst = rt, imm = rd (MFC0, DMFC0, MFC1, DMFC1, CFC1)
WAY MTC0
WAY MTC               ; rt, imm = rd (MTC0, DMTC0, MTC1, DMTC1, CTC1)
WAY BC0               ; rt = the condition bits (rt & 3), imm = the offset
WAY FPU               ; rs = fs (rd field), rt = ft, imm = funct | fmt << 8 | fd << 16
WAY BC1               ; BC1F/T/FL/TL by rt & 3; rs = FCR31's bit number of the cc
WAY MOVCI             ; (R10000) MOVF / MOVT by bit 16: rs, rt = that bit number, dst = rd
WAY COP1X             ; (R10000) by funct: LWXC1 ... SDXC1 (rs, rt, imm = the FPR), PREFX, MADD ...
WAY COPZR             ; (R3000) COP2, COP3: by rs
WAY COPZ0             ; (R3000) rt = the coprocessor, dst = rt (MFCz, CFCz: it becomes 0)

%define O(x) R4K_OP_ %+ x

; The tables, the R4000's; what the other two decode differently is in dec_r10k and dec_r3k, and
; goes in at the start (k_dec_core).
[section .data]
align 8
dec_tables:
; main opcode → op, class (two bytes each)
  db 0, CL_SPECIAL,       0, CL_REGIMM,       O(J), CL_J,         O(JAL), CL_D31 | CL_J
  db O(BEQ), CL_BR2,      O(BNE), CL_BR2,     O(BLEZ), CL_BR2,    O(BGTZ), CL_BR2
  db O(ADDI), CL_IMMS,    O(ADDIU), CL_IMMS,  O(SLTI), CL_IMMS,   O(SLTIU), CL_IMMS
  db O(ANDI), CL_IMMZ,    O(ORI), CL_IMMZ,    O(XORI), CL_IMMZ,   O(LUI), CL_DT | CL_LUI
  db 0, CL_COP0,          0, CL_COP1,         O(COPZ), CL_COPZ,   O(COPZ), CL_COPZ
  db O(BEQL), CL_BR2,     O(BNEL), CL_BR2,    O(BLEZL), CL_BR2,   O(BGTZL), CL_BR2
  db O(DADDI), CL_IMMS,   O(DADDIU), CL_IMMS, O(LDL), CL_LOADM,   O(LDR), CL_LOADM
  db O(RI), CL_NONE,      O(RI), CL_NONE,     O(RI), CL_NONE,     O(RI), CL_NONE
  db O(LB), CL_IMMS,      O(LH), CL_IMMS,     O(LWL), CL_LOADM,   O(LW), CL_IMMS
  db O(LBU), CL_IMMS,     O(LHU), CL_IMMS,    O(LWR), CL_LOADM,   O(LWU), CL_IMMS
  db O(SB), CL_STORE,     O(SH), CL_STORE,    O(SWL), CL_STORE,   O(SW), CL_STORE
  db O(SDL), CL_STORE,    O(SDR), CL_STORE,   O(SWR), CL_STORE,   O(CACHE), CL_STORE
  db O(LL), CL_IMMS,      O(LWC1), CL_STORE,  O(COPZ), CL_COPZ,   O(COPZ), CL_COPZ
  db O(LLD), CL_IMMS,     O(LDC1), CL_STORE,  O(COPZ), CL_COPZ,   O(LD), CL_IMMS
  db O(SC), CL_LOADM,     O(SWC1), CL_STORE,  O(COPZ), CL_COPZ,   O(COPZ), CL_COPZ
  db O(SCD), CL_LOADM,    O(SDC1), CL_STORE,  O(COPZ), CL_COPZ,   O(SD), CL_STORE
; SPECIAL: funct → op, class
dec_special:
  db O(SLL), CL_SHI,      O(RI), CL_NONE,     O(SRL), CL_SHI,     O(SRA), CL_SHI
  db O(SLLV), CL_RRR,     O(RI), CL_NONE,     O(SRLV), CL_RRR,    O(SRAV), CL_RRR
  db O(JR), CL_S,         O(JALR), CL_S | CL_DD, O(RI), CL_NONE,  O(RI), CL_NONE
  db O(SYSCALL), CL_NONE, O(BREAK), CL_NONE,  O(RI), CL_NONE,     O(SYNC), CL_NONE
  db O(MFHI), CL_DD,      O(MTHI), CL_S,      O(MFLO), CL_DD,     O(MTLO), CL_S
  db O(DSLLV), CL_RRR,    O(RI), CL_NONE,     O(DSRLV), CL_RRR,   O(DSRAV), CL_RRR
  db O(MULT), CL_RR,      O(MULTU), CL_RR,    O(DIV), CL_RR,      O(DIVU), CL_RR
  db O(DMULT), CL_RR,     O(DMULTU), CL_RR,   O(DDIV), CL_RR,     O(DDIVU), CL_RR
  db O(ADD), CL_RRR,      O(ADDU), CL_RRR,    O(SUB), CL_RRR,     O(SUBU), CL_RRR
  db O(AND), CL_RRR,      O(OR), CL_RRR,      O(XOR), CL_RRR,     O(NOR), CL_RRR
  db O(RI), CL_NONE,      O(RI), CL_NONE,     O(SLT), CL_RRR,     O(SLTU), CL_RRR
  db O(DADD), CL_RRR,     O(DADDU), CL_RRR,   O(DSUB), CL_RRR,    O(DSUBU), CL_RRR
  db O(TGE), CL_RR,       O(TGEU), CL_RR,     O(TLT), CL_RR,      O(TLTU), CL_RR
  db O(TEQ), CL_RR,       O(RI), CL_NONE,     O(TNE), CL_RR,      O(RI), CL_NONE
  db O(DSLL), CL_SHI,     O(RI), CL_NONE,     O(DSRL), CL_SHI,    O(DSRA), CL_SHI
  db O(DSLL), CL_SHI32,   O(RI), CL_NONE,     O(DSRL), CL_SHI32,  O(DSRA), CL_SHI32
; REGIMM: rt → op, class
dec_regimm:
  db O(BLTZ), CL_BR1,     O(BGEZ), CL_BR1,    O(BLTZL), CL_BR1,   O(BGEZL), CL_BR1
  db O(RI), CL_NONE,      O(RI), CL_NONE,     O(RI), CL_NONE,     O(RI), CL_NONE
  db O(TGEI), CL_S | CL_SX, O(TGEIU), CL_S | CL_SX, O(TLTI), CL_S | CL_SX, O(TLTIU), CL_S | CL_SX
  db O(TEQI), CL_S | CL_SX, O(RI), CL_NONE,   O(TNEI), CL_S | CL_SX, O(RI), CL_NONE
  db O(BLTZAL), CL_BR1AL, O(BGEZAL), CL_BR1AL, O(BLTZALL), CL_BR1AL, O(BGEZALL), CL_BR1AL
  times 12 db O(RI), CL_NONE
; COP0: rs → op, class
dec_cop0:
  db O(MFC0), CL_MFC0,    O(DMFC0), CL_MFC0,  O(RI), CL_NONE,     O(RI), CL_NONE
  db O(MTC0), CL_MTC0,    O(DMTC0), CL_MTC0,  O(RI), CL_NONE,     O(RI), CL_NONE
  db O(BC0), CL_BC0
  times 7 db O(RI), CL_NONE
  times 16 db 0, CL_CO0
; COP1: rs → op, class (the formats S, D, W, L and every reserved rs: an FPU operation, which
; raises E when it runs if the format isn't one it has; the R10000: RI for an rs below 16)
dec_cop1:
  db O(MFC1), CL_MFC,     O(DMFC1), CL_MFC,   O(CFC1), CL_MFC,    O(FPU), CL_FPU
  db O(MTC1), CL_MTC,     O(DMTC1), CL_MTC,   O(CTC1), CL_MTC,    O(FPU), CL_FPU
  db 0, CL_BC1
  times 23 db O(FPU), CL_FPU
; COP0's CO functions: funct → op, up to ERET (the rest are no-ops)
dec_co0:
  db O(C0NOP), CL_NONE,   O(TLBR), CL_NONE,   O(TLBWI), CL_NONE
  times 3 db O(C0NOP), CL_NONE
  db O(TLBWR), CL_NONE,   O(C0NOP), CL_NONE,  O(TLBP), CL_NONE
  times 15 db O(C0NOP), CL_NONE
  db O(ERET), CL_NONE
%if (dec_special - dec_tables) != 128 || (dec_regimm - dec_special) != 128 || (dec_cop0 - dec_regimm) != 64
  %error "the decoder's tables"
%endif
%if (dec_cop1 - dec_cop0) != 64 || (dec_co0 - dec_cop1) != 64
  %error "the decoder's tables"
%endif
__SECT__

; What the others decode differently.  DEC place (a table, an index), how many entries, op, class
[section .rdata]
%macro DEC 5
  db (%1 - dec_tables) / 2 + %2, %3, %4, %5
%endmacro
dec_r10k:                                         ; MIPS IV (r10k.inc 5, 8)
  DEC dec_tables, 0x13, 1, 0, CL_COP1X
  DEC dec_tables, 0x33, 1, O(PREF), CL_NONE
  DEC dec_tables, 0x3b, 1, O(RI), CL_NONE
  DEC dec_special, 1, 1, 0, CL_MOVCI
  DEC dec_special, 10, 1, O(MOVZ), CL_RRR
  DEC dec_special, 11, 1, O(MOVN), CL_RRR
  DEC dec_co0, 16, 1, O(RI), CL_NONE              ; (RFE: um 357)
  dd 0
dec_r3k:                                          ; MIPS I (r3kcore.inc 9), and nothing else
  DEC dec_tables, 0x12, 2, 0, CL_COPZR
  DEC dec_tables, 0x14, 12, O(RI), CL_NONE
  DEC dec_tables, 0x27, 1, O(RI), CL_NONE
  DEC dec_tables, 0x2c, 2, O(RI), CL_NONE
  DEC dec_tables, 0x2f, 2, O(RI), CL_NONE         ; (LWC0 is reserved, and SWC0)
  DEC dec_tables, 0x34, 5, O(RI), CL_NONE
  DEC dec_tables, 0x3c, 4, O(RI), CL_NONE
  DEC dec_special, 15, 1, O(RI), CL_NONE
  DEC dec_special, 20, 4, O(RI), CL_NONE
  DEC dec_special, 28, 4, O(RI), CL_NONE
  DEC dec_special, 44, 20, O(RI), CL_NONE
  DEC dec_cop0, 1, 3, O(C0NOP), CL_NONE
  DEC dec_cop0, 2, 1, 0, CL_COPZ0                 ; (CFC0)
  DEC dec_cop0, 5, 3, O(C0NOP), CL_NONE
  DEC dec_cop0, 9, 7, O(C0NOP), CL_NONE
  DEC dec_cop1, 1, 1, O(FPU), CL_FPU
  DEC dec_cop1, 5, 1, O(FPU), CL_FPU
  DEC dec_co0, 16, 1, O(ERET), CL_NONE            ; RFE
  DEC dec_co0, 24, 1, O(C0NOP), CL_NONE
  dd 0
__SECT__

section .text

;
; k_dec_core - r4k_core's: the tables become those of the CPU that k_core names.
;   clobbers rax, rcx, rdx
;
k_dec_core:
  push rsi
  push rdi
  lea rdx, [dec_tables]
  mov al, [k_core]
  lea rsi, [dec_r10k]
  cmp al, R4K_CORE_R10000
  je .next
  jb .out
  lea rsi, [dec_r3k]
.next:
  lodsd                                           ; place | how many << 8 | op << 16 | class << 24
  test eax, eax
  jz .out
  movzx edi, al
  lea rdi, [rdx + rdi*2]
  movzx ecx, ah
  shr eax, 16
  rep stosw
  jmp .next
.out:
  pop rdi
  pop rsi
  ret

;
; r4k_decode - the record of one instruction word.
;   in:  ecx = the word
;   out: rax = the record (r4k.inc section 10)
;   clobbers rcx, rdx, r8, r9
;
; Inside: ebx = the word, r8 = dec_tables, al = the class, edx = the word's rd (dst in the end), and
; what goes into the record: ecx = op, esi = rs, edi = rt, ebp = imm, which starts as sa.  So rbp
; isn't the CPU here, and which one this is, k_core says:
;
%macro DC_UNLESS 2.nolist                         ; %1 = the CPU: goes to %2 on the others
  test byte [k_core], R4K_CORE_%1
  jz %2
%endmacro
r4k_decode:
  push rbx
  push rsi
  push rdi
  push rbp
  mov ebx, ecx
  mov esi, ecx
  shr esi, 21
  and esi, 31
  mov edi, ecx
  shr edi, 16
  and edi, 31
  movzx edx, ch
  shr edx, 3
  mov ebp, ecx
  shr ebp, 6
  and ebp, 31
  lea r8, [dec_tables]
  shr ecx, 26                                     ; the main opcode
dc_look:                                          ; rcx = the entry's place
  movzx eax, word [r8 + rcx*2]
  movzx ecx, al
  shr eax, 8
  test al, al
  js .way
dc_imm:                                           ; the immediate
  mov ah, al
  shr ah, 4
  jz .none
  dec ah
  jz dc_regs                                      ; CL_SA
  dec ah
  jz .sa32
  movsx ebp, bx
  dec ah
  jz dc_regs                                      ; CL_SX
  dec ah
  jz .br
  dec ah
  jz .lui
  movzx ebp, bp
  dec ah
  jz dc_regs                                      ; CL_ZX
  mov ebp, ebx                                    ; CL_J
  shl ebp, 6
  shr ebp, 4
  jmp dc_regs
.sa32:
  add ebp, 32
  jmp dc_regs
.lui:
  shl ebp, 14
.br:
  shl ebp, 2
  jmp dc_regs
.none:
  xor ebp, ebp
dc_regs:                                          ; the registers
  test al, CL_DT
  jz .rd
  mov edx, edi
  test al, CL_DD
  jz .dst
  mov dl, 31                                      ; (edx is below 256 in any case)
.rd:
  test al, CL_DD
  jz .sink
.dst:
  test edx, edx                                   ; (r0 is never written)
  jnz .t
.sink:
  mov dl, R4K_SINK
.t:
  test al, CL_T
  jnz .s
  xor edi, edi
.s:
  test al, CL_S
  jnz .rec
  xor esi, esi
.rec:
  mov eax, edx                                    ; op | rs << 8 | rt << 16 | dst << 24 | imm << 32
  shl eax, 8
  or eax, edi
  shl eax, 8
  or eax, esi
  shl eax, 8
  or eax, ecx
  shl rbp, 32
  or rax, rbp
  pop rbp
  pop rdi
  pop rsi
  pop rbx
  ret
dc_look.way:                                      ; (0x80 + the routine's number)
  add al, al
  lea r9, [dc_ways]
  movzx eax, word [r9 + rax]
  add rax, r9
  jmp rax

; The routines.  They end in dc_look, with another entry's place, or in dc_imm or dc_regs (there imm
; is what ebp has) with a class in al and what it takes in esi, edi and edx.
dc_ways:
  dw dc_special - dc_ways, dc_regimm - dc_ways, dc_cop0 - dc_ways, dc_cop1 - dc_ways, dc_co0 - dc_ways
  dw dc_copz - dc_ways, dc_mfc0 - dc_ways, dc_mfc - dc_ways, dc_mtc0 - dc_ways, dc_mtc - dc_ways
  dw dc_bc0 - dc_ways, dc_fpu - dc_ways, dc_bc1 - dc_ways, dc_movci - dc_ways, dc_cop1x - dc_ways
  dw dc_copzr - dc_ways, dc_copz0 - dc_ways
%if ($ - dc_ways) != _way * 2
  %error "dc_ways doesn't have a routine for each WAY"
%endif

dc_special:
  mov ecx, ebx
  and ecx, 63
  add ecx, (dec_special - dec_tables) / 2
  jmp dc_look
dc_regimm:
  mov ecx, edi
  DC_UNLESS R3000, .all
  and ecx, 0x11                                   ; (every encoding is one of the four branches)
.all:
  add ecx, (dec_regimm - dec_tables) / 2
  jmp dc_look
dc_cop0:
  lea ecx, [rsi + (dec_cop0 - dec_tables) / 2]
  jmp dc_look
dc_cop1:
  lea ecx, [rsi + (dec_cop1 - dec_tables) / 2]
  jmp dc_look
dc_co0:
  mov ecx, ebx
  and ecx, 63
  cmp ecx, 24
  jbe .op
  xor ecx, ecx                                    ; (no function: a no-op, as 0 is)
.op:
  add ecx, (dec_co0 - dec_tables) / 2
  jmp dc_look

dc_copzr:
  mov ecx, R4K_OP_BC0
  cmp esi, 8                                      ; BCzF, BCzT
  je dc_bc0
  mov ecx, R4K_OP_COPZ
  test esi, ~2                                    ; MFCz, CFCz; the rest
  jnz dc_copz
dc_copz0:
  mov ecx, R4K_OP_COPZ
  mov al, CL_T | CL_DD
  mov edx, edi                                    ; (rd is rt here)
  jmp dc_copz.z
dc_copz:
  mov al, CL_T
.z:
  mov edi, ebx
  shr edi, 26
  and edi, 3
  jmp dc_imm
dc_bc0:
  and edi, 3
  DC_UNLESS R3000, .rt
  and edi, 1                                      ; (the coprocessor << 1 | the condition)
  mov eax, ebx
  shr eax, 26
  and eax, 3
  lea edi, [rdi + rax*2]
.rt:
  mov al, CL_T | CL_BR
  jmp dc_imm

dc_mfc0:
  cmp edx, R4K_C0_PERFCNT
  jne dc_mfc
  call dc_perf
dc_mfc:
  mov al, CL_DT
  jmp dc_mtc.reg
dc_mtc0:
  cmp edx, R4K_C0_PERFCNT
  jne dc_mtc
  call dc_perf
dc_mtc:
  mov al, CL_T
.reg:
  mov ebp, edx
  jmp dc_regs
dc_perf:                                          ; (the others have no register 25, and none of these)
  mov edx, ebx
  and edx, 3
  add edx, R4K_C0_PERF
  ret

dc_bc1:
  mov ecx, edi
  and ecx, 3                                      ; (the four ids follow each other)
  DC_UNLESS R3000, .op
  and ecx, 1                                      ; (no likely ones)
.op:
  add ecx, R4K_OP_BC1F
  call dc_cc
  mov esi, edi
  mov al, CL_S | CL_BR
  jmp dc_imm
dc_movci:
  mov ecx, edi
  and ecx, 1
  add ecx, R4K_OP_MOVF
  call dc_cc
  mov al, CL_RRR
  jmp dc_imm
dc_cc:                                            ; edi = cc << 2 | ... → FCR31's bit: 23, or 24 + cc
  shr edi, 2
  jz .cc0
  add edi, 24
  test byte [k_core], R4K_CORE_R10000
  jnz .ret
.cc0:                                             ; (the others have the one)
  mov edi, R4K_FCR31_C_BIT
.ret:
  ret

dc_fpu:
  mov eax, ebx
  and eax, 63                                     ; funct
  DC_UNLESS R3000, dc_fun                         ; a double's registers are even (r3kcore.inc 8): fs and ft
  cmp esi, 17                                     ; of format D, fd of D but for CVT.S and CVT.W, and CVT.D's
  jne .s
  and edx, -2
  and edi, -2
  cmp eax, 32
  jb .fd
.s:
  cmp eax, 33
  jne dc_fun
.fd:
  and ebp, -2
dc_fun:                                           ; imm = funct | fmt << 8 | what ebp has << 16
  shl ebp, 8
  or ebp, esi
  shl ebp, 8
  or ebp, eax
  mov esi, edx                                    ; fs
dc_rr:
  mov al, CL_RR
  jmp dc_regs
dc_cop1x:
  mov eax, ebx
  and eax, 63                                     ; funct
  mov ecx, R4K_OP_PREFX
  cmp al, 15
  je .none
  mov cl, R4K_OP_FPUX
  test al, 32
  jz .mem
  test al, 6
  jnz .none
  shl esi, 8                                      ; MADD ...: imm = ... | fd << 16 | fr << 24; the format is
  or ebp, esi                                     ; funct 0: 16 S, 17 D
  mov esi, eax
  and esi, 1
  add esi, 16
  jmp dc_fun
.mem:
  test al, 0x36
  jnz .none
  lea ecx, [rax + R4K_OP_LWXC1]                   ; (the four ids follow each other: functs 0, 1, 8, 9)
  test al, 8
  jz dc_rr                                        ; a load's FPR is fd, ...
  sub ecx, 6
  mov ebp, edx                                    ; ... a store's fs
  jmp dc_rr
.none:                                            ; (no function, FPUX of format 0: RI, but CpU first)
  mov al, CL_NONE
  jmp dc_imm

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Decoded pages
; ════════════════════════════════════════════════════════════════════════════════════════════════

; CODE_SET, CODE_CLR byte: the page has a decoded copy (code[]), or none any more.  The R3000's byte
; has the system's watch bit beside it (r4k.inc 11), which another thread may be changing.
%macro CODE_SET 1
  lock or byte [%1], R4K_CODE_DECODED
%endmacro
%macro CODE_CLR 1
  lock and byte [%1], ~R4K_CODE_DECODED
%endmacro

;
; r4k_ctx_init(void *mem, u64 bytes, u64 ram_size) - lays out a context in zeroed memory:
; r4k_ctx_t, pages[] (8 bytes per RAM page), code[] (1 byte per RAM page), then the arena.
;
r4k_ctx_init:
  mov r9, rcx                                     ; ctx
  lea rax, [rcx + r4k_ctx_t_size + 63]
  and rax, ~63
  mov [r9 + r4k_ctx_t.pages], rax
  shr r8, 12                                      ; RAM pages
  mov [r9 + r4k_ctx_t.npages], r8
  lea rax, [rax + r8*8]
  mov [r9 + r4k_ctx_t.code], rax
  add rax, r8
  add rax, 63
  and rax, ~63
  mov [r9 + r4k_ctx_t.arena], rax
  mov [r9 + r4k_ctx_t.free], rax
  lea rax, [rcx + rdx - R4K_PG_BYTES]             ; the last place a page fits
  mov [r9 + r4k_ctx_t.limit], rax
  ret

;
; r4k_attach(r4k_t *cpu, void *ctx) - the CPU runs from this context.
;
r4k_attach:
  mov [rcx + r4k_t.ctx], rdx
  mov [rdx + r4k_ctx_t.cpu], rcx
  mov rax, [rdx + r4k_ctx_t.pages]
  mov [rcx + r4k_t.pg_pages], rax
  mov rax, [rdx + r4k_ctx_t.code]
  mov [rcx + r4k_t.pg_code], rax
  mov qword [rcx + r4k_t.win_va], 1
  lea rax, [rdx + r4k_ctx_t.jit_exitop]           ; (2026-12-17) the exits counted in the
  mov [rcx + r4k_t.exitop], rax                   ; context's array; and caught up with it
  mov rax, [rdx + r4k_ctx_t.gen]
  mov [rcx + r4k_t.ctx_gen], rax
  mov rax, [rdx + r4k_ctx_t.pgen]
  mov [rcx + r4k_t.ctx_pgen], rax
  ret

;
; r4k_threads(void *ctx, u32 on) - (2026-12-17, r4k.inc 15) the context's CPUs run at once, each
; on a host thread of its own (1), or one thread runs them in turn (0).  Only while none runs,
; after r4k_flush; each CPU takes it up at its next r4k_sync.  (2026-12-18) The flush matters
; for turning them on: blocks made with one thread have the forms without aligns, prefixes and
; the call records' quadword (r4kjit.asm KJ_MT), which a thread could see half patched.
;
r4k_threads:
  mov [rcx + r4k_ctx_t.mt], edx
  ret

;
; r4k_flush(void *ctx) - (2026-12-17) every decoded page and block goes, and flush_req is
; cleared; pgen moves, so every CPU's r4k_sync empties its translation cache and fetch window.
; Only while no CPU is in r4k_run; under threads under the context's lock too (a DMA's marks,
; r4k_written, on another thread).
;
r4k_flush:
  push rsi
  push rdi
  mov rsi, rcx
  cmp dword [rsi + r4k_ctx_t.mt], 0
  je .flush
.lock:
  mov eax, 1
  xchg eax, [rsi + r4k_ctx_t.lock]
  test eax, eax
  jz .flush
.spin:
  pause
  cmp dword [rsi + r4k_ctx_t.lock], 0
  jne .spin
  jmp .lock
.flush:
  call k_flush_pages
  mov dword [rsi + r4k_ctx_t.flush_req], 0
  inc qword [rsi + r4k_ctx_t.pgen]
  mov dword [rsi + r4k_ctx_t.lock], 0
  pop rdi
  pop rsi
  ret

;
; r4k_sync(r4k_t *cpu) - (2026-12-17, r4k.inc 15) under threads, on the CPU's own thread before a
; run: the CPU catches up with its context.  Its mt flag; pages gone since (pgen: a drop, a
; flush) - its translation cache and fetch window empty, which takes its store keys too; else
; pages decoded since (gen) - its store keys for decoded pages go (k_dtlb_keys).  gen is read
; before code[] is: a page published before that gen was is seen decoded.
;   clobbers rax, rcx, rdx, r8, r9
;
r4k_sync:
  push rbp
  mov rbp, rcx
  mov rdx, [rbp + r4k_t.ctx]
  mov eax, [rdx + r4k_ctx_t.mt]
  mov [rbp + r4k_t.mt], al
  mov rax, [rdx + r4k_ctx_t.pgen]
  cmp rax, [rbp + r4k_t.ctx_pgen]
  je .gen
  mov [rbp + r4k_t.ctx_pgen], rax
  mov rax, [rdx + r4k_ctx_t.gen]
  mov [rbp + r4k_t.ctx_gen], rax
  call k_dtlb_flush                               ; (clobbers rax, rcx; the window too)
  jmp .out
.gen:
  mov rax, [rdx + r4k_ctx_t.gen]
  cmp rax, [rbp + r4k_t.ctx_gen]
  je .out
  mov [rbp + r4k_t.ctx_gen], rax
  call k_dtlb_keys                                ; (clobbers rax, rcx, rdx, r8, r9)
.out:
  pop rbp
  ret

;
; r4k_rom(void *ctx, void *host, u64 pa, u64 bytes) - the read-only fetch window.
;
r4k_rom:
  mov [rcx + r4k_ctx_t.rom_host], rdx
  mov [rcx + r4k_ctx_t.rom_pa], r8
  mov [rcx + r4k_ctx_t.rom_bytes], r9
  ret

;
; r4k_written(void *ctx, u64 pa, u64 bytes) - memory changed behind the CPU: every decoded word
; in [pa, pa + bytes) is marked stale.
;   clobbers rax, rcx, rdx, r8-r11
;
r4k_written:
  test r8, r8
  jz .done
  cmp dword [rcx + r4k_ctx_t.mt], 0
  jne .mt
.marks:
  lea r9, [rdx + r8 + 3]                          ; end (exclusive), rounded up to a word
  and r9, ~3
  and rdx, ~3
  mov r10, [rcx + r4k_ctx_t.code]
  mov r11, [rcx + r4k_ctx_t.pages]
  mov r8, [rcx + r4k_ctx_t.npages]
.page:
  cmp rdx, r9
  jae .done
  mov rax, rdx
  shr rax, 12
  cmp rax, r8
  jae .done                                       ; beyond RAM: nothing decoded there
  test byte [r10 + rax], R4K_CODE_DECODED         ; (the R3000's may be watched only: r3kfast.asm has
  jz .skip                                        ; woken the watchers)
  mov rax, [r11 + rax*8]                          ; the decoded page
.word:
  mov ecx, edx
  and ecx, 0xffc
  mov byte [rax + R4K_PG_REC + rcx*2], R4K_OP_STALE
  shr ecx, 2                                      ; a word a block was made from: the page's
  bt [rax + R4K_PG_COVER], ecx                    ; blocks die (r4kjit.asm)
  jnc .nc
  push rax
  call kj_kill_page                               ; (keeps rcx, rdx; clobbers rax)
  pop rax
.nc:
  add rdx, 4
  cmp rdx, r9
  jae .done
  test edx, 0xfff
  jnz .word
  jmp .page
.skip:
  add rdx, 4096
  and rdx, ~0xfff
  jmp .page
.done:
  ret
.mt:                                              ; (2026-12-17) threads: the data in RAM before
  mfence                                          ; code[] is read (a page being decoded compares
  push rbx                                        ; its words with RAM once published), the marks
  mov rbx, rcx                                    ; under the context's lock (the blocks' deaths)
.lock:
  mov eax, 1
  xchg eax, [rbx + r4k_ctx_t.lock]
  test eax, eax
  jz .locked
.spin:
  pause
  cmp dword [rbx + r4k_ctx_t.lock], 0
  jne .spin
  jmp .lock
.locked:
  mov rcx, rbx
  call .marks
  mov dword [rbx + r4k_ctx_t.lock], 0
  pop rbx
  ret

;
; k_page_drop (2026-11-16) - the decoded page at rax has become data: forget its decoded copy, so
; that stores to it go straight to RAM again.  A physical page that once held code - another
; program's, freed and given to this one for its data - stays decoded until the arena's next flush,
; and every store to it took the slow way (the page's code[] byte, k_mark_stale) for as long as the
; program ran: 110.applu's arrays, a twentieth of its time.  k_mark_stale counts stores to words
; already stale (stored to again without having run since: data) and calls this at R4K_PG_DROP_AT.
; Its blocks die (kj_kill_page), pages[] and code[] forget it, no translation cache slot gives its
; records (dtlb_rec), and the slots that translate to it get back their store keys where D allows
; (the inverse of k_dtlb_keys).  Its memory stays in the arena until the next flush; fetched
; again, it is decoded afresh.  Not while it is the fetch window's page (code running from it):
; the count starts again instead.
;   keeps everything but rax and rdx (as k_mark_stale)
;
k_page_drop:
  lea rdx, [rax + R4K_PG_REC]
  cmp rdx, [rbp + r4k_t.win_rec]
  je .keep
  push rcx
  push rsi
  push r8
  push r9
  push r10
  push r11
  mov rsi, rax
  cmp byte [rbp + r4k_t.mt], 0
  je .drop
  mov r10, [rbp + r4k_t.ctx]                      ; (2026-12-17) threads: under the context's
.lock:                                            ; lock, if no other CPU dropped it first; pgen
  mov eax, 1                                      ; moves (their windows and slots on it go,
  xchg eax, [r10 + r4k_ctx_t.lock]                ; r4k_sync: till then they may run its old
  test eax, eax                                   ; records - r4k.inc 15)
  jz .locked
.spin:
  pause
  cmp dword [r10 + r4k_ctx_t.lock], 0
  jne .spin
  jmp .lock
.locked:
  mov rax, [rsi]
  shr rax, 12
  mov rdx, [rbp + r4k_t.pg_pages]
  cmp [rdx + rax*8], rsi
  je .drop_mt
  mov dword [r10 + r4k_ctx_t.lock], 0
  jmp .done
.drop_mt:
  mov rax, rsi
  call kj_kill_page
  mov rax, [rsi]
  mov r9, rax
  shr rax, 12
  mov rdx, [rbp + r4k_t.pg_pages]
  mov qword [rdx + rax*8], 0
  mov rdx, [rbp + r4k_t.pg_code]
  CODE_CLR rdx + rax
  inc qword [r10 + r4k_ctx_t.pgen]
  mov dword [r10 + r4k_ctx_t.lock], 0
  jmp .mine
.drop:
  call kj_kill_page                               ; (keeps everything but rax)
  mov rax, [rsi]                                  ; its pa
  mov r9, rax
  shr rax, 12
  mov rdx, [rbp + r4k_t.pg_pages]
  mov qword [rdx + rax*8], 0
  mov rdx, [rbp + r4k_t.pg_code]
  CODE_CLR rdx + rax
.mine:                                            ; (this CPU's slots: no records, keys back)
  lea r8, [rsi + R4K_PG_REC]
  xor ecx, ecx
.slot:
  cmp [rbp + r4k_t.dtlb_rec + rcx*8], r8
  jne .wkey
  mov qword [rbp + r4k_t.dtlb_rec + rcx*8], 0
.wkey:
  mov r10d, ecx
  shl r10d, R4K_DTLB_SHIFT
  mov r11, [rbp + r4k_t.dtlb + r10 + 8]           ; xor (bit 0: D clear)
  test r11b, 1
  jnz .next
  mov rax, [rbp + r4k_t.dtlb + r10]               ; key
  mov rdx, rax
  xor rdx, r11
  and rdx, -4096                                  ; the slot's pa page
  cmp rdx, r9
  jne .next
  shr rdx, 12                                     ; (not while the page is watched)
  add rdx, [rbp + r4k_t.pg_code]
  test byte [rdx], R4K_CODE_WATCH
  jnz .next
  mov [rbp + r4k_t.dtlb + r10 + 24], rax          ; wkey: stores straight to host again
.next:
  inc ecx
  cmp ecx, R4K_DTLB_N
  jb .slot
  inc qword [rbp + r4k_t.stat_pgdrop]
.done:
  pop r11
  pop r10
  pop r9
  pop r8
  pop rsi
  pop rcx
  ret
.keep:
  mov dword [rax + R4K_PG_DATA], 0
  ret

;
; k_page - the decoded page holding pa, decoding it if needed (the fetch path, r4k.asm).
;   in:  rbp = r4k_t *, rdx = pa (k_xlate's)
;   out: rax = the page (its header), or 0 if pa is neither RAM nor the ROM window (or, under
;        threads, the ROM's page can't be made now: the bus reads it), or 1 (threads) if it is
;        RAM with no page now - the arena full or the context's lock busy: k_fetch_slow runs
;        the word from the scratch record
;   clobbers rcx, rdx, r8-r11 (saves the rest)
; Under threads (2026-12-17, r4k.inc 15) a page is made under the context's lock - not waited
; for, and looked for again once held - published (pages[], code[]), fenced, then compared with
; RAM: a word stored to since it was copied (its store saw no code[] byte) is stale.  gen moves:
; the other CPUs' store keys for it go (r4k_sync).  A full arena sets flush_req instead.
;
k_page:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rsi, [rbp + r4k_t.ctx]
  mov rbx, rdx
  and rbx, ~0xfff                                 ; the page's pa
  mov rax, rbx
  shr rax, 12
  cmp rax, [rsi + r4k_ctx_t.npages]
  jae .rom
  mov rcx, [rsi + r4k_ctx_t.pages]
  mov rax, [rcx + rax*8]
  test rax, rax
  jnz .out
  cmp dword [rsi + r4k_ctx_t.mt], 0
  jne .mt
  call .alloc                                     ; rax = a new page, rdi = its records
  mov rcx, rbx
  add rcx, [rbp + r4k_t.ram]                      ; the source words: RAM, or in cache mode RAM as
  cmp dword [rbp + r4k_t.cmode], 0                ; instruction fetches see it (the secondary's
  je .src                                         ; lines where it holds them, r4kcache.asm)
  mov rdx, rbx
  call k_cm_page_view
.src:
  call .decode
  mov rcx, [rsi + r4k_ctx_t.pages]
  mov rdx, rbx
  shr rdx, 12
  mov [rcx + rdx*8], r12
  mov rcx, [rsi + r4k_ctx_t.code]
  CODE_SET rcx + rdx
.new:
  call k_dtlb_keys                                ; (no store may write it directly now)
.hook:                                            ; the system's page_fn: r12 = the page or 0, r13 = the pc
  mov rax, [rsi + r4k_ctx_t.page_fn]              ; fetched
  test rax, rax
  jz .made
  mov rcx, rsi
  mov rdx, r12
  mov r8d, r13d
  call rax
.made:
  mov rax, r12
  test rax, rax
  jnz .out
  inc eax
  jmp .out
.mt:
  mov eax, 1
  xchg eax, [rsi + r4k_ctx_t.lock]
  test eax, eax
  jnz .scratch
  mov rax, rbx
  shr rax, 12
  mov rcx, [rsi + r4k_ctx_t.pages]
  mov rax, [rcx + rax*8]
  test rax, rax
  jnz .unlock                                     ; (another CPU made it meanwhile)
  mov rax, [rsi + r4k_ctx_t.free]
  cmp rax, [rsi + r4k_ctx_t.limit]
  ja .mt_full
  call .alloc
  mov rcx, rbx
  add rcx, [rbp + r4k_t.ram]
  call .decode
  mov rcx, [rsi + r4k_ctx_t.pages]
  mov rdx, rbx
  shr rdx, 12
  mov [rcx + rdx*8], r12                          ; published,
  mov rcx, [rsi + r4k_ctx_t.code]
  CODE_SET rcx + rdx
  mfence                                          ; fenced,
  mov rcx, rbx                                    ; compared
  add rcx, [rbp + r4k_t.ram]
  xor edx, edx
.mt_cmp:
  mov eax, [rcx + rdx*4]
  cmp eax, [r12 + R4K_PG_RAW + rdx*4]
  je .mt_same
  mov byte [r12 + R4K_PG_REC + rdx*8], R4K_OP_STALE
.mt_same:
  inc edx
  cmp edx, 1024
  jb .mt_cmp
  inc qword [rsi + r4k_ctx_t.gen]
  mov dword [rsi + r4k_ctx_t.lock], 0
  jmp .new
.mt_full:
  mov dword [rsi + r4k_ctx_t.flush_req], 1
  mov dword [rsi + r4k_ctx_t.lock], 0
.scratch:
  xor r12d, r12d
  jmp .hook
.unlock:
  mov dword [rsi + r4k_ctx_t.lock], 0
  jmp .out
.rom:
  btr rbx, R4K_PA_BUS_BIT
  mov rdx, rbx
  sub rdx, [rsi + r4k_ctx_t.rom_pa]
  jb .none
  cmp rdx, [rsi + r4k_ctx_t.rom_bytes]
  jae .none
  shr rdx, 12
  mov rax, [rsi + r4k_ctx_t.rom_pages + rdx*8]
  test rax, rax
  jnz .out
  cmp dword [rsi + r4k_ctx_t.mt], 0               ; (threads: under the lock, waited for; the
  je .rom_dec                                     ; arena full, the bus reads the word)
.rom_lock:
  mov eax, 1
  xchg eax, [rsi + r4k_ctx_t.lock]
  test eax, eax
  jz .rom_got
.rom_spin:
  pause
  cmp dword [rsi + r4k_ctx_t.lock], 0
  jne .rom_spin
  jmp .rom_lock
.rom_got:
  mov rax, [rsi + r4k_ctx_t.rom_pages + rdx*8]
  test rax, rax
  jnz .unlock
  mov rax, [rsi + r4k_ctx_t.free]
  cmp rax, [rsi + r4k_ctx_t.limit]
  jbe .rom_dec
  mov dword [rsi + r4k_ctx_t.flush_req], 1
  xor eax, eax
  jmp .unlock
.rom_dec:
  call .alloc
  mov rcx, rbx
  sub rcx, [rsi + r4k_ctx_t.rom_pa]
  add rcx, [rsi + r4k_ctx_t.rom_host]
  call .decode
  mov rdx, rbx
  sub rdx, [rsi + r4k_ctx_t.rom_pa]
  shr rdx, 12
  mov dword [r12 + R4K_PG_FLAGS], R4K_PGF_ROM     ; (its kind before it is published)
  mov [rsi + r4k_ctx_t.rom_pages + rdx*8], r12
  mov rax, r12
  cmp dword [rsi + r4k_ctx_t.mt], 0
  jne .unlock
  jmp .out
.none:
  xor eax, eax
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; .alloc: r12 = a fresh page from the arena (flushing it first when full), header pa = rbx.
; (Called with rsp 8 mod 16 + its own return address: aligned again for the calls below.)
.alloc:
  mov r12, [rsi + r4k_ctx_t.free]
  cmp r12, [rsi + r4k_ctx_t.limit]
  jbe .room
  call k_flush_pages
  mov r12, [rsi + r4k_ctx_t.free]
.room:
  lea rax, [r12 + R4K_PG_BYTES]
  mov [rsi + r4k_ctx_t.free], rax
  mov [r12], rbx                                  ; header: pa
  mov qword [r12 + R4K_PG_FLAGS], 0               ; (and R4K_PG_DATA)
  mov qword [r12 + R4K_PG_XN], 0
  mov qword [r12 + R4K_PG_XT], 0
  mov dword [r12 + R4K_PG_DEP], 0
  inc qword [rsi + r4k_ctx_t.ndecode]
  lea rdi, [r12 + R4K_PG_BLK]                     ; no blocks yet: counts of 0, nothing covered
  mov ecx, (R4K_PG_BYTES - R4K_PG_BLK) / 8        ; (k_page saved rdi)
  xor eax, eax
  rep stosq
  ret

; .decode: decode the 1024 words at rcx (host) into page r12.
.decode:
  push r13
  push r14
  sub rsp, 40
  mov r13, rcx
  xor r14d, r14d
.dw:
  mov ecx, [r13 + r14*4]
  mov [r12 + R4K_PG_RAW + r14*4], ecx
  call r4k_decode
  mov [r12 + R4K_PG_REC + r14*8], rax
  inc r14d
  cmp r14d, 1024
  jb .dw
  mov qword [r12 + R4K_PG_REC + 1024*8], R4K_OP_PAGEEND
  add rsp, 40
  pop r14
  pop r13
  ret

;
; k_flush_pages - drop every decoded page (the arena is full): pages[], code[] and rom_pages[]
; cleared, the arena emptied, the CPU's fetch window cleared.
;   in:  rsi = the context
;   clobbers rax, rcx, rdx, rdi (callers save them)
;
k_flush_pages:
  push rdi
  mov rdi, [rsi + r4k_ctx_t.pages]
  mov rcx, [rsi + r4k_ctx_t.npages]
  xor eax, eax
  rep stosq
  mov rdi, [rsi + r4k_ctx_t.code]
  mov rcx, [rsi + r4k_ctx_t.npages]
  mov rdx, 0x0101010101010101 * R4K_CODE_WATCH    ; (the watched pages stay watched; the array ends at a
  add rcx, 7                                      ; multiple of 64)
  shr rcx, 3
.code:
  and [rdi], rdx
  add rdi, 8
  dec rcx
  jnz .code
  lea rdi, [rsi + r4k_ctx_t.rom_pages]
  mov ecx, R4K_ROM_PAGES
  rep stosq
  mov rax, [rsi + r4k_ctx_t.arena]
  mov [rsi + r4k_ctx_t.free], rax
  inc qword [rsi + r4k_ctx_t.nflush]
  mov rax, [rsi + r4k_ctx_t.jit]                  ; the blocks go too: they name the pages'
  test rax, rax                                   ; records
  jz .nj
  add rax, R4K_JIT_HTAB
  mov [rsi + r4k_ctx_t.jit_free], rax
  mov rax, [rsi + r4k_ctx_t.jit_cell0]            ; (and the loads' and stores' cells)
  mov [rsi + r4k_ctx_t.jit_cell], rax
  mov rax, [rsi + r4k_ctx_t.jit_cold0]            ; (and the blocks' stubs)
  mov [rsi + r4k_ctx_t.jit_cold], rax
.nj:
  mov rax, [rsi + r4k_ctx_t.cpu]
  test rax, rax
  jz .nc
  mov qword [rax + r4k_t.win_va], 1
  mov [rax + r4k_t.rs_floor], rsp                 ; (2026-11-25) no RET to a level pushed before:
                                                  ; its continuation was in the blocks just freed
                                                  ; (r4kjit.asm t_end_ret; below every block's rsp)
  ; no page is decoded now: the data translation cache's store keys may all be given back
  ; (k_dtlb_keys took them from decoded pages' slots), so it is emptied and refills
  push rbp
  mov rbp, rax
  call k_dtlb_flush                               ; (clobbers rax, rcx)
  pop rbp
.nc:
  pop rdi
  ret
