;
; sbcc.asm - the Sync Bus Controller Chip, one per CPU
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Window pa 0x1e000000-0x1effffff, always 32-bit uncached accesses (Ty):
;
;    0x1e000000-0x1e3fffff  locks, normal operation.  Lock number = pa[21:12] : pa[7:2] (64K).
;                           read  = try to take: 0 if this SBCC got it, 1 otherwise
;                           write 0 = release (whoever holds it)
;    0x1e400000-0x1e4000ff  registers (IRIX struct sbcc, clover2.h)
;    0x1ec00000-0x1effffff  the same locks, diagnostic: the Sync Bus is not used, so only this
;                           SBCC's own copy of the lock state changes
;
;  Every SBCC keeps its own copy of every lock's state (Ty's belief: an SRAM per SBCC, kept
;  coherent over the Sync Bus).  Here: one byte per lock per SBCC, 0 free, 1 held by this SBCC,
;  2 held by another.  A normal take/release updates every SBCC's copy at once (the Sync Bus is
;  modelled as instantaneous).  A lock's eight copies are one quadword (sync_locks), so a take is
;  one lock cmpxchg and a release one store: with the CPUs on threads (b2r -M) IRIX's locks need
;  no other lock, and the first to get there wins (sbcc_take, sbcc_free: sys/mt.asm calls them).
;
;  Writes of a non-zero value set a lock: in the diagnostic window that is certain (ide uses it
;  as a 1-bit-per-lock memory, writing 1s and 0s and reading them back); in the normal window it
;  is a GUESS that it is a take through the Sync Bus (succeeding if the lock is free).
;
;  From the ide diagnostics (inferred from their code):
;    - a read of a lock this SBCC already holds returns 1, like any held lock (bus 4, 0xb005f100:
;      clear, take every lock - 0 - then read them all again and see 1).
;    - writing 0 releases the lock whoever holds it (mp 15, 0xb007b860: the slaves write 0 to the
;      master's locks, 0xb007beac, and the master then takes them again - 0).
;    - in the diagnostic window the copy is a plain test-and-set bit: a held lock reads 1
;      whoever holds it (ide's sema_ram test).
;
;  Registers.  16 significant bits; on IP7-class boards the high byte is on data bits 23:16 and
;  the low byte on 7:0 (Ty; clover2.h IP517_TO_IP79), elsewhere bits 15:0.  Values are kept in
;  their logical 16-bit form.
;
;      0x00 + 4 id   level[id]       id 0..13: the CPU interrupt level(s) for interrupts from id
;      0x40 + 4 id   status[id]      the status byte of the last interrupt from id; reading it
;                                    clears id's pending bit (the PROM's diagnostic checks that)
;      0x80          elevel          level for id E (VME via the IO board in slot E); reading
;                                    it clears eintpending (the PROM's diagnostic checks that)
;      0xa0          flevel          the same for id F
;      0xb0          overrun         GUESS: bit id set when an interrupt from id arrives while
;                                    the previous one is still pending
;      0xc0          id              this SBCC's Sync Bus id (initialised to the MP Bus ID)
;      0xc4/0xc8     eintenable / eintpending
;      0xcc/0xd0     fintenable / fintpending
;      0xd4/0xd8     idintenable / idintpending      bit id: 16 stored bits, E and F among them,
;                                    set by the IO board's interrupts (sbcc_io_irq) and cleared
;                                    by reading elevel / flevel (once derived from e/fintpending
;                                    non-zero, which failed a write and read-back: .id_pend)
;      0xfc          intxmit         logical bit 15 busy/enable, bit 12 destination type
;                                    (0 SINGLE, 1 GROUP), 11:8 destination id, 7:0 status
;
;  Level bits: bit k of a level register drives SBCC output level k (k = 0..4); the IRIX names
;  SBCC_LEVELBIT3/4/5/7/8 are the Cause bits those levels reach on the R3000 boards.
;  out = OR over ids of (pending & enabled) ? level[id] : 0, plus E/F's VME pending & enable.
;
;  Sending: a write to intxmit with bit 15 set sends the status byte at once; the busy bit reads
;  back 0.  SINGLE to a CPU id delivers it; SINGLE to a non-CPU id is logged only.
;  GROUP: destid is a mask of groups (clover2.h GROUP0 = 0x4, GROUP1 = 0x8), and the message goes
;  to every CPU in a named group, the sender included.  ide's group interrupt test (mp 19,
;  0xb007cfc0) sends 0x9c55 (GROUP, destid 0xc) from the master and from each slave, and expects
;  every other CPU to see it in idintpending / status[sender].  GUESS - membership isn't
;  documented: CPU ids 0-3 are GROUP0 and 4-7 GROUP1, and the sender hears its own message.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%define ARRAYS mpbus                              ; (its arrays': mem.inc)

default rel
bits 64

global sbcc_init, sbcc_read, sbcc_write, sbcc_io_irq, sbcc_send, sbcc_take, sbcc_free

VIEW_OTHERS     equ 0x0202020202020202            ; every SBCC's copy: held by another
%if PS_CPUS > 8
  %error "sbcc.asm: sync_locks has a byte for each of 8 SBCCs"
%endif

section .bss
alignb 64
sync_locks_ptr: array 65536 * 8, 4096             ; by lock number: byte n is CPU n's SBCC's copy
alignb 64

section .text

; The lanes: the IP7 class splits the 16 bits as d[23:16] and d[7:0], the IP17 has them on d[15:0]
; (board_t.sbcc_split, the board files' BOARD_SBCC_SPLIT)

; TO_LOGICAL reg: bus value → 16-bit logical value (in place)
%macro TO_LOGICAL 1      ; (clobbers r10d)
  cmp dword [g_board + board_t.sbcc_split], 0
  je %%plain
  mov r10d, %1
  shr r10d, 8
  and r10d, 0xff00
  and %1, 0xff
  or %1, r10d
  jmp %%done
%%plain:
  and %1, 0xffff
%%done:
%endmacro

; TO_BUS reg: logical value → bus value (in place; clobbers edx)
%macro TO_BUS 1
  cmp dword [g_board + board_t.sbcc_split], 0
  je %%plain
  mov edx, %1
  shl edx, 8
  and edx, 0xff0000
  and %1, 0xff
  or %1, edx
  jmp %%done
%%plain:
  and %1, 0xffff
%%done:
%endmacro

; void sbcc_init(node_t *rcx)
sbcc_init:
  mov eax, [rcx + node_t.id]
  mov [rcx + node_t.sbcc + sbcc_t.id], eax
  ret

; sbcc_recompute(rcx = node): the level outputs → isrc, pins.  Preserves rbx, rsi, rdi, r12+.
sbcc_recompute:
  lea r8, [rcx + node_t.sbcc]
  mov r9d, [r8 + sbcc_t.id_pend]
  and r9d, [r8 + sbcc_t.id_en]
  xor eax, eax
  xor edx, edx
.id:
  bt r9d, edx
  jnc .next
  or eax, [r8 + sbcc_t.level + rdx*4]
.next:
  inc edx
  cmp edx, 16
  jb .id
  mov r9d, [r8 + sbcc_t.eint_pend]
  test r9d, [r8 + sbcc_t.eint_en]
  jz .nof
  or eax, [r8 + sbcc_t.level + 14*4]
.nof:
  mov r9d, [r8 + sbcc_t.fint_pend]
  test r9d, [r8 + sbcc_t.fint_en]
  jz .done
  or eax, [r8 + sbcc_t.level + 15*4]
.done:
  and eax, ISRC_SBCC_MASK
  mov [r8 + sbcc_t.out], eax
  mov edx, [rcx + node_t.isrc]
  and edx, ~ISRC_SBCC_MASK
  or edx, eax
  mov [rcx + node_t.isrc], edx
  jmp node_update_pins                            ; (tail call)

; sbcc_deliver(rcx = target node, edx = source id, r8d = status byte)
sbcc_deliver:
  lea r9, [rcx + node_t.sbcc]
  cmp edx, 14
  jae .nostatus
  mov [r9 + sbcc_t.status + rdx*4], r8d
.nostatus:
  bt dword [r9 + sbcc_t.id_pend], edx
  jnc .fresh
  bts dword [r9 + sbcc_t.overrun], edx
.fresh:
  bts dword [r9 + sbcc_t.id_pend], edx
  jmp sbcc_recompute

; void sbcc_send(u32 source id ecx, u32 cpu edx, u32 status r8d): a Sync Bus interrupt message
; from a device that isn't a CPU (the RealityEngine MPG), SINGLE to one CPU, as intxmit sends
; one.  A CPU number that doesn't exist is dropped.
sbcc_send:
  cmp edx, [g_ncpus]
  jae .out
  lea rax, [g_node]
  mov rax, [rax + rdx*8]
  mov edx, ecx
  mov rcx, rax
  jmp sbcc_deliver                                ; (tail call)
.out:
  ret

; void sbcc_io_irq(node_t *rcx, u32 level edx): an IO board in slot F interrupts this CPU on
; one of its levels; a bit latches in fintpending, and idintpending's bit F (15) is set (the PROM
; tests that bit, then reads fintpending and flevel, 0xbfc067a4; IRIX 5.3's IO interrupt routine
; reads fintpending and then flevel, unix.IP15 0x8000538c).  Reading flevel clears both.  Levels
; 1-7 (VME IRQ 1-7) set bit L;
; the board's own interrupts - level 0 and IO3's levels 8-10 (SCSI0, SCSI1, ENET) - all set
; bit 0.  ide's SCSI interrupt test (io 10) waits for bit 0 both through vector 0 and through
; vector 8 (0xb008285c: SETMASK 0x100, then fintpending & 1).  GUESS beyond that: clover2.h
; only calls fintpending "VME interrupt pending for id F".
sbcc_io_irq:
  xor eax, eax
  cmp edx, 8
  cmovb eax, edx
  bts dword [rcx + node_t.sbcc + sbcc_t.fint_pend], eax
  bts dword [rcx + node_t.sbcc + sbcc_t.id_pend], 15
  jmp sbcc_recompute

; LOCK_WORD: r9 = the address of the lock's copies (pa in edx: its number is pa[21:12] : pa[7:2]).
; Clobbers rax, r8.
%macro LOCK_WORD 0
  mov eax, edx
  shr eax, 12
  and eax, 0x3ff
  shl eax, 6
  mov r8d, edx
  shr r8d, 2
  and r8d, 0x3f
  or eax, r8d
  mov r9, [sync_locks_ptr]
  lea r9, [r9 + rax*8]
%endmacro

; u32 sbcc_take(node_t *rcx, u32 pa edx): a lock read in the normal window: 0: this SBCC has it now,
; 1: it was held, by this one or another.  Any thread, no lock held.  Clobbers rax, rcx, rdx, r8-r11.
sbcc_take:
  LOCK_WORD
  mov ecx, [rcx + node_t.id]
  shl ecx, 3                                      ; its copy: bits cl + 7 to cl
  mov edx, 1 ^ 2
  shl rdx, cl
  mov r8, VIEW_OTHERS
  xor r8, rdx                                     ; its own: 1
  mov rax, [r9]
.try:
  mov rdx, rax
  shr rdx, cl
  test dl, dl
  jnz .held
  lock cmpxchg [r9], r8
  jne .try
  xor eax, eax
  ret
.held:
  mov eax, 1
  ret

; void sbcc_free(node_t *rcx, u32 pa edx): 0 written to a lock in the normal window: it is free,
; whoever had it.  Any thread, no lock held.  Clobbers rax, r8, r9.
sbcc_free:
  LOCK_WORD
  mov qword [r9], 0
  ret

; u32 sbcc_read(node_t *rcx, u32 pa edx)
sbcc_read:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  mov eax, edx
  sub eax, PA_SBCC_LOCKS
  cmp eax, SBCC_LOCKS_SIZE
  jb .lock
  cmp eax, 0x400100
  jb .reg
  cmp eax, 0xc00000
  jae .diag
  jmp .unknown

.lock:                                            ; normal take: through the Sync Bus
  call sbcc_take
  jmp .out
.diag:                                            ; diagnostic take: this SBCC's copy only
  LOCK_WORD
  mov ecx, [rbx + node_t.id]
  mov dl, 1
  xor eax, eax
  lock cmpxchg [r9 + rcx], dl
  setne al                                        ; (held: 1)
  movzx eax, al
  jmp .out

.reg:
  movzx eax, al
  lea r8, [rbx + node_t.sbcc]
  cmp eax, 0x38
  jb .level
  cmp eax, 0x40
  jb .unknown
  cmp eax, 0x78
  jb .status
  cmp eax, 0x80
  je .elevel
  cmp eax, 0xa0
  je .flevel
  cmp eax, 0xb0
  je .overrun
  cmp eax, 0xc0
  je .id
  cmp eax, 0xc4
  je .eint_en
  cmp eax, 0xc8
  je .eint_pend
  cmp eax, 0xcc
  je .fint_en
  cmp eax, 0xd0
  je .fint_pend
  cmp eax, 0xd4
  je .id_en
  cmp eax, 0xd8
  je .id_pend
  cmp eax, 0xfc
  je .intxmit
  jmp .unknown
.level:
  mov eax, [r8 + sbcc_t.level + rax]
  jmp .bus
.status:                                          ; reading status[id] clears id's pending bit
  sub eax, 0x40
  shr eax, 2
  btr dword [r8 + sbcc_t.id_pend], eax
  mov eax, [r8 + sbcc_t.status + rax*4]
  push rax
  push rax
  mov rcx, rbx
  call sbcc_recompute
  pop rax
  pop rax
  jmp .bus
.elevel:                                          ; reading elevel clears eintpending and
  and dword [r8 + sbcc_t.eint_pend], 0            ; idintpending's bit E (14)
  btr dword [r8 + sbcc_t.id_pend], 14
  mov eax, [r8 + sbcc_t.level + 14*4]
  jmp .bus_recompute
.flevel:                                          ; reading flevel clears fintpending and
  and dword [r8 + sbcc_t.fint_pend], 0            ; idintpending's bit F (15)
  btr dword [r8 + sbcc_t.id_pend], 15
  mov eax, [r8 + sbcc_t.level + 15*4]
.bus_recompute:
  push rax
  push rax
  mov rcx, rbx
  call sbcc_recompute
  pop rax
  pop rax
  jmp .bus
.overrun:
  mov eax, [r8 + sbcc_t.overrun]
  jmp .bus
.id:
  mov eax, [r8 + sbcc_t.id]
  jmp .bus
.eint_en:
  mov eax, [r8 + sbcc_t.eint_en]
  jmp .bus
.eint_pend:
  mov eax, [r8 + sbcc_t.eint_pend]
  jmp .bus
.fint_en:
  mov eax, [r8 + sbcc_t.fint_en]
  jmp .bus
.fint_pend:
  mov eax, [r8 + sbcc_t.fint_pend]
  jmp .bus
.id_en:
  mov eax, [r8 + sbcc_t.id_en]
  jmp .bus
.id_pend:                                         ; 16 stored bits: E and F as well, set by the
  mov eax, [r8 + sbcc_t.id_pend]                  ; IO board's interrupts (sbcc_io_irq) and
  movzx eax, ax                                   ; cleared by reading elevel / flevel.  (They
  jmp .bus                                        ; were derived from e/fintpending != 0, so a
                                                  ; write and read-back of idintpending failed:
                                                  ; the IP17 ide's bus 2 SBC_REGS, 0xa0115f70)
.intxmit:
  mov eax, [r8 + sbcc_t.intxmit]
.bus:
  TO_BUS eax
  jmp .out
.unknown:
  mov rcx, rbx
  mov edx, LOGK_READ
  mov r8d, esi
  xor r9d, r9d
  test dword [g_trace], TRACE_UNKNOWN
  jz .zero
  call node_log_access
.zero:
  xor eax, eax
.out:
  BACK 40, rbx, rsi

; void sbcc_write(node_t *rcx, u32 pa edx, u32 data r8d, u32 be r9d)
sbcc_write:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  mov eax, edx
  sub eax, PA_SBCC_LOCKS
  cmp eax, SBCC_LOCKS_SIZE
  jb .lock
  cmp eax, 0x400100
  jb .reg
  cmp eax, 0xc00000
  jae .diag
  jmp .unknown

.lock:                                            ; write 0 = release, through the Sync Bus,
  test edi, edi                                   ; whoever holds it
  jnz .lock_set
  call sbcc_free
  jmp .out

.diag:                                            ; this SBCC's copy only: write 0 frees,
  LOCK_WORD                                       ; non-zero sets (ide's "semaphore ram as a
  mov ecx, [rbx + node_t.id]                      ; small memory" test, 0xb005e300, writes 1s
  test edi, edi                                   ; and 0s and reads them back)
  setnz al
  mov [r9 + rcx], al
  jmp .out
.lock_set:                                        ; non-zero write, normal window: GUESS - the
  call sbcc_take                                  ; same as the diagnostic window's "set", made
  jmp .out                                        ; through the Sync Bus: a take that succeeds
                                                  ; if the lock is free

.reg:
  movzx eax, al
  lea r8, [rbx + node_t.sbcc]
  mov r9d, edi
  TO_LOGICAL r9d
  cmp eax, 0x38
  jb .level
  cmp eax, 0x40
  jb .unknown
  cmp eax, 0x78
  jb .status
  cmp eax, 0x80
  je .elevel
  cmp eax, 0xa0
  je .flevel
  cmp eax, 0xb0
  je .overrun
  cmp eax, 0xc0
  je .id
  cmp eax, 0xc4
  je .eint_en
  cmp eax, 0xc8
  je .eint_pend
  cmp eax, 0xcc
  je .fint_en
  cmp eax, 0xd0
  je .fint_pend
  cmp eax, 0xd4
  je .id_en
  cmp eax, 0xd8
  je .id_pend
  cmp eax, 0xfc
  je .intxmit
  jmp .unknown
.level:
  mov [r8 + sbcc_t.level + rax], r9d
  jmp .recompute
.status:
  sub eax, 0x40
  shr eax, 2
  mov [r8 + sbcc_t.status + rax*4], r9d
  jmp .out
.elevel:
  mov [r8 + sbcc_t.level + 14*4], r9d
  jmp .recompute
.flevel:
  mov [r8 + sbcc_t.level + 15*4], r9d
  jmp .recompute
.overrun:
  mov [r8 + sbcc_t.overrun], r9d
  jmp .out
.id:
  mov [r8 + sbcc_t.id], r9d
  jmp .out
.eint_en:
  mov [r8 + sbcc_t.eint_en], r9d
  jmp .recompute
.eint_pend:
  mov [r8 + sbcc_t.eint_pend], r9d
  jmp .recompute
.fint_en:
  mov [r8 + sbcc_t.fint_en], r9d
  jmp .recompute
.fint_pend:
  mov [r8 + sbcc_t.fint_pend], r9d
  jmp .recompute
.id_en:
  mov [r8 + sbcc_t.id_en], r9d
  jmp .recompute
.id_pend:
  mov [r8 + sbcc_t.id_pend], r9d
  jmp .recompute
.intxmit:
  mov eax, r9d
  and eax, ~0x8000                                ; sent at once: busy reads back 0
  mov [r8 + sbcc_t.intxmit], eax
  test r9d, 0x8000
  jz .out
  test dword [g_trace], TRACE_SBCC | TRACE_UNKNOWN
  jz .send
  mov rcx, rbx
  mov edx, LOGK_WRITE | LOGK_DEV | 0xf00
  mov r8d, esi
  mov r9d, edi
  call node_log_access
  lea r8, [rbx + node_t.sbcc]
  mov r9d, edi
  TO_LOGICAL r9d
.send:
  test r9d, 0x1000
  jnz .group
  mov edx, r9d
  shr edx, 8
  and edx, 15
  cmp edx, [g_ncpus]
  jae .out                                        ; not a CPU (logged above)
  lea rcx, [g_node]
  mov rcx, [rcx + rdx*8]
  mov edx, [rbx + node_t.id]
  mov r8d, r9d
  movzx r8d, r8b
  call sbcc_deliver
  jmp .out
.group:                                           ; destid = a mask of groups (GROUP0 0x4, GROUP1 0x8)
  mov esi, r9d
  xor edi, edi
.group_next:
  cmp edi, [g_ncpus]
  jae .out
  mov eax, edi
  shr eax, 2
  add eax, 10                                     ; CPU id's group bit: 0x4 << (id >> 2), in 11:8
  bt esi, eax
  jnc .group_skip
  lea rcx, [g_node]
  mov rcx, [rcx + rdi*8]
  mov edx, [rbx + node_t.id]
  movzx r8d, sil
  call sbcc_deliver
.group_skip:
  inc edi
  jmp .group_next
.recompute:
  mov rcx, rbx
  call sbcc_recompute
  jmp .out
.unknown:
  test dword [g_trace], TRACE_UNKNOWN
  jz .out
  mov rcx, rbx
  mov edx, r12d
  shl edx, 8
  or edx, LOGK_WRITE
  mov r8d, esi
  mov r9d, edi
  call node_log_access
.out:
  BACK 40, rbx, rsi, rdi, r12
