;
; r4kfpu.asm - the core's floating-point operations (r4k.inc, r10k.inc and r3kcore.inc, section 8)
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  What the interpreter does for COP1's operations, on the host's SSE; most run in blocks instead
;  (r4kjit.asm).  During r4k_run MXCSR holds the guest's rounding mode (FCR31.RM), every exception
;  masked.  An operation loads MXCSR (which clears its flags), runs, and reads the flags back:
;  IE → V, ZE → Z, OE → O, UE → U (tiny and inexact), PE → I.
;
;  One way for both formats (2026-12-28; before that a routine for each operation and format): a
;  single is computed as a double and rounded to a single at the end.  That gives the bits and the
;  flags that the single's own instruction gives: a double has more than twice a single's bits and
;  two, enough that rounding twice is rounding once for + - * / and the root (Figueroa 1995), and in
;  the three directed modes it always is.  MADD's two steps and RSQRT's are each rounded to the
;  format.
;
;  The cases the CPUs leave to software are found before or after:
;    - operands: a quiet NaN or a denormal → E; a signalling NaN → V and the default NaN (E first);
;    - results: tiny (UE, or an exact denormal result) → E, or flushed when FS is set and the U
;      and I enables are clear (manual table 7-1);
;    - conversions to W / L: a NaN, an infinity, or out of range after rounding → E.
;  Then fp_end: Cause = what was raised; a trap (E, or an enabled bit) leaves the destination and
;  Flags alone and returns FPE; otherwise Flags |= Cause and the result is written.
;
;  In an operation: rbx = its record, esi = its funct (COP1X's: 64 on), edi = a value's format -
;  even: 32 bits, odd: 64 - and rbp = the CPU.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "r4k.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global k_fpu, k_fpux, k_ctc1, k_fcr31_out, k_fcr31_in, k_fcc_in, k_fp_pin
extern k_cause_ip, k_intreq

%define C(x) rbp + r4k_t. %+ x
%define C0(n) rbp + r4k_t.cp0 + 8*(n)
%define K(x) rbp + r4k_t.k + kc_t. %+ x
%define STATUS C0(R4K_C0_STATUS)
%define FR_BYTE byte [STATUS + 3], R4K_SR_FR >> 24        ; (to test FR, and FS below)
%define FS_BYTE byte [C(fcr31) + 3], R4K_FCR31_FS >> 24

FMT_C equ 0                                       ; (a result: C.cond's)
FMT_S equ 16
FMT_D equ 17
FMT_W equ 20
FMT_L equ 21

; an operand's class
FCL_DEN  equ 1                                    ; a denormal
FCL_SNAN equ 2                                    ; a NaN: a signalling one (the fraction's first
                                                  ; bit is 1: MIPS),
FCL_QNAN equ 4                                    ; a quiet one

; eax's bits 1:0, a rounding mode as FCR31 has it (nearest, zero, up, down) -> eax = MXCSR for it:
; every exception masked, no flags, RC (nearest, down, up, zero)
%macro FP_MODE 0
  neg eax
  and eax, 3
  shl eax, 13
  or eax, 0x1f80
%endmacro

section .text

;
; k_fcr31_out - FCR31 to where a run has it (the run's start, CTC1): its conditions into fcc[]
; (r4k.inc section 8), and MXCSR = the guest's rounding mode (FCR31.RM), noted in fp_mxcsr.
; (2026-11-25) Under r4k_t.fp_ieee, with FCR31.FS set, DAZ too: the JIT's ADD SUB MUL DIV SQRT no
; longer check their operands there (r4kjit.asm .rec_fsd), and IRIX's emulation of the E exception
; flushes a denormal operand to zero when FS is set (6.5.5's softfp_dispatch)
; - Performer runs so, and perfly drew no car when SSE used the denormals
; themselves.  (IRIX also sets Inexact for each such flush; the JIT doesn't.)  The interpreter
; checks its operands before it computes, and DAZ leaves results alone, so its operations are as
; they were; C.cond compares without DAZ (fo_c; in blocks: T_FCMP).
;   returns edx = FCR31; clobbers rax, rcx, r8
;
k_fcr31_out:
  mov edx, [C(fcr31)]
fcr31_out:                                        ; ... edx's
  mov eax, edx
  bt edx, R4K_FCR31_C_BIT
  setc byte [C(fcc)]
  UNLESS_R10K .rm
  mov ecx, eax                                    ; (pdep here, pext in k_fcc_in: the R10000 only,
                                                  ; on Zen 1 and 2 they are slow microcode)
  shr ecx, 24                                     ; (bits 31:25, the R10000's; bit 24's byte, FS's, stays 0)
  and ecx, 0xfe
  mov r8, 0x0101010101010101
  pdep rcx, rcx, r8
  mov [C(fcc) + 1], rcx
.rm:
  mov byte [C(fp_nojit)], 0
  FP_MODE
  test edx, R4K_FCR31_FS
  jz .set
  cmp byte [C(fp_ieee)], 0
  je .set
  or eax, 0x8040                                  ; DAZ, and FTZ (2026-11-25: the JIT's FRESN keeps
  IF_R10K .set                                    ; tiny results, flushed by FTZ as FS flushes them -
  bt edx, 1                                       ; to zero, but in RP / RM the R4000 flushes to the
  setc byte [C(fp_nojit)]                         ; smallest normal: there FP stays out of blocks.
.set:                                             ; The R10000 flushes to zero in every mode)
  mov [C(fp_mxcsr)], eax
  vldmxcsr [C(fp_mxcsr)]
  ret

; fp_mode: FP_MODE.
fp_mode:
  FP_MODE
  ret

;
; k_ctc1 - CTC1 to FCR31: edx = the value.  Returns eax = FPE if the new Cause has E or an enabled
; bit (taken after the write: r4k.inc section 8), else 0.
;   MXCSR is written each time, also when the rounding mode stays: that clears the host's flags, and
; with a flag left standing there after the guest has cleared its own the guest hung (2026-12-28).
;   clobbers rax, rcx, rdx, r8
;
k_ctc1:
  and edx, [K(fcr31)]
  mov [C(fcr31)], edx
  call fcr31_out
  IF_R3K .pin
  call fp_traps
  mov eax, R4K_EXC_FPE
  jnz .ret
  xor eax, eax
.ret:
  ret
.pin:                                             ; (the R3010 interrupts, r3kcore.inc 8)
  call k_fp_pin
  xor eax, eax
  ret

; fp_traps: ecx = the bits of FCR31's Cause that trap: E, and those that are enabled (ZF: none).
; Clobbers r8.
fp_traps:
  mov ecx, [C(fcr31)]
  mov r8d, ecx
  shr r8d, R4K_FCR31_ENABLE_SHIFT
  and r8d, 0x1f
  or r8d, R4K_FX_E
  shr ecx, R4K_FCR31_CAUSE_SHIFT
  and ecx, r8d
  ret

;
; k_fp_pin - (the R3000's) the R3010's interrupt from FCR31: its pin is held while Cause has E or a
; bit whose Enable is set; Cause.IP and int_req follow, and r14 = 0 (a check before the next
; instruction).
;   clobbers rax, rcx, rdx, r8
;
k_fp_pin:
  mov ecx, [C(fcr31)]                             ; (fp_traps in line: every CTC1 comes here, in
                                                  ; MIPS I programs two for each conversion to an
                                                  ; integer)
  mov eax, ecx
  shr eax, R4K_FCR31_ENABLE_SHIFT
  and eax, 0x1f
  or al, R4K_FX_E
  shr ecx, R4K_FCR31_CAUSE_SHIFT
  and ecx, eax
  mov edx, [C(fp_pin)]                            ; (0: not connected)
  cmovz edx, ecx
  cmp edx, [C(fp_irq)]
  je .same
  xor r14d, r14d
  mov [C(fp_irq)], edx
  call k_cause_ip
  jmp k_intreq
.same:
  ret

;
; k_fcr31_in - ... and back -> eax = FCR31.  k_fcc_in: only its conditions, from fcc[].
;   The page JIT's FP operations (r4kjit.asm, 2026-11-15) run only when they can raise nothing but
; Inexact, and leave it in MXCSR.PE instead of writing FCR31: this ORs it into Flags.I.  Called
; where FCR31 is read or MXCSR is about to be loaded: k_fpu (whose tail then clears MXCSR's flags,
; so only the JIT's are folded), CFC1, the run's end.  (Cause is not written by the JIT's
; operations: GUESS that nothing reads it but the handlers of enabled traps, and blocks with traps
; enabled leave COP1 to the interpreter.)
;   (2026-11-25) Under fp_ieee the JIT's results may also underflow, overflow or divide by zero
; (r4kjit.asm FRESN): ZE → Z, OE → O, UE → U.  But not UE on the R10000 with FS: the only tiny
; results are FTZ's then, for which it raises nothing (r10k.inc 8; their Inexact can't be told from
; the others').
;   (2026-12-28) MXCSR is only looked at, by jumps the host foresees: with a value made of it CFC1,
; what the guest makes of that, and its CTC1 would wait for all the FP operations before (ammp,
; whose conversions to integers change the rounding mode and back: 2% slower).  So no shifting the
; flags into place here, though it is shorter: docs/tuning.md "The floating-point status".
;   clobbers rcx, rdx
;
k_fcr31_in:
  vstmxcsr [C(tmp)]
  test byte [C(tmp)], 0x1c                        ; ZE, OE, UE
  jnz .more
.pe:
  test byte [C(tmp)], 0x20
  jz k_fcc_in
  or dword [C(fcr31)], R4K_FX_I << R4K_FCR31_FLAG_SHIFT
k_fcc_in:
  movzx eax, byte [C(fcc)]
  shl eax, R4K_FCR31_C_BIT
  mov ecx, ~R4K_FCR31_C
  IF_R10K .eight
.put:
  and ecx, [C(fcr31)]
  or eax, ecx
  mov [C(fcr31)], eax
  ret
.eight:
  mov rcx, [C(fcc) + 1]
  mov rdx, 0x0101010101010101
  pext rcx, rcx, rdx
  shl ecx, 24
  or eax, ecx
  mov ecx, ~0xfe800000
  jmp .put
k_fcr31_in.more:
  cmp byte [C(fp_ieee)], 0
  je k_fcr31_in.pe
  call fp_flags
  and edx, R4K_FX_Z | R4K_FX_O | R4K_FX_U | R4K_FX_I
  UNLESS_R10K .all
  test FS_BYTE
  jz .all
  and edx, ~R4K_FX_U
.all:
  shl edx, R4K_FCR31_FLAG_SHIFT
  or [C(fcr31)], edx
  jmp k_fcc_in

; fp_flags: MXCSR's flags as Cause's bits → edx.  Clobbers rcx.
fp_flags:
  vstmxcsr [C(tmp)]
  mov ecx, [C(tmp)]
  xor edx, edx
  shr ecx, 1                                      ; IE: V
  adc edx, edx
  shr ecx, 2                                      ; (not DE) ZE: Z
  adc edx, edx
  shr ecx, 1                                      ; OE: O
  adc edx, edx
  shr ecx, 1                                      ; UE: U
  adc edx, edx
  shr ecx, 1                                      ; PE: I
  adc edx, edx
  ret

;
; k_fpu - the operation in the record at r12; k_fpux - MADD, MSUB, NMADD, NMSUB (CU1 checked by the
; caller).  Returns eax = 0, or the exception's request.
;   clobbers rax, rcx, rdx, rsi, r8, xmm0-xmm3
;
k_fpux:
  movzx eax, byte [r12 + 4]                       ; (which of the four: funct 4:3)
  shr eax, 3
  and eax, 3
  or eax, 64
  jmp k_fpu.in
k_fpu:
  movzx eax, byte [r12 + 4]
.in:
  push rbx
  push rdi
  mov rbx, r12
  mov esi, eax
  call k_fcr31_in                                 ; (the JIT's operations' flags)
  movzx edi, byte [rbx + 5]                       ; fmt
  cmp edi, FMT_S
  jb .nofmt
  mov rax, [K(fpops)]
  bt rax, rsi                                     ; (COP1X's as 0 to 3: there in any case)
  jnc fo_e
  IF_R3K .nolong
  UNLESS_R10K .go
  cmp byte [C(x64ok)], 0                          ; the L format in 32-bit user or supervisor mode: E.  To
  jne .go                                         ; L: ROUND, TRUNC, CEIL, FLOOR, CVT
  lea eax, [rsi - 8]
  cmp eax, 4
  jb fo_e
  cmp esi, 37
  je fo_e
.nolong:
  cmp edi, FMT_L
  je fo_e
.go:
  xor edx, edx                                    ; (the operands' classes)
  lea eax, [rsi - 32]
  cmp eax, 2
  jb fo_cvt
  cmp edi, FMT_D                                  ; the others have S and D
  ja fo_e
  cmp esi, 5
  jb fo_arith
  cmp esi, 8
  jb fo_sign
  cmp esi, 16
  jb fo_int
  cmp esi, 64
  jae fo_arith
  cmp esi, 48
  jae fo_c
  cmp esi, 36
  jae fo_int
  cmp byte [C(x4ok)], 0                           ; MIPS IV's
  je fo_e
  cmp esi, 20
  jb fo_movc
  jmp fo_arith
.nofmt:                                           ; no format but an rs without an instruction
                                                  ; (r10k.inc 5), or a
  mov eax, R4K_EXC_RI                             ; COP1X function that isn't one
  IF_R10K fp_out
  jmp fo_e

; ── registers and operands ──────────────────────────────────────────────────────────────────────

; freg: rcx = where FPR ecx is, for a value of format edi.  With FR = 0 the odd ones are the high
; halves of those below, and a double's number is even (r4k.inc section 8; as r4k.asm's FGR32 /
; FGR64).
freg:
  test FR_BYTE
  jnz .whole
  btr ecx, 0
  jnc .whole
  test dil, 1
  jnz .whole
  lea rcx, [C(fpr) + rcx*8 + 4]
  ret
.whole:
  lea rcx, [C(fpr) + rcx*8]
  ret

; fp_put: rax = the result, of format edi → fd.  Clobbers rcx.
fp_put:
  movzx ecx, byte [rbx + 6]
  test edi, edi
  jz .cc
  call freg
  test dil, 1
  jnz .all
  UNLESS_R10K .half
  test FR_BYTE                                    ; (the R10000 with FR = 1: the high half cleared,
  jz .half                                        ; r10k.inc 8)
  mov eax, eax
.all:
  mov [rcx], rax
  ret
.half:
  mov [rcx], eax
  ret
.cc:                                              ; the condition fd >> 2 (the others have the one): its byte
  shr ecx, 2                                      ; of fcc, 0 or cc + 1
  IF_R10K .n
  xor ecx, ecx
.n:
  call fp_cc
  mov [C(fcc) + rcx], al
  ret
fp_cc:
  cmp ecx, 1
  sbb ecx, -1
  ret

; fp_load: xmm0 = the single or double in rax (edi).
fp_load:
  vmovq xmm0, rax
  test dil, 1
  jnz .d
  vcvtss2sd xmm0, xmm0, xmm0
.d:
  ret

; ops2: xmm0 = fs, xmm1 = ft; ops1: xmm0 = fs; opnd: xmm0 = FPR ecx.  Of format edi, as doubles;
; what xmm0 had goes on to xmm1, and xmm1's to xmm2.  Their classes are ORed into edx.
;   clobbers rax, rcx, r8
ops2:
  movzx ecx, byte [rbx + 2]
  call opnd
ops1:
  movzx ecx, byte [rbx + 1]
opnd:
  vmovaps xmm2, xmm1
  vmovaps xmm1, xmm0
  call freg
  mov rax, [rcx]
  call fp_load
  mov ecx, 11                                     ; the exponent's bits
  test dil, 1
  jnz .d
  shl rax, 32
  mov cl, 8
.d:
  add rax, rax                                    ; (without the sign)
  mov r8, rax
  shl r8, cl                                      ; the fraction
  jz .num
  neg ecx
  sar rax, cl                                     ; the exponent: 0, or all ones?
  mov ecx, FCL_DEN
  jz .cl
  inc eax
  jnz .num
  mov cl, FCL_QNAN
  test r8, r8
  jns .cl
  mov cl, FCL_SNAN
.cl:
  or edx, ecx
.num:
  ret

; fp_ready: the operands are numbers (edx, ZF)?  Then MXCSR = the guest's.  Else the operation ends
; here: E, or V and the default NaN; the R3010 looks for a NaN first, and a quiet one gives the
; default NaN too, with nothing raised.
fp_ready:
  test edx, edx
  jnz .no
  vldmxcsr [C(fp_mxcsr)]
  ret
.no:
  pop rax
  IF_R3K .r3
  test dl, FCL_QNAN | FCL_DEN
  jnz fo_e
.v:
  mov edx, R4K_FX_V
.nan:
  call fp_nan
  jmp fp_end
.r3:
  test dl, FCL_SNAN
  jnz .v
  test dl, FCL_QNAN
  mov edx, 0
  jnz .nan
; (on into fo_e)

; ── results ─────────────────────────────────────────────────────────────────────────────────────

fo_e:                                             ; the operation is software's
  mov edx, R4K_FX_E
  jmp fp_end

; fp_res: an operation has given the double xmm0: its result, of format edi, ends it.
fp_res:
  call fp_val
; fp_end: edx = what was raised; rax = the result, of format edi.
fp_end:
  and dword [C(fcr31)], ~(0x3f << R4K_FCR31_CAUSE_SHIFT)
  mov ecx, edx
  shl ecx, R4K_FCR31_CAUSE_SHIFT
  or [C(fcr31)], ecx
  call fp_traps
  jz .write
  IF_R3K .r3
  mov eax, R4K_EXC_FPE
  jmp fp_out
.r3:                                              ; (trapped or not, the result and the flags; E: neither)
  test dl, R4K_FX_E
  jnz .done
.write:
  mov ecx, edx                                    ; Flags |= Cause
  shl ecx, R4K_FCR31_FLAG_SHIFT
  or [C(fcr31)], ecx
  call fp_put
.done:
  xor eax, eax
  UNLESS_R3K fp_out
  call k_fp_pin                                   ; the R3010's interrupt, which the operation that traps
  call fp_traps                                   ; takes itself if the CPU takes interrupts now
  mov eax, 0
  jz fp_out
  cmp [C(int_req)], al
  je fp_out
  mov eax, R4K_EXC_INT | R3C_EXCF_INT
fp_out:
  vldmxcsr [C(fp_mxcsr)]                          ; (flags clear: only the JIT's are folded next)
  pop rdi
  pop rbx
  ret

; fp_val: xmm0 (a double) as a result of format edi, rounded to it → rax = its bits, edx = what the
; operation raised (Cause's bits), with E for a tiny result unless FS flushes it.  fp_val.s: the
; single in xmm0.
;   clobbers rcx, r8
fp_val:
  test dil, 1
  jnz .d
  vcvtsd2ss xmm0, xmm0, xmm0
.s:
  vmovd eax, xmm0
  mov r8d, 0x00800000                             ; (the smallest normal)
  shl r8, 32
  shl rax, 32                                     ; (a single in the high half, from here)
  jmp .flags
.d:
  vmovq rax, xmm0
  mov r8d, 0x00100000
  shl r8, 32
.flags:
  call fp_flags
  test dl, R4K_FX_V
  jnz fp_nan
  test dl, R4K_FX_U
  jnz .tiny
  mov rcx, rax                                    ; (UE is for inexact ones: an exact denormal?)
  btr rcx, 63
  test rcx, rcx
  jz .out
  cmp rcx, r8
  jb .tiny
.out:
  test dil, 1
  jnz .ret
  shr rax, 32
.ret:
  ret
.tiny:
  test FS_BYTE
  jz .e
  xor edx, edx
  shr rax, 63                                     ; flushed: 0 of its sign, ...
  IF_R10K .zero                                   ; ... and nothing raised (r10k.inc 8)
  mov ecx, [C(fcr31)]
  test ecx, (R4K_FX_U | R4K_FX_I) << R4K_FCR31_ENABLE_SHIFT
  jnz .e
  mov dl, R4K_FX_U | R4K_FX_I                     ; (manual table 7-1)
  xor ecx, eax                                    ; RP a positive one, RM a negative one: the smallest
  and ecx, 3                                      ; normal of its sign
  cmp ecx, 2
  jne .zero
  shl rax, 63
  or rax, r8
  jmp .out
.zero:
  shl rax, 63
  jmp .out
.e:
  mov edx, R4K_FX_E
  ret
; fp_nan: rax = the default NaN of format edi
fp_nan:
  mov rax, 0x7ff7ffffffffffff
  test dil, 1
  jnz .d
  mov eax, 0x7fbfffff
.d:
  ret

; ── the operations ──────────────────────────────────────────────────────────────────────────────

; ADD, SUB, MUL, DIV, SQRT (functs 0 to 4); of MIPS IV RECIP = 1 / fs (21), RSQRT = 1 / sqrt(fs)
; (22), and MADD, MSUB, NMADD, NMSUB (64 to 67): (fs * ft) + or - fr, the N forms' sign changed
; after that.
fo_arith:
  cmp esi, 64
  jae .three
  cmp esi, 4
  jb .two
  call ops1
  jmp .have
.three:
  movzx ecx, byte [rbx + 7]
  call opnd
.two:
  call ops2
.have:
  call fp_ready
  cmp esi, 2
  jb .add
  je .mul
  cmp esi, 4
  jb .div
  cmp esi, 64
  jae .madd
  cmp esi, 21
  je .recip
  vsqrtsd xmm0, xmm0, xmm0
  jb fp_res                                       ; SQRT (4)
  test dil, 1                                     ; (RSQRT: each step rounded)
  jnz .recip
  vcvtsd2ss xmm0, xmm0, xmm0
  vcvtss2sd xmm0, xmm0, xmm0
.recip:
  vmovaps xmm1, xmm0
  vmovsd xmm0, [fp_one]
.div:
  vdivsd xmm0, xmm0, xmm1
  jmp fp_res
.mul:
  vmulsd xmm0, xmm0, xmm1
  jmp fp_res
.add:
  call fp_add
  jmp fp_res
.madd:
  vmulsd xmm0, xmm0, xmm1
  call fp_val
  test dl, R4K_FX_E | R4K_FX_V                    ; (the product's exceptions are the result's too: these end
  jnz fp_end                                      ; it there)
  push rdx
  call fp_load
  vmovaps xmm1, xmm2
  vldmxcsr [C(fp_mxcsr)]
  call fp_add
  call fp_val
  pop rcx
  test dl, R4K_FX_E                               ; (E alone)
  jnz fp_end
  or edx, ecx
  test esi, 2
  jz fp_end
  test dl, R4K_FX_V                               ; (not a default NaN's sign)
  jnz fp_end
  call fp_neg
  jmp fp_end
fp_add:                                           ; xmm0 + or - xmm1, by esi's bit 0
  test esi, 1
  jnz .sub
  vaddsd xmm0, xmm0, xmm1
  ret
.sub:
  vsubsd xmm0, xmm0, xmm1
  ret
fp_neg:                                           ; the sign of rax, of format edi, changed.  Clobbers rcx
  mov ecx, edi
  shl ecx, 5
  or ecx, 31                                      ; (31, or 63, from the low 6 bits)
  btc rax, rcx
  ret
[section .rdata]
align 8
fp_one: dq 1.0
__SECT__

; ABS, MOV, NEG (5, 6, 7).  ABS, NEG: the sign bit of anything, nothing raised, Cause cleared.  MOV
; leaves FCR31 alone (r4k.inc section 8); the R3010's clears Cause, as the others do.
fo_sign:
  movzx ecx, byte [rbx + 1]
  call freg
  mov rax, [rcx]
  cmp esi, 6
  je .mov
  call fp_neg
  cmp esi, 7
  je fp_end
  btr rax, rcx
  jmp fp_end
.mov:
  IF_R3K fp_end
.put:
  call fp_put
  xor eax, eax
  jmp fp_out

; MOVF, MOVT (17: ft = cc << 2 | tf), MOVZ, MOVN (18, 19: by the register ft): MOV, or nothing, but
; that a single's high half is cleared all the same: fd to itself.
fo_movc:
  movzx ecx, byte [rbx + 2]
  cmp esi, 17
  jne .reg
  mov eax, ecx
  shr ecx, 2
  call fp_cc
  xor al, [C(fcc) + rcx]
  jmp .by
.reg:
  cmp qword [C(regs) + rcx*8], 0
  setne al
  xor eax, esi
.by:
  movzx ecx, byte [rbx + 1]
  test al, 1                                      ; (0: it moves)
  jz .from
  movzx ecx, byte [rbx + 6]
.from:
  call freg
  mov rax, [rcx]
  jmp fo_sign.put

; CVT.S (32: from D, W, L), CVT.D (33: from S, W, L)
fo_cvt:
  lea r8d, [rsi - 32 + FMT_S]                     ; the result's format
  cmp edi, FMT_W
  jae .int
  mov eax, edi
  xor eax, r8d
  dec eax                                         ; (D and S are there, and no others below W)
  jnz fo_e
  push r8
  call ops1
  pop rdi
  call fp_ready
  jmp fp_res
.int:
  cmp edi, FMT_L
  ja fo_e
  movzx ecx, byte [rbx + 1]
  call freg
  movsxd rax, dword [rcx]
  test dil, 1
  jz .have
  mov rax, [rcx]
.have:
  mov edi, r8d
  vldmxcsr [C(fp_mxcsr)]
  test dil, 1
  jnz .d
  vcvtsi2ss xmm0, xmm0, rax                       ; (straight: L has more bits than a double)
  call fp_val.s
  jmp fp_end
.d:
  vcvtsi2sd xmm0, xmm0, rax
  jmp fp_res

; ROUND, TRUNC, CEIL, FLOOR to L and W (8 to 15: funct 1:0 is the rounding mode), CVT.W and CVT.L
; (36, 37: by FCR31's)
fo_int:
  call ops1
  test edx, edx                                   ; a NaN or a denormal: E
  jnz .e
  mov eax, esi
  cmp esi, 16
  jb .own
  vldmxcsr [C(fp_mxcsr)]
  jmp .round
.own:
  call fp_mode
  mov [C(tmp)], eax
  vldmxcsr [C(tmp)]
  mov eax, esi
  shr eax, 2
  inc eax                                         ; (L, L, L, L, W, W, W, W)
.round:
  and eax, 1
  lea edi, [rax + FMT_W]
  vroundsd xmm1, xmm0, xmm0, 4 | 8                ; (by MXCSR, no Inexact from it)
  vcvttsd2si rax, xmm1
  vcvtsi2sd xmm2, xmm2, rax
  vucomisd xmm1, xmm2                             ; out of range, an infinity: E
  jne .e
  test dil, 1
  jnz .in
  movsxd rcx, eax
  cmp rcx, rax
  jne .e
.in:
  vucomisd xmm1, xmm0
  je fp_end
  mov dl, R4K_FX_I
  jmp fp_end
.e:
  UNLESS_R3K fo_e                                 ; (the R3010's CVT.W writes 0 all the same)
  mov edi, FMT_W
  xor eax, eax
  call fp_put
  jmp fo_e

; C.cond (48 to 63): cond bit 0 unordered, 1 equal, 2 less, 3 signalling (V on any NaN).  C = one of
; its bits 2:0 holds.
fo_c:
  cmp byte [rbx + 6], 4                           ; (a condition other than 0 is MIPS IV's)
  jb .cc0
  UNLESS_R10K .cc0
  cmp byte [C(x4ok)], 0
  je fo_e
.cc0:
  mov dword [C(tmp)], 0x1f80                      ; (2026-12-22: without k_fcr31_out's DAZ, which made any two
  vldmxcsr [C(tmp)]                               ; denormals equal: C.cond has no E, and compares what
  call ops2                                       ; is there.  fp_out puts MXCSR back)
  mov ecx, 1
  test dl, FCL_SNAN | FCL_QNAN
  jnz .nan
  xor edx, edx
  vucomisd xmm0, xmm1
  mov cl, 4
  jb .rel
  mov cl, 2
  je .rel
  xor ecx, ecx
.rel:
  test esi, ecx
  setnz al
  xor edi, edi                                    ; (FMT_C)
  jmp fp_end
.nan:
  test dl, FCL_SNAN
  jnz .v
  xor edx, edx
  test esi, 8
  jz .rel
.v:
  mov edx, R4K_FX_V
  jmp .rel
