;
; r3k_decode.asm - MIPS-I instruction predecoder
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  What this is
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  The R3000 model executes *predecoded* instructions (r3k.inc section 7): an 8 byte
;  record holding a dense operation id, the three register indices the operation actually uses
;  and an immediate that has already been extended/shifted the way the operation needs it.  The
;  predecoder runs when a word is written into the I-cache (refill, or a store into the I-cache
;  RAM, which a data store reaches when the caches are swapped) and for every fetch that doesn't
;  go through an I-cache entry (uncached, or from the D-cache RAM when swapped).  It is
;  therefore *not* on the per-cycle path of cached code, and it is written for clarity of the
;  tables rather than raw speed.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Calling convention (internal, not Win64)
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;      in:   eax = instruction word (guest value)
;      out:  rax = predecoded record
;      clobbers rcx, rdx, r8, r9, flags.   Everything else is preserved.
;
;  A Win64 wrapper, r3k_predecode_w64(u32 word) -> u64, is provided for test tools.
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Decoding, step by step
; ════════════════════════════════════════════════════════════════════════════════════════════════
;
;  1. The primary opcode (bits 31:26) indexes primary_table.  Each entry is a word: the low byte
;     is the operation id, the high byte the *format* (how rs/rt/dst/imm are filled in, F_*).
;     Three primary opcodes need a second level:
;       SPECIAL (0)   the funct field (bits 5:0) indexes special_table, same entry layout.
;       REGIMM  (1)   the R3000 decodes only rt[0] (0 = less than zero, 1 = greater or equal)
;                     and rt[4] (link).  The remaining rt bits are ignored, so every REGIMM
;                     encoding is one of BLTZ/BGEZ/BLTZAL/BGEZAL - there is no reserved
;                     instruction exception in this space.
;       COPz (16-19)  see .cop below and "COPz second level".
;  2. The format handler extracts the fields and builds the record:
;       rax = op | rs << 8 | rt << 16 | dst << 24 | imm << 32,   dst 0 → 32 (the sink).
;
;  Instruction formats, for reference:
;
;      ┌────────┬───────┬───────┬────────────────────────────────┐
;      │ 31:26  │ 25:21 │ 20:16 │ 15:0                           │  I-type
;      │ op     │ rs    │ rt    │ immediate                      │
;      ├────────┼───────┴───────┴────────────────────────────────┤
;      │ op     │ target (25:0)                                  │  J-type
;      ├────────┼───────┬───────┬───────┬───────┬────────────────┤
;      │ op     │ rs    │ rt    │ rd    │ sa    │ funct (5:0)    │  R-type
;      │        │       │       │ 15:11 │ 10:6  │                │
;      └────────┴───────┴───────┴───────┴───────┴────────────────┘
;

%include "r3k.inc"
%include "short.inc"                              ; (sys/: shorter instructions)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel

; ── formats ─────────────────────────────────────────────────────────────────────────────────────
F_NONE  equ 0     ; nothing                                          SYSCALL, BREAK, RI, COPz, ...
F_R3    equ 1     ; rs, rt, dst = rd                                 ADD .. SLTU, SLLV .. SRAV
F_SH    equ 2     ; rt, dst = rd, imm = sa                           SLL, SRL, SRA
F_JR    equ 3     ; rs                                               JR, MTHI, MTLO
F_JALR  equ 4     ; rs, dst = rd                                     JALR
F_MFHL  equ 5     ; dst = rd                                         MFHI, MFLO
F_MD    equ 6     ; rs, rt                                           MULT .. DIVU
F_IS    equ 7     ; rs, dst = rt, imm = sext(imm16)                  ADDI, ADDIU, SLTI, SLTIU, loads
F_IZ    equ 8     ; rs, dst = rt, imm = zext(imm16)                  ANDI, ORI, XORI
F_LUI   equ 9     ; dst = rt, imm = imm16 << 16                      LUI
F_BR2   equ 10    ; rs, rt, imm = sext(imm16) << 2                   BEQ, BNE
F_BR1   equ 11    ; rs, imm = sext(imm16) << 2                       BLEZ, BGTZ, BLTZ, BGEZ
F_BRL   equ 12    ; rs, dst = 31, imm = sext(imm16) << 2             BLTZAL, BGEZAL
F_J     equ 13    ; imm = target << 2                                J
F_JAL   equ 14    ; dst = 31, imm = target << 2                      JAL
F_ST    equ 15    ; rs, rt, imm = sext(imm16)                        stores, LWCz, SWCz
F_MFC   equ 16    ; dst = rt, imm = rd                               MFCz, CFCz
F_MTC   equ 17    ; rt, imm = rd                                     MTCz, CTCz
F_BC    equ 18    ; imm = sext(imm16) << 2                           BCzF, BCzT
F_FPU   equ 19    ; rs = fs, rt = ft, imm = fop | cond << 8 | fd << 16   R3010 operations

%define E(op, fmt) dw ((fmt) << 8) | (op)

section .rdata
align 64
; ── primary opcode table, indexed by bits 31:26 ─────────────────────────────────────────────────
primary_table:
  E(R3K_OP_RI,    F_NONE)    ; 0  SPECIAL   (second level)
  E(R3K_OP_RI,    F_NONE)    ; 1  REGIMM    (second level)
  E(R3K_OP_J,     F_J)       ; 2  J
  E(R3K_OP_JAL,   F_JAL)     ; 3  JAL
  E(R3K_OP_BEQ,   F_BR2)     ; 4  BEQ
  E(R3K_OP_BNE,   F_BR2)     ; 5  BNE
  E(R3K_OP_BLEZ,  F_BR1)     ; 6  BLEZ      (rt is ignored by the R3000)
  E(R3K_OP_BGTZ,  F_BR1)     ; 7  BGTZ      (rt is ignored by the R3000)
  E(R3K_OP_ADDI,  F_IS)      ; 8  ADDI
  E(R3K_OP_ADDIU, F_IS)      ; 9  ADDIU
  E(R3K_OP_SLTI,  F_IS)      ; 10 SLTI
  E(R3K_OP_SLTIU, F_IS)      ; 11 SLTIU     (sign extended immediate, unsigned compare)
  E(R3K_OP_ANDI,  F_IZ)      ; 12 ANDI
  E(R3K_OP_ORI,   F_IZ)      ; 13 ORI
  E(R3K_OP_XORI,  F_IZ)      ; 14 XORI
  E(R3K_OP_LUI,   F_LUI)     ; 15 LUI
  E(R3K_OP_RI,    F_NONE)    ; 16 COP0      (second level)
  E(R3K_OP_RI,    F_NONE)    ; 17 COP1      (second level)
  E(R3K_OP_RI,    F_NONE)    ; 18 COP2      (second level)
  E(R3K_OP_RI,    F_NONE)    ; 19 COP3      (second level)
  times 12 E(R3K_OP_RI, F_NONE) ; 20-31 reserved
  E(R3K_OP_LB,    F_IS)      ; 32 LB
  E(R3K_OP_LH,    F_IS)      ; 33 LH
  E(R3K_OP_LWL,   F_IS)      ; 34 LWL       (dst = rt; the merge reads rt at MEM)
  E(R3K_OP_LW,    F_IS)      ; 35 LW
  E(R3K_OP_LBU,   F_IS)      ; 36 LBU
  E(R3K_OP_LHU,   F_IS)      ; 37 LHU
  E(R3K_OP_LWR,   F_IS)      ; 38 LWR
  E(R3K_OP_RI,    F_NONE)    ; 39 reserved
  E(R3K_OP_SB,    F_ST)      ; 40 SB
  E(R3K_OP_SH,    F_ST)      ; 41 SH
  E(R3K_OP_SWL,   F_ST)      ; 42 SWL
  E(R3K_OP_SW,    F_ST)      ; 43 SW
  E(R3K_OP_RI,    F_NONE)    ; 44 reserved
  E(R3K_OP_RI,    F_NONE)    ; 45 reserved
  E(R3K_OP_SWR,   F_ST)      ; 46 SWR
  E(R3K_OP_RI,    F_NONE)    ; 47 reserved
  E(R3K_OP_RI,    F_NONE)    ; 48 LWC0      reserved on the R3000
  E(R3K_OP_LWC1,  F_ST)      ; 49 LWC1
  E(R3K_OP_LWC2,  F_ST)      ; 50 LWC2
  E(R3K_OP_LWC3,  F_ST)      ; 51 LWC3
  times 4 E(R3K_OP_RI, F_NONE)  ; 52-55 reserved
  E(R3K_OP_RI,    F_NONE)    ; 56 SWC0      reserved on the R3000
  E(R3K_OP_SWC1,  F_ST)      ; 57 SWC1
  E(R3K_OP_SWC2,  F_ST)      ; 58 SWC2
  E(R3K_OP_SWC3,  F_ST)      ; 59 SWC3
  times 4 E(R3K_OP_RI, F_NONE)  ; 60-63 reserved

; ── SPECIAL table, indexed by funct (bits 5:0) ──────────────────────────────────────────────────
special_table:
  E(R3K_OP_SLL,     F_SH)    ; 0  SLL       (SLL r0, r0, 0 is the canonical NOP)
  E(R3K_OP_RI,      F_NONE)  ; 1
  E(R3K_OP_SRL,     F_SH)    ; 2  SRL
  E(R3K_OP_SRA,     F_SH)    ; 3  SRA
  E(R3K_OP_SLLV,    F_R3)    ; 4  SLLV      (shift amount = rs & 31)
  E(R3K_OP_RI,      F_NONE)  ; 5
  E(R3K_OP_SRLV,    F_R3)    ; 6  SRLV
  E(R3K_OP_SRAV,    F_R3)    ; 7  SRAV
  E(R3K_OP_JR,      F_JR)    ; 8  JR
  E(R3K_OP_JALR,    F_JALR)  ; 9  JALR
  E(R3K_OP_RI,      F_NONE)  ; 10
  E(R3K_OP_RI,      F_NONE)  ; 11
  E(R3K_OP_SYSCALL, F_NONE)  ; 12 SYSCALL
  E(R3K_OP_BREAK,   F_NONE)  ; 13 BREAK
  E(R3K_OP_RI,      F_NONE)  ; 14
  E(R3K_OP_RI,      F_NONE)  ; 15
  E(R3K_OP_MFHI,    F_MFHL)  ; 16 MFHI
  E(R3K_OP_MTHI,    F_JR)    ; 17 MTHI
  E(R3K_OP_MFLO,    F_MFHL)  ; 18 MFLO
  E(R3K_OP_MTLO,    F_JR)    ; 19 MTLO
  times 4 E(R3K_OP_RI, F_NONE)  ; 20-23
  E(R3K_OP_MULT,    F_MD)    ; 24 MULT
  E(R3K_OP_MULTU,   F_MD)    ; 25 MULTU
  E(R3K_OP_DIV,     F_MD)    ; 26 DIV
  E(R3K_OP_DIVU,    F_MD)    ; 27 DIVU
  times 4 E(R3K_OP_RI, F_NONE)  ; 28-31
  E(R3K_OP_ADD,     F_R3)    ; 32 ADD
  E(R3K_OP_ADDU,    F_R3)    ; 33 ADDU
  E(R3K_OP_SUB,     F_R3)    ; 34 SUB
  E(R3K_OP_SUBU,    F_R3)    ; 35 SUBU
  E(R3K_OP_AND,     F_R3)    ; 36 AND
  E(R3K_OP_OR,      F_R3)    ; 37 OR
  E(R3K_OP_XOR,     F_R3)    ; 38 XOR
  E(R3K_OP_NOR,     F_R3)    ; 39 NOR
  E(R3K_OP_RI,      F_NONE)  ; 40
  E(R3K_OP_RI,      F_NONE)  ; 41
  E(R3K_OP_SLT,     F_R3)    ; 42 SLT
  E(R3K_OP_SLTU,    F_R3)    ; 43 SLTU
  times 20 E(R3K_OP_RI, F_NONE) ; 44-63

; ── COPz second level ───────────────────────────────────────────────────────────────────────────
;
;  ┌──────────────────────────────────────────────────────────────────────────────────────────┐
;  │ rs (25:21)     COP0                 COP2..3 (absent coprocessor)                         │
;  ├──────────────────────────────────────────────────────────────────────────────────────────┤
;  │ 00000  MF      MFC0  dst=rt imm=rd  MFCz  dst=rt (reads 0)                               │
;  │ 00010  CF      CFC0  dst=rt (reads 0)  MFCz                                              │
;  │ 00100  MT      MTC0  rt     imm=rd  MTCz  (no effect)                                    │
;  │ 00110  CT      CTC0  (no effect)    MTCz                                                 │
;  │ 01000  BC      BC0F/BC0T by rt[0]   BCzF/BCzT by rt[0], test CpCond z                    │
;  │ 1xxxx  CO      TLBR(1) TLBWI(2) TLBWR(6) TLBP(8) RFE(16) by funct, anything else no-op   │
;  │                                     COPz (no effect)                                     │
;  │ other          no effect (COP0 / COPz)                                                   │
;  └──────────────────────────────────────────────────────────────────────────────────────────┘
;
;  COP1 (the R3010) has its own table: MFC1, CFC1, MTC1, CTC1, BC1F/T; its CO row and the
;  unused rs values are R3010 operations (section "R3010 operations" below).
;
;  The coprocessor usable check (Status.CU[z], with CP0 always usable in kernel mode) is done at
;  execution time, not here.  Each table below has 32 entries indexed by rs; the CO row is
;  handled separately.

cop0_rs_table:
  E(R3K_OP_MFC0, F_MFC)      ; 0  MFC0
  E(R3K_OP_COP0, F_NONE)     ; 1
  E(R3K_OP_CFC0, F_MFC)      ; 2  CFC0
  E(R3K_OP_COP0, F_NONE)     ; 3
  E(R3K_OP_MTC0, F_MTC)      ; 4  MTC0
  E(R3K_OP_COP0, F_NONE)     ; 5
  E(R3K_OP_CTC0, F_NONE)     ; 6  CTC0
  E(R3K_OP_COP0, F_NONE)     ; 7
  E(R3K_OP_BC0F, F_BC)       ; 8  BC0F (BC0T selected by rt[0] in code)
  times 23 E(R3K_OP_COP0, F_NONE)

%macro COPZ_RS_TABLE 1
cop%1_rs_table:
  E(R3K_OP_MFC%1, F_MFC)     ; 0  MFCz
  E(R3K_OP_COP%1, F_NONE)    ; 1
  E(R3K_OP_MFC%1, F_MFC)     ; 2  CFCz
  E(R3K_OP_COP%1, F_NONE)    ; 3
  E(R3K_OP_MTC%1, F_MTC)     ; 4  MTCz
  E(R3K_OP_COP%1, F_NONE)    ; 5
  E(R3K_OP_MTC%1, F_MTC)     ; 6  CTCz
  E(R3K_OP_COP%1, F_NONE)    ; 7
  E(R3K_OP_BC%1F, F_BC)      ; 8  BCzF (BCzT selected by rt[0] in code)
  times 23 E(R3K_OP_COP%1, F_NONE)
%endmacro
COPZ_RS_TABLE 2
COPZ_RS_TABLE 3

cop1_rs_table:
  E(R3K_OP_MFC1, F_MFC)      ; 0  MFC1  rt = FGR[fs]
  E(R3K_OP_FPU,  F_FPU)      ; 1
  E(R3K_OP_CFC1, F_MFC)      ; 2  CFC1  rt = FCR[fs]
  E(R3K_OP_FPU,  F_FPU)      ; 3
  E(R3K_OP_MTC1, F_MTC)      ; 4  MTC1  FGR[fs] = rt
  E(R3K_OP_FPU,  F_FPU)      ; 5
  E(R3K_OP_CTC1, F_MTC)      ; 6  CTC1  FCR[fs] = rt
  E(R3K_OP_FPU,  F_FPU)      ; 7
  E(R3K_OP_BC1F, F_BC)       ; 8  BC1F (BC1T selected by rt[0] in code)
  times 23 E(R3K_OP_FPU, F_FPU) ; 9-31: unimplemented (fop 0 → Cause.E when executed)

; ── R3010 operations ────────────────────────────────────────────────────────────────────────────
;
;  The R3010 operation is identified by fmt (rs) and funct.  The decoder turns the pair into a
;  dense *fop* (r3k.inc R3K_FOP_*) so the core dispatches with one table lookup; everything the
;  R3010 does not implement (other formats, other functions, W arithmetic, CVT.S.S, CVT.W.W,
;  ...) is fop 0, which raises the unimplemented exception (Cause.E) when it executes.
;
;  It also applies the even-register rule: a double operand or result named by an odd
;  register uses its even partner (FR = 0), so the core can index FGRs directly.  Bit 6 of a
;  table entry marks a double *source*, bit 7 a double *destination*; the fop is bits 5:0.
;
%define FS_D 0x40
%define FD_D 0x80

fpu_s_table:                 ; fmt 16 (S), by funct
  db R3K_FOP_ADD_S, R3K_FOP_SUB_S, R3K_FOP_MUL_S, R3K_FOP_DIV_S, 0, R3K_FOP_ABS_S, R3K_FOP_MOV_S, R3K_FOP_NEG_S  ; 0-7
  times 24 db 0                                                                                       ; 8-31
  db 0, R3K_FOP_CVT_D_S|FD_D, 0, 0, R3K_FOP_CVT_W_S, 0, 0, 0                                          ; 32-39
  times 8 db 0                                                                                        ; 40-47
  times 16 db R3K_FOP_C_S                                                                             ; 48-63
fpu_d_table:                 ; fmt 17 (D), by funct
  db R3K_FOP_ADD_D|FS_D|FD_D, R3K_FOP_SUB_D|FS_D|FD_D, R3K_FOP_MUL_D|FS_D|FD_D, R3K_FOP_DIV_D|FS_D|FD_D
  db 0, R3K_FOP_ABS_D|FS_D|FD_D, R3K_FOP_MOV_D|FS_D|FD_D, R3K_FOP_NEG_D|FS_D|FD_D                      ; 0-7
  times 24 db 0                                                                                       ; 8-31
  db R3K_FOP_CVT_S_D|FS_D, 0, 0, 0, R3K_FOP_CVT_W_D|FS_D, 0, 0, 0                                     ; 32-39
  times 8 db 0                                                                                        ; 40-47
  times 16 db R3K_FOP_C_D|FS_D                                                                        ; 48-63
fpu_w_table:                 ; fmt 20 (W), by funct: only the conversions from W
  times 32 db 0                                                                                       ; 0-31
  db R3K_FOP_CVT_S_W, R3K_FOP_CVT_D_W|FD_D, 0, 0, 0, 0, 0, 0                                          ; 32-39
  times 24 db 0                                                                                       ; 40-63

cop_rs_tables: ADDRS
  ADDRS cop0_rs_table, cop1_rs_table, cop2_rs_table, cop3_rs_table

; COP0 CO functions, indexed by funct (bits 5:0); all others are no-ops (R3K_OP_COP0).
cop0_co_table:
  db R3K_OP_COP0, R3K_OP_TLBR, R3K_OP_TLBWI, R3K_OP_COP0, R3K_OP_COP0, R3K_OP_COP0, R3K_OP_TLBWR, R3K_OP_COP0   ; 0-7
  db R3K_OP_TLBP, R3K_OP_COP0, R3K_OP_COP0,  R3K_OP_COP0, R3K_OP_COP0, R3K_OP_COP0, R3K_OP_COP0,  R3K_OP_COP0   ; 8-15
  db R3K_OP_RFE,  R3K_OP_COP0, R3K_OP_COP0,  R3K_OP_COP0, R3K_OP_COP0, R3K_OP_COP0, R3K_OP_COP0,  R3K_OP_COP0   ; 16-23
  times 40 db R3K_OP_COP0                                                                                          ; 24-63

format_table: ADDRS
  ADDRS fmt_none, fmt_r3, fmt_sh, fmt_jr, fmt_jalr, fmt_mfhl, fmt_md, fmt_is, fmt_iz, fmt_lui
  ADDRS fmt_br2, fmt_br1, fmt_brl, fmt_j, fmt_jal, fmt_st, fmt_mfc, fmt_mtc, fmt_bc, fmt_fpu

section .text

global r3k_predecode
global r3k_predecode_w64

;
; u64 r3k_predecode_w64(u32 word)   - Win64 wrapper for tools and tests
;
r3k_predecode_w64:
  mov eax, ecx
  jmp r3k_predecode          ; rcx, rdx, r8, r9 are volatile in Win64: nothing to save

;
; r3k_predecode - see the convention at the top of the file
;
; Register use while decoding:
;   r8d  the instruction word (kept for field extraction)
;   ecx  operation id
;   edx  format, then scratch
;   r9d  scratch
;
r3k_predecode:
  mov r8d, eax
  shr eax, 26                                     ; eax = primary opcode
  jz .special                                     ; 0 = SPECIAL
  cmp eax, 1
  je .regimm                                      ; 1 = REGIMM
  mov edx, eax
  and edx, 0x3c
  cmp edx, 16
  je .cop                                         ; 16..19 = COP0..COP3
  lea r9, [primary_table]                         ; (tables are addressed through a register:
  movzx eax, word [r9 + rax*2]                    ;  [label + index] can't be RIP-relative)
.dispatch:                                        ; ax = format:op
  movzx ecx, al                                   ; ecx = op id
  movzx edx, ah                                   ; edx = format
  lea r9, [format_table]
  jmp [r9 + rdx*8]

.special:
  mov eax, r8d
  and eax, 0x3f                                   ; funct
  lea r9, [special_table]
  movzx eax, word [r9 + rax*2]
  jmp .dispatch

.regimm:
  ; op = BLTZ + rt[0] + 2 * rt[4]   (BLTZ, BGEZ, BLTZAL, BGEZAL are consecutive ids)
  mov eax, r8d
  shr eax, 16
  mov ecx, eax
  and ecx, 1                                      ; rt[0]: greater or equal
  shr eax, 3
  and eax, 2                                      ; rt[4] → 2: link
  add ecx, eax
  add ecx, R3K_OP_BLTZ
  mov edx, F_BR1
  mov eax, F_BRL
  cmp ecx, R3K_OP_BLTZAL
  cmovae edx, eax                                 ; the linking forms write r31
  lea r9, [format_table]
  jmp [r9 + rdx*8]

.cop:
  and eax, 3                                      ; z
  bt r8d, 25
  jc .cop_co                                      ; rs[4] set: coprocessor operation
  lea r9, [cop_rs_tables]
  mov r9, [r9 + rax*8]
  mov edx, r8d
  shr edx, 21
  and edx, 31                                     ; rs
  movzx edx, word [r9 + rdx*2]
  cmp dl, R3K_OP_BC0F                             ; BC: rt[0] selects the T(rue) form,
  je .cop_bc                                      ;     which is always the F id + 1
  cmp dl, R3K_OP_BC1F
  je .cop_bc
  cmp dl, R3K_OP_BC2F
  je .cop_bc
  cmp dl, R3K_OP_BC3F
  jne .cop_done
.cop_bc:
  bt r8d, 16
  adc dl, 0
.cop_done:
  mov eax, edx
  jmp .dispatch

.cop_co:
  test eax, eax
  jnz .copz_co
  mov eax, r8d
  and eax, 0x3f
  lea r9, [cop0_co_table]
  movzx ecx, byte [r9 + rax]
  jmp fmt_none
.copz_co:
  cmp eax, 1
  je .cop1_co
  ; COP2 → R3K_OP_COP2, COP3 → COP3 (ids 82, 87: 72 + 5 * z)
  lea ecx, [rax + rax*4 + R3K_OP_COP0]
  jmp fmt_none
.cop1_co:
  mov ecx, R3K_OP_FPU
  jmp fmt_fpu

;
; Format handlers.  ecx = op, r8d = word.  Each builds rax and returns.
;
; Field positions: rs = 25:21, rt = 20:16, rd = 15:11, sa = 10:6.
;
%macro FIELD 3                  ; dst32, start, len   (dst = (r8d >> start) & ((1 << len) - 1))
  mov %1, (%3 << 8) | %2
  bextr %1, r8d, %1
%endmacro

; pack: rax = ecx | (rs r9d << 8) | (rt edx << 16) | (dst << 24) | (imm << 32)
; The handlers build eax as op|rs<<8|rt<<16|dst<<24 and r9 as imm, then:
%macro FINISH_DST 0             ; dst in edx: map 0 → 32, then fold into byte 3 of eax
  mov r9d, R3K_REG_SINK
  test edx, edx
  cmovz edx, r9d
  shl edx, 24
  or eax, edx
%endmacro

fmt_none:                                         ; nothing
  mov eax, ecx
  or eax, R3K_REG_SINK << 24
  ret

fmt_r3:                                           ; rs, rt, dst = rd
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  FIELD edx, 16, 5
  shl edx, 16
  or eax, edx
  FIELD edx, 11, 5
  FINISH_DST
  ret

fmt_sh:                                           ; rt, dst = rd, imm = sa
  FIELD edx, 16, 5
  shl edx, 16
  lea eax, [rcx + rdx]
  FIELD edx, 11, 5
  FINISH_DST
  FIELD edx, 6, 5
  shl rdx, 32
  or rax, rdx
  ret

fmt_jr:                                           ; rs
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  or eax, R3K_REG_SINK << 24
  ret

fmt_jalr:                                         ; rs, dst = rd
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  FIELD edx, 11, 5
  FINISH_DST
  ret

fmt_mfhl:                                         ; dst = rd
  mov eax, ecx
  FIELD edx, 11, 5
  FINISH_DST
  ret

fmt_md:                                           ; rs, rt
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  FIELD edx, 16, 5
  shl edx, 16
  or eax, edx
  or eax, R3K_REG_SINK << 24
  ret

fmt_is:                                           ; rs, dst = rt, imm = sext(imm16)
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  FIELD edx, 16, 5
  FINISH_DST
  movsx rdx, r8w
  shl rdx, 32
  or rax, rdx
  ret

fmt_iz:                                           ; rs, dst = rt, imm = zext(imm16)
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  FIELD edx, 16, 5
  FINISH_DST
  movzx edx, r8w
  shl rdx, 32
  or rax, rdx
  ret

fmt_lui:                                          ; dst = rt, imm = imm16 << 16
  mov eax, ecx
  FIELD edx, 16, 5
  FINISH_DST
  movzx edx, r8w
  shl rdx, 48
  or rax, rdx
  ret

fmt_br2:                                          ; rs, rt, imm = sext(imm16) << 2
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  FIELD edx, 16, 5
  shl edx, 16
  or eax, edx
  or eax, R3K_REG_SINK << 24
  movsx edx, r8w
  shl edx, 2
  shl rdx, 32
  or rax, rdx
  ret

fmt_br1:                                          ; rs, imm = sext(imm16) << 2
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  or eax, R3K_REG_SINK << 24
  movsx edx, r8w
  shl edx, 2
  shl rdx, 32
  or rax, rdx
  ret

fmt_brl:                                          ; rs, dst = 31, imm = sext(imm16) << 2
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  or eax, 31 << 24
  movsx edx, r8w
  shl edx, 2
  shl rdx, 32
  or rax, rdx
  ret

fmt_j:                                            ; imm = target << 2
  mov eax, ecx
  or eax, R3K_REG_SINK << 24
  mov edx, r8d
  shl edx, 6
  shr edx, 4                                      ; (word & 0x03FFFFFF) << 2
  shl rdx, 32
  or rax, rdx
  ret

fmt_jal:                                          ; dst = 31, imm = target << 2
  mov eax, ecx
  or eax, 31 << 24
  mov edx, r8d
  shl edx, 6
  shr edx, 4
  shl rdx, 32
  or rax, rdx
  ret

fmt_st:                                           ; rs, rt, imm = sext(imm16)
  FIELD edx, 21, 5
  shl edx, 8
  lea eax, [rcx + rdx]
  FIELD edx, 16, 5
  shl edx, 16
  or eax, edx
  or eax, R3K_REG_SINK << 24
  movsx rdx, r8w
  shl rdx, 32
  or rax, rdx
  ret

fmt_mfc:                                          ; dst = rt, imm = rd
  mov eax, ecx
  FIELD edx, 16, 5
  FINISH_DST
  FIELD edx, 11, 5
  shl rdx, 32
  or rax, rdx
  ret

fmt_mtc:                                          ; rt, imm = rd
  FIELD edx, 16, 5
  shl edx, 16
  lea eax, [rcx + rdx]
  or eax, R3K_REG_SINK << 24
  FIELD edx, 11, 5
  shl rdx, 32
  or rax, rdx
  ret

fmt_bc:                                           ; imm = sext(imm16) << 2
  mov eax, ecx
  or eax, R3K_REG_SINK << 24
  movsx edx, r8w
  shl edx, 2
  shl rdx, 32
  or rax, rdx
  ret

;
; fmt_fpu: an R3010 operation (or an unused COP1 rs value: always fop 0)
;
;   rs byte = fs (15:11), rt byte = ft (20:16), dst = sink (an operation never writes a GPR),
;   imm = fop | cond << 8 | fd << 16    (cond = funct 3:0, used by C.cond)
;
;   fd, and fs/ft of a double source, are made even here.  ft is a second source only of
;   ADD SUB MUL DIV and C.cond, so it always has fs's format.
;
fmt_fpu:
  FIELD edx, 21, 5                                ; fmt
  FIELD r9d, 0, 6                                 ; funct
  sub edx, 16
  jb .unimpl                                      ; rs < 16: not an operation
  lea rax, [fpu_s_table]
  test edx, edx
  jz .look
  lea rax, [fpu_d_table]
  cmp edx, 1
  je .look
  lea rax, [fpu_w_table]
  cmp edx, 4
  jne .unimpl
.look:
  movzx edx, byte [rax + r9]                      ; fop | FS_D | FD_D
  test edx, 0x3f
  jz .unimpl
  mov eax, edx                                    ; build the immediate in eax:
  and eax, 0x3f                                   ;   fop
  and r9d, 15
  shl r9d, 8
  or eax, r9d                                     ;   | cond << 8
  FIELD r9d, 6, 5                                 ;   fd
  test dl, FD_D
  jz .fd
  and r9d, 30
.fd:
  shl r9d, 16
  or eax, r9d                                     ;   | fd << 16
  shl rax, 32                                     ; into the imm field (no 32-bit writes to rax
  FIELD r9d, 11, 5                                ;  from here on: they would clear it)
  test dl, FS_D
  jz .fs
  and r9d, 30
.fs:
  shl r9d, 8
  or ecx, r9d                                     ; op | fs << 8
  FIELD r9d, 16, 5                                ; ft
  test dl, FS_D
  jz .ft
  and r9d, 30
.ft:
  shl r9d, 16
  or ecx, r9d                                     ;    | ft << 16
  or ecx, R3K_REG_SINK << 24
  or rax, rcx
  ret
.unimpl:                                          ; fop 0
  mov eax, ecx
  or eax, R3K_REG_SINK << 24
  ret
