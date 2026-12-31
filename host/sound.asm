;
; sound.asm - the Audio/Serial Option's sound on the computer's own: --sound
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  What it plays goes to Windows' default output, or into a file:
;      --sound auto        the default output, and another one when that changes
;      --sound exclusive   the same in Windows' exclusive mode: the output's shortest period, and no
;                          other program can be heard while the board plays
;      --sound FILE.wav    the samples as the board's digital output has them, 24 bits, before the
;                          volume (a second format goes into FILE-2.wav, and so on)
;      --sound none        nowhere
;      --sound mute        as auto, with silence for the samples: for measuring at night
;                          (exclusive,mute: as exclusive)
;
;  The way to Windows is WASAPI in its low-latency form: a stream of IAudioClient3 in shared mode, with
;  the shortest period the output's driver has (128 frames, 2.7 ms, with Microsoft's own HD Audio
;  driver; 10 ms with drivers that have only that), and its event answered on Windows' real-time work
;  queue for "Pro Audio" (rtworkq.dll), whose threads the audio engine keeps the rest of the system
;  away from.  Microsoft's "Low latency audio" says to do both.  The exclusive mode has no engine in
;  between and the device's own shortest period (often 3 ms where the shared one is 10); it holds the
;  output only while the board plays, and goes back to the shared way where it can't be had.
;  docs/aso.md "The sound on Windows".
;
;  The samples' way: sys/aso.asm hands them over as the board's converters take them, under the
;  device lock, a millisecond's or less at a time (snd_words).  There they get the volume and the
;  output's rate, and go into a ring; the queue's thread takes a period of them at each event
;  (render).  Neither waits for the other.
;
;  Two clocks: the board's converters run on the guest's time, the output on its own crystal, some
;  parts in a million apart.  The board follows: g_snd_trim makes its sample clocks a little faster or
;  slower, so that after each period the ring still holds a margin (1.25 ms).  What is heard has the
;  output's own speed always, so this can't be heard; IRIX sees a converter whose crystal is that much
;  off, as every one's is.  When the ring holds a little less than a period all the same (the computer
;  was held up), the period is made of what there is, a bit slower: that can't be heard either, as a
;  gap would be.  Less than three quarters of one is a gap.  After both the margin grows by half a
;  millisecond, up to 10; it shrinks again once that much of it has not been needed for a while.
;
;  The rates: 44.1 kHz on an output of 48 kHz goes through a windowed sinc of 48 taps, half a
;  millisecond; equal rates go as they are.
;
;  A thread of this module's opens the output, opens the new one when the user picks another or pulls
;  the plug, and stops the stream when nothing has played for ten seconds (Windows doesn't go to sleep
;  while one runs).
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "mem.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)
%include "ptrs.inc"                               ; (sys/: ADDRS, NUMS)

default rel
bits 64

global snd_open, snd_close, snd_format, snd_words, snd_gain, snd_running, g_snd_trim, g_snd_out
global g_snd_playing

extern LoadLibraryExA, GetProcAddress, CreateThread, CreateEventA, SetEvent, WaitForSingleObject
extern CloseHandle, CreateFileA, WriteFile, SetFilePointer
extern QueryPerformanceCounter, QueryPerformanceFrequency
extern log_str, log_dec, log_hex32, log_nl, log_flush

RING            equ 16384                         ; frames of four floats (a power of 2)
TAPS            equ 48                            ; the rate conversion's filter, its positions between
PHASES          equ 256                           ;   two samples (and linear between those)
LOWS            equ 8                             ; periods the ring's lowest level is taken over
GOODS           equ 10000                         ; periods without a gap until the margin may shrink
MARGIN_US       equ 1250                          ; what the ring still holds after a period
MARGIN_STEP     equ 500                           ;   more after it ran out,
MARGIN_MAX      equ 10000                         ;   at most,
MARGIN_REST     equ 64                            ;   and not again within so many periods
SPARE_US        equ 750                           ; it shrinks when this much was always left
QUIET_S         equ 10                            ; seconds without a sound until the stream stops
QUIET_X         equ 3                             ;   (the exclusive one: until others have the output)
LOOK_S          equ 3                             ; seconds between two looks for an output when there is
                                                  ;   none, and without an event until one is given up
XFRAMES         equ 4096                          ; the exclusive mode's longest period
WAVB            equ 49152                         ; the file's buffer

AUDCLNT_E_UNSUPPORTED_FORMAT equ 0x88890008
AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED equ 0x88890019
EVENTCALLBACK   equ 0x00040000                    ; AUDCLNT_STREAMFLAGS_
EXCLUSIVE       equ 1                             ; AUDCLNT_SHAREMODE_
SILENT          equ 2                             ; AUDCLNT_BUFFERFLAGS_

SINK_NONE       equ 0
SINK_FILE       equ 1
SINK_OUT        equ 2

; COM slot: a method of the object in rcx
%macro COM 1
  mov rax, [rcx]
  call [rax + %1 * 8]
%endmacro
; RELEASE variable
%macro RELEASE 1
  mov rcx, [%1]
  test rcx, rcx
  jz %%none
  and qword [%1], 0
  COM 2
%%none:
%endmacro

section .rdata
align 16
f_half:      dd 0.5, 0.5, 0.5, 0.5
f_two:       dd 0.70710678, 0.70710678, 0.70710678, 0.70710678
f_24bit:     dd 1.1920929e-7, 1.1920929e-7, 1.1920929e-7, 1.1920929e-7 ; 2^-23
f_2m24:      dd 5.9604645e-8                      ; 2^-24
f_16:        dd 32768.0, -32768.0, 32767.0        ; 16 bits: a whole one, the lowest, the highest
f_24:        dd 8388608.0, -8388608.0, 8388607.0
mxcsr_ours:  dd 0x9fc0                            ; no traps, denormals are 0
align 8
d_beta2:     dq 14.0625                           ; the Kaiser window's (beta / 2) squared: 7.5
d_one:       dq 1.0
d_tiny:      dq 1.0e-10
d_pi:        dq 3.14159265358979324
d_half:      dq 24.0                              ; TAPS / 2
d_phases:    dq 0.00390625                        ; 1 / PHASES
d_cut:       dq 0.955                             ; the filter's middle, a part of half the lower rate
d_steer:     dq -8589934592.0                     ; -2^32 / 0.5 s
d_steer_up:  dq -268435456.0                      ; -2^32 / (2 LOWS)
d_trim_hi:   dq 214748364.0                       ; 5 %
d_trim_lo:   dq -214748364.0

clsid_enum:  dd 0xbcde0395
             dw 0xe52f, 0x467c
             db 0x8e, 0x3d, 0xc4, 0x57, 0x92, 0x91, 0x69, 0x2e
iid_enum:    dd 0xa95664d2
             dw 0x9614, 0x4f35
             db 0xa7, 0x46, 0xde, 0x8d, 0xb6, 0x36, 0x17, 0xe6
iid_client3: dd 0x7ed4ee07
             dw 0x8e67, 0x4cd4
             db 0x8c, 0x1a, 0x2b, 0x7a, 0x59, 0x87, 0xad, 0x42
iid_render:  dd 0xf294acfc
             dw 0x3146, 0x4483
             db 0xa7, 0xbf, 0xad, 0xdc, 0xa7, 0xc2, 0x60, 0xe2
iid_unknown: dd 0
             dw 0, 0
             db 0xc0, 0, 0, 0, 0, 0, 0, 0x46
iid_acb:     dd 0xa27003cf
             dw 0x2354, 0x4f2a
             db 0x8d, 0x6a, 0xab, 0x7c, 0xff, 0x15, 0x43, 0x7e
iid_notify:  dd 0x7991eec9
             dw 0x7e89, 0x4d85
             db 0x83, 0x90, 0x6c, 0x70, 0x3c, 0xec, 0x60, 0xc0

s_ole:       db "ole32.dll", 0
s_rtwq:      db "rtworkq.dll", 0
ole_names:   db "CoInitializeEx", 0, "CoCreateInstance", 0, "CoTaskMemFree", 0, 0
rt_names:    db "RtwqStartup", 0, "RtwqLockSharedWorkQueue", 0, "RtwqCreateAsyncResult", 0
             db "RtwqPutWaitingWorkItem", 0, "RtwqUnlockWorkQueue", 0, "RtwqShutdown", 0, 0
align 2
w_class:     dw 'P', 'r', 'o', ' ', 'A', 'u', 'd', 'i', 'o', 0

; the exclusive mode's formats, the best first: a sample's bits in memory, how many of them count, 1:
; said in the long form (0: some drivers know only the old one)
x_forms:     db 24, 24, 1,  32, 24, 1,  32, 32, 1,  16, 16, 1,  16, 16, 0,  0

; --sound's words
words:       db "none", 0
             db "auto", 0
             db "mute", 0
             db "exclusive", 0
             db "exclusive,mute", 0
             db 0

s_snd:       db "b2r: sound: ", 0
s_hz:        db " Hz, ", 0
s_ch:        db " channels, a period of ", 0
s_us:        db " us", 0
s_alone:     db ", for this program alone", 0
s_noalone:   db " (not in the exclusive mode: 0x", 0
s_noalone2:  db ")", 0
s_nodev:     db "no output (0x", 0
s_nodev2:    db "); one that comes later is taken", 0
s_noway:     db "no way to Windows' outputs: ole32.dll or rtworkq.dll isn't there", 0
s_nofile:    db "can't write ", 0
s_gaps:      db " gaps, ", 0
s_slower:    db " periods played slower, the margin is ", 0

section .data
align 8
cb_vtbl:     ADDRS cb_qi, com_ref, com_ref, cb_params, cb_invoke
nt_vtbl:     ADDRS nt_qi, com_ref, com_ref, nt_ok, nt_ok, nt_ok, nt_default, nt_ok
cb_obj:      ADDRS cb_vtbl
nt_obj:      ADDRS nt_vtbl
margin:      dd MARGIN_US                         ; the ring's margin now, us
rested:      dd MARGIN_REST                       ; periods since it last grew
spf:         dd 2                                 ; the board's samples a frame, its rate
rate:        dd 48000
; the exclusive mode's format, a WAVEFORMATEXTENSIBLE: two channels of integers
x_fmt:       dw 0xfffe, 2
             dd 0, 0
             dw 0, 0, 22, 0
             dd 3                                 ; SPEAKER_FRONT_LEFT, _RIGHT
             dd 1
             dw 0, 0x10
             db 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71

section .bss
alignb 16
ring_ptr:    array RING * 16
coef_ptr:    array ((PHASES + 1) * TAPS) * 4
alignb 64
hist:        resb 2 * TAPS * 16                   ; the last TAPS frames, twice, so in one piece from
                                                  ; any of them on
gainv:       resd 4                               ; the volume: left, right, left, right, / 2^23
fr:          resd 4                               ; a frame's samples as they come
frn:         resd 1
sink:        resd 1
g_snd_out:   resd 1                               ; 1: it goes to Windows, so the run is on the host's time
g_snd_trim:  resd 1                               ; the board's sample clocks: this much faster, / 2^32
mute:        resd 1
excl:        resd 1                               ; 1: in the exclusive mode, where it can be had
; between the two sides: each word is written by one of them
r_put:       resd 1                               ; frames put into the ring (the pushing side)
r_get:       resd 1                               ; frames taken from it (the queue's thread)
g_snd_playing: resd 1                             ; the board's channel runs
low:         resd 1                               ; the ring's lowest level after a period, over LOWS of
lown:        resd 1                               ;   them; how often it was told
target:      resd 1                               ; what that is to be: the margin in frames
; the pushing side's
lown_seen:   resd 1
same:        resd 1                               ; 1: the rates are equal
c_dev:       resd 1                               ; the filter's: the output's rate, the board's
c_gst:       resd 1
hi:          resd 1                               ; the newest frame in hist
alignb 8
rt:          resq 1                               ; the next frame's time after hist's middle, and a
step:        resq 1                               ;   frame's, in the board's frames (32.32)
steer_k:     resq 1                               ; g_snd_trim for a frame too many
; the queue's thread's
low_min:     resd 1
low_k:       resd 1
r_play:      resd 1                               ; 1: it plays; 0: it waits for the ring to fill,
gapped:      resd 1                               ;   1: after a gap
runouts:     resd 1                               ; gaps, and periods made of less than one
slower:      resd 1
level:       resd 1                               ; frames the output's buffer is filled up to, and at
level0:      resd 1                               ;   first
ontime:      resd 1                               ; events since one was late
good:        resd 1                               ; periods since the ring last held too little, and its
floor:       resd 1                               ;   lowest level in them
qpc_last:    resq 1
qpc_late:    resq 1                               ; an event this long after the last one was late
; the output
d_rate:      resd 1                               ; its rate; 0: there is none
d_ch:        resd 1                               ; its channels, and which are behind: left, right (-1:
d_rl:        resd 1                               ;   none)
d_rr:        resd 1
d_period:    resd 1
d_bufn:      resd 1
d_err:       resd 1
d_usual:     resd 1                               ; 1: with the engine's usual period
d_excl:      resd 1                               ; 1: it is an exclusive one, and a sample's bytes there
d_form:      resd 1                               ;   (0: the shared one's floats)
x_err:       resd 1                               ; why it is none
changed:     resd 1                               ; 1: open the output anew
started:     resd 1
stopping:    resd 1
quit:        resd 1
quiet_s:     resd 1                               ; seconds: without a sound, without an output (or
look_s:      resd 1                               ;   without an event of its), the events until then
events:      resd 1
events_seen: resd 1
rt_task:     resd 1
rt_queue:    resd 1
alignb 8
rt_key:      resq 1
enum:        resq 1
device:      resq 1
client:      resq 1
rclient:     resq 1
result:      resq 1
ev_buf:      resq 1                               ; the output's event; to this module's thread; from it,
ev_mgr:      resq 1                               ;   the first time; the queue's thread has stopped
ev_ready:    resq 1
ev_idle:     resq 1
h_mgr:       resq 1
f_coinit:    resq 1                               ; ole_names, rt_names
f_create:    resq 1
f_free:      resq 1
f_rtstart:   resq 1
f_rtlock:    resq 1
f_rtresult:  resq 1
f_rtput:     resq 1
f_rtunlock:  resq 1
f_rtstop:    resq 1
; the file's
wav_name:    resq 1
wav_h:       resq 1
wav_n:       resd 1                               ; its number, its bytes, the ones in wbuf
wav_bytes:   resd 1
wbufn:       resd 1
wrote:       resd 1
namebuf:     resb 280
hdr:         resb 44
wbuf_ptr:    array WAVB
xbuf_ptr:    array XFRAMES * 2 * 4                ; the exclusive mode's period, not yet integers

section .text

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The board's side (under the device lock)
; ════════════════════════════════════════════════════════════════════════════════════════════════

; void snd_format(u32 Hz ecx, u32 samples a frame edx): what comes from here on
snd_format:
  cmp ecx, [rate]
  jne .new
  cmp edx, [spf]
  je .ret
.new:
  mov [rate], ecx
  mov [spf], edx
  xorps xmm0, xmm0
  movaps [fr], xmm0
  and dword [frn], 0
  cmp dword [sink], SINK_FILE
  je wav_end
.ret:
  ret

; void snd_gain(float left xmm0, float right xmm1).  (Its caller has MXCSR in order: sys/aso.asm gains.)
snd_gain:
  unpcklps xmm0, xmm1
  movlhps xmm0, xmm0
  mulps xmm0, [f_24bit]
  movaps [gainv], xmm0
  ret

; void snd_running(u32 ecx): the board's channel runs (1), or has stopped
snd_running:
  mov [g_snd_playing], ecx
  test ecx, ecx
  jz .stopped
  mov eax, [lown]                                 ; (what was told before is over)
  mov [lown_seen], eax
  cmp dword [sink], SINK_OUT
  jne .ret
  and dword [quiet_s], 0
  cmp dword [started], 0
  jne .ret
  mov rcx, [ev_mgr]
  jmp SetEvent
.stopped:
  mov dword [g_snd_trim], 0
.ret:
  ret

; void snd_words(u32 *samples rcx, u32 how many edx): the board's, 24 bits each in a word.  A CPU's thread
; may come with its guest's rounding and flags in MXCSR (r4k/r4kfpu.asm): they are kept.
snd_words:
  cmp dword [sink], SINK_FILE
  jb .ret
  je wav_words
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  stmxcsr [rsp + 32]
  ldmxcsr [mxcsr_ours]
  mov rsi, rcx
  mov edi, edx
  mov eax, [d_rate]
  test eax, eax
  jz .out                                         ; (no output)
  mov ecx, [rate]
  test ecx, ecx
  jz .out
  cmp eax, [c_dev]
  jne .filter
  cmp ecx, [c_gst]
  je .word
.filter:
  call make_filter
.word:
  test edi, edi
  jz .steer
  dec edi
  mov eax, [rsi]
  add rsi, 4
  shl eax, 8
  sar eax, 8
  mov ecx, [frn]
  lea rdx, [fr]
  mov [rdx + rcx*4], eax
  inc ecx
  mov [frn], ecx
  cmp ecx, [spf]
  jb .word
  and dword [frn], 0
  cmp ecx, 1
  jne .frame
  mov [rdx + 4], eax                              ; (one sample: on both sides)
.frame:
  cvtdq2ps xmm0, [fr]
  mulps xmm0, [gainv]
  call frame_in
  jmp .word
.steer:                                           ; the ring's level has been told: the clocks after it
  mov eax, [lown]
  cmp eax, [lown_seen]
  je .out
  mov [lown_seen], eax
  mov eax, [low]
  sub eax, [target]
  cvtsi2sd xmm0, eax
  js .few
  mulsd xmm0, [steer_k]
  jmp .trim
.few:                                             ; too few: half of them by the next time it is told
  cvtsi2sd xmm1, dword [d_period]
  mulsd xmm0, [d_steer_up]
  divsd xmm0, xmm1
.trim:
  minsd xmm0, [d_trim_hi]
  maxsd xmm0, [d_trim_lo]
  cvtsd2si eax, xmm0
  mov [g_snd_trim], eax
.out:
  ldmxcsr [rsp + 32]
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
.ret:
  ret

; frame_in(xmm0 = a frame of the board's): the output's frames that come out of it, into the ring.
; Clobbers rax, rcx, rdx, r8-r11, xmm0-xmm4.
frame_in:
  cmp dword [same], 0
  jne ring_put
  mov eax, [hi]
  inc eax
  xor ecx, ecx
  cmp eax, TAPS
  cmove eax, ecx
  mov [hi], eax
  shl eax, 4
  lea r9, [hist]
  add r9, rax
  movaps [r9], xmm0
  movaps [r9 + TAPS * 16], xmm0
  add r9, 16                                      ; (the oldest of the last TAPS)
  mov r8, [rt]
  mov rax, 1 << 32
  sub r8, rax
.next:
  mov rax, r8
  shr rax, 32
  jnz .later
  mov eax, r8d                                    ; where between two frames: a row of coef, and how
  shr eax, 24                                     ; far to the next one
  imul eax, eax, TAPS * 4
  mov r10, [coef_ptr]
  add r10, rax
  mov eax, r8d
  and eax, 0xffffff
  cvtsi2ss xmm4, eax
  mulss xmm4, [f_2m24]
  shufps xmm4, xmm4, 0
  xorps xmm0, xmm0
  xor edx, edx
.tap:
  movaps xmm1, [r10 + rdx]
  movaps xmm2, [r10 + rdx + TAPS * 4]
  subps xmm2, xmm1
  mulps xmm2, xmm4
  addps xmm1, xmm2
  movaps xmm2, xmm1
  shufps xmm2, xmm2, 0x00
  mulps xmm2, [r9 + rdx*4]
  addps xmm0, xmm2
  movaps xmm2, xmm1
  shufps xmm2, xmm2, 0x55
  mulps xmm2, [r9 + rdx*4 + 16]
  addps xmm0, xmm2
  movaps xmm2, xmm1
  shufps xmm2, xmm2, 0xaa
  mulps xmm2, [r9 + rdx*4 + 32]
  addps xmm0, xmm2
  shufps xmm1, xmm1, 0xff
  mulps xmm1, [r9 + rdx*4 + 48]
  addps xmm0, xmm1
  add edx, 16
  cmp edx, TAPS * 4
  jb .tap
  call ring_put
  add r8, [step]
  jmp .next
.later:
  mov [rt], r8
  ret

; ring_put(xmm0 = a frame of the output's).  Clobbers rax, rcx, rdx.
ring_put:
  mov ecx, [r_put]
  mov edx, ecx
  sub edx, [r_get]
  cmp edx, RING
  jae .ret                                        ; (nobody takes them)
  mov eax, ecx
  and eax, RING - 1
  shl eax, 4
  mov rdx, [ring_ptr]
  movaps [rdx + rax], xmm0
  inc ecx
  mov [r_put], ecx
.ret:
  ret

; make_filter(eax = the output's rate, ecx = the board's): the conversion between them
make_filter:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov [c_dev], eax
  mov [c_gst], ecx
  mov ebx, eax
  cvtsi2sd xmm0, ebx                              ; what a frame too many in the ring asks of the
  movsd xmm1, [d_steer]                           ; clocks: gone in half a second
  divsd xmm1, xmm0
  movsd [steer_k], xmm1
  call set_target
  xor eax, eax
  cmp ebx, [c_gst]
  sete al
  mov [same], eax
  mov eax, [c_gst]
  shl rax, 32
  xor edx, edx
  div rbx
  mov [step], rax
  mov rax, 1 << 32
  mov [rt], rax
  xor eax, eax
  lea rdi, [hist]
  mov ecx, 2 * TAPS * 16 / 4
  rep stosd
  cmp dword [same], 0
  jne .out
  movsd xmm0, [d_cut]                             ; the filter's cutoff, a part of half the board's rate
  cvtsi2sd xmm1, ebx
  cvtsi2sd xmm2, dword [c_gst]
  divsd xmm1, xmm2
  minsd xmm1, [d_one]
  mulsd xmm0, xmm1
  movsd [rsp + 40], xmm0
  mov rdi, [coef_ptr]
  xor esi, esi                                    ; the row: how far between two frames
.row:
  xor ebx, ebx
  xorpd xmm5, xmm5                                ; (its sum)
.tap:
  cvtsi2sd xmm3, esi                              ; the tap's distance from there, in frames
  mulsd xmm3, [d_phases]
  lea eax, [rbx - (TAPS / 2 - 1)]
  cvtsi2sd xmm0, eax
  subsd xmm0, xmm3
  movsd xmm1, [d_one]                             ; the window: 1 - (distance / 24)^2, and Bessel's I0
  movapd xmm2, xmm0                               ; of beta times its root, by its series
  divsd xmm2, [d_half]
  mulsd xmm2, xmm2
  subsd xmm1, xmm2
  xorpd xmm2, xmm2
  maxsd xmm1, xmm2
  mulsd xmm1, [d_beta2]
  movsd xmm2, [d_one]                             ; the term, the sum
  movapd xmm3, xmm2
  mov ecx, 1
.series:
  cvtsi2sd xmm4, ecx
  mulsd xmm2, xmm1
  divsd xmm2, xmm4
  divsd xmm2, xmm4
  addsd xmm3, xmm2
  inc ecx
  cmp ecx, 40
  je .window
  comisd xmm2, [d_tiny]
  ja .series
.window:
  movapd xmm1, xmm0                               ; the sinc: sin(pi c d) / (pi d), or c in its middle
  movsd xmm2, [rsp + 40]
  mulsd xmm1, xmm1
  comisd xmm1, [d_tiny]
  jb .sinc
  mulsd xmm0, [d_pi]
  mulsd xmm2, xmm0
  movsd [rsp + 32], xmm2
  fld qword [rsp + 32]
  fsin
  fstp qword [rsp + 32]
  movsd xmm2, [rsp + 32]
  divsd xmm2, xmm0
.sinc:
  mulsd xmm2, xmm3
  addsd xmm5, xmm2
  cvtsd2ss xmm2, xmm2
  movss [rdi + rbx*4], xmm2
  inc ebx
  cmp ebx, TAPS
  jb .tap
  movsd xmm0, [d_one]                             ; (each row's sum is 1)
  divsd xmm0, xmm5
  cvtsd2ss xmm0, xmm0
  shufps xmm0, xmm0, 0
  xor ebx, ebx
.scale:
  movaps xmm1, [rdi + rbx*4]
  mulps xmm1, xmm0
  movaps [rdi + rbx*4], xmm1
  add ebx, 4
  cmp ebx, TAPS
  jb .scale
  add rdi, TAPS * 4
  inc esi
  cmp esi, PHASES
  jbe .row
.out:
  BACK 48, rbx, rsi, rdi

; set_target(): the margin in the output's frames.  Clobbers rax, rcx, rdx.
set_target:
  mov eax, [margin]
  mov ecx, [d_rate]
  imul rax, rcx
  xor edx, edx
  mov ecx, 1000000
  div rcx
  mov [target], eax
  ret

; ── the file ────────────────────────────────────────────────────────────────────────────────────

; wav_words(rcx = the samples, edx = how many)
wav_words:
  push rbx
  push rsi
  push rdi
  sub rsp, 64
  mov rsi, rcx
  mov ebx, edx
  cmp qword [wav_h], 0
  jne .open
  test edx, edx
  jz .out
  call wav_begin
  cmp qword [wav_h], 0
  je .out
.open:
  mov edi, [wbufn]
  mov rdx, [wbuf_ptr]
.word:
  test ebx, ebx
  jz .kept
  dec ebx
  mov eax, [rsi]
  add rsi, 4
  mov [rdx + rdi], ax                             ; 24 bits, the low byte first
  shr eax, 16
  mov [rdx + rdi + 2], al
  add edi, 3
  cmp edi, WAVB
  jb .word
  mov [wbufn], edi
  call wav_flush
  xor edi, edi
  mov rdx, [wbuf_ptr]
  jmp .word
.kept:
  mov [wbufn], edi
.out:
  BACK 64, rbx, rsi, rdi

; wav_flush(): the buffer into the file
wav_flush:
  sub rsp, 56
  mov r8d, [wbufn]
  test r8d, r8d
  jz .out
  add [wav_bytes], r8d
  mov rcx, [wav_h]
  mov rdx, [wbuf_ptr]
  lea r9, [wrote]
  mov qword [rsp + 32], 0
  call WriteFile
  and dword [wbufn], 0
.out:
  add rsp, 56
  ret

; wav_begin(): the next file: its name, and a header whose sizes come at its end
wav_begin:
  push rsi
  push rdi
  sub rsp, 72
  inc dword [wav_n]
  mov rsi, [wav_name]
  lea rdi, [namebuf]
  xor ecx, ecx
  xor edx, edx                                    ; (the last '.')
.len:
  mov al, [rsi + rcx]
  test al, al
  jz .end
  cmp al, '.'
  cmove edx, ecx
  cmp al, '\'
  je .folder
  cmp al, '/'
  jne .name
.folder:
  xor edx, edx
.name:
  inc ecx
  cmp ecx, 260
  jb .len
.end:
  test edx, edx
  cmovz edx, ecx
  mov r8d, ecx
  mov ecx, edx
  rep movsb                                       ; the name up to it, "-2", the rest
  mov eax, [wav_n]
  cmp eax, 1
  je .rest
  mov byte [rdi], '-'
  inc rdi
  mov r9d, 10
  xor r11d, r11d
.digit:
  xor edx, edx
  div r9d
  add edx, '0'
  mov [rsp + 40 + r11], dl
  inc r11d
  test eax, eax
  jnz .digit
.back:
  dec r11d
  mov al, [rsp + 40 + r11]
  stosb
  test r11d, r11d
  jnz .back
.rest:
  mov al, [rsi]
  inc rsi
  stosb
  test al, al
  jnz .rest
  lea rcx, [namebuf]
  mov edx, 0x40000000                             ; GENERIC_WRITE
  mov r8d, 1                                      ; (others may read it)
  xor r9d, r9d
  mov dword [rsp + 32], 2                         ; CREATE_ALWAYS
  mov dword [rsp + 40], 0x80
  mov qword [rsp + 48], 0
  call CreateFileA
  cmp rax, -1
  jne .made
  lea rcx, [s_snd]
  call log_str
  lea rcx, [s_nofile]
  call log_str
  lea rcx, [namebuf]
  call log_str
  call log_nl
  call log_flush
  mov dword [sink], SINK_NONE
  jmp .out
.made:
  mov [wav_h], rax
  and dword [wav_bytes], 0
  and dword [wbufn], 0
  call wav_header
.out:
  add rsp, 72
  pop rdi
  pop rsi
  ret

; wav_header(): the 44 bytes at its start, for wav_bytes of samples
wav_header:
  sub rsp, 56
  lea rcx, [hdr]
  mov dword [rcx], 'RIFF'
  mov eax, [wav_bytes]
  mov [rcx + 40], eax
  add eax, 36
  mov [rcx + 4], eax
  mov dword [rcx + 8], 'WAVE'
  mov dword [rcx + 12], 'fmt '
  mov dword [rcx + 16], 16
  mov word [rcx + 20], 1                          ; PCM
  mov eax, [spf]
  mov [rcx + 22], ax
  lea eax, [rax*2 + rax]
  mov [rcx + 32], ax                              ; bytes a frame
  mov edx, [rate]
  mov [rcx + 24], edx
  imul eax, edx
  mov [rcx + 28], eax
  mov word [rcx + 34], 24
  mov dword [rcx + 36], 'data'
  mov rcx, [wav_h]
  lea rdx, [hdr]
  mov r8d, 44
  lea r9, [wrote]
  mov qword [rsp + 32], 0
  call WriteFile
  add rsp, 56
  ret

; wav_end(): the file is done.  (Its header has the format as it was, only the sizes are new.)
wav_end:
  sub rsp, 56
  cmp qword [wav_h], 0
  je .out
  call wav_flush
  mov eax, [wav_bytes]
  mov [hdr + 40], eax
  add eax, 36
  mov [hdr + 4], eax
  mov rcx, [wav_h]
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call SetFilePointer
  mov rcx, [wav_h]
  lea rdx, [hdr]
  mov r8d, 44
  lea r9, [wrote]
  mov qword [rsp + 32], 0
  call WriteFile
  mov rcx, [wav_h]
  call CloseHandle
  and qword [wav_h], 0
.out:
  add rsp, 56
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  The queue's thread
; ════════════════════════════════════════════════════════════════════════════════════════════════

; u32 render(): the output has taken a period: the next one.  0, or a call's error.
render:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  sub rsp, 56
  cmp dword [d_excl], 0
  mov ebx, [d_bufn]                               ; (alone: one of the two buffers, whole)
  jne .room
  mov rcx, [client]
  lea rdx, [rsp + 40]
  COM 6                                           ; GetCurrentPadding
  test eax, eax
  js .out
  lea rcx, [rsp + 32]                             ; an event long after the last one: the buffer gets
  call QueryPerformanceCounter                    ; a period more to be safe
  mov rax, [rsp + 32]
  mov rcx, rax
  xchg rcx, [qpc_last]
  test rcx, rcx
  jz .intime
  sub rax, rcx
  cmp rax, [qpc_late]
  jbe .intime
  call more_level
.intime:
  mov ebx, [level]
  sub ebx, [rsp + 40]
  jg .less
  call more_level                                 ; (the engine tells before it takes them: one more
  mov ebx, [level]                                ; period has to be there)
  sub ebx, [rsp + 40]
  jle .none
.less:                                            ; no event late for long: a period less again
  inc dword [ontime]
  cmp dword [ontime], GOODS
  jb .room
  and dword [ontime], 0
  mov eax, [level]
  sub eax, [d_period]
  cmp eax, [level0]
  jb .room
  mov [level], eax
  jmp .none
.room:
  mov rcx, [rclient]
  mov edx, ebx
  lea r8, [rsp + 32]
  COM 3                                           ; GetBuffer
  test eax, eax
  js .out
  mov r12d, [r_get]
  mov esi, [r_put]
  sub esi, r12d                                   ; what there is
  mov r13d, SILENT
  cmp dword [r_play], 0
  jne .plays
  mov eax, ebx                                    ; it begins once a period and the margin are there,
  add eax, [target]                               ; or with what there is when no more will come
  mov ecx, esi
  sub ecx, eax                                    ; (more than that: the output took a while to start)
  cmp dword [g_snd_playing], 0
  jne .enough
  mov eax, 1
.enough:
  cmp esi, eax
  jb .release
  mov dword [r_play], 1
.skip:                                            ; what is too many is left out: silence, or after a
  test ecx, ecx                                   ; gap anything (the sound has a jump there anyway)
  jle .plays
  cmp dword [gapped], 0
  jne .leave
  mov eax, r12d
  and eax, RING - 1
  shl eax, 4
  mov rdx, [ring_ptr]
  xorps xmm0, xmm0
  cmpneqps xmm0, [rdx + rax]
  movmskps eax, xmm0
  test eax, eax
  jnz .plays
.leave:
  inc r12d
  dec esi
  dec ecx
  jmp .skip
.plays:
  and dword [gapped], 0
  xor r13d, r13d
  mov r14d, ebx                                   ; r14d frames are made of esi
  cmp esi, ebx
  jb .short
  mov esi, ebx
.make:
  mov rdi, [rsp + 32]
  cmp dword [d_form], 0
  je .floats
  mov rdi, [xbuf_ptr]
.floats:
  mov ecx, esi                                    ; (rdi to, r12d from, ecx of the ring's, r8d made of
  mov r8d, r14d                                   ; them, ebx in all)
  call frames_out
  mov [r_get], r12d
  cmp dword [d_form], 0
  je .made
  mov rsi, [xbuf_ptr]
  mov rdi, [rsp + 32]
  lea ecx, [rbx*2]
  call ints_out
.made:
  cmp dword [r_play], 0
  je .release
  inc dword [rested]
  mov eax, [r_put]                                ; the ring's level: its lowest over a few periods
  sub eax, r12d
  cmp eax, [low_min]
  jae .higher
  mov [low_min], eax
.higher:
  cmp eax, [floor]
  jae .floor
  mov [floor], eax
.floor:
  inc dword [low_k]
  cmp dword [low_k], LOWS
  jb .release
  mov eax, [low_min]
  mov [low], eax
  inc dword [lown]
  or dword [low_min], -1
  and dword [low_k], 0
  add dword [good], LOWS
  cmp dword [good], GOODS
  jb .release
  and dword [good], 0
  or ecx, -1
  xchg ecx, [floor]
  mov eax, [d_rate]                               ; what was always left, in us
  imul rcx, rcx, 1000000
  xchg rax, rcx
  xor edx, edx
  test ecx, ecx
  jz .release
  div rcx
  cmp rax, SPARE_US
  jb .release
  mov eax, [margin]
  sub eax, MARGIN_STEP
  cmp eax, MARGIN_US
  jb .release
  mov [margin], eax
  call set_target
.release:
  mov rcx, [rclient]
  mov edx, ebx
  mov r8d, r13d
  COM 4                                           ; ReleaseBuffer
  jmp .out
.none:
  xor eax, eax
.out:
  BACK 56, rbx, rsi, rdi, r12, r13, r14
.short:                                           ; the ring holds less than a period
  cmp dword [g_snd_playing], 0
  je .last
  and dword [good], 0
  or dword [floor], -1
  or dword [low_min], -1                          ; (what the clocks go by starts again too)
  and dword [low_k], 0
  cmp dword [rested], MARGIN_REST
  jb .same
  and dword [rested], 0
  mov eax, [margin]
  add eax, MARGIN_STEP
  cmp eax, MARGIN_MAX
  ja .same
  mov [margin], eax
  call set_target
.same:
  lea eax, [rbx + rbx*2]
  shr eax, 2
  cmp esi, eax
  jb .gap
  inc dword [slower]                              ; not much less: the period is made of it
  and dword [low], 0
  inc dword [lown]
  jmp .make
.gap:
  inc dword [runouts]
  mov dword [gapped], 1
.last:                                            ; the last ones, then silence
  and dword [r_play], 0
  mov r14d, esi
  jmp .make

; more_level(): the output's buffer is kept a period fuller, if it is that long
more_level:
  and dword [ontime], 0
  mov eax, [level]
  add eax, [d_period]
  cmp eax, [d_bufn]
  ja .ret
  mov [level], eax
.ret:
  ret

; frames_out(rdi = floats, the output's channels, r12d = the ring's frame, ecx = how many from there on,
; r8d = how many are made of them, as many or more, ebx = how many in all: the rest are silent).  r12d
; goes on.  Clobbers rax, rcx, rdx, rdi, r8-r11, xmm0-xmm2.
frames_out:
  push rsi
  push r13
  push r14
  push r15
  mov r14d, r12d
  add r12d, ecx
  mov r15d, ebx
  sub r15d, r8d                                   ; the silent ones
  mov r9d, [d_ch]
  lea r10, [r9*4]                                 ; a frame's bytes
  xor esi, esi                                    ; the place in them, and a step (32.32): 1, or from
  mov r13, 1 << 32                                ; the first to the last in less
  cmp ecx, r8d
  je .frames
  lea eax, [rcx - 1]
  shl rax, 32
  lea ecx, [r8 - 1]
  xor edx, edx
  div rcx
  mov r13, rax
.frames:
  mov ecx, r8d
  mov r11, [ring_ptr]
  test ecx, ecx
  jz .silence
.frame:
  mov rax, rsi
  shr rax, 32
  add eax, r14d
  and eax, RING - 1
  shl eax, 4
  movaps xmm0, [r11 + rax]
  test esi, esi
  jz .whole
  add eax, 16                                     ; between it and the next one
  and eax, RING * 16 - 1
  movaps xmm1, [r11 + rax]
  subps xmm1, xmm0
  mov eax, esi
  shr eax, 8
  cvtsi2ss xmm2, eax
  mulss xmm2, [f_2m24]
  shufps xmm2, xmm2, 0
  mulps xmm1, xmm2
  addps xmm0, xmm1
.whole:
  add rsi, r13
  cmp dword [mute], 0
  je .heard
  xorps xmm0, xmm0
.heard:
  movhlps xmm1, xmm0                              ; (the two behind)
  cmp r9d, 2
  je .two
  jb .one
  xor eax, eax
.zero:
  and dword [rdi + rax*4], 0
  inc eax
  cmp eax, r9d
  jb .zero
  cmp dword [d_rl], 0
  jl .two
  mov eax, [d_rl]
  movss [rdi + rax*4], xmm1
  shufps xmm1, xmm1, 0x55
  mov eax, [d_rr]
  movss [rdi + rax*4], xmm1
  movlps [rdi], xmm0
  jmp .done
.two:
  mulps xmm1, [f_two]
  addps xmm0, xmm1
  movlps [rdi], xmm0
  jmp .done
.one:
  addps xmm0, xmm1
  movaps xmm1, xmm0
  shufps xmm1, xmm1, 0x55
  addss xmm0, xmm1
  mulss xmm0, [f_half]
  movss [rdi], xmm0
.done:
  add rdi, r10
  dec ecx
  jnz .frame
.silence:
  mov ecx, r15d
  imul ecx, r9d
  xor eax, eax
  rep stosd
  pop r15
  pop r14
  pop r13
  pop rsi
  ret

; ints_out(rsi = floats, rdi = the exclusive mode's integers, ecx = how many): of d_form bytes, 24 of the
; bits counting, or 16.  Clobbers rax, rcx, rsi, rdi, xmm0.
ints_out:
  movss xmm0, [rsi]
  add rsi, 4
  cmp dword [d_form], 3
  jb .two
  mulss xmm0, [f_24]
  maxss xmm0, [f_24 + 4]
  minss xmm0, [f_24 + 8]
  cvtss2si eax, xmm0
  je .three
  shl eax, 8
  stosd
  jmp .next
.three:
  stosw
  shr eax, 16
  stosb
  jmp .next
.two:
  mulss xmm0, [f_16]
  maxss xmm0, [f_16 + 4]
  minss xmm0, [f_16 + 8]
  cvtss2si eax, xmm0
  stosw
.next:
  dec ecx
  jnz ints_out
  ret

; ── the objects it is called through ────────────────────────────────────────────────────────────

com_ref:                                          ; AddRef, Release: they are always there
  mov eax, 1
  ret
nt_ok:
  xor eax, eax
  ret

; HRESULT QueryInterface(this rcx, REFIID rdx, void **r8)
cb_qi:
  lea r9, [iid_acb]
  jmp qi
nt_qi:
  lea r9, [iid_notify]
qi:
  mov rax, [rdx]
  mov r10, [rdx + 8]
  cmp rax, [r9]
  jne .unknown
  cmp r10, [r9 + 8]
  je .yes
.unknown:
  cmp rax, [iid_unknown]
  jne .no
  cmp r10, [iid_unknown + 8]
  jne .no
.yes:
  mov [r8], rcx
  xor eax, eax
  ret
.no:
  mov qword [r8], 0
  mov eax, 0x80004002                             ; E_NOINTERFACE
  ret

; HRESULT GetParameters(this rcx, u32 *flags rdx, u32 *queue r8)
cb_params:
  and dword [rdx], 0
  mov eax, [rt_queue]
  mov [r8], eax
  xor eax, eax
  ret

; HRESULT Invoke(this rcx, IRtwqAsyncResult *rdx): the output's event
cb_invoke:
  sub rsp, 40
  inc dword [events]
  cmp dword [stopping], 0
  jne .stop
  call render
  test eax, eax
  js .broken
  call wait_event
  test eax, eax
  jns .out
.broken:                                          ; (the output has gone)
  mov dword [changed], 1
  mov rcx, [ev_mgr]
  call SetEvent
.stop:
  mov rcx, [ev_idle]
  call SetEvent
.out:
  xor eax, eax
  add rsp, 40
  ret

; u32 wait_event(): the callback, at the output's next event: 0, or the call's error
wait_event:
  sub rsp, 40
  mov rcx, [ev_buf]
  mov edx, 1
  mov r8, [result]
  lea r9, [rt_key]
  call [f_rtput]
  add rsp, 40
  ret

; HRESULT OnDefaultDeviceChanged(this rcx, flow edx, role r8d, name r9): the outputs' (0), for
; everything but calls (0)
nt_default:
  or edx, r8d
  jnz .ret
  sub rsp, 40
  mov dword [changed], 1
  mov rcx, [ev_mgr]
  call SetEvent
  add rsp, 40
.ret:
  xor eax, eax
  ret

; ════════════════════════════════════════════════════════════════════════════════════════════════
;  This module's thread, and the start and the end
; ════════════════════════════════════════════════════════════════════════════════════════════════

mgr:
  push rbx
  sub rsp, 48
  xor ecx, ecx
  xor edx, edx                                    ; COINIT_MULTITHREADED
  call [f_coinit]
  call [f_rtstart]
  mov [d_err], eax
  test eax, eax
  js .fail
  lea rcx, [w_class]
  xor edx, edx
  lea r8, [rt_task]
  lea r9, [rt_queue]
  call [f_rtlock]
  mov [d_err], eax
  test eax, eax
  js .fail
  lea rcx, [clsid_enum]
  xor edx, edx
  mov r8d, 23                                     ; CLSCTX_ALL
  lea r9, [iid_enum]
  lea rax, [enum]
  mov [rsp + 32], rax
  call [f_create]
  mov [d_err], eax
  test eax, eax
  js .fail
  mov rcx, [enum]
  lea rdx, [nt_obj]
  COM 6                                           ; RegisterEndpointNotificationCallback
.open:
  and dword [changed], 0
  mov ecx, 1                                      ; (in the exclusive mode only a question: other
  call out_find                                   ; programs keep the output until the board plays)
  mov rcx, [ev_ready]
  call SetEvent
  jmp .look
.wait:
  mov rcx, [ev_mgr]
  mov edx, 1000
  call WaitForSingleObject
.look:
  cmp dword [quit], 0
  jne .quit
  cmp dword [changed], 0
  jne .again
  cmp dword [d_rate], 0
  je .none
  cmp dword [started], 0
  je .alive
  mov eax, [events]                               ; it runs: do its events come?  (An output that was
  cmp eax, [events_seen]                          ; pulled out has none, and Windows' own word that
  je .none                                        ; there is another one may be missing.)
  mov [events_seen], eax
  and dword [look_s], 0
.alive:
  cmp dword [g_snd_playing], 0
  je .quiet
  and dword [quiet_s], 0
  cmp dword [started], 0
  jne .wait
  cmp qword [client], 0
  jne .start
  xor ecx, ecx
  call out_find
  cmp dword [d_rate], 0
  je .none
.start:
  call out_start
  jmp .wait
.quiet:
  cmp dword [started], 0
  je .wait
  inc dword [quiet_s]
  mov ecx, QUIET_S
  mov eax, QUIET_X
  cmp dword [d_excl], 0
  cmovne ecx, eax
  cmp [quiet_s], ecx
  jb .wait
  call out_stop
  cmp dword [d_excl], 0
  je .wait
  call out_drop
  jmp .wait
.none:                                            ; no output, or a dead one: a look for another
  inc dword [look_s]
  cmp dword [look_s], LOOK_S
  jb .wait
.again:
  and dword [look_s], 0
  call out_close
  jmp .open
.quit:
  call out_close
  mov rcx, [enum]
  lea rdx, [nt_obj]
  COM 7                                           ; UnregisterEndpointNotificationCallback
  RELEASE enum
  mov ecx, [rt_queue]
  call [f_rtunlock]
  call [f_rtstop]
  xor eax, eax
  jmp .out
.fail:
  mov rcx, [ev_ready]
  call SetEvent
  xor eax, eax
.out:
  BACK 48, rbx

; out_find(ecx = 1: in the exclusive mode only ask): the output's stream, in the way asked for, or
; else in the next best
out_find:
  sub rsp, 40
  and dword [d_usual], 0
  call out_open
  test eax, eax
  jns .out
  mov dword [d_usual], 1                          ; (not with the shortest period, say)
  xor ecx, ecx
  call out_open
.out:
  mov [d_err], eax
  add rsp, 40
  ret

; u32 activate(): the device's client: 0, or the call's error
activate:
  sub rsp, 56
  mov rcx, [device]
  lea rdx, [iid_client3]
  mov r8d, 23
  xor r9d, r9d
  lea rax, [client]
  mov [rsp + 32], rax
  COM 3                                           ; Activate
  add rsp, 56
  ret

; u32 out_open(ecx = 1: in the exclusive mode only ask): the default output's stream, not yet running:
; 0, or a call's error
out_open:
  push rbx
  push rsi
  push rdi
  sub rsp, 80
  mov [rsp + 72], ecx
  mov rcx, [enum]
  xor edx, edx                                    ; eRender, eConsole
  xor r8d, r8d
  lea r9, [device]
  COM 4                                           ; GetDefaultAudioEndpoint
  test eax, eax
  js .out
  call activate
  test eax, eax
  js .fail
  and dword [d_excl], 0
  and dword [d_form], 0
  or dword [d_rl], -1
  cmp dword [excl], 0
  je .shared
  mov ecx, [rsp + 72]
  call out_alone
  mov [x_err], eax
  mov ebx, [x_fmt + 4]                            ; (its rate)
  test eax, eax
  js .again
  mov dword [d_ch], 2
  mov dword [d_excl], 1
  cmp dword [rsp + 72], 0
  je .event
  RELEASE client                                  ; (asked: the output is let go)
  RELEASE device
  jmp .known
.again:                                           ; a client whose Initialize has failed is no good
  and dword [d_form], 0
  RELEASE client
  call activate
  test eax, eax
  js .fail
.shared:
  mov rcx, [client]
  lea rdx, [rsp + 48]
  COM 8                                           ; GetMixFormat
  test eax, eax
  js .fail
  mov rsi, [rsp + 48]
  mov edi, AUDCLNT_E_UNSUPPORTED_FORMAT           ; floats: what the engine mixes in
  cmp word [rsi + 14], 32
  jne .format
  movzx eax, word [rsi]
  cmp eax, 3
  je .float
  cmp eax, 0xfffe
  jne .format
  cmp dword [rsi + 24], 3
  jne .format
.float:
  movzx eax, word [rsi + 2]                       ; the channels, and where the two behind are: the
  mov [d_ch], eax                                 ; back ones, else the side ones
  cmp word [rsi], 3
  je .places
  mov eax, [rsi + 20]
  mov ecx, 0x30                                   ; SPEAKER_BACK_LEFT, _RIGHT
  mov edx, eax
  and edx, ecx
  cmp edx, ecx
  je .behind
  mov ecx, 0x600                                  ; SPEAKER_SIDE_LEFT, _RIGHT
  mov edx, eax
  and edx, ecx
  cmp edx, ecx
  jne .places
.behind:
  mov edx, ecx                                    ; (a speaker's place: how many bits below its own)
  neg edx
  and edx, ecx
  dec edx
  and edx, eax
  popcnt edx, edx
  lea eax, [rdx + 1]
  cmp eax, [d_ch]                                 ; (a place the output has no channel for)
  jae .places
  mov [d_rl], edx
  mov [d_rr], eax
.places:
  mov rcx, [client]
  mov rdx, rsi
  lea r8, [rsp + 56]                              ; the usual period, the step, the shortest, the
  lea r9, [rsp + 60]                              ; longest
  lea rax, [rsp + 64]
  mov [rsp + 32], rax
  lea rax, [rsp + 68]
  mov [rsp + 40], rax
  COM 18                                          ; GetSharedModeEnginePeriod
  mov edi, eax
  test eax, eax
  js .format
  mov rcx, [client]
  mov edx, EVENTCALLBACK
  mov r8d, [rsp + 64]
  cmp dword [d_usual], 0
  je .period
  mov r8d, [rsp + 56]
.period:
  mov [d_period], r8d
  mov r9, rsi
  and qword [rsp + 32], 0
  COM 20                                          ; InitializeSharedAudioStream
  mov edi, eax
  test eax, eax
  js .format
  mov ebx, [rsi + 4]                              ; (its rate)
.format:
  mov rcx, rsi
  call [f_free]
  mov eax, edi
  test eax, eax
  js .fail
.event:
  mov rcx, [client]
  mov rdx, [ev_buf]
  COM 13                                          ; SetEventHandle
  test eax, eax
  js .fail
  mov rcx, [client]
  lea rdx, [d_bufn]
  COM 4                                           ; GetBufferSize
  test eax, eax
  js .fail
  mov rcx, [client]
  lea rdx, [iid_render]
  lea r8, [rclient]
  COM 14                                          ; GetService
  test eax, eax
  js .fail
  xor ecx, ecx
  lea rdx, [cb_obj]
  xor r8d, r8d
  lea r9, [result]
  call [f_rtresult]
  test eax, eax
  js .fail
  lea rcx, [rsp + 48]                             ; late: 1.75 periods after the last event
  call QueryPerformanceFrequency
  mov rax, [rsp + 48]
  mov ecx, [d_period]
  imul rax, rcx
  imul rax, rax, 7
  xor edx, edx
  lea rcx, [rbx*4]
  div rcx
  mov [qpc_late], rax
  mov eax, [d_period]
  mov [level], eax
  mov [level0], eax
  and dword [ontime], 0
.known:
  mov [d_rate], ebx                               ; (the board's side may put its frames)
  call set_target
  xor eax, eax
  jmp .out
.fail:
  mov edi, eax
  call out_close
  mov eax, edi
.out:
  BACK 80, rbx, rsi, rdi

; u32 out_alone(ecx = 1: only ask): the client's stream in the exclusive mode, with the device's shortest
; period, in the best of x_forms it takes, at the rate the device is set to: 0, or a call's error.  Its
; period in frames in d_period.
out_alone:
  push rbx
  push rsi
  push rdi
  sub rsp, 80
  mov [rsp + 72], ecx
  mov rcx, [client]
  lea rdx, [rsp + 56]
  COM 8                                           ; GetMixFormat
  test eax, eax
  js .out
  mov rcx, [rsp + 56]
  mov ebx, [rcx + 4]
  call [f_free]
  lea rsi, [x_forms]
  lea rdi, [x_fmt]
.form:
  movzx eax, byte [rsi]
  test eax, eax
  jz .none
  mov [rdi + 4], ebx
  mov [rdi + 14], ax
  mov ecx, eax
  shr ecx, 3
  mov [d_form], ecx
  shl ecx, 1                                      ; (a frame's bytes)
  mov [rdi + 12], cx
  imul ecx, ebx
  mov [rdi + 8], ecx
  movzx eax, byte [rsi + 1]
  mov [rdi + 18], ax
  mov dword [rdi], 0x2fffe                        ; WAVE_FORMAT_EXTENSIBLE, two channels
  mov word [rdi + 16], 22
  cmp byte [rsi + 2], 0
  jne .ask
  mov word [rdi], 1                               ; WAVE_FORMAT_PCM
  mov word [rdi + 16], 0
.ask:
  mov rcx, [client]
  mov edx, EXCLUSIVE
  mov r8, rdi
  xor r9d, r9d
  COM 7                                           ; IsFormatSupported
  test eax, eax
  jz .have
  add rsi, 3
  jmp .form
.none:
  mov eax, AUDCLNT_E_UNSUPPORTED_FORMAT
  jmp .out
.have:
  mov rcx, [client]
  lea rdx, [rsp + 56]
  lea r8, [rsp + 64]
  COM 9                                           ; GetDevicePeriod: the usual one, the shortest, 100 ns
  test eax, eax
  js .out
  mov rax, [rsp + 64]                             ; the shortest in frames
  imul rax, rbx
  add rax, 5000000
  xor edx, edx
  mov ecx, 10000000
  div rcx
  mov [d_period], eax
  cmp eax, XFRAMES
  ja .none
  xor eax, eax
  cmp dword [rsp + 72], 0
  jne .out
  mov esi, 2                                      ; (twice at most)
.init:
  mov rcx, [client]
  mov edx, EXCLUSIVE
  mov r8d, EVENTCALLBACK
  mov r9, [rsp + 64]
  mov [rsp + 32], r9
  mov [rsp + 40], rdi
  and qword [rsp + 48], 0
  COM 3                                           ; Initialize
  cmp eax, AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED
  jne .out
  dec esi
  jz .out
  mov rcx, [client]                               ; the hardware wants another length: it says which,
  lea rdx, [d_period]                             ; and takes that from a new client
  COM 4                                           ; GetBufferSize
  test eax, eax
  js .out
  mov eax, [d_period]
  cmp eax, XFRAMES
  ja .none
  imul rax, rax, 10000000
  mov ecx, ebx
  shr ecx, 1
  add rax, rcx
  xor edx, edx
  mov ecx, ebx
  div rcx
  mov [rsp + 64], rax
  RELEASE client
  call activate
  test eax, eax
  jns .init
.out:
  BACK 80, rbx, rsi, rdi

; out_start(): the stream runs from now on
out_start:
  sub rsp, 40
  mov rcx, [ev_idle]                              ; (what an output that went away has left set)
  xor edx, edx
  call WaitForSingleObject
  and dword [stopping], 0
  and dword [r_play], 0
  and dword [gapped], 0
  or dword [low_min], -1
  and dword [low_k], 0
  and dword [good], 0
  or dword [floor], -1
  and dword [quiet_s], 0
  and dword [look_s], 0
  and qword [qpc_last], 0
  mov dword [started], 1
  cmp dword [d_excl], 0
  je .wait
  mov rcx, [rclient]                              ; (alone: its first buffer has to be there before)
  mov edx, [d_bufn]
  lea r8, [rsp + 32]
  COM 3                                           ; GetBuffer
  test eax, eax
  js .failed
  mov rcx, [rclient]
  mov edx, [d_bufn]
  mov r8d, SILENT
  COM 4                                           ; ReleaseBuffer
.wait:
  call wait_event
  test eax, eax
  js .failed
  mov rcx, [client]
  COM 10                                          ; Start
  test eax, eax
  jns .out
.failed:
  mov dword [changed], 1
.out:
  add rsp, 40
  ret

; out_stop(): it stops, and the callback with it
out_stop:
  sub rsp, 40
  cmp dword [started], 0
  je .out
  mov dword [stopping], 1
  mov rcx, [client]
  COM 11                                          ; Stop
  mov rcx, [ev_buf]
  call SetEvent
  mov rcx, [ev_idle]
  mov edx, 1000
  call WaitForSingleObject
  mov rcx, [client]
  COM 12                                          ; Reset
  and dword [started], 0
  mov eax, [r_put]                                ; (what was left)
  mov [r_get], eax
.out:
  add rsp, 40
  ret

; out_close(): the output is given back, and there is none; out_drop(): only given back
out_close:
  and dword [d_rate], 0
out_drop:
  sub rsp, 40
  call out_stop
  RELEASE result
  RELEASE rclient
  RELEASE client
  RELEASE device
  add rsp, 40
  ret

; load(rcx = a DLL's name, rsi = functions' names, rdi = where to): ZF set: it, or one of them, isn't
; there
load:
  sub rsp, 40
  xor edx, edx
  mov r8d, 0x800                                  ; LOAD_LIBRARY_SEARCH_SYSTEM32
  call LoadLibraryExA
  mov [rsp + 32], rax
  test rax, rax
  jz .out
.name:
  mov rcx, [rsp + 32]
  mov rdx, rsi
  call GetProcAddress
  stosq
  test rax, rax
  jz .out
.skip:
  lodsb
  test al, al
  jnz .skip
  cmp byte [rsi], 0
  jne .name
  test rdi, rdi
.out:
  lea rsp, [rsp + 40]                             ; (ZF stays)
  ret

; u32 snd_open(char *rcx): --sound's word: 1; 0: that is none
snd_open:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rbx, rcx
  lea rsi, [words]                                ; one of the words?
  xor edi, edi
.words:
  xor ecx, ecx
.letter:
  mov al, [rsi + rcx]
  cmp al, [rbx + rcx]
  jne .other
  inc ecx
  test al, al
  jnz .letter
  jmp .word
.other:
  lodsb
  test al, al
  jnz .other
  inc edi
  cmp byte [rsi], 0
  jne .words
  jmp .file
.word:                                            ; none, auto, mute, exclusive, exclusive,mute
  test edi, edi
  jz .yes
  cmp edi, 3
  setae al
  mov [excl], al
  cmp edi, 2
  sete al
  cmp edi, 4
  sete cl
  or al, cl
  mov [mute], al
  mov dword [d_err], 0x80004005                   ; (E_FAIL)
  lea rcx, [s_ole]
  lea rsi, [ole_names]
  lea rdi, [f_coinit]
  call load
  jz .noway
  lea rcx, [s_rtwq]
  lea rsi, [rt_names]
  lea rdi, [f_rtstart]
  call load
  jz .noway
  lea rdi, [ev_buf]
  mov esi, 4
.event:
  xor ecx, ecx
  xor edx, edx
  xor r8d, r8d
  xor r9d, r9d
  call CreateEventA
  stosq
  dec esi
  jnz .event
  xor ecx, ecx
  xor edx, edx
  lea r8, [mgr]
  xor r9d, r9d
  mov dword [rsp + 32], 0
  mov qword [rsp + 40], 0
  call CreateThread
  mov [h_mgr], rax
  test rax, rax
  jz .noway
  mov dword [sink], SINK_OUT
  mov dword [g_snd_out], 1
  mov rcx, [ev_ready]
  mov edx, 5000
  call WaitForSingleObject
  cmp dword [d_rate], 0
  je .no
  lea rcx, [s_snd]
  call log_str
  mov ecx, [d_rate]
  call log_dec
  lea rcx, [s_hz]
  call log_str
  mov ecx, [d_ch]
  call log_dec
  lea rcx, [s_ch]
  call log_str
  mov eax, [d_period]
  imul rax, rax, 1000000
  xor edx, edx
  mov ecx, [d_rate]
  div rcx
  mov ecx, eax
  call log_dec
  lea rcx, [s_us]
  call log_str
  cmp dword [excl], 0
  je .line
  lea rcx, [s_alone]
  cmp dword [d_excl], 0
  jne .how
  lea rcx, [s_noalone]
  call log_str
  mov ecx, [x_err]
  call log_hex32
  lea rcx, [s_noalone2]
.how:
  call log_str
  jmp .line
.noway:
  lea rcx, [s_snd]
  call log_str
  lea rcx, [s_noway]
  call log_str
  jmp .line
.no:
  lea rcx, [s_snd]
  call log_str
  lea rcx, [s_nodev]
  call log_str
  mov ecx, [d_err]
  call log_hex32
  lea rcx, [s_nodev2]
  call log_str
.line:
  call log_nl
  call log_flush
  jmp .yes
.file:                                            ; a file's name, with a point in it (not another word)
  xor ecx, ecx
  xor edx, edx
.char:
  mov al, [rbx + rcx]
  test al, al
  jz .named
  cmp al, '.'
  sete r8b
  or dl, r8b
  inc ecx
  cmp ecx, 260
  jb .char
  xor edx, edx
.named:
  mov eax, edx
  test edx, edx
  jz .out
  mov [wav_name], rbx
  mov dword [sink], SINK_FILE
.yes:
  mov eax, 1
.out:
  BACK 48, rbx, rsi, rdi

; void snd_close(): the run ends: the file's sizes, the output given back
snd_close:
  sub rsp, 40
  cmp dword [sink], SINK_FILE
  jb .out
  ja .output
  mov dword [sink], SINK_NONE
  call wav_end
  jmp .out
.output:
  mov dword [sink], SINK_NONE
  mov dword [quit], 1
  mov rcx, [ev_mgr]
  call SetEvent
  mov rcx, [h_mgr]
  mov edx, 3000
  call WaitForSingleObject
  mov eax, [runouts]
  or eax, [slower]
  jz .out
  lea rcx, [s_snd]
  call log_str
  mov ecx, [runouts]
  call log_dec
  lea rcx, [s_gaps]
  call log_str
  mov ecx, [slower]
  call log_dec
  lea rcx, [s_slower]
  call log_str
  mov ecx, [margin]
  call log_dec
  lea rcx, [s_us]
  call log_str
  call log_nl
.out:
  add rsp, 40
  ret
