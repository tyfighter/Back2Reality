;
; l2.asm - the second-level cache of the IP7-class boards, one per CPU
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Nothing here comes from documentation.  Every rule below is inferred from what the IRIX 5.3
;  ide diagnostics (812-0121-007, ide.IP5) expect, and the addresses name the ide code that shows
;  it.  Ty has not confirmed any of it yet.
;
;  Shape.  Direct mapped, 16-byte lines (one tag word per 16 bytes of the tag window,
;  IP7STAG_BASE_ADDR 0xbc800004), 256 KiB or 1 MiB of data by the board (board_t.l2_last: that
;  less 1).  Line n holds the pa whose bits [log2(size) - 1 : 4] are n.  The data window (pa
;  0x1c000000 + off) is the data RAM byte for byte, so line n is at offset 16 n.
;
;  Tag word.  Bits 13:12 the state, M = 0, S = 1, E = 2 ("VAL"), I = 3 (project memory
;  "L2 / read-buffer diag windows").  Then a tag field, pa[27:18] or pa[27:20] (the bits that a
;  line's number leaves), at a board-specific place (boards/ip*.inc).  The tag RAM has no other
;  bits: they read 0 (ide's L2 sizing, 0xb001c6b8, tells the two 256 KiB variants apart by
;  writing -1 and reading bits 1:0).  256 MiB of memory at most, then.
;  Here a tag is that pa, the bits of the line's number 0, with the state in bits 1:0, on every
;  board; only the tag window (node.asm lr_l2tag, lw_l2tag) puts it in the board's form.  So a
;  line is there if tag ^ pa's is below 3, and that is its state.
;
;  Who goes through it.  Every CPU data access to RAM, cached or uncached (kseg0, kseg1, mapped);
;  instruction fetches only read it (l2_fetch: the L2 is data only; the core's bus_ifetch says
;  which reads are fetches).
;    - ide's "state changes from invalid to valid" (path 5, 0xb005fdf0) invalidates every line,
;      reads an L2's worth of memory *uncached* and expects every line E afterwards;
;    - its SDENDIAN test (cpu 4, 0xb00527b0) marks lines E, byte-stores through kseg1 and expects
;      them M;
;    - its block fill tests (path 1, 0xb0088098) write lines through the data and tag windows
;      and expect cached loads to return the L2's data, not memory's.
;  DIRECT_MEM (0x10000000) and TOPMEM (0xf0000000, IRIX's "back door") go straight to memory and
;  are not snooped.  ide runs uncached from DIRECT_MEM while its cpu 5 test (0xb0052b50) stores
;  over its own code at pa 0x40000 through kseg1: those stores have to stay in the L2.  The PROM
;  keeping its early stack in DIRECT_MEM, before anything initialises the L2, fits too.
;
;  Policy.  Write-back with write allocate; on a miss, an M victim is written back first.
;  Coherence between the CPUs' L2s is Illinois (MESI) over the MP Bus:
;    read miss           the other L2s holding the line drop to S (an M one writes it back
;                        first, "EXMOD"); this L2 takes it E if nobody had it, else S
;    write miss          the other L2s write back if M and invalidate; this L2 takes it M
;    write hit           E -> M silently; S -> M after invalidating the other copies
;  IO boards (SCSI DMA, the VME loopback) snoop too, through l2_dma: an M line is written back
;  first, then the line goes I if the IO writes memory, S if it only reads.
;
;  Inclusion: when a line leaves an L2 (replaced, or invalidated by another CPU or an IO write),
;  that CPU's R3000 D-cache loses it too (l1_inval).  NOT modelled: an L2 miss costs no more time
;  than a hit.  The tags start out invalid (on the hardware they would be random until the PROM
;  clears them).
;
;  Write grants.  A line this L2 holds in M can take the CPU's stores without a bus cycle, so
;  node.asm (wg_offer) lets the core merge them into the line's host memory itself (r3k.inc
;  section 12).  Everything here that takes a line out of M - replacement, a snoop, an IO access,
;  a tag-window write - revokes the grant first (wg_drop).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "boards/ip7family.inc"                   ; (its BOARD_PFX: these are ps_l2_read ...)
%include "sys.inc"
%include "short.inc"                              ; (sys/: shorter instructions)

default rel
bits 64

global l2_init, l2_read, l2_write, l2_fetch, l2_data, l2_dma, l2_written, l2_peek, l2_holds, l2_flush
extern r3k_wrevoke, r3k_wrevoke_all, g_fx_ctx, g_board

L2_M       equ 0
L2_S       equ 1
L2_E       equ 2
L2_I       equ 3

section .text

; void l2_flush(node_t *rcx): every M line written back to memory, then every line invalid and
; no write grants.  For the switch to the fast core (host/b2r.asm -O), which reads and writes
; RAM itself: the L2 is empty from then on and nothing fills it again (the fast core never asks
; node.asm for RAM; l2_dma finds nothing to snoop).  The R3000's own D-cache is write-through, so
; it holds nothing memory doesn't.  Clobbers rax, rcx, rdx, r10, r11, xmm0.
l2_flush:
  mov r11d, [g_board + board_t.l2_last]
  sub r11d, 15                                    ; the last line's place, and down
.line:
  mov r10d, r11d
  shr r10d, 2
  add r10, [rcx + node_t.l2tag]
  mov eax, [r10]
  mov edx, eax
  and eax, 3                                      ; its state
  and edx, ~3
  or edx, r11d                                    ; ... and its pa
  call line_out
  sub r11d, 16
  jns .line                                       ; (and on into l2_init)

; void l2_init(node_t *rcx): every line invalid, and no write grants.  Clobbers rax, rcx, rdx.
l2_init:
  push rdi
  mov rdi, [rcx + node_t.l2tag]
  mov rcx, [rcx + node_t.cpu]
  call r3k_wrevoke_all
  mov ecx, [g_board + board_t.l2_last]
  shr ecx, 4
  inc ecx
  mov eax, L2_I
  rep stosd
  pop rdi
  ret

; l2_find(rcx = node, edx = pa, below 0x10000000): the line for pa.  Below: it is in that node's L2
; and eax is its state; else it isn't.  r10 = its tag word, r11d = the tag pa has in it in M.
; Changes only these.
l2_find:
  mov r11d, [g_board + board_t.l2_last]
  and r11d, edx                                   ; pa's place in the L2
  mov r10d, r11d
  shr r10d, 4
  xor r11d, edx                                   ; pa without it
  mov rax, [rcx + node_t.l2tag]
  lea r10, [rax + r10*4]
  mov eax, [r10]
  xor eax, r11d
  cmp eax, L2_I
  ret

; u32 *l2_write(node_t *rcx, u32 pa edx): the host address of the 16-byte line that holds pa
; (memory space, < 0x10000000) in this CPU's L2, after making it present and M, for a write; u32
; *l2_read(...): after making it present.  0 if it misses and there is no RAM at pa to fill it
; from: the line is left alone and the caller reports the bus error.  A hit needs no RAM - ide's
; "quick walk through 256M memory" (cpu 8) runs on tags it wrote itself.  Change only rax, r10,
; r11 and xmm0.
l2_write:
  call l2_find
  push r8
  mov r8d, 1
  jae l2_get
  cmp eax, L2_S
  je l2_get                                       ; S: the other copies go first
  mov [r10], r11d                                 ; E, M -> M
  pop r8
  jmp l2_data
l2_read:
  call l2_find
  jae l2_miss
; u32 *l2_data(node_t *rcx, u32 pa edx): where the 16 bytes for pa are in this CPU's L2's data RAM.
; Changes only rax.
l2_data:
  mov eax, [g_board + board_t.l2_last]
  and eax, edx
  and eax, ~15
  add rax, [rcx + node_t.l2data]
  ret
l2_miss:
  push r8
  xor r8d, r8d

; the rest of l2_write (r8d 1) and l2_read (0), their r8 pushed: the line isn't there, or (eax =
; L2_S) it is, shared, and is to be written.  r10, r11 as l2_find gave them.
l2_get:
  push rbx
  push rsi
  push rdi
  push rdx
  mov rbx, rcx                                    ; (snoop: all but this one)
  mov rsi, r10
  mov edi, r11d
  cmp eax, L2_S
  je .snoop
  cmp edx, [g_ram_size]
  jae .none
  mov eax, [rsi]                                  ; what is in the line goes: its state and pa
  xor edx, edi                                    ; (the low 4 bits don't matter below)
  or edx, eax
  and eax, 3
  cmp eax, L2_I
  je .snoop                                       ; an empty line: nothing leaves
  call line_out
  call l1_inval                                   ; inclusion: the R3000 loses it too
.snoop:
  mov edx, [rsp]
  call snoop
  mov r10d, [rsi]
  xor r10d, edi
  dec r10d
  jz .there                                       ; (it is there, in S)
  and edx, ~15
  mov r10, [g_ram]
  movups xmm0, [r10 + rdx]
  test r8d, r8d
  jnz .fill
  sub edi, eax                                    ; a read: E, or S if another L2 has it too
  add edi, L2_E
.fill:
  call l2_data
  movups [rax], xmm0
.there:
  mov [rsi], edi
  call l2_data
  jmp .out
.none:
  xor eax, eax
.out:
  pop rdx
  pop rdi
  pop rsi
  pop rbx
  pop r8
  ret

; u32 l2_peek(node_t *rcx, u32 pa edx): the RAM word at pa (< g_ram_size) as this CPU would read
; it - from its L2 if the line is there, else memory - without changing any state.  For
; idle.asm's "does this store change anything" (node_bus_write).  Clobbers rax, r10, r11.
l2_peek:
  call l2_find
  jae .mem
  call l2_data
  mov r10d, edx
  and r10d, 12
  mov eax, [rax + r10]
  ret
.mem:
  mov eax, edx
  and eax, ~3
  add rax, [g_ram]
  mov eax, [rax]
  ret

; u32 *l2_fetch(node_t *rcx, u32 pa edx): the 16 bytes holding instruction word pa.  The L2 is
; data only (Ty, 2026-10-23): a fetch that hits is served from it - ide's "instructions get
; executed from 2nd cache" (path 3) - but a miss reads memory, after the L2s give up an M copy,
; and allocates nothing.  ide's block fill tests (path 1) leave dirty lines all over the L2 while
; their code is fetched through kseg0, and expect those lines intact.  GUESS: the other L2s drop
; to S, as for any MP Bus read.  0 if it misses and there is no RAM.  Changes only rax, r10, r11
; and xmm0.
l2_fetch:
  call l2_find
  jb l2_data
  cmp edx, [g_ram_size]
  jae .none
  push rbx
  push r8
  xor ebx, ebx                                    ; (this L2 missed, so only the others act)
  xor r8d, r8d
  call snoop
  pop r8
  pop rbx
  mov eax, edx
  and eax, ~15
  add rax, [g_ram]
  ret
.none:
  xor eax, eax
  ret

; void l2_dma(u32 pa ecx, u32 into_memory edx): an IO board reads (0) or writes (1) memory in the
; line holding pa.  Every L2 holding it writes it back if M, then drops to S (read) or I (write).
; Call it before the IO touches memory.  On the fast core the L2s are empty (l2_flush): nothing to do.
; Clobbers rax, rdx, r8, r10, r11, xmm0.
l2_dma:
  cmp ecx, [g_ram_size]
  jae .done
  cmp qword [g_fx_ctx], 0
  jne .done
  push rbx
  xor ebx, ebx
  mov r8d, edx
  mov edx, ecx
  call snoop
  pop rbx
.done:
  ret

; snoop(rbx = node, edx = pa, r8d): the other CPUs' L2s see this one's bus cycle for the line that
; holds pa, r8d = 1 for a write (read for ownership / invalidate), 0 for a read; rbx = 0: an IO
; board's, all of them do.  eax = 1 if one of them had the line.  Changes only rax, r10, r11 and
; xmm0.
snoop:
  push rcx
  push rsi
  push rdi
  xor esi, esi                                    ; the CPU
  xor edi, edi
.cpu:
  lea rax, [g_node]
  mov rcx, [rax + rsi*8]
  cmp rcx, rbx
  je .next
  test rcx, rcx
  jz .next
  call l2_find
  jae .next
  mov edi, 1
  call line_out
  inc r11d                                        ; S
  test r8d, r8d
  jz .put
  or r11d, L2_I
  call l1_inval                                   ; that CPU's R3000 loses it too
.put:
  mov [r10], r11d
.next:
  inc esi
  cmp esi, [g_ncpus]
  jb .cpu
  mov eax, edi
  pop rdi
  pop rsi
  pop rcx
  ret

; line_out(rcx = node, edx = pa, eax = its state): the line of pa in that node's L2 stops being M
; (it is replaced, invalidated, or shared): what memory lacks, an M line's data, goes there (a tag
; naming no memory: dropped), and its CPU may no longer store into it without a bus cycle: the write
; grant that node_bus_write gave it (node.asm wg_offer, r3k.inc section 12) is revoked.  Changes
; only rax and xmm0.
line_out:
  push rcx
  test eax, eax
  jnz .clean
  cmp edx, [g_ram_size]
  jae .clean
  call l2_data
  movups xmm0, [rax]
  mov eax, edx
  and eax, ~15
  add rax, [g_ram]
  movups [rax], xmm0
.clean:
  mov rcx, [rcx + node_t.cpu]
  call r3k_wrevoke                                ; (changes only rax)
  pop rcx
  ret

; u32 l2_holds(node_t *rcx, u32 pa edx): 1 if that node's L2 has the line holding pa valid (any
; state), else 0 (idle.asm: a line it watches must be one the other CPUs' writes snoop away).
; Clobbers rax, r10, r11.
l2_holds:
  call l2_find
  setb al
  movzx eax, al
  ret

; l1_inval(rcx = node, edx = pa): the board takes the 16 bytes at pa away from that CPU's R3000
; D-cache - the L2 keeps it a subset of itself.  ide's "cached data references" (path 6,
; 0xb0060a3c) reads a line into the D-cache, makes the L2 replace it with an uncached read of
; an address L2-size away, and expects an isolated load of the first line to miss (CM).
; The R3000's caches are SRAMs on the board, so this is the board writing a tag RAM, not the
; CPU knowing about the bus: a tag (r3k.inc section 7: (pa & 0xFFFFF000) | 1) that names pa is
; cleared.  NOT done for the I-cache (the L2 is data only).  GUESS: with Status.SwC = 1 it is
; still the D-cache RAM that is cleared.  Changes only rax.
l1_inval:
  push rdx
  push r10
  push r11
  and edx, ~15
  mov r10, [rcx + node_t.cpu]
  mov eax, [r10 + r3k_t.dcache_mask]
  and eax, edx
  mov r10, [r10 + r3k_t.dcache]
  lea r10, [r10 + rax*2]                          ; the line's four entries, 8 bytes a word
  mov eax, edx
  and eax, 0xFFFFF000
  inc eax                                         ; the tag of a valid entry for pa
  mov r11d, 3
.word:
  cmp [r10 + r11*8], eax
  je .drop
  cmp edx, [rcx + node_t.iw + r11*4]              ; a line an idle CPU's loop refills every pass
  je .seen                                        ; (idle.asm): wake it as for a D-cache word
  jmp .next
.drop:
  mov dword [r10 + r11*8], 0
.seen:
  mov dword [rcx + node_t.snooped], 1             ; (idle.asm: a polling CPU may have read it)
  mov [rcx + node_t.snoop_pa], edx
.next:
  dec r11d
  jns .word
  pop r11
  pop r10
  pop rdx
  ret

; void l2_written(u32 pa ecx, u32 bytes edx): an IO board has written these bytes: the data is there.
; The fast core's decoded words of them go stale, and the CPUs that watch one of their lines wake
; (r3k.inc section 14; what lies beyond the RAM it leaves out).  The accurate core's L2s have seen them
; before (l2_dma).  Clobbers the volatile registers
l2_written:
  mov rax, [g_fx_ctx]
  test rax, rax
  jz .ret
  mov r8d, edx
  mov edx, ecx
  mov rcx, rax
  jmp r3k_fx_written
.ret:
  ret
