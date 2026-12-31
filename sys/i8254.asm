;
; i8254.asm - the per-CPU Intel 8254 programmable interval timer
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Wiring (Ty): CLK2 = the board's crystal, 3.6864 MHz on IP5-IP15 and 10 MHz on the IP17
;  (BOARD_PIT_HZ, sys/sys.inc); CLK0 = CLK1 = NOT OUT2, so counters 0 and 1 count once per period
;  of counter 2.  CS = pa 0x1f600000-0x1f60000f, A1:A0 = pa[3:2]; the 8254's D7:D0 are
;  CPU data bits 31:24 (big-endian: the byte at offset 0 of each word).
;      0x1f600000 counter 0     0x1f600004 counter 1     0x1f600008 counter 2     0x1f60000c control
;
;  Interrupts: timer 0 ("scheduling clock") and timer 1 ("fast clock") are latched pending bits
;  in the MPSR, cleared by reading pa 0x1f100000 / 0x1f180000, ORed onto Int2 / Int4.  The latch
;  is set on a rising edge of OUT0 / OUT1 (GUESS: edge-triggered latch).  GATE inputs are assumed
;  tied high (GUESS), so modes 1 and 5 (gate triggered) never start.
;
;  The model is lazy.  Counter 2's input clocks are CLK2 ticks derived from the node's clock (below);
;  on every access, every acknowledge (pit_ack0/1) and every round's node_tick the counters are
;  advanced by the clocks elapsed since the last time, arithmetically (no per-clock stepping).
;  pit_due says, by the same arithmetic, when the next timer edge comes: dev_wait's naps end there.  Counter 2's OUT rising edges are the input
;  clocks of counters 0 and 1 (an 8254 counts on the falling edge of CLK, = the rising edge of
;  OUT2 here; either way one count per OUT2 period in modes 2 and 3).
;
;  Simplifications (deliberate):
;    - mode 2 (rate generator): OUT's one-clock low pulse at count 1 is not visible to reads;
;      the rising edge is counted at the reload.
;    - mode 3 (square wave): the count read back is reconstructed from the position in the
;      period (N, N-2, ..., for each half), which is how the chip counts for even N.
;    - a new count written in mode 2/3 while counting takes effect at once instead of at the end
;      of the current period.
;    - BCD counting is not modelled (counts are binary); mode 4's strobe is just an edge.
;
;  The two times (sys.inc, the device clock).  The guest uses this chip for two things that want
;  different clocks when the devices are on host time:
;    - As a stopwatch for its own instructions.  IRIX's _ticksper1024inst (read from the 5.3 /unix) loads
;      counter 2 with 10000, runs a 1024-instruction loop and latches the count, on each CPU as it starts
;      (cboot, initmasterpda): delay_calibrate, cache_preempt_limit, findcpufreq (hinv's MHz, nearest of a
;      table), all before it starts the clock.  It wants CPU cycles: in host time the loop fits between two
;      movements of the host's clock, or lands on one, and the answer is noise (hinv said 25 MHz and 8 MHz,
;      and the delay loops are set from it).
;    - As the clock.  startrtclock_8254 sets counter 2 to 1024, CLK0 = 3600 Hz, and counter 0 to 36: timer
;      0 at 100 Hz, and each interrupt acknowledged.  That wants host time.
;  So, per chip, with no knowledge of IRIX beyond the wiring: programming counter 2 (the control word; a
;  latch command isn't programming) puts this chip on cycles, and acknowledging timer 0 puts it on host
;  time - unless the CPU is in the boot PROM (Status.BEV set: sys/node.asm lr_tack, sys/ip17.asm t0_ack),
;  whose own timer tests acknowledge it before any clock runs.  Calibration programs counter 2 on every
;  pass, so it reads cycles even after a reboot from a running kernel; startrtclock's counter 2 is on
;  cycles only until its first tick is acknowledged, at most one period (10 ms of cycles: 400,000 at
;  40 MHz).  Without g_dev_host, always cycles.  At each change pit_t.t is rebased to the new clock so
;  that nothing jumps.  IRIX therefore rates the CPUs by their cycles (40 MHz on the R3000 boards),
;  whatever the host makes of them; its delay loops are that many cycles.
;
;  So CPU 0's chip on host time also says that an operating system is up (host/b2r.asm os_up), and it
;  must not say so any longer than that: when CPU 0 is back in the boot PROM, its chip goes back on cycles
;  (pit_prom).  The IP17's PROM does that by itself, programming counter 2 at once.  The Power Series' leaves
;  it to the monitor that it loads: the chip stayed on host time for 1 to 11 s more after a shutdown
;  (measured 2026-12-27).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global pit_init, pit_read, pit_write, pit_tick, pit_t0_ack, pit_prom, pit_ack0, pit_ack1, pit_due

section .text

; void pit_init(node_t *rcx): power-up: counters unprogrammed (not armed), OUT high
pit_init:
  lea rdx, [rcx + node_t.pit]
  mov eax, 3
.c:
  mov byte [rdx + pitc_t.out], 1
  mov byte [rdx + pitc_t.rw], 3
  mov dword [rdx + pitc_t.reload], 0x10000
  mov dword [rdx + pitc_t.count], 0x10000
  add rdx, pitc_t_size
  dec eax
  jnz .c
  mov rax, [rcx + node_t.cpu]
  mov rax, [rax + r3k_t.now]
  mov rdx, [g_pit_tick_mul]
  mul rdx
  shrd rax, rdx, 32
  mov [rcx + node_t.pit + pit_t.t], rax
  ret

; rax = ctr_advance(r8 = pitc_t *, rdx = input clocks): advance one counter, return the number of
; OUT rising edges.  Clobbers rax, rcx, rdx, r9, r10, r11.
ctr_advance:
  xor eax, eax
  test rdx, rdx
  jz .ret
  cmp byte [r8 + pitc_t.armed], 0
  je .ret
  cmp byte [r8 + pitc_t.null], 0
  je .loaded
  ; the first input clock after the write loads the count register into the counting element
  mov byte [r8 + pitc_t.null], 0
  mov ecx, [r8 + pitc_t.reload]
  mov [r8 + pitc_t.count], ecx
  mov dword [r8 + pitc_t.phase], 0
  dec rdx
  jz .ret
.loaded:
  movzx ecx, byte [r8 + pitc_t.mode]
  cmp ecx, 2
  je .m2
  cmp ecx, 3
  je .m3
  cmp ecx, 1
  je .ret                                         ; gate triggered: never started (gates high)
  cmp ecx, 5
  je .ret
  ; modes 0 and 4: count down once; OUT goes high (edge) when the count reaches 0, then the
  ; counter keeps wrapping with OUT unchanged
  mov ecx, [r8 + pitc_t.count]                    ; 0..0x10000
  cmp byte [r8 + pitc_t.out], 0
  jne .wrap
  test ecx, ecx
  jz .wrap
  cmp rdx, rcx
  jb .wrap
  mov byte [r8 + pitc_t.out], 1
  mov eax, 1
.wrap:
  sub rcx, rdx
  and ecx, 0xffff
  mov [r8 + pitc_t.count], ecx
.ret:
  ret

.m2:                                              ; c in 1..N; a rising edge at every reload
  mov ecx, [r8 + pitc_t.count]
  cmp rdx, rcx
  jb .m2_less
  sub rdx, rcx                                    ; clocks after the first reload
  mov rax, rdx
  mov r9d, [r8 + pitc_t.reload]
  xor edx, edx
  div r9                                          ; rax = further periods, rdx = into the period
  inc rax
  mov ecx, r9d
  sub ecx, edx
  mov [r8 + pitc_t.count], ecx
  ret
.m2_less:
  sub ecx, edx
  mov [r8 + pitc_t.count], ecx
  xor eax, eax
  ret

.m3:                                              ; phase in [0, N); a rising edge at phase 0
  mov eax, [r8 + pitc_t.phase]
  add rax, rdx
  mov r9d, [r8 + pitc_t.reload]
  xor edx, edx
  div r9
  mov [r8 + pitc_t.phase], edx
  ret

; u32 ctr_count(r8 = pitc_t *): the value the counting element shows now.  Clobbers eax, ecx, edx.
ctr_count:
  mov eax, [r8 + pitc_t.count]
  cmp byte [r8 + pitc_t.mode], 3
  jne .done
  cmp byte [r8 + pitc_t.armed], 0
  je .done
  mov ecx, [r8 + pitc_t.reload]                   ; N
  mov edx, [r8 + pitc_t.phase]                    ; p
  lea eax, [rcx + 1]
  shr eax, 1                                      ; h = ceil(N / 2) clocks of OUT high
  cmp edx, eax
  jb .first
  sub edx, eax
.first:
  add edx, edx
  mov eax, ecx
  sub eax, edx
  jns .done
  xor eax, eax
.done:
  and eax, 0xffff
  ret

; void pit_t0_ack(node_t *rcx): the CPU acknowledged timer 0: the chip is its clock, on host time from
; here if the devices are (top of file).  Preserves every register.
pit_t0_ack:
  cmp dword [g_dev_host], 0
  je .ret
  cmp dword [rcx + node_t.pit + pit_t.host], 0
  jne .ret
  push rbx
  push rsi
  push rdi
  push rax
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  mov rbx, rcx
  call pit_catchup                                ; (on cycles, up to now)
  mov dword [rbx + node_t.pit + pit_t.host], 1
  mov rax, [g_dev_now]
  mov rdx, [g_pit_tick_mul]
  mul rdx
  shrd rax, rdx, 32
  mov [rbx + node_t.pit + pit_t.t], rax
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret

; void pit_prom(node_t *rcx): the CPU is in the boot PROM: the chip is no operating system's clock any more,
; so it is on cycles again (top of file)
pit_prom:
  cmp dword [rcx + node_t.pit + pit_t.host], 0
  je .ret
  push rbx
  push rsi
  push rdi
  mov rbx, rcx
  call pit_catchup                                ; (on host time, up to now)
  call on_cycles
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret

; on_cycles(rbx = node): the chip, caught up, goes on by the CPU's cycles.  Clobbers rax, rdx
on_cycles:
  and dword [rbx + node_t.pit + pit_t.host], 0
  mov rax, [rbx + node_t.cpu]
  mov rax, [rax + r3k_t.now]
  mov rdx, [g_pit_tick_mul]
  mul rdx
  shrd rax, rdx, 32
  mov [rbx + node_t.pit + pit_t.t], rax
  ret

; pit_catchup(rbx = node): advance all three counters to this chip's clock (top of file), latch the
; interrupts of counters 0 and 1.  Clobbers rax, rcx, rdx, r8-r11, rsi, rdi.
pit_catchup:
  cmp dword [rbx + node_t.pit + pit_t.host], 0
  je .cycles
  mov rax, [g_dev_now]
  jmp .now
.cycles:
  mov rax, [rbx + node_t.cpu]
  mov rax, [rax + r3k_t.now]
.now:
  mov rdx, [g_pit_tick_mul]
  mul rdx
  shrd rax, rdx, 32                               ; CLK2 ticks now
  mov rdx, rax
  sub rdx, [rbx + node_t.pit + pit_t.t]
  jbe .done
  mov [rbx + node_t.pit + pit_t.t], rax
  lea r8, [rbx + node_t.pit + 2 * pitc_t_size]
  call ctr_advance                                ; counter 2 ← CLK2
  test rax, rax
  jz .done
  mov rsi, rax                                    ; OUT2 rising edges = clocks of counters 0, 1
  lea r8, [rbx + node_t.pit + 0 * pitc_t_size]
  mov rdx, rsi
  call ctr_advance
  test rax, rax
  jz .no0
  or dword [rbx + node_t.isrc], ISRC_TIM0
.no0:
  lea r8, [rbx + node_t.pit + 1 * pitc_t_size]
  mov rdx, rsi
  call ctr_advance
  test rax, rax
  jz .done
  or dword [rbx + node_t.isrc], ISRC_TIM1
.done:
  ret

; void pit_tick(node_t *rcx)
pit_tick:
  push rbx
  push rsi
  push rdi
  mov rbx, rcx
  call pit_catchup
  pop rdi
  pop rsi
  pop rbx
  ret

; void pit_ack0(node_t *rcx), pit_ack1(node_t *rcx): the CPU acknowledged timer 0 / timer 1 (the
; board's read or write: sys/node.asm lr_tack, sys/ip17.asm).  The chip is caught up to now first,
; so that an edge that came before the acknowledgement is one the acknowledgement clears, as the
; board's latch would be; then the timer's pending bit is cleared.  (Until 2026-12-13 the bit was
; cleared first: an edge the lazy model hadn't counted yet was latched after the acknowledgement,
; one interrupt more than the board gives.)  Timer 0's clock switch is the caller's (pit_t0_ack).
; Preserve every register.
pit_ack0:
  push r12
  mov r12d, ~ISRC_TIM0
  jmp pit_ack
pit_ack1:
  push r12
  mov r12d, ~ISRC_TIM1
pit_ack:
  push rbx
  push rsi
  push rdi
  push rax
  push rcx
  push rdx
  push r8
  push r9
  push r10
  push r11
  mov rbx, rcx
  call pit_catchup
  and [rbx + node_t.isrc], r12d
  pop r11
  pop r10
  pop r9
  pop r8
  pop rdx
  pop rcx
  pop rax
  pop rdi
  pop rsi
  pop rbx
  pop r12
  ret

; u64 pit_due(node_t *rcx): the device clock of this chip's next timer edge, OUT0's or OUT1's rising
; edge (each latches its timer's interrupt), while the chip is on host time; all ones when it isn't,
; or when neither edge is coming.  From the counters as pit_catchup left them at pit_t.t, by
; ctr_advance's arithmetic (ctr_first); it changes nothing.  For dev_wait, whose naps end there
; (host/b2r.asm pits_due).  Clobbers rax, rcx, rdx, r8-r11.
pit_due:
  mov rax, -1
  cmp dword [rcx + node_t.pit + pit_t.host], 0
  je .ret
  push rbx
  push rsi
  push rdi
  mov rbx, rcx
  lea r8, [rbx + node_t.pit + 2 * pitc_t_size]
  call ctr_first                                  ; counter 2, on CLK2
  test rax, rax
  jz .none
  mov rsi, rax                                    ; rsi = CLK2 clocks to OUT2's next edge
  mov rdi, rdx                                    ; rdi = between the edges after it (0: none)
  mov r11, -1                                     ; r11 = the first timer edge, CLK2 clocks away
  lea r8, [rbx + node_t.pit + 0 * pitc_t_size]
  call .edge
  lea r8, [rbx + node_t.pit + 1 * pitc_t_size]
  call .edge
  cmp r11, -1
  je .none
  ; the least device clock D at which pit_catchup reaches CLK2 tick t + r11:
  ; D * PIT_TICK_MUL >> 32 >= t + r11, so D = ceil(((t + r11) << 32) / PIT_TICK_MUL)
  mov rax, [rbx + node_t.pit + pit_t.t]
  add rax, r11
  mov rdx, rax
  shr rdx, 32
  shl rax, 32
  mov rcx, [g_pit_tick_mul]
  add rax, rcx
  adc rdx, 0
  sub rax, 1
  sbb rdx, 0
  div rcx
  jmp .out
.none:
  mov rax, -1
.out:
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret
.edge:                                            ; r8 = counter 0 or 1, clocked by OUT2's edges:
  call ctr_first                                  ; the first rsi CLK2 clocks away, then one every
  test rax, rax                                   ; rdi.  r11 = the earlier of r11 and its edge
  jz .e_out
  dec rax                                         ; (OUT2 edges after the first)
  jz .e_first
  test rdi, rdi
  jz .e_out                                       ; (OUT2 has no more edges)
  mul rdi                                         ; (< 65537 * 65536: no overflow)
.e_first:
  add rax, rsi
  cmp rax, r11
  jae .e_out
  mov r11, rax
.e_out:
  ret

; ctr_first(r8 = pitc_t *): rax = input clocks to the counter's next OUT rising edge as ctr_advance
; counts them (0: none coming), rdx = input clocks between the edges after it (0: no more).  Modes 2
; and 3 have an edge every reload (mode 2 at count 1 of c, mode 3 at phase 0); modes 0 and 4 one
; edge when the count runs out with OUT low; modes 1 and 5 never start (gates high).  A count not
; loaded yet takes one clock first.  Clobbers rax, rcx, rdx.
ctr_first:
  xor eax, eax
  xor edx, edx
  cmp byte [r8 + pitc_t.armed], 0
  je .ret
  movzx ecx, byte [r8 + pitc_t.mode]
  cmp ecx, 2
  je .m23
  cmp ecx, 3
  je .m23
  test ecx, ecx
  jz .m04
  cmp ecx, 4
  jne .ret
.m04:
  cmp byte [r8 + pitc_t.out], 0
  jne .ret                                        ; (OUT high: no edge until it is written again)
  mov eax, [r8 + pitc_t.count]
  cmp byte [r8 + pitc_t.null], 0
  je .ret
  mov eax, [r8 + pitc_t.reload]                   ; (1 clock to load, then the whole count)
  inc eax
  ret
.m23:
  mov edx, [r8 + pitc_t.reload]                   ; N
  cmp byte [r8 + pitc_t.null], 0
  jne .fresh
  mov eax, [r8 + pitc_t.count]                    ; mode 2: c
  cmp ecx, 3
  jne .ret
  mov eax, edx                                    ; mode 3: N - phase
  sub eax, [r8 + pitc_t.phase]
  ret
.fresh:
  lea eax, [rdx + 1]
.ret:
  ret

; u32 pit_read(node_t *rcx, u32 pa edx): the byte in data bits 31:24
pit_read:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov rbx, rcx
  mov r12d, edx
  call pit_catchup
  mov eax, r12d
  shr eax, 2
  and eax, 3
  cmp eax, 3
  je .ctl                                         ; the control word can't be read
  imul eax, eax, pitc_t_size
  lea r8, [rbx + node_t.pit + rax]
  cmp byte [r8 + pitc_t.slatched], 0
  je .count
  mov byte [r8 + pitc_t.slatched], 0
  movzx eax, byte [r8 + pitc_t.status]
  jmp .have
.count:
  cmp byte [r8 + pitc_t.latched], 0
  jne .latch
  call ctr_count
  jmp .pick
.latch:
  mov eax, [r8 + pitc_t.latch]
.pick:                                            ; eax = 16-bit value; choose the byte
  movzx ecx, byte [r8 + pitc_t.rw]
  cmp ecx, 1
  je .lsb_done
  cmp ecx, 2
  je .msb_done
  cmp byte [r8 + pitc_t.rmsb], 0
  jne .msb_done
  mov byte [r8 + pitc_t.rmsb], 1                  ; LSB now, MSB next
  movzx eax, al
  jmp .have
.lsb_done:
  movzx eax, al
  mov byte [r8 + pitc_t.latched], 0
  jmp .have
.msb_done:
  movzx eax, ah
  mov byte [r8 + pitc_t.rmsb], 0
  mov byte [r8 + pitc_t.latched], 0
  jmp .have
.ctl:
  xor eax, eax
.have:
  shl eax, 24
  mov r12d, eax
  mov rcx, rbx
  call node_update_pins
  mov eax, r12d
  BACK 40, rbx, rsi, rdi, r12

; latch_count(r8 = counter): the counter latch command / read-back count latch
latch_count:
  cmp byte [r8 + pitc_t.latched], 0
  jne .done                                       ; a held latch isn't overwritten
  call ctr_count
  mov [r8 + pitc_t.latch], eax
  mov byte [r8 + pitc_t.latched], 1
  mov byte [r8 + pitc_t.rmsb], 0
.done:
  ret

; latch_status(r8 = counter): OUT, null count, RW, mode, BCD
latch_status:
  cmp byte [r8 + pitc_t.slatched], 0
  jne .done
  movzx eax, byte [r8 + pitc_t.out]
  shl eax, 7
  movzx ecx, byte [r8 + pitc_t.null]
  shl ecx, 6
  or eax, ecx
  movzx ecx, byte [r8 + pitc_t.rw]
  shl ecx, 4
  or eax, ecx
  movzx ecx, byte [r8 + pitc_t.mode]
  shl ecx, 1
  or eax, ecx
  or al, [r8 + pitc_t.bcd]
  mov [r8 + pitc_t.status], al
  mov byte [r8 + pitc_t.slatched], 1
.done:
  ret

; void pit_write(node_t *rcx, u32 pa edx, u32 data r8d, u32 be r9d)
pit_write:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 32
  mov rbx, rcx
  mov r12d, edx
  mov r13d, r8d
  test r9d, BE_LANE3
  jz .out                                         ; the 8254 is on data bits 31:24 only
  call pit_catchup
  shr r13d, 24                                    ; the byte
  mov eax, r12d
  shr eax, 2
  and eax, 3
  cmp eax, 3
  je .control
  ; ── a count byte ──
  imul eax, eax, pitc_t_size
  lea r8, [rbx + node_t.pit + rax]
  movzx ecx, byte [r8 + pitc_t.rw]
  cmp ecx, 1
  je .lsb
  cmp ecx, 2
  je .msb
  cmp byte [r8 + pitc_t.wmsb], 0
  jne .second
  mov [r8 + pitc_t.wlsb], r13b                    ; LSB of an LSB/MSB pair
  mov byte [r8 + pitc_t.wmsb], 1
  jmp .done
.second:
  mov byte [r8 + pitc_t.wmsb], 0
  movzx eax, byte [r8 + pitc_t.wlsb]
  shl r13d, 8
  or eax, r13d
  jmp .count
.lsb:
  mov eax, r13d
  jmp .count
.msb:
  mov eax, r13d
  shl eax, 8
.count:                                           ; eax = the new count (0 = 65536)
  test eax, eax
  jnz .nz
  mov eax, 0x10000
.nz:
  mov [r8 + pitc_t.reload], eax
  movzx ecx, byte [r8 + pitc_t.mode]
  cmp ecx, 2
  je .periodic
  cmp ecx, 3
  je .periodic
  ; one-shot modes: (re)start, OUT low until the terminal count (mode 0; mode 4 keeps OUT high
  ; but uses the same "not yet fired" flag)
  mov byte [r8 + pitc_t.out], 0
.arm:
  mov byte [r8 + pitc_t.null], 1
  mov byte [r8 + pitc_t.armed], 1
  jmp .done
.periodic:
  cmp byte [r8 + pitc_t.armed], 0
  je .arm                                         ; first count: load on the next clock
  mov ecx, [r8 + pitc_t.phase]                    ; already counting: the new period at once
  cmp ecx, eax
  jb .ph
  xor edx, edx
  mov eax, ecx
  div dword [r8 + pitc_t.reload]
  mov [r8 + pitc_t.phase], edx
.ph:
  mov eax, [r8 + pitc_t.reload]
  cmp [r8 + pitc_t.count], eax
  jbe .done
  mov [r8 + pitc_t.count], eax
  jmp .done

  ; ── the control word ──
.control:
  mov eax, r13d
  shr eax, 6
  cmp eax, 3
  je .readback
  imul eax, eax, pitc_t_size
  lea r8, [rbx + node_t.pit + rax]
  mov eax, r13d
  shr eax, 4
  and eax, 3
  jnz .program
  call latch_count                                ; RW = 00: counter latch command
  jmp .done
.program:
  mov ecx, r13d
  shr ecx, 6
  cmp ecx, 2
  jne .prog
  cmp dword [rbx + node_t.pit + pit_t.host], 0
  je .prog
  mov r10d, eax
  call on_cycles                                  ; counter 2: back on cycles (top of file)
  mov eax, r10d
.prog:
  mov [r8 + pitc_t.rw], al
  mov eax, r13d
  shr eax, 1
  and eax, 7
  cmp eax, 6
  jb .m
  sub eax, 4                                      ; modes 6, 7 are 2, 3
.m:
  mov [r8 + pitc_t.mode], al
  mov ecx, r13d
  and ecx, 1
  mov [r8 + pitc_t.bcd], cl
  mov byte [r8 + pitc_t.armed], 0                 ; stops until a count is written
  mov byte [r8 + pitc_t.null], 1
  mov byte [r8 + pitc_t.wmsb], 0
  mov byte [r8 + pitc_t.rmsb], 0
  mov byte [r8 + pitc_t.latched], 0
  mov byte [r8 + pitc_t.slatched], 0
  and dword [r8 + pitc_t.phase], 0
  xor ecx, ecx
  test eax, eax
  setnz cl                                        ; OUT: low in mode 0, high otherwise
  mov [r8 + pitc_t.out], cl
  jmp .done
.readback:                                        ; 11 /COUNT /STATUS CNT2 CNT1 CNT0 0
  mov esi, 1                                      ; bit 1 = counter 0 ... bit 3 = counter 2
.rb:
  bt r13d, esi
  jnc .rbnext
  lea eax, [rsi - 1]
  imul eax, eax, pitc_t_size
  lea r8, [rbx + node_t.pit + rax]
  test r13d, 0x20
  jnz .rbs
  call latch_count
.rbs:
  test r13d, 0x10
  jnz .rbnext
  call latch_status
.rbnext:
  inc esi
  cmp esi, 4
  jb .rb
.done:
  mov rcx, rbx
  call node_update_pins
.out:
  BACK 32, rbx, rsi, rdi, r12, r13
