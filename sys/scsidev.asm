;
; scsidev.asm - SCSI target devices: disks and CD-ROMs backed by image files
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  Up to 8 targets on each of the IO3 board's two SCSI buses.  A device is an image file the host
;  maps into memory (-D: host/b2r.asm; -R: host/media.asm).  The controller (wd33c93.asm) hands
;  a command descriptor block to sdev_exec, which works out the status byte and the data phase:
;  the direction, and a host buffer (into the image, or a response built here) and its length.
;  The controller then moves the data with the IO board's DMA engine.
;
;  Block sizes.  Disks use 512-byte blocks.  CD-ROMs also start in 512-byte mode, like the drives
;  SGI shipped (SGI's CD volume headers count 512-byte blocks: the IRIX 5.3 CD's whole-volume
;  partition is 1,025,536 blocks of 512).  MODE SELECT can switch a CD-ROM to 2048.
;
;  Commands: TEST UNIT READY, REZERO, REQUEST SENSE, READ(6/10), WRITE(6/10), SEEK(6/10),
;  INQUIRY, MODE SELECT(6), RESERVE/RELEASE, MODE SENSE(6) (pages 1, 3, 4), START STOP UNIT,
;  SEND DIAGNOSTIC, PREVENT ALLOW, READ CAPACITY, VERIFY, SYNCHRONIZE CACHE, READ TOC; a CD-ROM
;  also READ HEADER and two of Toshiba's own, C4h (eject) and C9h (below).  Anything else: CHECK
;  CONDITION, ILLEGAL REQUEST / invalid opcode.  CD-ROMs are read-only (DATA PROTECT on writes).
;  LUNs other than 0 don't exist.  A reset of the bus (sdev_reset) ends a medium's lock and brings
;  the block length back to 512, as SCSI-2 has it, but not its unit attention (GUESS: firmware
;  doesn't need one).
;
;  A CD-ROM drive's medium comes and goes (docs/scsi.md "Removable media").  The drive itself is
;  there from the start, empty or not (IRIX looks for drives once, when it boots).  Empty, it
;  answers NOT READY / medium not present (2 / 3Ah) to what needs a medium; after one goes in, the
;  next command but INQUIRY and REQUEST SENSE is answered UNIT ATTENTION / medium may have changed
;  (6 / 28h), which is SCSI-2's.  The guest ejects with START STOP UNIT's LoEj bit or C4h, unless it
;  locked the medium in (PREVENT ALLOW MEDIUM REMOVAL): then ILLEGAL REQUEST / medium removal
;  prevented (5 / 53h / 02h).  The host puts media in and takes them out with sdev_insert and
;  sdev_eject (host/media.asm).  The block length stays as MODE SELECT left it (GUESS).
;  C9h: IRIX sends it to a Toshiba before it looks for a medium (mediad's act_like_a_cdrom,
;  mount_iso9660) and doesn't look at the answer: accepted, nothing to do.
;
;  Geometry reported in mode page 4 (disks only matter to fx): 8 heads, 64 sectors per track,
;  cylinders = blocks / 512.  Made up; nothing in the boot path checks it.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "cold.inc"                               ; (sys/: shorter instructions)

default rel
bits 64

global sdev_attach, sdev_type, sdev_exec, sdev_out_done, sdev_medium, sdev_insert, sdev_eject, sdev_reset, g_sx
global g_sdev_did
extern irixfix_sniff                              ; (sys/irixfix.asm)

DEV_NONE   equ 0
DEV_DISK   equ 1
DEV_CDROM  equ 2

ST_GOOD    equ 0x00
ST_CHECK   equ 0x02

DIR_NONE   equ 0
DIR_IN     equ 1                                  ; target → initiator (memory)
DIR_OUT    equ 2

struc sdev_t
  .type:   resd 1
  .bsize:  resd 1
  .key:    resb 1       ; sense key, additional sense code / qualifier
  .asc:    resb 1
  .ascq:   resb 1
           resb 1
  .post:   resd 1       ; 1: a MODE SELECT's parameter list is arriving
  .base:   resq 1       ; the image in host memory
  .size:   resq 1       ; bytes
  .flags:  resd 1       ; a CD-ROM drive's medium: SDM_* (sys.inc)
           resd 1
endstruc

; the data phase of the last command
struc sx_t
  .status: resd 1
  .dir:    resd 1
  .len:    resd 1
           resd 1
  .ptr:    resq 1
endstruc

section .bss
alignb 64
devs:      resb 16 * sdev_t_size
g_sx:      resb sx_t_size
g_sdev_did: resd 4                                ; how many commands each kind of device got, by DEV_*
                                                  ; (host/page.asm)
resp:      resb 256                               ; responses built here
outbuf:    resb 256                               ; MODE SELECT parameter lists land here

section .rdata
inq_disk:  db 0x00, 0x00, 0x02, 0x02, 31, 0, 0, 0x00
           db "SEAGATE ", "ST31200N        ", "8648"
inq_cd:    db 0x05, 0x80, 0x02, 0x02, 31, 0, 0, 0x00
           db "TOSHIBA ", "CD-ROM XM-3401TA", "0283"
; the commands that need a medium in the drive, a bit per opcode (00h-7Fh): TEST UNIT READY,
; REZERO, READ(6), WRITE(6), SEEK(6); READ CAPACITY, READ(10), WRITE(10), SEEK(10), VERIFY,
; SYNCHRONIZE CACHE; READ TOC, READ HEADER
align 8, db 0
medium_ops:
  dq (1 << 0x00) | (1 << 0x01) | (1 << 0x08) | (1 << 0x0a) | (1 << 0x0b) | \
     (1 << 0x25) | (1 << 0x28) | (1 << 0x2a) | (1 << 0x2b) | (1 << 0x2f) | (1 << 0x35)
  dq (1 << (0x43 - 0x40)) | (1 << (0x44 - 0x40))

section .text

; rbx = &devs[ctl * 8 + id]   (ecx = ctl, edx = id)
%macro DEV 0
  lea eax, [rcx*8 + rdx]
  and eax, 15
  imul eax, eax, sdev_t_size
  lea rbx, [devs]
  add rbx, rax
%endmacro

; void sdev_attach(u32 ctl ecx, u32 id edx, u32 type r8d, u8 *base r9, u64 size [rsp + 40]):
; before the machine runs.  base 0: a CD-ROM drive with no medium in it
sdev_attach:
  push rbx
  DEV
  mov [rbx + sdev_t.type], r8d
  mov dword [rbx + sdev_t.bsize], 512
  mov [rbx + sdev_t.base], r9
  mov rax, [rsp + 8 + 40]
  mov [rbx + sdev_t.size], rax
  xor eax, eax
  test r9, r9
  jnz .in
  mov eax, SDM_OUT
.in:
  mov [rbx + sdev_t.flags], eax
  pop rbx
  ret

; u32 sdev_type(u32 ctl ecx, u32 id edx)
sdev_type:
  push rbx
  DEV
  mov eax, [rbx + sdev_t.type]
  pop rbx
  ret

; ── a CD-ROM drive's medium, from the host's side (host/media.asm: with the devices held) ───────

; u32 sdev_medium(u32 ctl ecx, u32 id edx): eax = SDM_* (sys.inc)
sdev_medium:
  push rbx
  DEV
  mov eax, [rbx + sdev_t.flags]
  pop rbx
  ret

; void sdev_insert(u32 ctl ecx, u32 id edx, u8 *base r8, u64 size r9): a medium into an empty
; drive.  The guest learns of it by the UNIT ATTENTION its next command gets
sdev_insert:
  push rbx
  DEV
  mov [rbx + sdev_t.base], r8
  mov [rbx + sdev_t.size], r9
  mov eax, [rbx + sdev_t.flags]
  and eax, SDM_LOCK                               ; (a PREVENT sent while it was empty)
  or eax, SDM_NEW
  mov [rbx + sdev_t.flags], eax
  pop rbx
  ret

; u32 sdev_eject(u32 ctl ecx, u32 id edx, u32 force r8d): the medium out of the drive.  eax = 0:
; it is out; 1: the guest has locked it in, and force is 0.  Its memory must stay mapped while the
; controller is in the middle of a transfer from it (wd33c93.asm scsi_paused)
sdev_eject:
  push rbx
  DEV
  mov eax, [rbx + sdev_t.flags]
  test eax, SDM_OUT
  jnz .out                                        ; (empty already)
  test eax, SDM_LOCK
  jz .take
  test r8d, r8d
  jnz .take
  mov eax, 1
  pop rbx
  ret
.take:
  call medium_out
.out:
  xor eax, eax
  pop rbx
  ret

; medium_out(rbx = dev): the drive is empty, unlocked.  Clobbers eax
medium_out:
  xor eax, eax
  mov [rbx + sdev_t.base], rax
  mov [rbx + sdev_t.size], rax
  mov dword [rbx + sdev_t.flags], SDM_OUT
  ret

; void sdev_reset(u32 ctl ecx): the bus was reset (wd33c93.asm scsi_pin_reset).  Its targets are in
; their first state again: nothing locked in, blocks of 512 bytes
sdev_reset:
  and ecx, 1
  imul ecx, ecx, 8 * sdev_t_size
  lea rdx, [devs]
  add rdx, rcx
  mov ecx, 8
.dev:
  mov dword [rdx + sdev_t.bsize], 512
  and dword [rdx + sdev_t.flags], ~SDM_LOCK
  add rdx, sdev_t_size
  dec ecx
  jnz .dev
  ret

; set the data phase: eax = dir, edx = length, r8 = buffer
%macro DATA 0
  mov [g_sx + sx_t.dir], eax
  mov [g_sx + sx_t.len], edx
  mov [g_sx + sx_t.ptr], r8
%endmacro

; check(rbx = dev, al = key, ah = asc): CHECK CONDITION with that sense, no data
check:
  mov [rbx + sdev_t.key], al
  mov [rbx + sdev_t.asc], ah
  mov byte [rbx + sdev_t.ascq], 0
  mov dword [g_sx + sx_t.status], ST_CHECK
  mov dword [g_sx + sx_t.dir], DIR_NONE
  mov dword [g_sx + sx_t.len], 0
  ret

; rax = blocks on the device (rbx = dev)
blocks:
  mov rax, [rbx + sdev_t.size]
  xor edx, edx
  mov ecx, [rbx + sdev_t.bsize]
  div rcx
  ret

; void sdev_exec(u32 ctl ecx, u32 id edx, u32 lun r8d, u8 *cdb r9)
sdev_exec:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, r9
  mov edi, r8d
  DEV
  mov dword [g_sx + sx_t.status], ST_GOOD
  mov dword [g_sx + sx_t.dir], DIR_NONE
  and dword [g_sx + sx_t.len], 0
  and dword [rbx + sdev_t.post], 0
  mov eax, [rbx + sdev_t.type]
  lea rdx, [g_sdev_did]
  inc dword [rdx + rax*4]
  movzx eax, byte [rsi]                           ; opcode
  cmp eax, 0x12
  je .inquiry                                     ; (INQUIRY answers for every LUN)
  test edi, edi
  jnz .badlun
  cmp eax, 0x03
  je .sense
  test dword [rbx + sdev_t.flags], SDM_NEW | SDM_OUT
  jnz .medium                                     ; (a CD-ROM drive, just loaded or empty)
.op:
  cmp eax, 0x08
  je .read6
  cmp eax, 0x0a
  je .write6
  cmp eax, 0x28
  je .read10
  cmp eax, 0x2a
  je .write10
  cmp eax, 0x1a
  je .modesense
  cmp eax, 0x15
  je .modeselect
  cmp eax, 0x25
  je .capacity
  cmp eax, 0x43
  je .toc
  ; the commands that just succeed
  cmp eax, 0x00
  je .good
  cmp eax, 0x01
  je .good
  cmp eax, 0x0b
  je .good
  cmp eax, 0x2b
  je .good
  cmp eax, 0x16
  je .good
  cmp eax, 0x17
  je .good
  cmp eax, 0x1d
  je .good
  cmp eax, 0x2f
  je .good
  cmp eax, 0x35
  je .good
  cmp eax, 0x1b
  je .startstop
  cmp eax, 0x1e
  je .prevent
  cmp dword [rbx + sdev_t.type], DEV_CDROM
  jne .badop
  cmp eax, 0x44
  je .header
  cmp eax, 0xc4
  je .eject
  cmp eax, 0xc9
  je .good
.badop:
  mov ax, 0x2005                                  ; ILLEGAL REQUEST, invalid command opcode
  call check
  jmp .out
.badlun:
  mov ax, 0x2505                                  ; ILLEGAL REQUEST, LUN not supported
  call check
  jmp .out
.good:
  and dword [rbx + sdev_t.key], 0
  jmp .out

  ; a drive whose medium has just gone in, or that has none (eax = the opcode)
.medium:
  test dword [rbx + sdev_t.flags], SDM_NEW
  jz .empty
  and dword [rbx + sdev_t.flags], ~SDM_NEW
  mov ax, 0x2806                                  ; UNIT ATTENTION, medium may have changed
  call check
  jmp .out
.empty:
  cmp eax, 0x80
  jae .op
  lea rcx, [medium_ops]
  bt [rcx], eax
  jnc .op                                         ; (does without one)
  test eax, eax
  jnz .notready
  or dword [rbx + sdev_t.flags], SDM_SEEN         ; TEST UNIT READY: the guest knows now
.notready:
  mov ax, 0x3a02                                  ; NOT READY, medium not present
  call check
  jmp .out

.startstop:                                       ; byte 4: bit 1 LoEj, bit 0 Start
  cmp dword [rbx + sdev_t.type], DEV_CDROM
  jne .good
  mov eax, [rsi + 4]
  and eax, 3
  cmp eax, 2
  je .eject                                       ; LoEj without Start: the medium out
  test eax, eax
  jz .good                                        ; stop
  test dword [rbx + sdev_t.flags], SDM_OUT        ; start, or load
  jnz .notready
  jmp .good
.eject:
  mov eax, [rbx + sdev_t.flags]
  test eax, SDM_OUT
  jnz .good                                       ; (nothing in it)
  test eax, SDM_LOCK
  jnz .locked
  call medium_out
  jmp .good
.locked:
  mov ax, 0x5305                                  ; ILLEGAL REQUEST, medium removal prevented
  call check
  mov byte [rbx + sdev_t.ascq], 2
  jmp .out
.prevent:                                         ; byte 4, bit 0: keep the medium in
  cmp dword [rbx + sdev_t.type], DEV_CDROM
  jne .good
  and dword [rbx + sdev_t.flags], ~SDM_LOCK
  test byte [rsi + 4], 1
  jz .good
  or dword [rbx + sdev_t.flags], SDM_LOCK
  jmp .good

.inquiry:
  lea rdi, [resp]
  lea rsi, [inq_disk]
  cmp dword [rbx + sdev_t.type], DEV_CDROM
  jne .inq
  lea rsi, [inq_cd]
.inq:
  mov ecx, 36
  rep movsb
  test r8d, r8d
  jz .inq_lun0
  mov byte [resp], 0x7f                           ; no such LUN
.inq_lun0:
  mov rsi, r9
  movzx edx, byte [rsi + 4]                       ; allocation length
  cmp edx, 36
  jbe .inq_len
  mov edx, 36
.inq_len:
  mov eax, DIR_IN
  lea r8, [resp]
  DATA
  jmp .out

.sense:
  lea rdi, [resp]
  xor eax, eax
  mov ecx, 18
  rep stosb
  mov byte [resp + 0], 0x70
  mov al, [rbx + sdev_t.key]
  mov [resp + 2], al
  mov byte [resp + 7], 10
  mov al, [rbx + sdev_t.asc]
  mov [resp + 12], al
  mov al, [rbx + sdev_t.ascq]
  mov [resp + 13], al
  and dword [rbx + sdev_t.key], 0                 ; reported: cleared
  movzx edx, byte [rsi + 4]
  test edx, edx
  jnz .s1
  mov edx, 4                                      ; SCSI-1: 0 means 4 bytes
.s1:
  cmp edx, 18
  jbe .s2
  mov edx, 18
.s2:
  mov eax, DIR_IN
  lea r8, [resp]
  DATA
  jmp .out

.read6:
  movzx eax, byte [rsi + 1]
  and eax, 0x1f
  shl eax, 16
  movzx ecx, byte [rsi + 2]
  shl ecx, 8
  or eax, ecx
  movzx ecx, byte [rsi + 3]
  or eax, ecx                                     ; LBA
  movzx edx, byte [rsi + 4]
  test edx, edx
  jnz .rw_in
  mov edx, 256
  jmp .rw_in
.read10:
  mov eax, [rsi + 2]
  bswap eax
  movzx edx, word [rsi + 7]
  xchg dl, dh
  jmp .rw_in
.write6:
  movzx eax, byte [rsi + 1]
  and eax, 0x1f
  shl eax, 16
  movzx ecx, byte [rsi + 2]
  shl ecx, 8
  or eax, ecx
  movzx ecx, byte [rsi + 3]
  or eax, ecx
  movzx edx, byte [rsi + 4]
  test edx, edx
  jnz .rw_out
  mov edx, 256
  jmp .rw_out
.write10:
  mov eax, [rsi + 2]
  bswap eax
  movzx edx, word [rsi + 7]
  xchg dl, dh
  jmp .rw_out

.rw_in:                                           ; eax = LBA, edx = blocks
  mov edi, DIR_IN
  jmp .rw
.rw_out:
  mov edi, DIR_OUT
  cmp dword [rbx + sdev_t.type], DEV_CDROM
  jne .rw
  mov ax, 0x2707                                  ; DATA PROTECT, write protected
  call check
  jmp .out
.rw:
  mov r10d, eax
  mov r11d, edx
  call blocks                                     ; rax = blocks on the device
  mov rcx, r10
  add rcx, r11
  cmp rcx, rax
  jbe .inrange
  mov ax, 0x2105                                  ; ILLEGAL REQUEST, LBA out of range
  call check
  jmp .out
.inrange:
  mov ecx, [rbx + sdev_t.bsize]
  mov rax, r10
  mul rcx
  mov r8, [rbx + sdev_t.base]
  add r8, rax
  mov eax, r11d
  imul eax, ecx
  mov edx, eax
  mov eax, edi
  DATA
  cmp edi, DIR_IN                                 ; a read: the IRIX fixes look for kernel
  jne .rw_done                                    ; images' headers (sys/irixfix.asm)
  mov rcx, r8
  call irixfix_sniff                              ; (edx = the length)
.rw_done:
  and dword [rbx + sdev_t.key], 0
  jmp .out

.capacity:
  call blocks
  dec eax
  bswap eax
  mov [resp], eax
  mov eax, [rbx + sdev_t.bsize]
  bswap eax
  mov [resp + 4], eax
  mov eax, DIR_IN
  mov edx, 8
  lea r8, [resp]
  DATA
  jmp .out

.modesense:
  lea rdi, [resp]
  push rsi
  xor eax, eax
  mov ecx, 128
  rep stosb
  pop rsi
  mov byte [resp + 3], 8                          ; block descriptor length
  cmp dword [rbx + sdev_t.type], DEV_CDROM
  jne .ms_rw
  mov byte [resp + 2], 0x80                       ; write protected
.ms_rw:
  call blocks
  cmp rax, 0xffffff
  jbe .ms_n
  mov eax, 0xffffff
.ms_n:
  bswap eax
  mov [resp + 4], eax                             ; density 0, number of blocks
  mov byte [resp + 4], 0
  mov eax, [rbx + sdev_t.bsize]
  bswap eax
  mov [resp + 8], eax                             ; reserved 0, block length
  mov byte [resp + 8], 0
  lea rdi, [resp + 12]                            ; the pages
  movzx ecx, byte [rsi + 2]
  and ecx, 0x3f
  cmp ecx, 0x3f
  je .ms_p1
  cmp ecx, 1
  je .ms_p1
  cmp ecx, 3
  je .ms_p3
  cmp ecx, 4
  je .ms_p4
  jmp .ms_done
.ms_p1:                                           ; read-write error recovery
  mov byte [rdi], 0x01
  mov byte [rdi + 1], 10
  add rdi, 12
  cmp ecx, 0x3f
  jne .ms_done
.ms_p3:                                           ; format device
  mov byte [rdi], 0x03
  mov byte [rdi + 1], 22
  mov word [rdi + 10], 0x4000                     ; 64 sectors per track (BE 0x0040)
  mov eax, [rbx + sdev_t.bsize]
  xchg al, ah
  mov [rdi + 12], ax                              ; bytes per sector
  add rdi, 24
  cmp ecx, 0x3f
  jne .ms_done
.ms_p4:                                           ; rigid disk geometry
  mov byte [rdi], 0x04
  mov byte [rdi + 1], 22
  push rcx
  call blocks
  shr rax, 9                                      ; cylinders = blocks / (8 * 64)
  mov ecx, eax
  shr ecx, 16
  mov [rdi + 2], cl
  mov [rdi + 3], ah
  mov [rdi + 4], al
  mov byte [rdi + 5], 8                           ; heads
  pop rcx
  add rdi, 24
.ms_done:
  lea rax, [resp]
  sub rdi, rax
  mov edx, edi                                    ; total length
  lea eax, [rdx - 1]
  mov [resp], al                                  ; mode data length
  mov rsi, r9
  movzx eax, byte [rsi + 4]                       ; allocation length
  cmp edx, eax
  jbe .ms_len
  mov edx, eax
.ms_len:
  mov eax, DIR_IN
  lea r8, [resp]
  DATA
  jmp .out

.modeselect:                                      ; the parameter list comes in, parsed after
  movzx edx, byte [rsi + 4]
  cmp edx, 255
  jbe .sel
  mov edx, 255
.sel:
  mov dword [rbx + sdev_t.post], 1
  mov eax, DIR_OUT
  lea r8, [outbuf]
  DATA
  jmp .out

.toc:                                             ; one data track at address 0
  lea rdi, [resp]
  xor eax, eax
  mov ecx, 20
  rep stosb
  mov byte [resp + 1], 18                         ; TOC data length (2 descriptors)
  mov byte [resp + 2], 1
  mov byte [resp + 3], 1
  mov byte [resp + 5], 0x14                       ; track 1: data
  mov byte [resp + 6], 1
  mov byte [resp + 13], 0x14                      ; lead-out
  mov byte [resp + 14], 0xaa
  call blocks
  bswap eax
  mov [resp + 16], eax
  mov rsi, r9
  movzx edx, word [rsi + 7]
  xchg dl, dh
  cmp edx, 20
  jbe .toc_len
  mov edx, 20
.toc_len:
  mov eax, DIR_IN
  lea r8, [resp]
  DATA
  jmp .out

.header:                                          ; READ HEADER: data mode 1, and its address
  mov eax, [rsi + 2]
  bswap eax
  mov r10d, eax                                   ; LBA
  call blocks
  cmp r10, rax
  jb .hd_in
  mov ax, 0x2105                                  ; ILLEGAL REQUEST, LBA out of range
  call check
  jmp .out
.hd_in:
  mov dword [resp], 1                             ; CD-ROM data mode 1, reserved
  mov eax, r10d
  test byte [rsi + 1], 2
  jz .hd_lba
  mov eax, [rbx + sdev_t.bsize]                   ; MSF: the 2048-byte sector, 150 after 0:0:0
  mul r10
  shr rax, 11
  add eax, 150
  xor edx, edx
  mov ecx, 75
  div ecx
  mov r10d, edx                                   ; frames
  xor edx, edx
  mov ecx, 60
  div ecx                                         ; eax = minutes, edx = seconds
  shl eax, 16
  shl edx, 8
  or eax, edx
  or eax, r10d
.hd_lba:
  bswap eax
  mov [resp + 4], eax
  movzx edx, word [rsi + 7]
  xchg dl, dh
  cmp edx, 8
  jbe .hd_len
  mov edx, 8
.hd_len:
  mov eax, DIR_IN
  lea r8, [resp]
  DATA
.out:
  BACK 32, rbx, rsi, rdi

; void sdev_out_done(u32 ctl ecx, u32 id edx, u32 bytes r8d): the data-out phase is over
sdev_out_done:
  push rbx
  DEV
  cmp dword [rbx + sdev_t.post], 0
  je .out
  and dword [rbx + sdev_t.post], 0
  cmp r8d, 12
  jb .out
  cmp byte [outbuf + 3], 8
  jb .out                                         ; no block descriptor
  movzx eax, byte [outbuf + 9]                    ; block length, bytes 9-11
  shl eax, 16
  movzx ecx, byte [outbuf + 10]
  shl ecx, 8
  or eax, ecx
  movzx ecx, byte [outbuf + 11]
  or eax, ecx
  cmp dword [rbx + sdev_t.type], DEV_CDROM
  jne .out                                        ; disks stay at 512
  cmp eax, 512
  je .set
  cmp eax, 2048
  jne .out
.set:
  mov [rbx + sdev_t.bsize], eax
.out:
  pop rbx
  ret
