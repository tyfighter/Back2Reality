;
; ds1216.asm - the IO board's non-volatile RAM and the Dallas DS1216 SmartWatch under it
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The IO3 board's NVRAM is a 2 KB SRAM sitting in a DS1216 SmartWatch socket (Ty).  Byte i of
;  the SRAM is at pa 0x17f10000 + 8 i (clover2.h NV_OFFSET 8), in the byte at offset 0 of that
;  word: data bits 31:24.  The last byte, 0x17f13ff8 (RT_CLOCK_ADDR), is "reserved by convention
;  to send the pattern recognition bits to".
;
;  The SmartWatch is invisible until it sees its 64-bit recognition pattern:
;      C5 3A A3 5C C5 3A A3 5C, each byte least significant bit first, on DQ0 (data bit 24 here),
;      in 64 consecutive SRAM *write* cycles.  A read cycle restarts the comparison (the monitor
;      reads RT_CLOCK_ADDR once before sending the pattern).  Until the pattern completes, every
;      access goes to the SRAM as usual.
;  The next 64 cycles go to the clock instead of the SRAM: reads shift the clock's 8 registers
;  out on DQ0, writes shift new values in, again register 0 first, LSB first.  (The IO3 monitor's
;  routine at 0xb0603550 does exactly this.)
;
;      reg  contents (BCD)                    reg  contents (BCD)
;       0   hundredths of a second             4   bits 2:0 day of week 1-7, bit 4 RST, bit 5 OSC
;       1   seconds                             5   date 01-31
;       2   minutes                             6   month 01-12
;       3   hours; bit 7 = 12-hour mode,        7   year 00-99
;           bit 5 = PM in 12-hour mode
;
;  The year: always 1999 (Ty, 2026-11-29).  The Power Series PROMs treat a year outside 72..99 as a
;  dead clock and reinitialise it forever ("setting secs=0 min=0 ..."), and the SCSI driver times
;  commands with the clock (Ty's 2018 notes); the IP17's PROM does the same (docs/ip17.md "The
;  date").  Until 2026-11-29 the clock ran -Y years behind the host (28 by default, the Gregorian
;  calendar's 28-year cycle), which runs out in 2028.  Now rtc_init sets the host's year aside:
;  the clock starts in RTC_YEAR on the host's month and day at the host's time of day, except that
;  a start before 4 June moves on RTC_LATER days (1 January starts as 4 June, 3 June as 4 November).
;  The IRIX 6.2 master's compiler licence keys start on 4-jun-99, and FLEXlm refuses the features
;  before then ("Feature start date is in the future": docs/irix-software.md).  So:
;    - every start is between 4 June and 31 December 1999, at the host's time of day;
;    - between runs the guest's dates go back twice a year (at the host's 1 January, by 7 months,
;      and 4 June, by 5), so a file made in the months before may look newer than one made after;
;    - a disk's time zone rule is applied to the 1999 date: from 1 January to mid-March the guest
;      is in summer time (an hour ahead of the host's local time), and the rule's weekday-based
;      changes fall on 1999's days, a few days off the host's;
;    - within a run the clock just runs on (into 2000 only in a run across the host's New Year,
;      and the PROM looks at the year only at the next start);
;    - the day of the week is 1999's; a leap year's 29 February starts as 1 March does (dfc takes
;      1999-02-29 as 1999-03-01);
;    - -h's time (host/b2r.asm clock_start) is taken into 1999 the same way.
;  The Onyx is the exception: its clock chip is another one (sys/io4.asm), its PROM has no such limit,
;  and its IRIX, 6.5.22, is of 2003: it keeps the host's year, and the start is the host's date.
;
;  Time.  The start (above) plus the device clock since (sys.inc: host time with the window, else
;  CPU 0's cycles), plus whatever offset the guest sets.  So it agrees with the 8254 once IRIX's
;  clock has started; before that, with the window, the 8254 counts CPU cycles (sys/i8254.asm,
;  the two times) while this reads host time.
;  The oscillator-off bit (OSC) is stored but the clock never stops (GUESS: nothing needs it).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global nv_read, nv_write, rtc_init, rtc_date, rtc_behind, rtc_days, rtc_set_date, rtc_to_second
global rtc_ahead
global g_nvram

extern GetSystemTime

NV_SIZE         equ 2048
RTC_YEAR        equ 1999            ; the year every start is in (the header's "The year")
RTC_FROM_M      equ 6               ; the first start date: 4 June (the compiler licence's keys)
RTC_FROM_D      equ 4
RTC_LATER       equ 154             ; an earlier date moves on this many days: 1 January to 4 June

section .data
align 8
pattern:        db 0xc5, 0x3a, 0xa3, 0x5c, 0xc5, 0x3a, 0xa3, 0x5c

section .bss
alignb 64
g_nvram:        resb NV_SIZE
rtc_base:       resq 1          ; centiseconds since 1970-01-01 (the start, in 1999) at cycle 0 ...
rtc_offset:     resq 1          ; ... plus what the guest set
rtc_ahead:      resq 1          ; device clock cycles the clock is ahead of it (sys/io4.asm rtc_step)
rtc_regs:       resb 8          ; the clock registers while unlocked
rtc_pos:        resd 1          ; pattern bits matched (0..64)
rtc_bit:        resd 1          ; unlocked: bit index of the next clock cycle (0..63)
rtc_wrote:      resd 1          ; unlocked: some of the 64 cycles were writes
rtc_flags:      resd 1          ; bit 7 of reg 3 (12-hour mode), bits 5:4 of reg 4 (OSC, RST)
rtc_dow_adj:    resd 1          ; day-of-week counter minus the date's weekday, mod 7

section .text

; ── calendar arithmetic (Howard Hinnant's days_from_civil / civil_from_days) ───────────────────

; rax = dfc(ecx = year, edx = month 1-12, r8d = day 1-31): days since 1970-01-01
rtc_days:
dfc:
  push rbx
  push rsi
  push rdi
  mov esi, edx                                    ; m
  mov edi, r8d                                    ; d
  mov eax, ecx
  cmp esi, 2
  ja .y
  dec eax
.y:
  mov ebx, eax                                    ; y
  xor edx, edx
  mov ecx, 400
  div ecx
  mov r9d, eax                                    ; era
  imul eax, eax, 400
  mov r10d, ebx
  sub r10d, eax                                   ; yoe
  lea eax, [rsi - 3]
  cmp esi, 2
  ja .m
  lea eax, [rsi + 9]
.m:
  imul eax, eax, 153
  add eax, 2
  xor edx, edx
  mov ecx, 5
  div ecx
  lea r11d, [rax + rdi - 1]                       ; doy
  imul eax, r10d, 365                             ; doe = yoe*365 + yoe/4 - yoe/100 + doy
  mov ecx, r10d
  shr ecx, 2
  add eax, ecx
  push rax
  mov eax, r10d
  xor edx, edx
  mov ecx, 100
  div ecx
  mov ecx, eax
  pop rax
  sub eax, ecx
  add eax, r11d
  mov ecx, eax
  imul rax, r9, 146097
  add rax, rcx
  sub rax, 719468
  pop rdi
  pop rsi
  pop rbx
  ret

; civil_from_days(rcx = days since 1970) → eax = year, edx = month, r8d = day
cfd:
  push rbx
  push rsi
  add rcx, 719468
  mov rax, rcx
  xor edx, edx
  mov r9d, 146097
  div r9                                          ; rax = era, rdx = doe
  mov r10, rax                                    ; era
  mov rsi, rdx                                    ; doe
  ; yoe = (doe - doe/1460 + doe/36524 - doe/146096) / 365
  mov rax, rsi
  xor edx, edx
  mov ecx, 1460
  div rcx
  mov rbx, rsi
  sub rbx, rax
  mov rax, rsi
  xor edx, edx
  mov ecx, 36524
  div rcx
  add rbx, rax
  mov rax, rsi
  xor edx, edx
  mov ecx, 146096
  div rcx
  sub rbx, rax
  mov rax, rbx
  xor edx, edx
  mov ecx, 365
  div rcx
  mov r11, rax                                    ; yoe
  ; doy = doe - (365*yoe + yoe/4 - yoe/100)
  imul rbx, r11, 365
  mov rax, r11
  shr rax, 2
  add rbx, rax
  mov rax, r11
  xor edx, edx
  mov ecx, 100
  div rcx
  sub rbx, rax
  mov rax, rsi
  sub rax, rbx                                    ; doy
  mov rsi, rax
  ; mp = (5*doy + 2) / 153
  lea rax, [rax*4 + rax]
  add rax, 2
  xor edx, edx
  mov ecx, 153
  div rcx
  mov rbx, rax                                    ; mp
  ; d = doy - (153*mp + 2)/5 + 1
  imul rax, rbx, 153
  add rax, 2
  xor edx, edx
  mov ecx, 5
  div rcx
  mov r8, rsi
  sub r8, rax
  inc r8                                          ; d
  lea rdx, [rbx + 3]                              ; m = mp < 10 ? mp + 3 : mp - 9
  cmp rbx, 10
  jb .m
  lea rdx, [rbx - 9]
.m:
  imul rax, r10, 400
  add rax, r11                                    ; y = yoe + era*400 ...
  cmp edx, 2
  ja .y
  inc rax                                         ; ... + (m <= 2)
.y:
  pop rsi
  pop rbx
  ret

; bcd(eax = 0..99) → al = BCD
%macro TO_BCD 0
  push rdx
  push rcx
  xor edx, edx
  mov ecx, 10
  div ecx
  shl eax, 4
  or eax, edx
  pop rcx
  pop rdx
%endmacro

; from_bcd(eax = BCD byte) → eax = value
%macro FROM_BCD 0
  push rdx
  mov edx, eax
  shr eax, 4
  and eax, 15
  imul eax, eax, 10
  and edx, 15
  add eax, edx
  pop rdx
%endmacro

; ── the clock ───────────────────────────────────────────────────────────────────────────────────

; void rtc_init(u32 year ecx, u32 month edx, u32 day r8d, u32 h:m:s r9d = h<<16 | m<<8 | s,
;               u32 hundredths [rsp + 40])  - the host's UTC (or -h's).  The year is set aside:
;               the start is RTC_YEAR's month / day, RTC_LATER days on if before 4 June (the
;               header's "The year"); on the Onyx the date as it is
rtc_init:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov esi, r9d
  mov ebx, [rsp + 32 + 24 + 40]                   ; (the 5th argument)
  cmp dword [g_family], FAMILY_IP19
  jb .y1999
  call dfc
  mov rdi, rax
  jmp .day
.y1999:
  mov ecx, RTC_YEAR                               ; (the host's year, ecx, set aside)
  call dfc                                        ; the host's month and day in 1999
  mov rdi, rax
  mov ecx, RTC_YEAR
  mov edx, RTC_FROM_M
  mov r8d, RTC_FROM_D
  call dfc
  cmp rdi, rax
  jae .day
  add rdi, RTC_LATER                              ; before 4 June: 154 days on (to 4 Jun .. 4 Nov)
.day:
  mov rax, rdi
  imul rax, rax, 86400
  mov ecx, esi
  shr ecx, 16
  movzx ecx, cl
  imul ecx, ecx, 3600
  add rax, rcx
  mov ecx, esi
  shr ecx, 8
  movzx ecx, cl
  imul ecx, ecx, 60
  add rax, rcx
  mov ecx, esi
  movzx ecx, cl
  add rax, rcx
  imul rax, rax, 100
  add rax, rbx
  mov [rtc_base], rax
  BACK 32, rbx, rsi, rdi

; void rtc_set_date(u32 year ecx, u32 month edx, u32 day r8d, u32 h:m:s r9d = h<<16 | m<<8 | s): the
; guest sets the clock (the Onyx's clock chip, sys/io4.asm).  The part of a second it is at stays:
; the chip's divider runs on, whatever is written
rtc_set_date:
  push rbx
  sub rsp, 32
  mov ebx, r9d
  call dfc
  imul rax, rax, 86400
  mov ecx, ebx
  shr ecx, 16
  movzx ecx, cl
  imul ecx, ecx, 3600
  add rax, rcx
  mov ecx, ebx
  shr ecx, 8
  movzx ecx, cl
  imul ecx, ecx, 60
  add rax, rcx
  movzx ecx, bl
  add rax, rcx
  imul rbx, rax, 100                              ; centiseconds
  call rtc_now
  sub rbx, rax
  xor edx, edx
  mov ecx, 100
  div rcx
  add rbx, rdx
  add [rtc_offset], rbx
  BACK 32, rbx

; rax = rtc_to_second(): the device clock's cycles to the guest's next second, 10 ms more at most
rtc_to_second:
  sub rsp, 40
  call rtc_now
  xor edx, edx
  mov ecx, 100
  div rcx
  mov eax, 100
  sub eax, edx
  mov edx, [g_cpu_hz]
  imul rax, rdx
  xor edx, edx
  div rcx
  add rsp, 40
  ret

; rax = rtc_now(): centiseconds now.  Clobbers rcx, rdx.
rtc_now:
  mov rax, [g_node]
  DEVCLOCK rax                                    ; (cycle time: CPU 0's is the system's)
  add rax, [rtc_ahead]
  mov rdx, 100
  mul rdx
  mov ecx, [g_cpu_hz]
  div rcx
  add rax, [rtc_base]
  add rax, [rtc_offset]
  ret

; rax = rtc_date(): the guest's date and time, UTC, in one number that compares as dates do:
; year << 40 | month << 32 | day << 24 | hour << 16 | minute << 8 | second.  For the host side
; (host/media.asm, host/copy.asm; any thread): it only reads, so it doesn't disturb a guest reading
; the clock
rtc_date:
  push rbx
  push rsi
  sub rsp, 40
  mov rax, [g_node]
  test rax, rax
  jnz .running
  mov rax, [rtc_base]                             ; (no machine yet: the start)
  jmp .have
.running:
  call rtc_now
.have:
  xor edx, edx
  mov ecx, 100
  div rcx
  xor edx, edx
  mov ecx, 86400
  div rcx
  mov ebx, edx                                    ; the second of the day
  mov rcx, rax
  call cfd                                        ; eax = year, edx = month, r8d = day
  shl rax, 8
  or rax, rdx
  shl rax, 8
  or rax, r8
  shl rax, 24
  mov rsi, rax
  mov eax, ebx
  xor edx, edx
  mov ecx, 3600
  div ecx
  shl eax, 16
  or rsi, rax                                     ; the hour
  mov eax, edx
  xor edx, edx
  mov ecx, 60
  div ecx
  shl eax, 8
  or eax, edx                                     ; the minute, the second
  or rax, rsi
  BACK 40, rbx, rsi

; rax = rtc_behind(): rtc_date's, and edx = the years it is behind the host's date (0: it isn't).
; What host/irixfile.asm wants to know for a file's date
rtc_behind:
  push rbx
  sub rsp, 48
  call rtc_date
  mov rbx, rax
  lea rcx, [rsp + 32]                             ; a SYSTEMTIME
  call GetSystemTime
  movzx edx, word [rsp + 32]
  mov rcx, rbx
  shr rcx, 40
  xor eax, eax
  sub edx, ecx
  cmovs edx, eax
  mov rax, rbx
  BACK 48, rbx

; rtc_latch(): fill rtc_regs from the current time
rtc_latch:
  push rbx
  push rsi
  sub rsp, 40
  call rtc_now
  xor edx, edx
  mov ecx, 100
  div rcx
  mov ebx, edx                                    ; hundredths
  mov rsi, rax                                    ; seconds
  mov eax, ebx
  TO_BCD
  mov [rtc_regs + 0], al
  mov rax, rsi
  xor edx, edx
  mov ecx, 86400
  div rcx
  mov rbx, rax                                    ; days
  mov eax, edx                                    ; seconds of the day
  xor edx, edx
  mov ecx, 60
  div ecx
  push rax
  mov eax, edx
  TO_BCD
  mov [rtc_regs + 1], al
  pop rax
  xor edx, edx
  div ecx                                         ; eax = hours, edx = minutes
  push rax
  mov eax, edx
  TO_BCD
  mov [rtc_regs + 2], al
  pop rax                                         ; hours 0-23
  test dword [rtc_flags], 0x80
  jz .h24
  xor ecx, ecx                                    ; 12-hour mode: 12 AM, 1-11, 12 PM, 1-11
  cmp eax, 12
  jb .am
  mov ecx, 0x20
  sub eax, 12
.am:
  test eax, eax
  jnz .h12
  mov eax, 12
.h12:
  TO_BCD
  or eax, ecx
  or eax, 0x80
  jmp .h
.h24:
  TO_BCD
.h:
  mov [rtc_regs + 3], al
  lea rax, [rbx + 4]                              ; 1970-01-01 was a Thursday; 1 = Sunday
  mov edx, [rtc_dow_adj]
  add rax, rdx                                    ; (the counter's offset, rtc_commit)
  xor edx, edx
  mov ecx, 7
  div rcx
  lea eax, [rdx + 1]
  mov ecx, [rtc_flags]
  and ecx, 0x30
  or eax, ecx
  mov [rtc_regs + 4], al
  mov rcx, rbx
  call cfd                                        ; eax = year, edx = month, r8d = day
  push rdx
  push rax
  mov eax, r8d
  TO_BCD
  mov [rtc_regs + 5], al
  pop rax
  pop rdx
  push rax
  mov eax, edx
  TO_BCD
  mov [rtc_regs + 6], al
  pop rax
  xor edx, edx
  mov ecx, 100
  div ecx
  mov eax, edx
  TO_BCD
  mov [rtc_regs + 7], al
  BACK 40, rbx, rsi

; rtc_commit(): the guest wrote all 8 registers: make the clock show them from now on
rtc_commit:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  movzx eax, byte [rtc_regs + 3]
  and eax, 0x80
  movzx ecx, byte [rtc_regs + 4]
  and ecx, 0x30
  or eax, ecx
  mov [rtc_flags], eax
  movzx eax, byte [rtc_regs + 7]                  ; year: 70-99 → 19xx, else 20xx
  FROM_BCD
  add eax, 1900
  cmp eax, 1970
  jae .cent
  add eax, 100
.cent:
  mov ebx, eax
  movzx eax, byte [rtc_regs + 6]
  and eax, 0x1f
  FROM_BCD
  mov esi, eax
  test esi, esi
  jnz .m
  mov esi, 1
.m:
  movzx eax, byte [rtc_regs + 5]
  and eax, 0x3f
  FROM_BCD
  mov edi, eax
  test edi, edi
  jnz .d
  mov edi, 1
.d:
  mov ecx, ebx
  mov edx, esi
  mov r8d, edi
  call dfc
  ; The day of week is a counter of its own (1-7, wrapping at midnight), not the date's weekday:
  ; keep the difference between what the guest wrote and the date's weekday.  ide's SmartWatch
  ; test (io 26) sets day 7 just before midnight and expects 1 after it.
  movzx ecx, byte [rtc_regs + 4]
  and ecx, 7
  jz .dow0                                        ; (0 isn't a day: no adjustment)
  lea r8, [rax + 4 + 7 * 4096]                    ; 1970-01-01 was a Thursday (0 = Sunday)
  push rax
  mov rax, r8
  xor edx, edx
  mov r8d, 7
  div r8
  pop rax
  dec ecx                                         ; written, 0-6
  sub ecx, edx
  add ecx, 7
  mov r8d, ecx
  mov ecx, eax                                    ; (keep the days)
  mov eax, r8d
  xor edx, edx
  mov r8d, 7
  div r8d
  mov [rtc_dow_adj], edx
  mov eax, ecx
  jmp .dow
.dow0:
  and dword [rtc_dow_adj], 0
.dow:
  imul rbx, rax, 86400                            ; seconds at midnight
  movzx eax, byte [rtc_regs + 3]
  test eax, 0x80
  jz .h24
  mov ecx, eax                                    ; 12-hour mode
  and eax, 0x1f
  FROM_BCD
  cmp eax, 12
  jne .notnoon
  xor eax, eax
.notnoon:
  test ecx, 0x20
  jz .hh
  add eax, 12
  jmp .hh
.h24:
  and eax, 0x3f
  FROM_BCD
.hh:
  imul eax, eax, 3600
  add rbx, rax
  movzx eax, byte [rtc_regs + 2]
  and eax, 0x7f
  FROM_BCD
  imul eax, eax, 60
  add rbx, rax
  movzx eax, byte [rtc_regs + 1]
  and eax, 0x7f
  FROM_BCD
  add rbx, rax
  imul rbx, rbx, 100
  movzx eax, byte [rtc_regs + 0]
  FROM_BCD
  add rbx, rax                                    ; the time the guest set, centiseconds
  and qword [rtc_offset], 0
  call rtc_now
  sub rbx, rax
  mov [rtc_offset], rbx
  BACK 32, rbx, rsi, rdi

; ── the SRAM and the SmartWatch protocol ────────────────────────────────────────────────────────

; u32 nv_read(u32 index ecx): the byte (0..255) the SRAM / clock puts on the bus
nv_read:
  push rbx
  sub rsp, 32
  and ecx, NV_SIZE - 1
  lea rax, [g_nvram]
  movzx ebx, byte [rax + rcx]
  cmp dword [rtc_pos], 64
  jae .clock
  and dword [rtc_pos], 0                          ; a read restarts the pattern comparison
  mov eax, ebx
  jmp .out
.clock:
  mov ecx, [rtc_bit]
  mov eax, ecx
  shr eax, 3
  lea rdx, [rtc_regs]
  movzx eax, byte [rdx + rax]
  and ecx, 7
  shr eax, cl
  and eax, 1
  and ebx, 0xfe                                   ; DQ0 from the clock, the rest from the SRAM
  or eax, ebx
  push rax
  push rax
  call rtc_step
  pop rax
  pop rax
.out:
  BACK 32, rbx

; void nv_write(u32 index ecx, u32 byte edx)
nv_write:
  push rbx
  sub rsp, 32
  and ecx, NV_SIZE - 1
  mov ebx, edx
  cmp dword [rtc_pos], 64
  jae .clock
  lea rax, [g_nvram]
  mov [rax + rcx], bl                             ; before recognition: the SRAM
  ; compare DQ0 with the next pattern bit
  mov ecx, [rtc_pos]
  mov eax, ecx
  shr eax, 3
  lea rdx, [pattern]
  movzx eax, byte [rdx + rax]
  and ecx, 7
  shr eax, cl
  xor eax, ebx
  test eax, 1
  jnz .mismatch
  inc dword [rtc_pos]
  cmp dword [rtc_pos], 64
  jb .out
  and dword [rtc_bit], 0                          ; recognised: the clock's next 64 cycles
  and dword [rtc_wrote], 0
  call rtc_latch
  jmp .out
.mismatch:
  ; restart; this bit may itself be the pattern's first (C5: LSB 1)
  xor eax, eax
  test ebx, 1
  setnz al
  mov [rtc_pos], eax
  jmp .out
.clock:
  mov ecx, [rtc_bit]
  mov eax, ecx
  shr eax, 3
  lea rdx, [rtc_regs]
  and ecx, 7
  mov r8d, 1
  shl r8d, cl
  not r8d
  and [rdx + rax], r8b
  mov r9d, ebx
  and r9d, 1
  shl r9d, cl
  or [rdx + rax], r9b
  mov dword [rtc_wrote], 1
  call rtc_step
.out:
  BACK 32, rbx

; rtc_step(): one clock cycle done; after 64, commit a write and go back to pattern matching
rtc_step:
  inc dword [rtc_bit]
  cmp dword [rtc_bit], 64
  jb .done
  and dword [rtc_pos], 0
  cmp dword [rtc_wrote], 0
  je .done
  sub rsp, 40
  call rtc_commit
  add rsp, 40
.done:
  ret
