;
; mpg.asm - the RealityEngine's MPG (MP Bus graphics interface), a pipe's board in an MP Bus slot
;
; ════════════════════════════════════════════════════════════════════════════════════════════════
;  This is the front end: all the CPUs see of the board, from the IP15 PROM, the GE8 EEPROM code
;  it runs and sash to the IRIX kernel, gfxinit, the X server and GL programs: the registers, the
;  command FIFO, 3-way transfers, IDMA, ODMA and the GEF interrupt, the retrace interrupt, the VC
;  bus, JTAG, the two EEPROMs.  Behind it, gfx/pipe.asm runs the guest's own CP and GE microcode
;  (translated: gfx/cp.asm, gfx/i860jit.asm) and the raster stream is drawn with Vulkan
;  (gfx/raster.asm, gfx/vk.asm).  Every access can also be recorded in a trace file for the
;  reference model (tools/re/repipe).
;  Present only when the host loads a GE8 EEPROM image (-G GE8prom.u); otherwise slot 12 is
;  empty and the PROM's badaddr probe of 0xb7000000 takes an MP Bus error.
;
;  Two pipes (b2r --pipes 2).  Pipe 0's board is in slot 12 (pa 0x17000000), pipe 1's in slot
;  13 (0x17400000): CONFIRMED in IRIX 5.3's and 6.2's venice_edtinit, which probe the two
;  addresses and make a board of each whose BOARD_ID ends in 0xEE.  Each has everything below of
;  its own, the EEPROMs, the pipe behind the FIFO and the display included; an access finds its
;  pipe by the slot (pa bit 22: PIPE_ENTER).  What the guest programs to tell them apart, the
;  interrupt vectors, the MPG only stores: their high nibbles are 4-8 for pipe 1 where they are
;  9-13 for pipe 0 (CONFIRMED in 5.3's venice_edtinit), and sbcc_send takes any.  So ids 4-7 are
;  no longer those CPUs', and two pipes go with 4 CPUs at most, but for the Onyx, whose pipes are
;  elsewhere (host/b2r.asm PIPES_CPUS, docs/re-pipes.md "The machine").  3-way transfers have one
;  trigger for both pipes: the special writes' halfword says which (mpg_3way).
;
;  Register map: IRIX venice_mpg.h, byte offsets from pa 0x17000000 (project memory
;  "RealityEngine / Venice"; the PROM and kernel use them as below).  Modelled:
;    0x000  BOARD_ID      read 0x000740ee.  The IP15 PROM (0xbfc... ioprom_copy_gfx_eeprom)
;                         takes bits 31:8 as the byte offset of the EEPROM window (0x740) and
;                         the low byte 0xee as "MPG-style EEPROM access".
;    0x004  MPG ID        read 1 (venice_mpg.h MPG_ID_VALUE for an MPG1)
;    0x01c  VCREAD_STATUS read 2 | READ_VALID: FIFO_NOTFULL always (everything completes at
;                         once); READ_VALID from a VCREAD_TRIGGER until the next VCREAD_ADDR
;                         write or RESET.  INFERRED from the RE ide's VC read (ide.diags.IP5.RE
;                         0x496160): it writes VCREAD_ADDR, waits for READ_VALID to clear, writes
;                         VCREAD_TRIGGER, waits for it to set, then reads VCREAD_DATA.  With
;                         READ_VALID held since gfxinit's last read, every RM and DG test hung in
;                         the first wait (2026-11-07).  Whether reading VCREAD_DATA also clears it
;                         is unknown; nothing seen depends on it.
;    0x74c  EEPROM_DATA   read: the GE8 EEPROM byte UBUS_ADDR2[1:0]:ADDR1:ADDR0 in bits 7:0
;    0x758  UBUS_STATUS   read 0x87: bit 7 = JTAG ready (the kernel polls it with no timeout),
;                         bits 2:0 = the GE count jumpers, 7 = 8 GEs (venice_mpg.h: 8 GEs 7,
;                         4 6, 2 5, 1 1), gfx/gfx.inc's GE_GE8.  The kernel tells the CP and
;                         GEs the count (p.hi 01, p.hi 02), and the CP deals work out to them in
;                         turn (.NEXT); X's cp.u can only deal images and copies out to 6, 8 or
;                         12 GEs (tools/re/repipe/cp.c), so one GE won't do.
;    0x2000-0x3fff  the command FIFO: a store to 0x2000 + cmd * 8 is command cmd (10 bits) with
;                   the stored word; data words go to 0x2000 (cmd 0)  -> gfx/pipe.asm
;  The rest are registers that hold what is written, from the RE diagnostics' MPGRegs table
;  (ide.diags.IP5.RE: name, word offset, width, writable mask, reset value, reset mask): a write
;  keeps value & writable mask, a read returns it.  RESET (0x008) written with bit 0 set puts
;  every register to (value & ~reset mask) | (reset value & reset mask), resets the CP and GE
;  and drops the ODMA queue.  Some also act:
;    0x008  RESET              1 bit, keeps its own value
;    0x018  VCREAD_DATA        the VC bus word fetched by the last VCREAD_TRIGGER
;    0x200  ODMA_COUNT         also written by the GE (its reg 0x63; see the ping)
;    0x300-0x310, 0x320  interrupt configs (vector | dst << 8 | enable << 12); RESET clears
;                         the enable bit.  0x300 (VIDEO0) is raised at the vertical retrace,
;                         60 times a second of guest time (mpg_vsync; GUESS: the 1280x1024 VOF's
;                         rate; host -b: the Windows desktop's, mpg_vsync_hz;
;                         the kernel's venice_video_intr reads nothing back from the MPG
;                         but the sequence id (0x800): it wakes the processes waiting for a retrace
;                         sequence id, loads the cursor and colormaps).  The rest (VIDEO1, FIFO
;                         marks) are stored only
;    0x31c  GEF_INTR_CLEAR     the host took the GEF message (see ODMA below)
;    0x500-0x510  FIFO marks, read/write pointers, FIFO_COUNT: the pipe drains every word the
;                         moment it arrives, so FIFO_COUNT reads 0 unless a diagnostic wrote it
;    0x600  3WAY_COUNT     the words a 3-way transfer still has to bring (tw_left).  venice_mpg.h:
;                         "3way count for cxt switch"; IRIX reads it as it takes a pipe from a
;                         process and writes it back with the pipe, so one stopped halfway can go
;                         on (INFERRED; until 2026-12-10 it was only storage here, and the rest of
;                         such a transfer was dropped)
;    0x700/0x704/0x708  VCWRITE_ADDR / VCWRITE_DATA / VCWRITE_FIFO: a VC bus write
;    0x720/0x724  VCREAD_ADDR / VCREAD_TRIGGER (the ADDR write clears READ_VALID, above)
;    0x748/0x750/0x754  JTAG (gfxinit's mpg_jt_*): 0x748 also selects the chain (bits 6:4 |
;                         3:2: RM0-3 0x0/0x4/0x8/0xc, DG 0x10, GE 0x30) and bit 7 shifts one bit
;                         instead of a byte; 0x754 is the TMS path (0x12 = to Shift-DR, 0x13 =
;                         to Shift-IR, 0x14 = stay, 3 = out); a write to 0x750 shifts its byte
;                         (or bit 0) in and reading 0x750 returns what came out (LSB first; a
;                         single bit in bit 7).  The DG chain: every DR scan starts with its
;                         IDCODE 0x01808057 (what venice_dg_present in gfxinit compares the first
;                         32 bits with; without it gfxinit skips the DG2 init and never sets the
;                         board info, so the X server gets a 0x0 screen) and then returns the bits
;                         shifted in (BYPASS-like, GUESS: 32 bits late).  A present RM's chain
;                         (2026-12-12): a DR scan's bits 0x11E5 and 0x11E6 are the board's type,
;                         both 1 an RM5, both 0 an RM4 (g_recfg's rmt: --rmtype), which
;                         gfxinit's venice_bdrev reads after 160 bits of 0x22 into the IR
;                         (CONFIRMED from its code, IRIX 5.3's and 6.2's alike: the bits are
;                         pgoff[0] + 7 and + 8 of a 0x2000-bit scan, pgoff[0] = 0x11DE, and an
;                         RM5 is both set; gfxinfo prints "RM" rm_rev + 4, and texture memory is
;                         0x400000 words, not 0x100000).  Every other bit, and the other chains,
;                         read back what was written (GUESS); until 2026-12-12 the type bits did
;                         too, so an RM4 was whatever gfxinit's buffer held there (its stack).
;    0x740/0x744/0x748  UBUS_ADDR0/1/2: the GE8 EEPROM byte address, a byte each (the PROM
;                         writes a whole byte to ADDR2; only bits 1:0 count, as the diags mask)
;    0x800  VER_RET_SEQ_BUF    also written by the GE (its reg 0x10, all 32 bits; see below)
;  Every other register offset below 0x2000 is plain storage, logged as unknown.
;
;  The VC bus (the DG2 display board's registers) is a 64K-word store, except:
;    0xa130, 0xa230  V_DG_RM_PRESENT_L of XMAP1 / XMAP2: the RM4 boards present.  IRIX 6.2's
;                    kernel (sub_80171550, 0x80171550: CONFIRMED 2026-12-09) reads XMAP1's low
;                    nibble | XMAP2's << 4 and takes 0xEE or 0xBB for one board, 0xEC or 0x73 for
;                    two, 0xE0 for four (else XMAP2's nibble 7, B or E, "illegal RM4 termination",
;                    and XMAP1's, 0 four, 3 or C two, B or E one, "illegal RM4 board count");
;                    the GE8 PROM (its compares at 0x330-0x360) and 5.3's kernel carry the same
;                    (INFERRED: the same immediates and messages).  Here XMAP1 0xE, 0xC or 0 by
;                    the configuration's count (gfx/vof.asm recfg_rms) and XMAP2 0xE.
;    0xa630          read 0xf, 0xa430 read 8: the DG2 Xilinx DONE bits gfxinit checks after
;                    loading each one serially (0xa630 bit 0 vfc, 1 vif, 2 vof, 3 di_ctrl;
;                    0xa430 bit 3 vdrc; venice_read_*_doneProg).  Loads always succeed.
;    0x8000-0x9fff   the DG2 configuration EEPROM, one byte per word in bits 7:0 (GUESS that
;                    this is the whole EEPROM window: venice.h puts the xmaps at 0xa000).
;    0xb100-0xb105   the VOF FPGA (below: a video format's load).
;
;  The DG2 EEPROM holds the video format (VOF) the display runs: the one last written there by
;  /usr/gfx/ucode/dg2prom, which IRIX's installer runs on 1280x1024_60.u (its exit op from IRIX
;  4.0.5H and 5.0 to 6.5.30), or by setmon -x (setmon(1G)).  Both copy a format file's two sections
;  into it byte for byte, changing only the file info's flags (genlock, TTL sync; setmon also sync
;  select: 0xD000, VOF_F_NOSYNC_RED | _BLUE | _ALPHA, by default), under a header (CONFIRMED
;  2026-12-14 from IRIX 6.2's dg2prom and setmon in IDA: vensetmon and venice_set_dg2_eeprom in
;  each).  The PROM and the kernel fall back to a built-in 1280x1024 VOF, the GE8 EEPROM's backup
;  VOF, when the EEPROM is invalid, but gfxinit refuses an invalid one ("DG eeprom contents invalid
;  (id)").  No real DG2 EEPROM has been dumped, so this one holds 1280x1024_60 as the installer
;  writes it, made from that backup VOF (file offset 0x7860, 0x1c20 bytes in Rev 12; its first 16
;  bytes are zero, where the header goes).  The backup VOF's two sections are 1280x1024_60.u's from
;  IRIX 5.2 to 6.5, byte for byte, but for pix_density's row for four RMs: 0 0 0 there, 1 1 1 in
;  that file and in every one of IRIX 6.2's 50 formats.  So the row is set to 1 1 1 (with the
;  backup's row, until 2026-12-14, IRIX ran four RMs in 8-bit RGB and the PROM said "no pixel
;  density will work").
;  The header, as big-endian words, as SGI's venice_set_dg2_eeprom writes it and the kernel's
;  venice_get_dg2_eeprom (0x80178870) checks it:
;    +0  0x00004447   "DG" in the low half (the kernel doesn't check the high half)
;    +4  0x1C18        the size (<= 8192, DG_EEPROM_SIZE): 7192, the most the kernel reads
;    +8  checksum      the byte sum of 16 .. 0x1C18
;    +c  10            the format revision the kernel accepts
;  The rest of the 8 KiB reads erased (0xff).
;  The EEPROM's video format (CONFIRMED 2026-12-07 from the 6.2 kernel's venice_dg2initVof,
;  0x801725d8, and venice_loadsection_dg2_top / _body, 0x80175e88 / 0x8017600c; +0x10 to +0x20
;  2026-12-14 from the writers): +0x10 and +0x14 xpmax and ypmax, the area X manages (venice.h; the
;  writers' -m, by default the format's active width and height; enoughRMs checks them against the
;  RM count: "eeprom VOF too big, using backup VOF"), +0x18 0 (setmon writes 1 when it puts the
;  format in the second place below), +0x1C and +0x20 0, +0x38 the format's top section (0x44 bytes:
;  the pixel clock's and the VIF's registers), +0x7C its body section (0xDA8 bytes: the VOF FPGA's
;  tables, then at +0xD30, so at +0xDAC here, the file info venice_calcframebuffer reads); from
;  +0xE24 a second format for a VS2 (+0xE24 its top section, +0xE68 its body; zeros in the backup
;  VOF).  The two sections are a format file's (gfx/vof.asm vof_body).  With --vof FILE (host) the
;  EEPROM is built so from that file instead (g_vof_body): its width and height, its two sections,
;  zeros to the backup VOF's size.  With --size (g_vof_size) the format is the backup VOF's made over
;  for a size of any kind (vof.asm vof_make), and so it is while the machine runs when a person or a
;  script says how large IRIX's desktop is to be (mpg_size: host/sizeui.asm).  Either way the file info
;  at +0xDAC, if the display takes it (vof.asm vof_fits), is the display's format (vof_set) and its
;  rate the retrace's.  With host -b the rate there, vof_framerate, is the Windows desktop's instead
;  (mpg_vsync_hz): IRIX has the display's rate from this EEPROM.
;
;  A video format's load.  The PROM loads the EEPROM's format into the VOF FPGA as it starts the
;  graphics, and so does the kernel, as it boots and whenever they are started anew: when the X server
;  starts (gfxinit), not at a logout, which only resets it.  Both write the VC bus in the same order
;  (CONFIRMED from recordings of the PROM, IRIX 6.2 and 6.5.22, and from 6.2's kernel,
;  venice_loadsection_dg2_body and 0x80175AA0):
;    0xb100  1, a few times: DG_VOF_STOP, bit 0.  The FPGA stands still.
;    0xb101, 0xb100   the 8,192 edge positions and what goes with them: not looked at
;    then for each vertical state i, 0 to 63:
;      0xb101  i
;      0xb102  a line type, i, and 0xb103 and 0xb104 its length as the format has it, less one (0
;              stays 0), the low byte and the 9th bit; for i under 16.  With bit 7 of 0xb100 set
;              meanwhile the two are word i of the display screen table; for i under 8
;      0xb102  the state's line type, and 0xb105 its number of lines
;    0xb100  0x30 (the PROM), or 0x31 and 0x34 (the kernels): bit 0 is gone, the FPGA runs
;  The display goes with it (since 2026-12-27; it kept the format it started with until then): vof_note
;  keeps the lengths and the numbers of lines as they are written, and at the end vof_loaded looks
;  whether they are the EEPROM's format's.  If they are, that is the display's format from there on, its
;  size with it (gfx/vk.asm disp_format).  setmon -n loads a format that isn't in the EEPROM, to try it:
;  the display stays as it is then.
;
;  The GE8 EEPROM is the host's image file, padded to its 256 KiB with 0xff (erased).  The
;  shipped GE8prom.u has a zero checksum word (header word 2), so a zero is replaced with the
;  sum the PROM checks: the bytes from 0x10 to the end, as unsigned bytes.
;
;  The ping: the PROM, sash and the kernel write ~ODMA_COUNT with privileged-hi 0x08 and read
;  ODMA_COUNT back to see whether the microcode is running.  The textport ucode answers by
;  storing the word to the GE's MPG-side register 0x63 (ODMA word count), which the pipe hands
;  back here (mpg_gef_store).  Before the ucode is loaded the pipe drops commands, so the PROM's
;  first ping fails and it loads the ucode, as on the real board.
;
;  ODMA and the GEF interrupt: how the GE talks to the host.  The GE's MPG-side stores (format
;  0x8000; gfx/pipe.asm -> mpg_gef_store).  The names are the RE diagnostics' (ide.diags.IP5.RE
;  table MPGGEFRegs, {number, width}); what they do is inferred from how ge.u uses them (its
;  routines 0xffe979a8, 0xffe97a38, 0xffe97ad8, 0xffe97b70) and from the kernel:
;    0x62  ODMA Page Table Pointer (26 bits): the host physical address of a list of 32-bit
;          physical page addresses (the kernel's struct venice_odmavec, kmap/rmap/kpcx_out...)
;    0x61  ODMA Offset (26 bits): the byte offset into the first page (the kernel passes
;          kpcx & 0xfff, "offset in page")
;    0x63  ODMA Word Count: count | bit 23 (overrun interrupt enable); the host reads it at 0x200
;    0x60  ODMA Data: the word goes to page[pos >> 12] + (pos & 0xfff), pos += 4 (pos starts at
;          the offset), and the count's low 23 bits go down by one.  It keeps its value (the
;          kernel reads kcomm[0] as the code, and PRINTF characters in the low byte, lbu 3(word)).
;          With the count at 0 the word is dropped; if bit 23 is set the first one dropped sends
;          the ODMA interrupt configured at 0x320 (when enabled) and clears bit 23.  GUESS, from
;          the diagnostics: ODMA "Walk 1's & 0's" polls the count after a transfer, GE_intr has
;          an "ODMA overrun interrupts" test, and without the limit a GE running past its list
;          wrote over low memory.
;    0x50  Host Interrupt (13 bits), laid out like the CPU-side interrupt configs (venice_mpg.h):
;          vector 7:0 | destination CPU 11:8 | enable 12.  Written with enable (0x10d0 for pipe 0)
;          it sends the interrupt: status byte = vector, from Sync Bus source id vector >> 4 (13
;          for pipe 0; IRIX dispatches on that id and hands the handler the status byte, which
;          venice_gef_intr compares with gef_intr_vector)
;    0x10  Retrace Sequence Id: the host reads it at 0x800 (VER_RET_SEQ_BUF), the GE's whole
;          32-bit value (INFERRED, 2026-11-01).  The diagnostics' MPGGEFRegs give the register 8
;          bits (and MPGRegs 0x800 a 13-bit writable mask, kept for CPU writes), but the kernel
;          needs more: venice_video_intr (0x8016EDC8) wakes a process waiting for a swap when
;          0x800, compared unsigned, reaches the 32-bit venice_data.retrace_seqid it counts up
;          and sends with each swap (p.hi 1F).  Kept to 8 bits, every swap from the 256th on
;          slept until its timeout, ~3,100 retraces: ideas, which animates by gettimeofday,
;          leapt from its fifth second to its last frame.
;    0x65  Little Endian: 1 = the two words of each doubleword change places (word n lands at
;          n ^ 1: GUESS from the diagnostics' ODMA Endian, which sends 0, 1, 2 ... and wants 1
;          first); ge.u sets 0, where each word lands in order with its value
;    0x66  Swap: any store exchanges the two ODMA register sets - list, offset/position and
;          word count (the one the host reads at 0x200) - so one transfer can be set up while
;          another runs.  Stores, data and host accesses all use the current set.  From the
;          diagnostics: ODMA_swap (count <- A, swap, count <- B, swap: the host reads A again)
;          and ODMA Swap (set A = 32 words, swap, set B = 16, swap, 15 words: A ends at 17).
;          The Little Endian bit is not swapped (GUESS: written once, between the two swaps).
;    A 64-bit store to any register but ODMA Data, the VC bus writes and PackerData only sets it
;    from its low word (GUESS).
;    A 64-bit store to ODMA Data goes out low word (address bit 2 = 0) first.
;    0x23 No Op, 0x64 Flush: taken, no effect.  ge.u writes 0x23 six times then 0x64 = 1
;          around every transfer.
;    0x41, 0x42  VC bus writes, 64 bits at a time: (value, VC address) (gfx/raster.asm
;          gfx_mpg_vc): 0x42 to HLIST (0xB080: the colormap and display IDs) and display-list
;          patches, 0x41 the cursor glyphs into the DG2's SRAM
;    0x11, 0x12  Feed CP: the words go back into the CP's FIFO (gfx/pipe.asm; ge.u's screen copies
;          send the CP u.hi 83 this way).
;    0x20-0x31  The packer (pk_store): pixels to host words, out as ODMA Data (in order with
;          the rest).  Fitted to the diagnostics' MPG1_func Packer, Converter and Pack Convert
;          subtests, which print every word they expect: all 256 come out (docs/re-gef.md).  An
;          input is the GEF's 48-bit register, four 12-bit fields (PackerData 0x20; ge.u's
;          reads store it with conversion code 1, each 16-bit half >> 4).  Comp 0-3 (0x24-0x27)
;          pick up to four components in turn: 1-4 = field n - 1, 5 = the low 32 bits, 0 none;
;          TruncPad (0x28) 0 keeps it, 1 / 2 its top 4 / 8 bits, 3 widens it to 16 (f << 4 |
;          f >> 8); Mask (0x29) ANDs it; ComponentSize (0x2a) 0-6 = 1, 4, 8, 12, 16, 24, 32
;          bits.  PackerStart (0x21) puts the next one at StartOffset (0x2b), counted from bit 0
;          up with Direction (0x2c) 1, from bit 31 down with 0, in word buffer Direction; the
;          bits not written keep what that buffer held; a full word goes out and the other
;          buffer takes over (a component that doesn't fit is split); Flush (0x22) sends a
;          part-filled word.  Endian (0x30) and Datastream (0x31) order the bytes going out.
;          ge.u's reads (lrectread): Comp 4, 3, 2, 1, 8 bits, TruncPad 2, Direction 0 = ABGR.
;          A read's inputs are the CP's readback references, rearranged by the GE (gfx/cp.asm,
;          tools/re/repipe/cp.c): pk_ref turns each into the pixel it names, from the GPU
;          (gfx/raster.asm raster_snap_pixel), so a host read can wait for the GPU.  A depth or
;          stencil read's are the pixels' values already (gfx/raster.asm raster_read_entry),
;          made into floats or packed by the GEs, and pass as they are.
;    0x67, 0x68, 0x69, 0x6a  Offset / WC / PTP / LE Save: a store (its value unused) sends the
;          other ODMA set's register - the one the last Swap put aside - out as the next ODMA Data
;          word, in order with the rest: Offset Save its position (where the next word would
;          go), WC Save its word count with bit 23 as it stands, PTP Save its list.  INFERRED from
;          0918 ge.u (docs/re-pick.md), which uses them three ways, always with a transfer swapped
;          aside: GL picking's end (GE 0x54, p.hi 12) sends {5, cookie} and then stores WC Save,
;          and the kernel's venice_gef_intr case 5 reads kcomm[2] as the pick buffer's words left
;          (22:0) with "no overrun" in bit 23, so the hits' count comes from that store alone;
;          sub_FFE99128 points a one-word transfer at a host word, then stores WC Save; and the
;          context save sub_FFE8D790 counts each of its PTP, Offset and WC Save stores as one ODMA
;          word.  Before 2026-11-13 they were dropped, kcomm[2] kept an older message's word and
;          IRIS GL's endpick / endselect got a wrong count (chess ignored every click).  LE Save
;          (0x6a) is never stored by ge.u: the Little Endian bit (not swapped here) is a GUESS.
;  Not modelled (no store seen yet): 0x3d PackerCtrl, 0x4a VC Bus.  mpg_gef_store takes no
;  register it doesn't know: the pipe logs each, once.
;  A GEF message is: 0x50 = 0, list, offset, count, 0x60 = code, the arguments, 0x50 = enable.
;  The message mustn't change under the host while it reads it, so list, offset, data and
;  interrupt stores go through an in-order queue that holds after an interrupt until the host's
;  GEF_INTR_CLEAR (0x31c).  The kernel stores the clear only once it has read the message: every
;  case of IRIX's GEF handler, ALIVE's included, loads its arguments from kcomm before the clear,
;  and after it touches only its own structures (CONFIRMED 2026-12-13 in 5.3's venice_gef_intr,
;  unix.IP5 and the /unix of irix_re_full_p0.img, and in 6.2's for the IP17, 0x8019D1B0).  So the
;  queue resumes at the run loop's next look, at the end of the round (mpg_service).  (Until
;  2026-12-13 it resumed one to two host sides after the clear, 3.4-6.8 ms of guest time under -f
;  on the IP17, for a read after the clear that the handlers don't make.)  GUESS: the real GE
;  waits somewhere in that protocol (0x66?); this gives the same order without stalling the GE.
;  A queue that is full (64K stores) behind a message the host hasn't cleared grows (oq_grow): the
;  GEs go on, and the message stays as it is.  Until 2026-12-23 the hold ended there, and the next
;  message overwrote it: with four programs' histograms on the Crimson (IRIX 6.2, SGI's
;  microcode) a page store of 122,880 words between two messages 8 did that, the kernel took the
;  second message twice and waited for the first for ever (docs/re-mpg.md "A full queue").
;
;  Trace file (host -g file): 8-byte records, little-endian
;      u32  kind << 28 | be << 24 | offset (24 bits)      u32 data
;  kind 1 FIFO store (offset within the FIFO), 2 register write, 3 register read (data = the
;  value read), 4 VC bus write (offset = VC address), 5 VC bus read, 6 GE MPG-side store
;  (offset = register | high word << 8: address bit 2), 7 GEF interrupt (data = the config),
;  8 a 3-way special write (be = 1 for an end write, offset = its halfword, data = its physical
;  address; the words it moves follow as FIFO stores).  be is the store's byte enables (r3k.inc
;  host lanes; 0xf for a word).  IDMA's list command and config aren't recorded, only the words
;  it feeds, as FIFO stores at offset 0.  tools/re/mpgtrace.py reads it; build/repipe.exe and
;  getest -t replay it.
; ════════════════════════════════════════════════════════════════════════════════════════════════
;

%include "sys.inc"
%include "pstat.inc"
%include "pipe.inc"                               ; (gfx/: a pipe's state, through rbp)
%include "short.inc"                              ; (sys/: shorter instructions)
%include "logf.inc"                               ; (sys/: LOG)

default rel
bits 64

extern CloseHandle
extern os_create, os_write, os_valloc, os_vfree    ; (sys/osutil.asm)
extern r3k_be_mask
extern pipe_init, pipe_fifo, pipe_fifo_n, pipe_take, pipe_give, pipe_reset, g_pipe_mpg, gfx_vc, gfx_mpg_vc, gfx_vc_read, raster_snap_pixel
extern raster_word                                ; (gfx/raster.asm)
PIPE_EXTERN g_gef_word                            ; (gfx/gef.asm)
PIPE_EXTERN g_rd_kind                             ; (gfx/raster.asm: the last read's kind, RK_REF 0)
extern pipe_sync, pipe_lock, pipe_trylock, pipe_unlock, SwitchToThread
PIPE_EXTERN g_pipe_threaded
extern g_pipe_msgs
extern irixcur_load, irixcur_reset                ; (sys/irixcur.asm: IRIX's cursor at the host's rate)
extern cap_vc, cap_mpg_vc
PIPE_EXTERN g_cap_on                              ; (gfx/capture.asm: a capture is open)
%if BOARD_DMA_SNOOP
extern l2_dma, l2_written
%endif
; g_idle_active (host/b2r.asm dev_wait): a write to the MPG (its FIFO, a register, a 3-way
; transfer, an IDMA started) says the guest is busy, so the run loop doesn't nap.  On the R3000
; boards sys/idle.asm's idle_after says so for any write already, and on the IP17 sys/ip17.asm's
; ip17_after for any store since 2026-12-12.  Before that nothing else did on the IP17 (its own
; executable had the R3000's idle schemes as stubs until 2026-12-14), and without this the
; windowed Crimson's guest napped 0.5 ms every 32,000
; cycles however busy it was: shad drew 30 swaps a second at 240 Hz and 57 with it, perfly 97 and
; 236, the idle desktop 0.04 host cores either way (2026-11-26, docs/ip17.md "What held shad").
; Reads don't count: a guest polling a register is waiting (on the R3000 boards' fast core any
; quantum it ran is busy anyway: sys/fxidle.asm fxi_after).
extern g_idle_active
extern ip17_irixfix_board                         ; (sys/irixfix.asm, the IP17's half)
extern g_fcg                                      ; (gfx/pipe.asm: 1 on the Onyx)
extern fcg_retrace, fcg_gef_int, fcg_overrun      ; (sys/fcg.asm: the Onyx's side of this)
extern fcg_odma, fcg_pk_config, fcg_pk_pixel
PIPE_EXTERN od_line, od_page, pf_cyc
extern p3way_pick                                 ; (sys/ip17.asm)

global mpg_read, mpg_write, mpg_init, mpg_finish, mpg_pending, mpg_gef_store, mpg_3way
global mpg_p3way, mpg_p3way_n, mpg_there
global mpg_vsync, mpg_vsync_due, mpg_vsync_hz
global mpg_size, mpg_size_is
global mpg_service
global g_ge8prom, g_ge8prom_size, g_mpg_trace, mpg_trace_pos
global g_vof_body, g_vof_size
; what the Onyx's adapter shares (sys/fcg.asm)
global mpg_trace, mpg_regs, mpg_eeprom_ptr, mpg_regs_reset, mpg_odma_reset, mpg_count, mpg_gef_clear
global mpg_vc_read, mpg_vc_write, mpg_jt_tms, mpg_jt_data, mpg_ee_write, pk_insert_n
global pk_so, pk_dir, pk_end, pk_ds
PIPE_EXTERN g_pipe_no                             ; (gfx/pipes.asm)
extern pipe_path
extern vof_fits, vof_set, vof_make, vof_room      ; (gfx/vof.asm: the display's video format,
PIPE_EXTERN g_vof_w, g_vof_h, g_vof_fx, g_vof_fy  ; the configuration's RM count)
PIPE_EXTERN g_vof_hz, g_recfg
extern disp_format, hx_sized                      ; (gfx/vk.asm, hlex.asm: another one while it runs)
PIPE_EXTERN g_retraces                            ; (gfx/vk.asm)
extern g_ps, g_ps_rd_ptr, g_ps_wr_ptr, g_ps_msg, pstat_retrace ; (gfx/pstat.asm)
PIPE_EXTERN g_pps
global mpg_read_t, mpg_write_t, mpg_3way_t, ps_timed, mpg_gather_3way, g_mpg_open, g_fl_wait

; (a read's extra latency: g_io_lat, the board's BOARD_IO_EXTRA << 32.  GUESS: no source gives the
; MPG's own)
EEPROM_SIZE     equ 0x40000
DG2_SIZE        equ 0x2000                        ; the VC bus window 0x8000-0x9fff
DG2_VOF_OFF     equ 0x7860                        ; GE8prom.u Rev 12: the backup VOF
DG2_VOF_OFF2    equ 0x9594                        ; GE10prom.u (the Onyx's): the same bytes there
DG2_VOF_SIZE    equ 0x1c20
DG2_EE_SIZE     equ 0x1C18                        ; the header's size: the most the kernel reads
DG2_W           equ 0x10                          ; the managed width and height
DG2_TOP         equ 0x38                          ; the format's top section (0x44 bytes),
DG2_SEC         equ 0x7C                          ; its body section (0xDA8 bytes),
DG2_INFO        equ DG2_SEC + 0xD30               ; and its file info in that, whose
DG2_HZ          equ DG2_INFO + 0x1C               ; vof_framerate is the rate in Hz, and whose
DG2_PD4         equ DG2_INFO + 0x4C               ; pix_density row for four RMs is 3 words
DG2_LINES       equ DG2_SEC                       ; (64 vertical states' lines, a byte each)
DG2_LENS        equ DG2_SEC + 0x80                ; (16 line types' lengths, a halfword each)
DG2_MAGIC       equ 0x47440000                    ; the header's first word, 0x00004447 big-endian
VOF_TOP         equ 8                             ; a format file's body (gfx/vof.asm vof_body):
VOF_SEC         equ 0x54                          ; its top section and body section
VC_VOF          equ 0xb100                        ; the VC bus: V_DG_VOF_CNTRL, and five more after it
VOF_STOP        equ 1                             ; (its DG_VOF_STOP: a load is under way)
REG_SPACE       equ MPG_FIFO
FIFO_END        equ MPG_FIFO_END

R_BOARD_ID      equ 0x000
R_MPG_ID        equ 0x004
R_RESET         equ 0x008
R_VCRDATA       equ 0x018
R_VCRSTATUS     equ 0x01c
R_ODMA_COUNT    equ 0x200
R_IDMA_SEQ      equ 0x104
R_IDMA_CNTL     equ 0x100
R_GEF_CLEAR     equ 0x31c
R_FIFO_COUNT    equ 0x510
R_3WAY_COUNT    equ 0x600
R_VCWADDR       equ 0x700
R_VCWDATA       equ 0x704
R_VCWFIFO       equ 0x708
R_VCRADDR       equ 0x720
R_VCRTRIGGER    equ 0x724
R_UBUS0         equ 0x740
R_UBUS1         equ 0x744
R_UBUS2         equ 0x748
R_EEPROM        equ 0x74c
R_UBUS_STATUS   equ 0x758
R_JTDATA        equ 0x750
R_JTTMS         equ 0x754
JT_CHAIN_DG     equ 0x10                          ; 0x748 bits 6:2
JT_SHIFT1       equ 0x80                          ; 0x748: shift one bit, not a byte
JT_TMS_DR       equ 0x12                          ; 0x754: Run-Test/Idle -> Shift-DR
JT_TMS_STAY     equ 0x14                          ; 0x754: stay in the Shift state
JT_RM_LAST      equ 0xc                           ; 0x748 bits 6:2: RM0-3 0x0, 0x4, 0x8, 0xC
JT_RMT          equ 0x11e5                        ; an RM chain's DR bits JT_RMT and JT_RMT + 1: the
                                                  ; board's type (gfxinit venice_bdrev: header)
RECFG_RMS       equ 0                             ; g_recfg's RM count and RM type (gfx/gfx.inc
RECFG_RMT       equ 36                            ; recfg's .rms, .rmt: gfx/vof.asm checks both)
DG_IDCODE       equ 0x01808057                    ; the DG2 chain's JTAG IDCODE (gfxinit)
R_RETRACE_SEQ   equ 0x800

BOARD_ID        equ 0x000740ee
UBUS_STATUS     equ 0x80 | 7                    ; (GE_GE8, 8 GEs: jumpers 7)


TK_FIFO         equ 1
TK_RWRITE       equ 2
TK_RREAD        equ 3
TK_VCWRITE      equ 4
TK_VCREAD       equ 5
TK_GESTORE      equ 6                             ; a GE MPG-side store: offset = register | high << 8
TK_GEFINTR      equ 7                             ; a GEF interrupt sent: data = the config
TK_3WAY         equ 8                             ; a 3-way special write: be = end, offset =
                                                  ; halfword, data = physical address
TBUF_SIZE       equ 1 << 20

; the GE's MPG-side registers, by SGI's names (ge_g.h's G_*, ge_mpg.h's MPG_*: IRIX 6.0's VENICE
; headers, build/re/ucode_versions; until 2026-11-30 G_DATA, G_OFFSET, G_LIST, G_COUNT, G_GEFCFG,
; G_RETRACE, G_VC41, G_VC42, G_LE, G_SWAP and G_OFFSAVE here), and the ODMA queue
G_ODMA_DATA     equ 0x60
G_ODMA_OFFSET   equ 0x61
MPG_ODMA_TABLE  equ 0x62                          ; the page table pointer
G_ODMA_COUNT    equ 0x63
MPG_GEF_INTR    equ 0x50
G_VER_RET_SEQ   equ 0x10                          ; the retrace sequence id
MPG_VCBUS       equ 0x41                          ; (value, VC address) pairs: VC bus writes
MPG_VCBUS_FIFO  equ 0x42                          ; (the same: HLIST and display-list patches)
G_ODMA_LITTLE   equ 0x65
G_ODMA_SWAP     equ 0x66
G_ODMA_OFFSET_SAVE equ 0x67                       ; 0x67-0x6a: Offset / WC / PTP / LE Save, the
                                                  ; other set's register as a data word
GEF_EN          equ 0x1000                        ; MPG_GEF_INTR's enable bit,
GEF_EN_FCG      equ 0x4000                        ; and the FCG's
GR_PACKER       equ 0xfe                          ; (fcg_regs: a register of the FCG's own packer,
GR_NONE         equ 0xff                          ; and none that is known)
OQ_HIGH         equ 0x100                         ; queued with a store to the high word (bit 2):
                                                  ; the queue's flag, not a register (G_HIGH until
                                                  ; 2026-11-30)
R_ODMA_INTR     equ 0x320
OQ_SIZE         equ 1 << 16                       ; queued stores {register, value}, at first,
OQ_SIZE_MAX     equ 1 << 22                       ; and at most (oq_grow)

section .rdata
; the registers that hold what is written: offset, writable mask, reset value, reset mask (the
; RE diagnostics' MPGRegs; the VC bus address / data / trigger registers aren't in its reset
; check, so their reset mask is 0 here)
regtab:
  dd R_RESET,      0x1,        0, 0               ; keeps its own value through a reset
  dd 0x00c,        0x1,        0, 0x1             ; slave little endian
  dd 0x010,        0x1,        0, 0x1             ; kernel little endian
  dd R_VCRDATA,    0xffffffff, 0, 0xffffffff      ; (the diags test 8 bits)
  dd 0x100,        0xfff,      0, 0xc00           ; IDMA control
  dd 0x104,        0xffff,     0, 0xffff          ; IDMA sequencer
  dd R_ODMA_COUNT, 0xffffffff, 0, 0xffffffff
  dd 0x300,        0x1fff,     0, 0x1000          ; video 0 interrupt
  dd 0x304,        0x1fff,     0, 0x1000          ; video 1 interrupt
  dd 0x308,        0x1fff,     0, 0x1000          ; FIFO high interrupt
  dd 0x30c,        0x1fff,     0, 0x1000          ; FIFO low interrupt
  dd 0x310,        0x1fff,     0, 0x1000          ; FIFO overflow interrupt
  dd R_GEF_CLEAR,  0x1,        0, 0x1
  dd 0x320,        0x1fff,     0, 0x1000          ; ODMA interrupt
  dd 0x500,        0xff,       0, 0xff            ; FIFO high water mark
  dd 0x504,        0xff,       0, 0xff            ; FIFO low water mark
  dd 0x508,        0xff,       0, 0xff            ; FIFO read pointer
  dd 0x50c,        0xff,       0, 0xff            ; FIFO write pointer
  dd R_FIFO_COUNT, 0xff,       0, 0xff
  dd R_3WAY_COUNT, 0x3f,       0, 0x3f            ; 3-way word count (tw_left)
  dd R_VCWADDR,    0xffff,     0, 0
  dd R_VCWDATA,    0xffffffff, 0, 0
  dd R_VCWFIFO,    0xffffffff, 0, 0
  dd R_VCRADDR,    0xffff,     0, 0
  dd R_VCRTRIGGER, 0x1,        0, 0
  dd R_UBUS0,      0xff,       0, 0xff
  dd R_UBUS1,      0xff,       0, 0xff
  dd R_UBUS2,      0xff,       0, 0xff
  dd 0x750,        0xff,       0, 0xff            ; JTAG shift data
  dd 0x754,        0xff,       0, 0xff            ; JTAG TMS
  dd R_RETRACE_SEQ, 0x1fff,    0, 0xff
  dd -1

; the GEs' registers on the Onyx's FCG (IRIX 6.0's ge_fcg.h, CONFIRMED) as the MPG's: the same work
; under other numbers (docs/ip19.md "The graphics adapter").  Its packer is another one (fcg.asm)
fcg_regs:
  times 0x10 db GR_NONE
  db G_VER_RET_SEQ                                ; 0x10 (0x11, 0x12: the pipe's, FeedCP)
  times 0x20 - 0x11 db GR_NONE
  db 0x20, 0x21, 0x22                             ; PackerData, Start, Flush
  db GR_PACKER, GR_PACKER, GR_PACKER              ; 0x23-0x25 its state's saves
  db 0x23                                         ; 0x26 No Op
  times 0x39 - 0x27 db GR_PACKER                  ; 0x27-0x38 its set-up
  times 0x40 - 0x39 db GR_NONE
  db MPG_VCBUS, MPG_VCBUS_FIFO                    ; 0x40, 0x41 VC bus writes (0x42 its push)
  times 0x60 - 0x42 db GR_NONE
  db G_ODMA_DATA, G_ODMA_OFFSET, GR_NONE          ; 0x60-0x62
  db G_ODMA_COUNT, 0x64, G_ODMA_LITTLE, G_ODMA_SWAP, 0x67, 0x68 ; 0x63-0x68
  times 0x6f - 0x69 db GR_NONE
  db MPG_GEF_INTR                                 ; 0x6f
  times 0x80 - 0x70 db GR_NONE

s_vofother:     db "mpg: a video format was loaded that isn't the DG2 EEPROM's: the display stays as it is", 0
s_vofnot:       db "mpg: the video format loaded is one the display can't show: it stays as it is", 0
align 32
p3w_first:      dd -1, -1, 0, -1, 0, -1, 0, -1    ; (mpg_p3way_n: what of four entries goes to the pipe, a
p3w_later:      dd 0, -1, 0, -1, 0, -1, 0, -1     ; block's first ones and the others)
pk_size:        db 1, 4, 8, 12, 16, 24, 32, 32    ; ComponentSize -> bits (7: not seen)

section .data                                     ; the host's options
align 8
g_mpg_trace:    dq 0                              ; trace file path (-g), 0 = no trace
g_ge8prom:      dq 0                              ; the EEPROM image file, 0 = no board
g_ge8prom_size: dd 0

PIPE_STATE mpg
g_vof_body:     dq 0                              ; --vof: the format file's body, 0 = none
g_vof_size:     dd 0                              ; --size, mpg_size: the size of the EEPROM's
                                                  ; format, w | h << 16; 0: none (dg2_fill)
vof_hz_b:       dd 0                              ; -b: the rate instead of any format's own
                                                  ; (mpg_vsync_hz); 0: its own
trace_h:        dq -1
trace_done:     dq 0                              ; the trace's bytes written so far (mpg_trace_pos)
vsync_period:   dq 0                              ; the device clock between vertical retraces:
                                                  ; the format's rate (mpg_init), or the host
                                                  ; desktop's (mpg_vsync_hz, -b)
pk_comp:        dd 5, 0, 0, 0                     ; the packer (pk_store): Comp 0-3, Mask,
pk_mask:        dd 0xffffffff                     ; ComponentSize, Endian, Datastream (at
pk_cs:          dd 6                              ; power-up: GUESS, a 32-bit word passes as
pk_end:         dd 3                              ; it is)
pk_ds:          dd 2
gef_en:         dd GEF_EN                         ; the enable bit of the GEF's config
alignb 64
present:        resd 1                            ; 1: the board is there
vc_valid:       resd 1                            ; VCREAD_STATUS READ_VALID
fl_state:       resd 1                            ; the GE8 flash: 1 after 0x40 (the next write
                                                  ; programs), 2 after 0x20 (a second 0x20 erases)
tbuf_n:         resd 1
                resd 1
odma_list:      resd 1                            ; GE reg 0x62
odma_pos:       resd 1                            ; byte position: GE reg 0x61, then + 4 per word
gef_cfg:        resd 1                            ; GE reg 0x50
oq_head:        resd 1
oq_tail:        resd 1
oq_n:           resd 1
gef_wait:       resd 1                            ; 1: an interrupt went out, no clear yet
release:        resd 1                            ; 1: the host cleared; the queue runs again at the
                                                  ; next look (mpg_service)
oq_full_logged: resd 1
oq_force:       resd 1                            ; -H: the pipe thread waits on a full queue
                                                  ; (oq_put) for mpg_service: 1 to run it, 2 to
                                                  ; end a message's hold as well
oq_mask:        dd OQ_SIZE - 1                    ; the queue's size - 1 (oq_grow)
odma_le:        resd 1                            ; GE reg 0x65
idma_addr:      resd 1                            ; IDMA: the vector list's address ...
idma_armed:     resd 1                            ; ... waiting for the config word
odma_list2:     resd 1                            ; the other ODMA set (GE reg 0x66 swaps):
odma_pos2:      resd 1                            ; list, position,
odma_count2:    resd 1                            ; word count
od_over:        resd 1                            ; the FCG: 1 once the count has run out (its
od_over2:       resd 1                            ; words are dropped from then on); the other set's
next_vsync:     resq 1                            ; the device clock (sys.inc) of the next vertical retrace
jt_dr:          resd 1                            ; the DG chain's data register, LSB out first
tw_left:        resd 1                            ; 3-way: words still to take
tw_cmd:         resd 1                            ; 3-way: the block's command, until its first word
tw_seen:        resd 8                            ; 3-way: halfword high bytes logged once
msg_state:      resd 1                            ; (pstat: a GEF message: 1 after 0x50 = no
msg_code:       resd 1                            ; enable, 2 once its first word gave the code)
alignb 8
pk_lo:          resq 1                            ; the packer: a low PackerData word's part
pk_lo_ok:       resd 1                            ; of an input, waiting
pk_tp:          resd 1                            ; TruncPad
pk_so:          resd 1                            ; StartOffset
pk_dir:         resd 1                            ; Direction
pk_img:         resd 2                            ; the two word buffers
pk_buf:         resd 1                            ; the current one
pk_pos:         resd 1                            ; its bits filled
pk_dirty:       resd 1                            ; bits put since a word last went out
alignb 64
mpg_regs:       resb 0
regs:           resb REG_SPACE                    ; storage for every register below the FIFO
mpg_eeprom_ptr: array EEPROM_SIZE                 ; the GE8's EEPROM
dg2_ptr:        array DG2_SIZE                    ; the DG2 configuration EEPROM
vc_ptr:         array 0x10000 * 4
tbuf_ptr:       array TBUF_SIZE
oq_ptr:         array 2 * OQ_SIZE * 4
oq_big:         resq 1                            ; the grown queue's memory, 0 while it is that array
jt_rmpos:       dd -1                             ; a present RM chain's DR scan: its next bit's
                                                  ; number (-1: none under way)
vl_lines:       resb 64                           ; the format last loaded into the VOF FPGA
vl_lens:        resb 16 * 2                       ; (vof_note): its vertical states' lines, and its
                                                  ; line types' lengths as written, low byte first
PIPE_STATE_END

%ifdef CRIMSONTEST                                ; (test/crimsontest.asm)
section .rdata
global mpg_places
mpg_places:     dd PIPE_OFS(present), PIPE_OFS(trace_h), PIPE_OFS(tw_left), PIPE_OFS(tw_cmd), PIPE_OFS(idma_armed), PIPE_OFS(tw_seen)
                dd PIPE_OFS(oq_mask), PIPE_OFS(oq_ptr), PIPE_OFS(oq_big), PIPE_OFS(gef_en), OQ_SIZE, OQ_SIZE_MAX, GEF_EN
%endif

section .bss
alignb 4
g_mpg_open:     resd PIPES_MAX                    ; pipe n: 1: the board is there and no IDMA waits for
                                                  ; its config: a word stored into the FIFO is for the
                                                  ; CP alone, so a CPU may gather it (sys/mt.asm)
g_fl_wait:      resd 1                            ; not 0: the guest waits for the GE8's flash, for
                                                  ; so many quanta at most (host/b2r.asm cpu_hold)
section .text
; OPEN value: g_mpg_open of the pipe in rbp.  Clobbers r10, r11.
%macro OPEN 1
  mov r11d, [g_pipe_no]
  lea r10, [g_mpg_open]
  mov dword [r10 + r11*4], %1
%endmacro

; u32 dg2_fill(u32 Hz ecx): the DG2 EEPROM, erased, then a video format under the header SGI's
; writers put (see the top):
;   - 1280x1024_60 as IRIX's installer writes it: the GE8 image's backup VOF with pix_density's row
;     for four RMs 1 1 1, as in that format's file;
;   - or --vof's file instead (g_vof_body);
;   - or a format of g_vof_size's size, whichever of those there is: made of the first
;     (gfx/vof.asm vof_make), at ecx Hz (0: 60).
; 0: an image too short to hold the backup VOF; the EEPROM is left erased
dg2_fill:
  push rsi
  push rdi
  push rbx
  sub rsp, 32
  mov ebx, ecx
  mov rdi, [dg2_ptr]
  mov ecx, DG2_SIZE
  mov al, 0xff
  rep stosb
  mov eax, DG2_VOF_OFF
  mov edx, DG2_VOF_OFF2
  cmp dword [g_fcg], 0
  cmovne eax, edx
  lea edx, [rax + DG2_VOF_SIZE]
  cmp [g_ge8prom_size], edx
  jb .none
  mov rsi, [mpg_eeprom_ptr]
  add rsi, rax
  mov rdx, [dg2_ptr]                              ; (rdx: up to .head)
  mov rdi, rdx
  mov ecx, DG2_VOF_SIZE
  rep movsb
  mov eax, 0x01000000                             ; 1, big-endian (0 in the backup VOF)
  mov [rdx + DG2_PD4], eax                        ; 8-bit RGB,
  mov [rdx + DG2_PD4 + 4], eax                    ; 10-bit RGB,
  mov [rdx + DG2_PD4 + 8], eax                    ; 10-bit RGBA
  mov eax, [g_vof_size]
  test eax, eax
  jnz .size
  mov rsi, [g_vof_body]
  test rsi, rsi
  jz .head
  lea rdi, [rdx + DG2_W]                          ; --vof: zeros to DG2_VOF_SIZE,
  xor eax, eax
  mov ecx, DG2_VOF_SIZE - DG2_W
  rep stosb
  mov eax, [rsi + VOF_SEC + 0xD30]                ; its width and height,
  mov [rdx + DG2_W], eax
  mov eax, [rsi + VOF_SEC + 0xD34]
  mov [rdx + DG2_W + 4], eax
  add rsi, VOF_TOP                                ; its sections
  lea rdi, [rdx + DG2_TOP]
  mov ecx, 0x44
  rep movsb
  mov rsi, [g_vof_body]
  add rsi, VOF_SEC
  lea rdi, [rdx + DG2_SEC]
  mov ecx, 0xDA8
  rep movsb
  jmp .head
.size:
  mov r8d, eax                                    ; a size: the format's, and the area X manages
  shr r8d, 16
  movzx ecx, ax
  mov eax, ecx
  bswap eax
  mov [rdx + DG2_W], eax
  mov eax, r8d
  bswap eax
  mov [rdx + DG2_W + 4], eax
  mov r9d, ebx
  mov eax, 60
  test r9d, r9d
  cmovz r9d, eax
  mov eax, ecx
  lea rcx, [rdx + DG2_SEC]
  mov edx, eax
  call vof_make
.head:
  mov rdi, [dg2_ptr]
  mov dword [rdi], DG2_MAGIC
  mov eax, DG2_EE_SIZE                            ; the size SGI's writers put
  bswap eax
  mov [rdi + 4], eax
  mov dword [rdi + 12], 0x0a000000                ; revision 10, big-endian
  call dg2_sum
  mov eax, 1
  jmp .out
.none:
  xor eax, eax
.out:
  add rsp, 32
  pop rbx
  pop rdi
  pop rsi
  ret

; void mpg_init(): build the pipe's two EEPROMs from the host's image, start the pipe, open its
; trace.  Call once a pipe, after the host has set g_ge8prom / g_ge8prom_size / g_mpg_trace and the
; pipe's g_vof_body or g_vof_size; does nothing without an image.
mpg_init:
  push rsi
  push rdi
  sub rsp, 72
  mov ecx, 60                                     ; the retrace: 60 Hz of the run's clock, until
  call vsync_rate                                 ; the format below says its own rate
  mov rsi, [g_ge8prom]
  test rsi, rsi
  jz .done
  ; the image, then 0xff to EEPROM_SIZE
  mov rdi, [mpg_eeprom_ptr]
  mov ecx, [g_ge8prom_size]
  cmp ecx, EEPROM_SIZE
  jbe .len_ok
  mov ecx, EEPROM_SIZE
.len_ok:
  mov edx, ecx
  rep movsb
  mov ecx, EEPROM_SIZE
  sub ecx, edx
  mov al, 0xff
  rep stosb
  ; a zero checksum word (big-endian word 2): fill in the byte sum of 0x10..end
  mov rsi, [mpg_eeprom_ptr]
  cmp dword [rsi + 8], 0
  jne .sum_done
  add rsi, 0x10
  mov ecx, EEPROM_SIZE - 0x10
  xor edx, edx
.sum:
  movzx eax, byte [rsi]
  add edx, eax
  inc rsi
  dec ecx
  jnz .sum
  bswap edx
  mov rsi, [mpg_eeprom_ptr]
  mov [rsi + 8], edx
.sum_done:
  xor ecx, ecx
  call dg2_fill
  test eax, eax
  jz .dg2_done
  mov rdi, [dg2_ptr]
  lea rcx, [rdi + DG2_INFO]                       ; the display's format, if it takes this one
  call vof_fits
  test eax, eax
  jz .dg2_done
  lea rcx, [rdi + DG2_INFO]
  call vof_set
  mov ecx, [g_vof_hz]                             ; the retrace at its rate (-b may change both)
  call vsync_rate
.dg2_done:
  mov dword [present], 1
  OPEN 1
  cmp dword [g_fcg], 0
  je .pipe
  mov dword [gef_en], GEF_EN_FCG
.pipe:
  ; the pipe behind the FIFO
  lea rax, [raster_word]
  mov [g_gef_word], rax
  lea rax, [mpg_gef_store]
  mov [g_pipe_mpg], rax
  call pipe_init
  ; the trace file
  mov rcx, [g_mpg_trace]
  test rcx, rcx
  jz .done
  call pipe_path                                  ; (pipe n's: FILE_pn.EXT)
  mov rcx, rax
  call os_create
  mov [trace_h], rax
  cmp dword [g_fcg], 0                            ; an FCG's trace begins with a read of its
  je .done                                        ; BOARD_ID (getest -t and tracescan tell the
  mov ecx, TK_RREAD << 28 | 0xf << 24             ; two boards apart by it)
  mov edx, 0xee180000
  call trace
.done:
  add rsp, 72
  pop rdi
  pop rsi
  ret

; u32 mpg_gef_store(u32 reg ecx, u32 value edx, u32 high r8d, u32 code r9d): a GE MPG-side store
; (gfx/pipe.asm; high = address bit 2, the high word of a 64-bit store; code = the GEF conversion
; code, address bits 14:10, which only the packer uses); 1 = taken.  Behind an FCG the registers
; have other numbers: fcg_regs gives the MPG's for the same work.
mpg_gef_store:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov ebx, ecx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  mov eax, r8d                                   ; (the trace keeps the high-word flag: bit 8)
  shl eax, 8
  or ecx, eax
  or ecx, TK_GESTORE << 28 | 0xf << 24
  call trace
  cmp dword [g_fcg], 0
  jne .fcg
.known:
  cmp ebx, MPG_VCBUS_FIFO
  je .vc42
  cmp ebx, MPG_VCBUS
  je .vc42
  cmp ebx, G_ODMA_DATA
  je .data
  cmp ebx, 0x23                                   ; (No Op, inside the packer's range)
  je .taken
  lea eax, [ebx - 0x20]
  cmp eax, 0x12
  jb .packer                                      ; 0x20-0x31
  test edi, edi                                   ; the high word of a 64-bit store to a
  jnz .taken                                      ; register: ignored (GUESS)
  cmp ebx, G_ODMA_COUNT
  je .queue
  cmp ebx, G_ODMA_LITTLE
  je .queue
  cmp ebx, G_ODMA_SWAP
  je .queue
  cmp ebx, G_ODMA_OFFSET
  je .queue
  cmp ebx, MPG_ODMA_TABLE
  je .queue
  lea eax, [ebx - G_ODMA_OFFSET_SAVE]             ; the Save registers: queued, so they read
  cmp eax, 4                                      ; the other set when their turn comes
  jb .queue
  cmp ebx, MPG_GEF_INTR
  je .gefcfg
  cmp ebx, G_VER_RET_SEQ
  je .retrace
  cmp ebx, 0x64
  je .taken
.unknown:
  xor eax, eax                                    ; not known: the pipe logs it
  jmp .out
.fcg:
  mov ecx, ebx
  lea rax, [fcg_regs]
  movzx ebx, byte [rax + rbx]
  cmp ebx, GR_NONE
  je .unknown
  cmp ebx, GR_PACKER
  jne .known
  test edi, edi                                   ; (a high word: ignored, as elsewhere)
  jnz .taken
  mov [rsp + 32], ecx
  call pk_pending
  mov ecx, [rsp + 32]
  mov edx, esi
  call fcg_pk_config                              ; (register ecx, value edx)
  jmp .taken
.data:
  test edi, edi
  jnz .data_high
  cmp dword [msg_state], 1                        ; (pstat: a message's first word is its code;
  jne .queue                                      ; the low byte is counted)
  movzx eax, sil
  mov [msg_code], eax
  mov dword [msg_state], 2
  jmp .queue
.data_high:
  or ebx, OQ_HIGH
  jmp .queue
.gefcfg:                                          ; pstat: a GEF message is 0x50 = 0, its words
  test esi, [gef_en]                              ; to 0x60 (the first the code), 0x50 = enable,
  jnz .gef_send                                   ; which sends the interrupt (gef_scan.py)
  mov dword [msg_state], 1
  jmp .queue
.gef_send:
  inc qword [g_pps + PS_GEFINT]
  cmp dword [msg_state], 2
  jne .gef_sent
  mov eax, [msg_code]
  lea rcx, [g_ps_msg]
  lock inc dword [rcx + rax*4]                    ; (either pipe's thread)
.gef_sent:
  mov dword [msg_state], 0
  jmp .queue
.retrace:                                         ; (all 32 bits: see 0x10 in the header)
  mov [regs + R_RETRACE_SEQ], esi                 ; (the FCG's 0x8010 reads it here too)
  jmp .taken
.vc42:                                            ; VC bus writes (gfx/raster.asm gfx_mpg_vc)
  mov ecx, esi
  mov edx, edi
  cmp dword [g_cap_on], 0
  je .vc42_go
  call cap_mpg_vc                                 ; (a capture open: gfx/capture.asm; keeps ecx, edx)
.vc42_go:
  call gfx_mpg_vc
  jmp .taken
.packer:
  mov ecx, ebx
  mov edx, esi
  mov r8d, edi
  mov r9d, r12d
  call pk_store
  jmp .taken
.queue:
  mov ecx, ebx
  mov edx, esi
  call oq_put
.taken:
  mov eax, 1
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; oq_put(ecx = register, edx = value): queue a store for odma_run (in order with the messages).
; With the pipe thread (-H, docs/re-threads.md) this is the pipe thread, holding the pipe lock, and
; odma_run is the CPU side's (mpg_service): it writes guest RAM and sends interrupts.  What a full
; queue does depends on what it holds:
;   - no message waits for the host's clear, or the host has cleared it and the queue waits for
;     the run loop's next look (release): the queue is run, here or, from the pipe thread, by the
;     CPU side, which the thread asks and waits for (oq_force = 1), the lock let go.  Both are
;     routine: every chunk of the kernel's venice_dmaread after the first comes right after the
;     last one's PICKFEED, and newtoy's 1280 x 406 chunks are 519,680 words (32-bit pixels:
;     nt2f's GEs, 2026-12-02; 2026-12-01 said 129,920).
;   - the host hasn't cleared a message: the queue grows (oq_grow), and the stores go on behind
;     it.  Only at OQ_SIZE_MAX, or without the memory, does the hold end all the same (oq_force =
;     2), so that a guest that never clears a message doesn't stop the pipe: the next message's
;     words may land in kcomm before the host has read this one.  Logged, once.
; Until 2026-12-23 both ended the hold, the first on the pipe thread's word: by the time the CPU
; side took the request it had often run the queue once, for the release, and a message sent then
; lost its hold unread.
oq_put:
  push rbx
  push rsi
  sub rsp, 40
  mov ebx, ecx
  mov esi, edx
.look:
  mov eax, [oq_n]
  cmp eax, [oq_mask]
  ja .full
  mov eax, [oq_tail]
  mov rcx, [oq_ptr]
  mov [rcx + rax*8], ebx
  mov [rcx + rax*8 + 4], esi
  inc eax
  and eax, [oq_mask]
  mov [oq_tail], eax
  inc dword [oq_n]
  cmp dword [g_pipe_threaded], 0
  jne .out
  call odma_run
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret
.full:
  cmp dword [gef_wait], 0                         ; (it changes under the pipe lock alone)
  je .run                                         ; no message waiting: the CPU side is behind
  cmp dword [release], 0
  jne .run                                        ; cleared: only the release is cut short
  call oq_grow
  test eax, eax
  jnz .look
  cmp dword [oq_full_logged], 0
  jne .force
  mov dword [oq_full_logged], 1
  LOG "mpg: the ODMA queue is full and the host hasn't cleared the GEF message (no ", \
      "GEF_INTR_CLEAR); going on regardless", NL
.force:
  mov ecx, 2
  jmp .turn
.run:
  mov ecx, 1
.turn:
  cmp dword [g_pipe_threaded], 0
  jne .t_full
  mov dword [gef_wait], 0
  mov dword [release], 0
  call odma_run
  jmp .look
.t_full:
  mov [rsp + 32], ecx
  call pipe_unlock
  mov ecx, [rsp + 32]
  mov [oq_force], ecx
.t_wait:
  mov rax, [g_pipe_msgs]                          ; (the Onyx's CPUs on threads: this thread does
  test rax, rax                                   ; it itself, or asks for it)
  jz .t_yield
  call rax
.t_yield:
  call SwitchToThread
  cmp dword [oq_force], 0                         ; (mpg_service clears it once it has run)
  jne .t_wait
  call pipe_lock
  jmp .look

; u32 oq_grow(): make the queue, which is full, twice as large -> eax = 1, or 0 when it can't be.
; The pipe lock is held, so the CPU side isn't in it
oq_grow:
  push rsi
  push rdi
  push rbx
  sub rsp, 32
  mov ebx, [oq_mask]
  inc ebx                                         ; its size, as it is
  cmp ebx, OQ_SIZE_MAX
  jae .no
  mov ecx, ebx
  shl rcx, 4                                      ; (twice the stores, 8 bytes each)
  call os_valloc
  test rax, rax
  jz .no
  mov rdi, rax                                    ; the stores in their order: from the head to
  mov eax, [oq_head]                              ; the array's end, then from its start
  mov rsi, [oq_ptr]
  lea rsi, [rsi + rax*8]
  mov ecx, ebx
  sub ecx, eax
  mov rdx, rdi
  rep movsq
  mov rsi, [oq_ptr]
  mov ecx, eax
  rep movsq
  mov [oq_ptr], rdx
  mov dword [oq_head], 0
  mov [oq_tail], ebx
  lea eax, [ebx*2 - 1]
  mov [oq_mask], eax
  mov rcx, [oq_big]
  mov [oq_big], rdx
  test rcx, rcx
  jz .grown
  call os_vfree
.grown:
  lea ecx, [ebx*2]
  LOG "mpg: the ODMA queue, full behind a GEF message the host hasn't cleared, grows to ", \
      DEC ecx, " stores", NL
  mov eax, 1
  jmp .out
.no:
  xor eax, eax
.out:
  add rsp, 32
  pop rbx
  pop rdi
  pop rsi
  ret

; void mpg_service(): every round (host/b2r.asm; -M's system thread every pass) and, with the
; pipe thread, while the CPU side waits for the pipe (gfx/pipe.asm g_pipe_svc).  First the end of
; the GE's hold: once the host has cleared the GEF message (release), the queue runs again, on
; either model (until 2026-12-13 mpg_tick ended it, one to two host sides later: see the header).
; Then, with the pipe thread, the CPU side's turn at the GE's queued stores: odma_run, which stops
; at a GEF message that waits for the host's clear, unless oq_put ends its hold (oq_force = 2).
; Only when the pipe lock is free at once: a busy pipe is asked again next round.
mpg_service:
  cmp dword [release], 0
  jne .release
.queue:
  cmp dword [g_pipe_threaded], 0
  je .ret
  cmp dword [oq_force], 0
  jne .go
  cmp dword [oq_n], 0
  je .ret
  cmp dword [gef_wait], 0
  jne .ret
.go:
  sub rsp, 40
  call pipe_trylock
  test eax, eax
  jz .out
  cmp dword [oq_force], 2
  jne .run
  mov dword [gef_wait], 0
  mov dword [release], 0
.run:
  call odma_run
  mov dword [oq_force], 0
  call pipe_unlock
.out:
  add rsp, 40
.ret:
  ret
.release:                                         ; (-H: the pipe thread adds to the queue.  The
  sub rsp, 40                                     ; lock waited for, as mpg_tick did: a try isn't
  call pipe_lock                                  ; counted in p_want, and the pipe thread could
  mov dword [release], 0                          ; keep it batch after batch)
  mov dword [gef_wait], 0
  call odma_run
  call pipe_unlock
  add rsp, 40
  jmp .queue

; ── the packer: GE registers 0x20-0x31 (see the header) ─────────────────────────────────────────
; pk_store(ecx = register, edx = value, r8d = high word, r9d = conversion code).  A PackerData
; store makes part of a 48-bit input: code 1 (ge.u's reads, format 0x8500) two 12-bit fields,
; each 16-bit half >> 4; code 0 (the diagnostics) its bits as they are (the high word's low 16).
; The numeric and colour codes (ge.u's reads of floats, depths and signed types: 0xF100-0xFD00)
; come converted, as code 0 (gfx/pipe.asm pipe_out); other codes are taken as code 0 (GUESS).  A low
; word waits for its high word; one with none (the next store is something else) is an input by
; itself.
pk_store:
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 40
  mov ebx, ecx
  mov esi, edx
  mov edi, r8d
  mov r12d, r9d
  cmp ebx, 0x20
  jne .config
  mov eax, esi
  cmp r12d, 1
  je .code1
  test edi, edi
  jz .low
  movzx eax, ax
  shl rax, 32
  jmp .high
.code1:
  FIELD ecx, eax, 4, 0xfff
  shr eax, 20
  and eax, 0xfff
  shl rax, 12
  or rax, rcx                                     ; two fields, bits 23:0
  test edi, edi
  jz .low
  shl rax, 24                                     ; (the high word's: fields 2 and 3)
  cmp dword [pk_lo_ok], 0
  je .alone1
  or rax, [pk_lo]
.alone1:
  mov dword [pk_lo_ok], 0
  mov rcx, rax
  call pk_ref                                     ; (a read's reference: the pixel)
  mov rcx, rax
  call pk_pixel
  jmp .out
.high:
  cmp dword [pk_lo_ok], 0
  je .alone
  or rax, [pk_lo]
.alone:
  mov dword [pk_lo_ok], 0
  mov rcx, rax
  call pk_pixel
  jmp .out
.low:
  mov [rsp + 32], rax
  call pk_pending
  mov rax, [rsp + 32]
  mov [pk_lo], rax
  mov dword [pk_lo_ok], 1
  jmp .out
.config:
  call pk_pending
  test edi, edi
  jnz .out                                        ; (a high word: ignored, as elsewhere)
  cmp ebx, 0x21
  je .start
  cmp ebx, 0x22
  je .flush
  lea eax, [ebx - 0x24]
  cmp eax, 4
  jb .comp
  mov eax, esi
  cmp ebx, 0x28
  je .tp
  cmp ebx, 0x29
  je .mask
  cmp ebx, 0x2a
  je .cs
  cmp ebx, 0x2b
  je .so
  cmp ebx, 0x2c
  je .dir
  cmp ebx, 0x30
  je .end
  cmp ebx, 0x31
  je .ds
  jmp .out                                        ; (0x2d-0x2f: not seen)
.start:                                           ; the first component at StartOffset, in
  mov eax, [pk_so]                                ; word buffer Direction
  mov [pk_pos], eax
  mov dword [pk_dirty], 0
  mov eax, [pk_dir]
  mov [pk_buf], eax
  mov dword [pf_cyc], 0                           ; (the FCG's: its first cycle)
  jmp .out
.flush:                                           ; a part-filled word goes out as it is
  cmp dword [pk_dirty], 0
  je .flushed
  call pk_emit
.flushed:
  mov dword [pk_pos], 0
  jmp .out
.comp:
  and esi, 7
  lea rcx, [pk_comp]
  mov [rcx + rax*4], esi
  jmp .out
.tp:
  and eax, 3
  mov [pk_tp], eax
  jmp .out
.mask:
  mov [pk_mask], eax
  jmp .out
.cs:
  and eax, 7
  mov [pk_cs], eax
  jmp .out
.so:
  and eax, 31
  mov [pk_so], eax
  jmp .out
.dir:
  and eax, 1
  mov [pk_dir], eax
  jmp .out
.end:
  and eax, 3
  mov [pk_end], eax
  jmp .out
.ds:
  and eax, 3
  mov [pk_ds], eax
.out:
  add rsp, 40
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; pk_ref(rcx = a code-1 input) -> rax: the input, or the pixel it names when it is a readback
; reference (tools/re/repipe/cp.c rbentry: the CP makes fields 0xFFF, y, x, 0xFFE), in either of
; two forms:
; - as the RGBA read's GE stage leaves it (5.3's ge.u 0xFFE60B98, 6.2's 0xFFE60AD0: fields y,
;   x[7:0] << 4, 0xE00 | x[11:8] << 4 | x[3:0], 0xFFE), field 2 0xE00 or more, which no x on the
;   screen is;
; - else x in field 2 and y in field 1, as the raster takes a copy's, and in field 0 what a read's
;   stage left of the CP's all ones, F.  No stage leaves 0xFFF (snoop's readout, run 8; IRIS GL's
;   colour-index lrectread) and the pixel comes as it is.  OpenGL's colour-index read (IRIX 6.2's
;   ge.u sub_FFEBAC58, CONFIRMED from its code) keeps ((h & M) << S) & 0xFFFF of each entry's
;   16-bit half h = field 0 << 4: M = the index clamp (GE_COLORCLAMP, 0x1CC, from u.hi 50: gt5's
;   send 255.0, 4095.0 and 3.0) << 4, ANDed with 0x7F0 or 0x7FF0 for the signed types, and S = 4
;   for the byte types (the packer then takes the field's top 8 bits), else 0.  So F = (M << S) >>
;   4, and the pixel's own field 0 f becomes (f << s) & F, s F's lowest bit, which is S while the
;   clamp is odd (INFERRED: true of every clamp gt5 sends).  Before 2026-12-04 field 0 was x,
;   unresolved through that stage: every index read came out x & 0xFF.  The float types' stage
;   (sub_FFEBAD18) converts the cut index to a float, beyond any reference: OPEN.
; The pixel comes from the last read (raster_snap_pixel: its first after the read fetches from the
; GPU, waited for, unless the last fetch still holds the rectangle).  After a depth or stencil read
; (g_rd_kind: gfx/raster.asm raster_read_kind) the input is the GEs' answer from the pixels' values
; (raster_read_entry), which a depth near 0.5 could make look like a reference: it passes as it is.
; Clobbers rcx, rdx, r8-r11.
pk_ref:
  sub rsp, 40
  mov rax, rcx
  cmp dword [g_rd_kind], 0                        ; (RK_REF: references)
  jne .out
  mov rdx, rcx
  shr rdx, 36
  cmp edx, 0xffe                                  ; field 3
  jne .out
  mov rdx, rcx
  shr rdx, 24
  and edx, 0xfff                                  ; field 2
  mov r8d, edx
  shr r8d, 8
  cmp r8d, 0xe
  je .staged
  mov r8d, ecx
  and r8d, 0xfff                                  ; field 0: F
  mov [rsp + 32], r8d
  mov r9, rcx
  shr r9, 12
  and r9d, 0xfff                                  ; field 1: y
  mov ecx, edx                                    ; x = field 2
  mov edx, r9d
  call raster_snap_pixel
  mov r8d, [rsp + 32]
  cmp r8d, 0xfff
  je .out                                         ; (no stage: the pixel as it is)
  mov edx, eax
  and edx, 0xfff                                  ; the pixel's field 0
  and rax, -0x1000
  bsf ecx, r8d                                    ; s (F = 0: field 0 is 0)
  jz .out
  shl edx, cl
  and edx, r8d
  or rax, rdx
  jmp .out
.staged:
  mov r9, rcx
  shr r9, 12
  and r9d, 0xfff                                  ; field 1
  mov r8d, r9d
  shr r8d, 4
  xor r8d, edx
  test r8d, 0xf                                   ; x[3:0] twice
  jnz .out
  shr r9d, 4                                      ; x[7:0]
  shr edx, 4
  and edx, 0xf
  shl edx, 8
  or r9d, edx                                     ; x
  mov edx, ecx
  and edx, 0xfff                                  ; y
  mov ecx, r9d
  call raster_snap_pixel
.out:
  add rsp, 40
  ret

; pk_pending(): a low PackerData word still waiting is an input by itself
pk_pending:
  cmp dword [pk_lo_ok], 0
  je .none
  mov dword [pk_lo_ok], 0
  mov rcx, [pk_lo]
  jmp pk_pixel                                    ; (its return is ours)
.none:
  ret

; pk_pixel(rcx = the 48-bit input): Comp 0-3 in turn, up to the first 0, which ends the list (ge.u
; writes a list only as far as its 0: X's 8-bit read leaves Comp 2, 3 as a 32-bit read set them,
; Comp 1, 0, 2, 1): 1-4 field n - 1, 5 the low 32 bits; TruncPad 0 as it is, 1 / 2 the top 4 / 8 bits of the 12-bit field, 3 the field widened
; to 16 bits (f << 4 | f >> 8; for 5 with TruncPad != 0 the field is bits 11:0); then Mask.  The
; FCG's packer does something else with it (sys/fcg.asm).
pk_pixel:
  cmp dword [g_fcg], 0
  jne fcg_pk_pixel
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov rsi, rcx
  xor ebx, ebx
.comp:
  lea rcx, [pk_comp]
  mov eax, [rcx + rbx*4]
  test eax, eax
  jz .done
  cmp eax, 5
  ja .next                                        ; (6, 7: not seen)
  je .raw
  lea ecx, [eax - 1]
  imul ecx, ecx, 12
  mov rdx, rsi
  shr rdx, cl
  and edx, 0xfff
  jmp .trunc
.raw:
  mov edx, esi
  cmp dword [pk_tp], 0
  je .masked
  and edx, 0xfff
.trunc:
  mov eax, [pk_tp]
  cmp eax, 1
  jne .t2
  shr edx, 8
  jmp .masked
.t2:
  cmp eax, 2
  jne .t3
  shr edx, 4
  jmp .masked
.t3:
  cmp eax, 3
  jne .masked
  mov eax, edx
  shl edx, 4
  shr eax, 8
  or edx, eax
.masked:
  and edx, [pk_mask]
  mov ecx, edx
  call pk_insert
.next:
  inc ebx
  cmp ebx, 4
  jb .comp
.done:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; pk_insert(ecx = component): ComponentSize bits; one wider than the bits left in the word is
; split, its first bits (the low ones with Direction 1, the high ones with 0) in this word.
; pk_insert_n(ecx = component, edx = n, 1-32): n bits of it
pk_insert:
  mov eax, [pk_cs]
  lea rdx, [pk_size]
  movzx edx, byte [rdx + rax]
pk_insert_n:
  push rbx
  push rsi
  sub rsp, 40
  mov esi, ecx
  mov ebx, edx
  cmp ebx, 32
  jae .wide
  mov ecx, ebx
  mov eax, 1
  shl eax, cl
  dec eax
  and esi, eax
.wide:
  mov eax, 32
  sub eax, [pk_pos]                               ; the bits left in this word
  cmp ebx, eax
  ja .split
  mov ecx, esi
  mov edx, ebx
  call pk_put
  jmp .out
.split:
  mov [rsp + 32], eax
  cmp dword [pk_dir], 0
  je .high_first
  mov ecx, esi                                    ; Direction 1: the low bits first
  mov edx, eax
  call pk_put
  mov ecx, [rsp + 32]
  mov edx, esi
  shr edx, cl
  mov ecx, edx
  mov edx, ebx
  sub edx, [rsp + 32]
  call pk_put
  jmp .out
.high_first:                                      ; Direction 0: the high bits first
  mov ecx, ebx
  sub ecx, eax
  mov edx, esi
  shr edx, cl
  mov ecx, edx
  mov edx, [rsp + 32]
  call pk_put
  mov ecx, esi
  mov edx, ebx
  sub edx, [rsp + 32]
  call pk_put
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; pk_put(ecx = bits, edx = n, at most the bits left): into the current word buffer at the
; position (Direction 1: from bit 0 up; 0: from bit 31 down); its other bits keep what the
; buffer held.  A full word goes out and the other buffer takes over.
pk_put:
  push rbx
  sub rsp, 32
  mov r8d, ecx
  mov r9d, edx
  mov eax, -1
  cmp r9d, 32
  jae .m
  mov ecx, r9d
  mov eax, 1
  shl eax, cl
  dec eax
.m:
  and r8d, eax
  mov ecx, [pk_pos]
  cmp dword [pk_dir], 0
  jne .sh
  mov ecx, 32
  sub ecx, [pk_pos]
  sub ecx, r9d
.sh:
  shl eax, cl                                     ; (0..31: n = 32 only at position 0)
  shl r8d, cl
  mov edx, [pk_buf]
  lea r10, [pk_img]
  mov r11d, [r10 + rdx*4]
  not eax
  and r11d, eax
  or r11d, r8d
  mov [r10 + rdx*4], r11d
  mov dword [pk_dirty], 1
  add [pk_pos], r9d
  cmp dword [pk_pos], 32
  jb .out
  call pk_emit
  mov dword [pk_pos], 0
  xor dword [pk_buf], 1
.out:
  add rsp, 32
  pop rbx
  ret

; pk_emit(): the current word buffer goes out as ODMA data, in Endian / Datastream order:
; Endian 0 reverses the units (Datastream 0 bytes, 1 halves, 2 words), 1 swaps the bytes inside
; each unit, 2 reverses the bytes, 3 leaves the word as it is
pk_emit:
  sub rsp, 40
  mov eax, [pk_buf]
  lea rcx, [pk_img]
  mov eax, [rcx + rax*4]
  mov ecx, [pk_end]
  cmp ecx, 3
  je .put
  cmp ecx, 2
  je .rev
  mov edx, [pk_ds]
  test edx, edx
  jnz .ds1
  bswap eax
  jmp .units
.ds1:
  cmp edx, 1
  jne .units
  rol eax, 16
.units:
  cmp ecx, 1
  jne .put
.rev:
  bswap eax
.put:
  mov edx, eax
  mov ecx, G_ODMA_DATA
  call oq_put
  mov dword [pk_dirty], 0
  add rsp, 40
  ret

; odma_run(): carry out queued GE stores until the queue is empty or an interrupt is waiting for
; the host's clear
odma_run:
  push rbx
  push rsi
  push rdi
  sub rsp, 32
  mov dword [od_line], -1                         ; (fcg_odma: the CPUs have run since)
  mov dword [od_page], -1
.next:
  cmp dword [gef_wait], 0
  jne .out
  cmp dword [oq_n], 0
  je .out
  mov eax, [oq_head]
  mov rcx, [oq_ptr]
  mov ebx, [rcx + rax*8]                          ; register
  mov esi, [rcx + rax*8 + 4]                      ; value
  inc eax
  and eax, [oq_mask]
  mov [oq_head], eax
  dec dword [oq_n]
  cmp ebx, G_ODMA_DATA
  je .data_lo
  cmp ebx, G_ODMA_DATA | OQ_HIGH
  je .data_hi
  cmp ebx, G_ODMA_COUNT
  je .count
  cmp ebx, G_ODMA_LITTLE
  je .le
  cmp ebx, G_ODMA_SWAP
  je .swap
  cmp ebx, G_ODMA_OFFSET
  je .offset
  cmp ebx, MPG_ODMA_TABLE
  je .list
  lea eax, [ebx - G_ODMA_OFFSET_SAVE]
  cmp eax, 4
  jb .save
  ; MPG_GEF_INTR
  mov [gef_cfg], esi
  test esi, [gef_en]
  jz .next
  mov ecx, TK_GEFINTR << 28 | 0xf << 24 | MPG_GEF_INTR
  mov edx, esi
  call trace
  mov dword [gef_wait], 1
  cmp dword [g_fcg], 0
  jne .fgef
  FIELD ecx, esi, 4, 15                           ; source id
  FIELD edx, esi, 8, 15                           ; CPU
  movzx r8d, sil                                  ; status = the vector
  call sbcc_send
  jmp .next
.fgef:                                            ; (the Onyx: an Ebus interrupt)
  mov ecx, esi
  call fcg_gef_int
  jmp .next
.count:
  mov [regs + R_ODMA_COUNT], esi
  mov dword [od_over], 0
  jmp .next
.le:
  and esi, 1
  mov [odma_le], esi
  jmp .next
.swap:                                            ; the two ODMA sets change places
  mov eax, [odma_list]
  mov ecx, [odma_list2]
  mov [odma_list], ecx
  mov [odma_list2], eax
  mov eax, [odma_pos]
  mov ecx, [odma_pos2]
  mov [odma_pos], ecx
  mov [odma_pos2], eax
  mov eax, [regs + R_ODMA_COUNT]
  mov ecx, [odma_count2]
  mov [regs + R_ODMA_COUNT], ecx
  mov [odma_count2], eax
  mov eax, [od_over]
  mov ecx, [od_over2]
  mov [od_over], ecx
  mov [od_over2], eax
  jmp .next
.list:
  mov [odma_list], esi
  jmp .next
.offset:
  mov [odma_pos], esi
  jmp .next
.data_lo:                                         ; (a 64-bit store: low word, then high)
.data_hi:
  call .word
  jmp .next
.save:                                            ; eax = register - 0x67: the other set's
  mov esi, [odma_pos2]                            ; register goes out as a data word of this
  test eax, eax                                   ; one (the stored value is unused)
  jz .save_out                                    ; 0x67 Offset Save: its position
  mov esi, [odma_count2]                          ; 0x68 WC Save: its count, bit 23 as it is
  dec eax                                         ; (GL picking's end: the hits' count)
  jz .save_out
  mov esi, [odma_list2]                           ; 0x69 PTP Save: its list
  dec eax
  jz .save_out
  mov esi, [odma_le]                              ; 0x6a LE Save: Little Endian (GUESS: never
.save_out:                                        ; stored by ge.u)
  call .word
  jmp .next

; .word (esi = the word): one ODMA word out, against the count.  Clobbers rdi (odma_run saved it).
.word:
  cmp dword [g_fcg], 0
  jne .fword
  mov eax, [regs + R_ODMA_COUNT]
  test eax, 0x7fffff
  jnz .counted
  test eax, 0x800000                              ; past the count: dropped; interrupt once
  jz .ret
  and dword [regs + R_ODMA_COUNT], ~0x800000
  mov eax, [regs + R_ODMA_INTR]
  test eax, 0x1000
  jz .ret
  FIELD ecx, eax, 4, 15
  FIELD edx, eax, 8, 15
  movzx r8d, al
  sub rsp, 40                                     ; (shadow space; .word runs one call deep)
  call sbcc_send
  add rsp, 40
.ret:
  ret
.counted:
  dec dword [regs + R_ODMA_COUNT]
  ; page = the list entry for pos >> 12 (a guest word in host RAM)
  mov eax, [odma_pos]
  shr eax, 12
  shl eax, 2
  add eax, [odma_list]
  mov ecx, [g_ram_size]
  lea edx, [rax + 4]
  cmp edx, ecx
  ja .skip                                        ; a list outside memory: dropped
%if BOARD_DMA_SNOOP
  mov edi, eax
  mov ecx, eax
  xor edx, edx
  sub rsp, 40
  call l2_dma                                     ; a dirty L2 line of the list is written back
  add rsp, 40                                     ; (the diags build their tables with cached
  mov eax, edi                                    ; stores)
  mov ecx, [g_ram_size]
%endif
  mov rdx, [g_ram]
  mov edi, [rdx + rax]
  and edi, ~0xfff
  mov eax, [odma_pos]
  and eax, 0xffc
  cmp dword [odma_le], 0
  je .be
  xor eax, 4                                      ; Little Endian: the doubleword's other word
.be:
  or edi, eax                                     ; pa
  lea edx, [rdi + 4]
  cmp edx, ecx
  ja .skip
%if BOARD_DMA_SNOOP
  mov ecx, edi
  mov edx, 1
  sub rsp, 40
  call l2_dma                                     ; the CPUs' L2s give the line up
  add rsp, 40
%endif
  mov rdx, [g_ram]
  mov [rdx + rdi], esi
%if BOARD_DMA_SNOOP
  mov ecx, edi
  mov edx, 4
  sub rsp, 40
  call l2_written
  add rsp, 40
%endif
.skip:
  add dword [odma_pos], 4
  ret
; The FCG's: the position is an I/O address, and the count with its bit 23 one 24-bit number: the
; word after the last borrows from bit 23 (0x800001 and two words leave 0x7FFFFF: ide's test,
; CONFIRMED), and interrupts.  That word and those after it are dropped (GUESS: they would go
; past the buffer), until a count is set again.
.fword:
  mov eax, [regs + R_ODMA_COUNT]
  cmp dword [od_over], 0
  jne .ret
  test eax, 0x7fffff
  jnz .fcounted
  test eax, 0x800000
  jz .ret
  dec dword [regs + R_ODMA_COUNT]
  mov dword [od_over], 1
  sub rsp, 40
  call fcg_overrun
  add rsp, 40
  ret
.fcounted:
  dec dword [regs + R_ODMA_COUNT]
  mov ecx, esi
  mov edx, [odma_pos]
  mov r8d, [odma_le]
  add dword [odma_pos], 4
  jmp fcg_odma                                    ; (the word, its I/O address, Little Endian)
.out:
  add rsp, 32
  pop rdi
  pop rsi
  pop rbx
  ret

; u32 mpg_pending(): non-zero when mpg_service has something to do on its next call, whatever the
; time: the host doesn't wait for time to pass then (dev_wait), nor -M's system thread
mpg_pending:
  mov eax, [release]
  cmp dword [g_pipe_threaded], 0                  ; -H: also the GE's queued stores, for
  je .ret                                         ; mpg_service
  or eax, [oq_force]
  cmp dword [gef_wait], 0
  jne .ret
  or eax, [oq_n]
.ret:
  ret

; void mpg_vsync(): the vertical retrace, once the device clock has reached it: the interrupt (when
; the guest has enabled it) and the next one's time.  The run loop looks every round, on either clock
; (host/b2r.asm dev_due), and dev_wait wakes for it (mpg_vsync_due), so a retrace comes within a
; round of when it is due.  The next one is a period after the one that was due, so the retrace
; keeps its phase however late a look comes, unless a host stall has passed that too: then a period
; after now, never a burst.  One rule for both clocks: until 2026-12-13 cycle time took the next
; from the look, which came only with the host side (every IO_CYCLES of CPU 0), so -f's retrace
; was 58.6 Hz on the IP17 and 52.1 Hz at 40 MHz.  When only the host side looked on host time too,
; an idle guest's retraces came 0-4.8 ms late and a program swapping on them carried that jitter to
; the screen: on a 240 Hz monitor 21% of ideas' frames stayed the even 4 refreshes (2026-11-12,
; docs/re-renderer.md "Pacing").  Clobbers the volatile registers.
mpg_vsync:
  cmp dword [present], 0
  je .ret
  mov rax, [g_node]                               ; the device clock (sys.inc)
  DEVCLOCK rax
  cmp rax, [next_vsync]
  jb .ret
  mov rdx, [next_vsync]
  add rdx, [vsync_period]
  cmp rdx, rax
  ja .vset
  mov rdx, [vsync_period]
  add rdx, rax
.vset:
  mov [next_vsync], rdx
  inc dword [g_retraces]                          ; (vk_present's pacing statistics)
  cmp dword [g_pipe_no], 0
  jne .no_tl
  mov ecx, [g_retraces]
  call pstat_retrace                              ; (the timeline, pipe 0's; keeps every register)
.no_tl:
  cmp dword [g_fcg], 0
  jne fcg_retrace                                 ; (the Onyx's: its own register, an Ebus interrupt)
  mov eax, [regs + 0x300]                         ; VIDEO0_INTR
  test eax, 0x1000
  jz .ret
  FIELD ecx, eax, 4, 15                           ; source id
  FIELD edx, eax, 8, 15                           ; CPU
  movzx r8d, al                                   ; status = the vector
  sub rsp, 40
  call sbcc_send
  add rsp, 40
.ret:
  ret

; u32 mpg_size(u32 w ecx, u32 h edx): while the machine runs: the format in the DG2 EEPROM is one of
; w x h from now on, at the display's present rate (a window's menu: host/sizeui.asm).  IRIX reads
; the EEPROM when it next starts its X server and loads the format, and the display goes with it
; (vof_loaded).  1: done; 0: the raster managers there are can't show that size
; (gfx/vof.asm vof_room), or the EEPROM has no format.  The caller holds the devices, so no CPU reads
; the EEPROM meanwhile (one halfway through it finds a wrong checksum, and IRIX takes its backup
; VOF, 1280x1024_60, until the next time)
mpg_size:
  push rbx
  sub rsp, 32
  mov ebx, edx
  shl ebx, 16
  or ebx, ecx
  call vof_room
  test eax, eax
  jz .out
  mov [g_vof_size], ebx
  mov ecx, [g_vof_hz]
  call dg2_fill
.out:
  add rsp, 32
  pop rbx
  ret

; u32 mpg_size_is() -> eax: the size of the DG2 EEPROM's format, w | h << 16, which IRIX's next X
; server has; 0: no format.  Any thread.  Clobbers edx, r8
mpg_size_is:
  mov r8, [dg2_ptr]
  xor eax, eax
  test r8, r8
  jz .ret
  cmp dword [r8], DG2_MAGIC
  jne .ret
  mov edx, [r8 + DG2_INFO + 4]
  bswap edx
  shl edx, 16
  mov eax, [r8 + DG2_INFO]
  bswap eax
  or eax, edx
.ret:
  ret

; u32 vof_note(eax = register, esi = value): a write to the VOF FPGA's registers, VC_VOF + 0 to 5,
; before vc_ptr has it.  What a load leaves in the FPGA is noted as far as vof_loaded compares it: a
; vertical state's lines (0xB105, the state in 0xB101) and a line type's length (0xB103 low, 0xB104
; high, the type in 0xB102; with 0xB100's bit 7 set the two take the display screen table's eight
; words).  eax = 1: a load has ended: 0xB100's DG_VOF_STOP was set and is no more; else 0.  A leaf;
; clobbers rcx, rdx, r8
vof_note:
  mov rdx, [vc_ptr]
  mov ecx, [rdx + VC_VOF*4]                       ; V_DG_VOF_CNTRL as it was
  cmp eax, 1
  jb .ctl
  cmp eax, 5
  je .lines
  cmp eax, 3
  jb .no
  test cl, 0x80
  jnz .no
  mov ecx, [rdx + (VC_VOF + 2)*4]                 ; the line type,
  and ecx, 15
  lea ecx, [rax + rcx*2 - 3]
  lea r8, [vl_lens]
  mov [r8 + rcx], sil
  jmp .no
.lines:
  mov ecx, [rdx + (VC_VOF + 1)*4]                 ; the vertical state
  and ecx, 63
  lea r8, [vl_lines]
  mov [r8 + rcx], sil
.no:
  xor eax, eax
  ret
.ctl:
  andn eax, esi, ecx
  and eax, VOF_STOP
  ret

; vof_loaded(): IRIX (or the PROM) has loaded a video format into the VOF FPGA and started it: the
; display goes with it when it is the DG2 EEPROM's, whose file info says its size, its rate and the
; cursor's offsets (the FPGA's tables say the timing alone: docs/re-display.md "The rest of the two
; sections").  Every load is the EEPROM's but setmon -n's, which IRIX shows at once and doesn't keep:
; that one leaves the display as it is, and so does one that the display can't show (vof_fits).
; Until 2026-12-27 the display kept the format it started with.  With -b the rate stays the Windows
; desktop's, and the EEPROM says so again.  In the CPU's write to 0xB100, the pipe not held
vof_loaded:
  push rbx
  push rsi
  sub rsp, 40
  mov rbx, [dg2_ptr]
  cmp dword [rbx], DG2_MAGIC
  jne .out
  call dg2_add
  bswap edx
  cmp [rbx + 8], edx                              ; (a format half written)
  jne .out
  lea r8, [vl_lines]                              ; the one loaded?
  xor ecx, ecx
.lines:
  movups xmm0, [r8 + rcx]
  movups xmm1, [rbx + DG2_LINES + rcx]
  pcmpeqb xmm0, xmm1
  pmovmskb eax, xmm0
  cmp eax, 0xffff
  jne .other
  add ecx, 16
  cmp ecx, 64
  jb .lines
  lea r8, [vl_lens]
  xor ecx, ecx
.lens:
  movzx eax, word [rbx + DG2_LENS + rcx*2]        ; (big-endian; IRIX writes one less, 0 for 0,
  xchg al, ah                                     ; and 9 bits of it: 6.2's kernel, 0x80175b00)
  sub eax, 1
  adc eax, 0
  xor ax, [r8 + rcx*2]
  test eax, 0x1ff
  jnz .other
  inc ecx
  cmp ecx, 16
  jb .lens
  lea rsi, [rbx + DG2_INFO]
  mov rcx, rsi
  call vof_fits
  test eax, eax
  jz .not
  mov eax, [rsi]                                  ; its size: the display's?
  bswap eax
  mov edx, [rsi + 4]
  bswap edx
  cmp eax, [g_vof_w]
  jne .size
  cmp edx, [g_vof_h]
  jne .size
  mov eax, [rsi + 8]                              ; yes: the cursor's offsets and the rate
  bswap eax
  mov [g_vof_fx], eax
  mov eax, [rsi + 0x0c]
  bswap eax
  mov [g_vof_fy], eax
  mov eax, [rsi + 0x1c]
  bswap eax
  mov [g_vof_hz], eax
  jmp .rate
.size:
  call pipe_sync                                  ; (what was drawn at the old size is drawn)
  mov rcx, rsi
  call disp_format
  call hx_sized
  call pipe_unlock
.rate:
  mov ecx, [vof_hz_b]
  test ecx, ecx
  jz .own
  call mpg_vsync_hz
  jmp .out
.own:
  mov ecx, [g_vof_hz]
  call vsync_rate
  jmp .out
.other:
  lea rcx, [s_vofother]
  jmp .say
.not:
  lea rcx, [s_vofnot]
.say:
  call log_str
  call log_nl
.out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; void mpg_vsync_hz(u32 Hz ecx): the display's video format at that rate instead of its own, before
; the guest's first instruction, and any other format's that IRIX loads later (vof_loaded): host -b
; gives the Windows desktop's refresh rate (2 to 250 Hz).
; The vertical retraces come at it, so the guest swaps (and counts retraces) at the rate the host's
; monitor shows them, and the format in the DG2 EEPROM says it (since 2026-12-23), so IRIX gives the
; true rate to a program that asks, as gfxinfo and Performer do.  Every retrace raises VIDEO0 as
; before, so IRIX's retrace-counted waits get that much shorter: a program that moves a fixed step a
; frame runs that much faster (docs/re-mpg.md "Vertical retrace").
mpg_vsync_hz:
  mov [vof_hz_b], ecx
  mov r8, [dg2_ptr]
  cmp dword [r8], DG2_MAGIC                       ; (left erased by an image too short: no format)
  jne vsync_rate
  mov [g_vof_hz], ecx
  mov r9d, ecx
  bswap ecx
  mov [r8 + DG2_HZ], ecx
  call dg2_sum
  mov ecx, r9d
  ; fall through

; vsync_rate(u32 Hz ecx): a vertical retrace every 1 / Hz s of the device clock.  Clobbers eax, edx
vsync_rate:
  test ecx, ecx
  jz .ret
  mov eax, [g_cpu_hz]
  xor edx, edx
  div ecx
  mov [vsync_period], rax
.ret:
  ret

; dg2_sum(): the checksum in the DG2 EEPROM's header, made anew: the byte sum of 16 .. DG2_EE_SIZE.
; Clobbers eax, ecx, edx, r8
dg2_sum:
  call dg2_add
  bswap edx
  mov [r8 + 8], edx
  ret

; dg2_add() -> edx = that sum, r8 = the EEPROM.  Clobbers eax, ecx
dg2_add:
  mov r8, [dg2_ptr]
  mov ecx, 16
  xor edx, edx
.sum:
  movzx eax, byte [r8 + rcx]
  add edx, eax
  inc ecx
  cmp ecx, DG2_EE_SIZE
  jb .sum
  ret

; u64 mpg_vsync_due(): the device clock of the next vertical retrace (all ones without the board),
; for dev_wait.  Keeps every register but rax.
mpg_vsync_due:
  mov rax, -1
  cmp dword [present], 0
  je .ret
  mov rax, [next_vsync]
.ret:
  ret

; void mpg_3way(node_t *rcx, u32 pa edx, u32 halfword r8d, u32 end r9d): a 3-way transfer moved
; memory words to the graphics board (sys/node.asm: after the trigger, the start write and an end
; write in another line each move words).  The board keeps the words the transfer asked for and
; they go into the FIFO as data words, as stores to FIFO offset 0 would.
; Every special write's halfword has the pipe in bit 6, 1 for pipe 1: the two boards share the
; trigger.  (CONFIRMED in IRIX's code: X's re.so ORs 0x40 into the starts, continuations and ends
; it makes for board 1, as libgl's and libGLcore's do; and the count's register, 0x600, is 6 bits.)
; How it picks the words is a GUESS, fitted to the X server's venSeqData3/4/26_ip7 (re.so) and
; IRIS GL's vertex and matrix blocks: the start write's halfword is (high byte) | (bit 7: a
; continuation) | (bits 5:0: word count - 1); a start that isn't a continuation begins a block
; of that many words.  Each special write moves its 16-byte line, as the patent has the L2 do:
; the block's first start from its own word to the line's end (a block needn't begin on a
; line), every later one (an end, a continuation start) the whole line; words past the block's
; count are dropped.  The X server writes the start at the block's first word, then an end at
; each line's last word and a continuation start at the next line's first; GL writes every 16
; bytes from an unaligned start.  Both make one stream that way.  (An earlier rule - four words
; from each start's own word, an end's the four after - duplicated two words of X's context
; loads, u.lo C0, whenever the block began 8 bytes into a line: their clip went in two slots
; late, and xterm's text past its fourth row piled up.)  The high byte is the graphics command (the
; patent says so): a nonzero one makes the block's first word that user-lo command's own word,
; as a store to FIFO offset command * 8 would, and the rest its data.  IRIS GL sends its
; vertices this way (0x0a01: command 0x0a with 2 words, 0x0f02: 0x0f with 3, 0x6b0f: 0x6b with
; a 4x4 matrix); the X server only uses 0 (its command goes first, as an ordinary FIFO store).
; Each high byte is logged once.
mpg_3way:
  FIELD eax, r8d, 6, 1                            ; the pipe
  PIPE_ENTER rax
  test rbp, rbp
  jz .ret                                         ; (there is no such pipe)
  cmp dword [present], 0
  je .ret
  mov dword [g_idle_active], 1                    ; the guest is busy (dev_wait: see the extern)
  inc qword [g_ps + CS_3WAY]                      ; (pstat)
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 80                                     ; [rsp + 32] the line's words for the ring
  mov dword [rsp + 64], 0                         ; ({offset, data}, 4 at most), [rsp + 64] how many
  mov ebx, edx                                    ; pa
  mov ecx, r8d                                    ; (the trace's record)
  movzx ecx, cx
  mov eax, r9d
  and eax, 1
  shl eax, 24
  or ecx, eax
  or ecx, TK_3WAY << 28
  mov r12d, r8d
  mov esi, r9d
  call trace                                      ; (edx = pa; keeps rbx, rsi, rdi)
  mov r8d, r12d
  mov r9d, esi
  mov r12d, r9d                                   ; end?
  test r9d, r9d
  jnz .range
  test r8d, 0x80
  jnz .range                                      ; a continuation: the count goes on
  mov eax, r8d
  and eax, 0x3f
  inc eax
  mov [tw_left], eax
  FIELD eax, r8d, 8, 0xff                         ; the command (0: data words only)
  mov [tw_cmd], eax
  lea rcx, [tw_seen]                              ; logged once
  bts [rcx], eax
  jc .first
  mov esi, r8d
  LOG "mpg: 3-way transfer, halfword ", HEX32 esi, NL
.first:
  mov esi, ebx                                    ; the block's first start: from its word
  and esi, ~3
  jmp .have
.range:
  mov esi, ebx                                    ; the others: the whole line
  and esi, ~15
.have:
  mov edi, esi
  or edi, 15
  and edi, ~3                                     ; (the line's last word)
  lea eax, [rdi + 4]
  cmp eax, [g_ram_size]
  ja .out                                         ; (outside memory: nothing)
%if BOARD_DMA_SNOOP
  mov ecx, esi
  xor edx, edx
  call l2_dma                                     ; "from memory or whichever L2 holds it dirty"
%endif
.word:
  cmp dword [tw_left], 0
  je .out
  dec dword [tw_left]
  mov rax, [g_ram]
  mov edx, [rax + rsi]
  mov ebx, edx
  mov r12d, [tw_cmd]                              ; FIFO offset command * 8: the command's
  shl r12d, 3                                     ; own word, then offset 0: data words
  mov dword [tw_cmd], 0
  mov ecx, r12d
  or ecx, TK_FIFO << 28 | 0xf << 24
  call trace
  cmp dword [g_pipe_threaded], 0
  je .now
  mov eax, [rsp + 64]                             ; with the pipe thread: kept for .out, which
  mov [rsp + 32 + rax*8], r12d                    ; publishes the line's words at once
  mov [rsp + 36 + rax*8], ebx
  inc eax
  mov [rsp + 64], eax
  jmp .next
.now:
  mov ecx, r12d                                   ; without: each runs now, as it comes
  mov edx, ebx
  call pipe_fifo
.next:
  add esi, 4
  cmp esi, edi
  jbe .word
.out:
  mov edx, [rsp + 64]
  test edx, edx
  jz .sent
  lea rcx, [rsp + 32]
  call pipe_fifo_n
.sent:
  add rsp, 80
  pop r12
  pop rdi
  pop rsi
  pop rbx
.ret:
  PIPE_LEAVE
  ret

; u32 mpg_gather_3way(gat_t *rcx, u32 pa edx, u32 halfword r8d, u32 end r9d): mpg_3way for a CPU on a
; thread of its own (sys/mt.asm "Gathered stores"), which doesn't hold the device lock: the line's
; words, read from memory now as mpg_3way does, go behind those in the CPU's gat_t (which has room
; for four more and is this pipe's) instead of into the FIFO.  What is left of the block (tw_left,
; tw_cmd) is the pipe's, so in effect the process's that has the pipe: IRIX keeps the count with the
; process (register 0x600), and takes a pipe from one only once its CPU is out of it.  0: done.  1:
; not taken, nothing changed: the first of its command byte, which mpg_3way logs.  No trace here:
; -g has no threads.  Keeps edx, r8, r9; clobbers the other volatile registers.
mpg_gather_3way:
  FIELD eax, r8d, 6, 1                            ; the pipe
  PIPE_ENTER rax
  test rbp, rbp
  jz .none
  cmp dword [present], 0
  je .none
  push rbx
  push rsi
  push rdi
  mov esi, edx
  test r9d, r9d
  jnz .range
  test r8d, 0x80
  jnz .range                                      ; a continuation: the count goes on
  FIELD eax, r8d, 8, 0xff                         ; the command
  mov r10d, eax
  shr r10d, 5
  lea r11, [tw_seen]
  mov r10d, [r11 + r10*4]
  bt r10d, eax                                    ; (modulo 32)
  jnc .log
  mov r10d, r8d
  and r10d, 0x3f
  inc r10d
  mov [tw_left], r10d
  mov [tw_cmd], eax
  and esi, ~3                                     ; the block's first start: from its word
  jmp .have
.range:
  and esi, ~15                                    ; the others: the whole line
.have:
  inc dword [rcx + gat_t.lines]
  mov edi, esi
  or edi, 15                                      ; (the line's last byte)
  cmp edi, [g_ram_size]
  jae .out                                        ; (outside memory: nothing)
  mov r10d, [tw_left]
  test r10d, r10d
  jz .out
  mov r11d, [tw_cmd]                              ; FIFO offset command * 8: the command's own
  shl r11d, 3                                     ; word, then offset 0: data words
  mov eax, [rcx + gat_t.n]
  mov rbx, [g_ram]
  add rdi, rbx
  add rsi, rbx
.word:
  mov ebx, [rsi]
  mov [rcx + gat_t.w + rax*8], r11d
  mov [rcx + gat_t.w + rax*8 + 4], ebx
  xor r11d, r11d
  inc eax
  dec r10d
  jz .last
  add rsi, 4
  cmp rsi, rdi
  jb .word
.last:
  mov [tw_left], r10d
  mov dword [tw_cmd], 0
  mov [rcx + gat_t.n], eax
.out:
  pop rdi
  pop rsi
  pop rbx
.none:
  xor eax, eax
  PIPE_LEAVE
  ret
.log:
  pop rdi
  pop rsi
  pop rbx
  mov eax, 1
  PIPE_LEAVE
  ret

; void mpg_p3way(node_t *rcx, u32 pa edx, u32 halfword r8d, u32 *words r9): the IP17's pseudo-3way
; (sys/ip17.asm p3way_store).  The RMP latched four words from the CPU's set and go stores (A, B,
; C, D, at r9) and made the halfword from their addresses (the set's command byte, the go's
; continuation, pipe and count byte); it sends the four as one 3-way line.  The pipe is bit 6, as
; mpg_3way's (CONFIRMED: 6.2's rec.so, sub_5F5BE1B0, adds 0x200 to the go's address for board 1;
; p3way_store sets it too for a go to the page IRIX has for pipe 1 here), and the count follows its
; rule: a halfword without the continuation bit (7) begins a block of (bits 5:0) + 1 words whose
; first word goes to FIFO offset command * 8 (bits 15:8; 0 = data words only); later words are data
; (offset 0), and words past the block's count are dropped (rec.so's venSeqData3_ip17 sends three,
; the fourth register stale).  INFERRED from IRIX 6.2's rec.so (venSeqData*_ip17, venLoadGC_ip17:
; IDA, build/ip17/ida62) and the IP7 halfword above; the RMP side is a GUESS.
mpg_p3way:
  FIELD eax, r8d, 6, 1                            ; the pipe
  PIPE_ENTER rax
  test rbp, rbp
  jz .ret
  cmp dword [present], 0
  je .ret
  inc qword [g_ps + CS_3WAY]                      ; (pstat)
  push rbx
  push rsi
  push rdi
  push r12
  sub rsp, 80                                     ; [rsp + 32] the words for the ring ({offset,
  mov rsi, r9                                     ; data}, 4 at most)
  mov edi, r8d                                    ; the halfword
  mov ecx, r8d                                    ; (the trace's record: the halfword, end 0,
  movzx ecx, cx                                   ; data = the go's pa)
  or ecx, TK_3WAY << 28
  call trace
  test edi, 0x80
  jnz .go                                         ; a continuation: the count goes on
  mov eax, edi
  and eax, 0x3f
  inc eax
  mov [tw_left], eax
  FIELD eax, edi, 8, 0xff
  mov [tw_cmd], eax
  lea rcx, [tw_seen]                              ; each command byte logged once
  bts [rcx], eax
  jc .go
  LOG "mpg: pseudo-3way transfer (IP17), halfword ", HEX32 edi, NL
.go:
  xor ebx, ebx                                    ; the register: A, B, C, D
  xor edi, edi                                    ; the words taken
.word:
  cmp dword [tw_left], 0
  je .out
  dec dword [tw_left]
  mov r12d, [tw_cmd]                              ; FIFO offset command * 8: the command's own
  shl r12d, 3                                     ; word, then offset 0: data words
  mov dword [tw_cmd], 0
  mov eax, [rsi + rbx*4]
  mov [rsp + 32 + rdi*8], r12d
  mov [rsp + 36 + rdi*8], eax
  inc edi
  mov edx, eax
  mov ecx, r12d
  or ecx, TK_FIFO << 28 | 0xf << 24
  call trace
  inc ebx
  cmp ebx, 4
  jb .word
.out:
  test edi, edi
  jz .sent
  lea rcx, [rsp + 32]                             ; (pipe_fifo_n: into the ring together with the
  mov edx, edi                                    ; pipe thread, else each through pipe_fifo)
  call pipe_fifo_n
.sent:
  add rsp, 80
  pop r12
  pop rdi
  pop rsi
  pop rbx
.ret:
  PIPE_LEAVE
  ret

; u32 mpg_there(): 1 if the first pipe's board is there.
mpg_there:
  mov rax, [g_pipes]
  test rax, rax
  jz .ret
  mov eax, [rax + PIPE_OFS(present)]
.ret:
  ret

; u32 mpg_p3way_n(const u64 *entries rcx, u32 n edx, u32 *latches r8): of the stores that the IP17's CPU has
; posted (sys/ip17.asm "Posted stores": {u32 offset in the pseudo-3way page, or P3W_PLAIN | offset in the
; FIFO, u32 word} each), how many from the first on are whole sends as IRIX 6.2's senders make them, or
; plain stores into the FIFO: those are done, as p3way_store, mpg_p3way and mpg_write do them one by
; one.  The first pipe's.  latches: p3way_store's, if they are that pipe's now, else 0 (no send is taken).
; A send is
;   - a set's doubleword, A and B, at command << 3;
;   - a go's, C and D, at 0x1800 + (count byte << 3): its first word alone sends if it begins a block of 3
;     words or fewer, and the second, if there is one, is passed over.
; So what goes to the pipe are the entries' own words in their order, with 0 for their offsets, or, at a
; block's first, the command << 3, which is the set's own: 32 bytes copied through a mask.  Never more
; words than entries.  Anything else ends the run: a command byte not seen before (mpg_p3way logs it),
; the second pipe's bit, half of a send, a register's word of an IDMA, every word of a trace (-g).
P3W_GO    equ 0x1800                              ; a go's first address
P3W_BYTE  equ 0xff << 3                           ; what of an address is the command or the count byte
P3W_MORE  equ 0x80 << 3                           ; the count byte's: the block goes on
P3W_OTHER equ 0x40 << 3                           ; ... the second pipe
align 16
mpg_p3way_n:
  push rbp
  xor eax, eax
  mov rbp, [g_pipes]
  mov r10d, [idma_armed]
  or r10d, [tw_cmd]
  jnz .none
  cmp qword [g_mpg_trace], 0
  jne .none
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  push r14
  push r15
  sub rsp, 56
  mov rsi, rcx
  mov [rsp + 32], rcx
  lea r12, [rcx + rdx*8]                          ; the end
  mov r13, r8
  mov ecx, edx
  call pipe_take                                  ; the place in the pipe's ring
  mov rdi, rax
  mov [rsp + 40], rax
  vmovdqu ymm1, [p3w_first]
  vmovdqu ymm2, [p3w_later]
  mov r11d, [tw_left]
  xor r14d, r14d                                  ; the last send's entries
  xor r15d, r15d                                  ; the last D's
  xor r9d, r9d                                    ; sends
  xor r10d, r10d                                  ; plain stores
.next:
  cmp rsi, r12
  jae .end
  mov ecx, [rsi]
  test ecx, ecx
  js .plain
  test r13, r13
  jz .end
  lea rax, [rsi + 3*8]
  cmp rax, r12
  ja .end
  mov edx, [rsi + 2*8]
  lea r8d, [rdx - P3W_GO]                         ; r8d = the count byte << 3
  mov eax, ecx
  or eax, r8d
  and eax, ~P3W_BYTE
  mov ebx, r8d
  and ebx, P3W_OTHER
  or eax, ebx
  lea ebx, [rcx + 4]
  xor ebx, [rsi + 8]
  or eax, ebx
  jnz .end
  add edx, 4                                      ; where the go's second word is
  test r8d, P3W_MORE
  jnz .later
  mov eax, ecx                                    ; (the command byte: seen before?)
  shr eax, 3 + 5
  mov eax, [tw_seen + rax*4]
  mov ebx, ecx
  shr ebx, 3
  bt eax, ebx
  jnc .end
  cmp r8d, 2 << 3
  ja .first
  vpand ymm0, ymm1, [rsi]                         ; a block of 3 words or fewer, the go's first one
  vmovdqu [rdi], ymm0                             ; the last
  lea rdi, [rdi + r8 + 8]
  xor r11d, r11d
  inc r9d
  mov r14, rsi
  add rsi, 3*8
  cmp rsi, r12
  jae .end
  cmp [rsi], edx
  jne .next
  mov r15, rsi                                    ; its second: into D only
  add rsi, 8
  jmp .next
.first:                                           ; a longer one's first four words
  lea rax, [rsi + 4*8]
  cmp rax, r12
  ja .end
  cmp [rsi + 3*8], edx
  jne .end
  vpand ymm0, ymm1, [rsi]
  vmovdqu [rdi], ymm0
  add rdi, 4*8
  shr r8d, 3
  lea r11d, [r8 + 1 - 4]
  jmp .sent
.later:                                           ; four more, or what is left of it
  lea rax, [rsi + 4*8]
  cmp rax, r12
  ja .end
  cmp [rsi + 3*8], edx
  jne .end
  vpand ymm0, ymm2, [rsi]
  vmovdqu [rdi], ymm0
  mov eax, 4
  cmp eax, r11d
  cmova eax, r11d
  sub r11d, eax
  lea rdi, [rdi + rax*8]
.sent:
  inc r9d
  mov r14, rsi
  lea r15, [rsi + 3*8]
  add rsi, 4*8
  jmp .next
.plain:
  mov rax, [rsi]
  btr rax, 31
  mov [rdi], rax
  add rsi, 8
  add rdi, 8
  inc r10d
  jmp .next
.end:
  vzeroupper
  mov [tw_left], r11d
  add [g_ps + CS_3WAY], r9                        ; (pstat)
  add [g_ps + CS_DIRECT], r10
  test r10d, r10d
  jz .latches
  mov dword [g_idle_active], 1                    ; (mpg_write)
.latches:                                         ; as the last of the sends leaves them
  test r14, r14
  jz .give
  mov eax, [r14 + 4]
  mov [r13 + 1*4], eax                            ; A
  mov eax, [r14 + 8 + 4]
  mov [r13 + 2*4], eax                            ; B
  mov eax, [r14 + 2*8 + 4]
  mov [r13 + 3*4], eax                            ; C
  test r15, r15
  jz .no_d
  mov eax, [r15 + 4]
  mov [r13 + 4*4], eax                            ; D
.no_d:
  mov eax, [r14]
  shl eax, 8 - 3
  mov ecx, [r14 + 2*8]
  lea edx, [rcx + PA_P3WAY + 4]
  shr ecx, 3
  mov al, cl
  mov [r13 + 5*4], eax                            ; CNTCMD
  xor eax, eax                                    ; the go's second word is still to be passed over, or
  lea rcx, [r14 + 3*8]                            ; was there
  cmp rcx, r15
  cmovne eax, edx
  mov [r13 + 6*4], eax
.give:
  mov rcx, rdi
  sub rcx, [rsp + 40]
  shr ecx, 3
  call pipe_give
  mov rax, rsi
  sub rax, [rsp + 32]
  shr eax, 3
  add rsp, 56
  pop r15
  pop r14
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
.none:
  pop rbp
  ret

;  IDMA (input DMA): the host stores a privileged-hi 0xFF command whose word is the physical
;  address of a list of venice_idmavec {u32 base, u32 words} (with bit 0 set: GUESS, a flag;
;  the diags always set it), then one more word, the config:
;  count of list entries 15:0 | interrupt vector 23:16 | destination CPU 27:24 | enable 31
;  (venice.h VENICE_IDMA_INTR_CONFIG; the diags' vd_set_idma).  The MPG keeps both to itself
;  (the CP never sees them: the diags start IDMA while a CP handler is POPping the data), reads
;  the listed memory and feeds every word into the FIFO as data, then sends the interrupt if
;  enabled (vector 0xa0 for pipe 0: VENICE_IDMA_VECTOR).  Here the whole transfer happens at
;  the config store.  GUESS: the count is list entries (the diags' IDMA_PIO "Fast": 512 entries
;  of 0x400 words, and the GE then reports 0x80000 words).  The sequence id (0x104) counts the
;  transfers.  IDMA control (0x100): CP command 7:0, passthrough 10, unstoppable 11 (venice_mpg.h),
;  all writable; privileged-hi 0xFE clears passthrough, 0xFD unstoppable (the diags'
;  IDMA_ODMA Interrupt).  Not modelled: stopping a transfer (it is over at once here).

; u32 idma_take(u32 FIFO offset ecx, u32 data edx): 1 if the MPG took the store for IDMA
idma_take:
  FIELD eax, ecx, 3, 0x3ff                        ; tag
  cmp eax, 0x3fe                                  ; privileged-hi 0xFE / 0xFD (the CP drops
  jne .not_fe                                     ; their word): passthrough / unstoppable off
  and dword [regs + R_IDMA_CNTL], ~0x400          ; (the diags' IDMA_ODMA Interrupt)
  jmp .no
.not_fe:
  cmp eax, 0x3fd
  jne .not_fd
  and dword [regs + R_IDMA_CNTL], ~0x800
  jmp .no
.not_fd:
  cmp eax, 0x3ff
  jne .not_cmd
  mov [idma_addr], edx                            ; privileged-hi 0xFF: the list
  mov dword [idma_armed], 1
  OPEN 0
  mov eax, 1
  ret
.not_cmd:
  cmp dword [idma_armed], 0
  je .no
  mov dword [idma_armed], 0
  OPEN 1
  test eax, eax
  jnz .no                                         ; (a command, not the config: on to the CP)
  sub rsp, 40
  mov ecx, [idma_addr]
  and ecx, ~7                                     ; (the diags set bit 0: GUESS, a flag)
  call idma_run                                   ; edx = the config
  add rsp, 40
  mov eax, 1
  ret
.no:
  xor eax, eax
  ret

; void idma_run(u32 list pa ecx, u32 config edx): the transfer (see above)
idma_run:
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 48                                      ; (home area + a slot at 32)
  mov r12d, ecx                                   ; the list entry
  mov r13d, edx
  movzx ebx, dx                                   ; entries left
.entry:
  test ebx, ebx
  jz .done
  lea eax, [r12 + 8]
  cmp eax, [g_ram_size]
  ja .done                                        ; (a list outside memory: the end)
%if BOARD_DMA_SNOOP
  mov ecx, r12d
  xor edx, edx
  call l2_dma                                     ; (from memory or whichever L2 holds it dirty)
%endif
  mov rax, [g_ram]
  mov esi, [rax + r12]                            ; base
  mov edi, [rax + r12 + 4]                        ; words
  add r12d, 8
  dec ebx
  test esi, 15                                    ; (the first line of a block)
  jz .word
%if BOARD_DMA_SNOOP
  mov ecx, esi
  xor edx, edx
  call l2_dma
%endif
.word:
  test edi, edi
  jz .entry
  lea eax, [rsi + 4]
  cmp eax, [g_ram_size]
  ja .entry                                       ; (outside memory: the rest of the block dropped)
%if BOARD_DMA_SNOOP
  test esi, 15
  jnz .coherent
  mov ecx, esi
  xor edx, edx
  call l2_dma
.coherent:
%endif
  mov rax, [g_ram]
  mov edx, [rax + rsi]
  mov [rsp + 32], edx
  mov ecx, TK_FIFO << 28 | 0xf << 24              ; FIFO offset 0: a data word (replays see the
  call trace                                      ; words, not the IDMA)
  xor ecx, ecx
  mov edx, [rsp + 32]
  call pipe_fifo
  add esi, 4
  dec edi
  jmp .word
.done:
  mov eax, [regs + R_IDMA_SEQ]                    ; the sequence id counts transfers (GUESS:
  inc eax                                         ; IDMA_ODMA Sequencer, 32 one-word transfers,
  movzx eax, ax                                   ; wants 32)
  mov [regs + R_IDMA_SEQ], eax
  test r13d, r13d                                 ; enable: the interrupt
  jns .out
  mov eax, r13d
  shr eax, 16
  movzx r8d, al                                   ; status = the vector
  mov ecx, r8d
  shr ecx, 4                                      ; source id
  FIELD edx, r13d, 24, 15                         ; CPU
  call sbcc_send
.out:
  add rsp, 48
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  ret

; odma_reset(): MPG RESET drops what the GE had queued, the wait for the host's clear, the GEF
; config, Little Endian, the second ODMA set and an armed IDMA.  The current list and position stay
; (regs_reset has the count).
mpg_odma_reset:
odma_reset:
  xor eax, eax
  mov [od_over], eax
  mov [od_over2], eax
  mov [idma_armed], eax
  OPEN 1
  mov [odma_le], eax
  mov [odma_list2], eax
  mov [odma_pos2], eax
  mov [odma_count2], eax
  mov [oq_head], eax
  mov [oq_tail], eax
  mov [oq_n], eax
  mov [gef_wait], eax
  mov [release], eax
  mov [gef_cfg], eax
  ret

; void mpg_finish(): write out and close the trace
mpg_finish:
  sub rsp, 40
  call trace_flush
  mov rcx, [trace_h]
  cmp rcx, -1
  je .no
  call CloseHandle
  mov qword [trace_h], -1
.no:
  add rsp, 40
  ret

; trace_flush(): write the buffered records.  Preserves nothing but the callee-saved registers.
trace_flush:
  sub rsp, 40
  mov rcx, [trace_h]
  cmp rcx, -1
  je .no
  mov r8d, [tbuf_n]
  test r8d, r8d
  jz .no
  add [trace_done], r8
  mov rdx, [tbuf_ptr]
  call os_write
.no:
  mov dword [tbuf_n], 0
  add rsp, 40
  ret

; u64 mpg_trace_pos(): where the -g trace has got to, in bytes (written and buffered: the positions
; tracescan prints and getest -r stops at), or -1 without a trace.  A capture records it
; (gfx/capture.asm, the header's +136), so its moment can be found in the trace.  Clobbers rax.
mpg_trace_pos:
  mov rax, -1
  cmp qword [trace_h], -1
  je .r
  mov eax, [tbuf_n]
  add rax, [trace_done]
.r:
  ret

; trace(ecx = kind << 28 | be << 24 | offset, edx = data): one record.  Preserves rbx, rsi, rdi
; and the other callee-saved registers (and nothing else).
mpg_trace:
trace:
  cmp qword [trace_h], -1
  je .no
  mov eax, [tbuf_n]
  mov r8, [tbuf_ptr]
  mov [r8 + rax], ecx
  mov [r8 + rax + 4], edx
  add eax, 8
  mov [tbuf_n], eax
  cmp eax, TBUF_SIZE
  jb .no
  sub rsp, 40
  call trace_flush
  add rsp, 40
.no:
  ret

; void mpg_vc_write(u32 address ecx, u32 value edx): a write on the DG2's VC bus, from the CPU
mpg_vc_write:
  push rbx
  push rsi
  sub rsp, 40
  movzx ebx, cx
  mov esi, edx
  mov dword [rsp + 32], 0                         ; (1: a video format's load is over)
  lea eax, [rbx - VC_VOF]                         ; the VOF FPGA's
  cmp eax, 6
  jae .vcw_word
  call vof_note
  mov [rsp + 32], eax
.vcw_word:
  mov eax, ebx
  mov rdx, [vc_ptr]
  mov [rdx + rax*4], esi
  sub eax, 0x8000                                 ; the DG2 EEPROM (0x8000-0x9fff): its byte, written
  cmp eax, DG2_SIZE                               ; at once.  The kernel's venice_set_dg2_eeprom
  jae .vcw_not_eeprom                             ; (6.2 IP17 0x80186990, setmon / inst's exit
  mov rdx, [dg2_ptr]                              ; commands) writes up to 64 bytes at 0x8000 + i,
  mov [rdx + rax], sil                            ; then reads the last back until it matches (GUESS:
.vcw_not_eeprom:                                  ; the write cycle never shows; the bytes last this run)
  mov ecx, ebx
  or ecx, TK_VCWRITE << 28 | 0xf << 24
  mov edx, esi
  call trace
  call pipe_lock                                  ; (-H: the VC bus state is the pipe's too)
  mov ecx, ebx                                    ; what scan-out needs (gfx/raster.asm)
  mov edx, esi
  cmp dword [g_cap_on], 0
  je .vcw_go
  call cap_vc                                     ; (a capture open: gfx/capture.asm; keeps ecx, edx)
.vcw_go:
  call gfx_vc
  cmp ebx, 0xb0a0                                 ; a VLIST call of STAGE_CURSOR_POS (0x224):
  jne .vcw_done                                   ; IRIX's kernel moving the cursor at the retrace
  cmp esi, 0x80000224                             ; (sys/irixcur.asm)
  jne .vcw_done
  cmp dword [g_fcg], 0                            ; (the Onyx's IRIX 6.5 keeps it elsewhere: not
  jne .vcw_done                                   ; looked for yet)
  call irixcur_load
.vcw_done:
  call pipe_unlock
  cmp dword [rsp + 32], 0
  je .vcw_out
  call vof_loaded                                 ; (the display goes with it)
.vcw_out:
  add rsp, 40
  pop rsi
  pop rbx
  ret

; u32 vc_read(ecx = VC address)
mpg_vc_read:
vc_read:
  movzx ecx, cx
  cmp ecx, 0xa130
  je .rm
  cmp ecx, 0xa230
  je .rm2
  cmp ecx, 0xa630
  je .done4
  cmp ecx, 0xa430
  je .done1
  lea eax, [rcx - 0x8000]
  cmp eax, 0x2000
  jb .eeprom
  call gfx_vc_read                                ; the SRAM, XMAPs, cursor and DAC memories
  test edx, edx                                   ; (gfx/raster.asm; a leaf, keeps ecx)
  jnz .got
  mov rax, [vc_ptr]                               ; anything else: the last word written there
  mov eax, [rax + rcx*4]
.got:
  ret
.rm:                                              ; XMAP1: the boards present, active low, RM0
  mov ecx, [g_recfg]                              ; first: 0xE one board, 0xC two, 0 four (the
  mov eax, 1                                      ; configuration's, gfx/vof.asm recfg_rms; its
  shl eax, cl                                     ; first dword, recfg.rms)
  dec eax
  not eax
  and eax, 0xf
  ret
.rm2:                                             ; XMAP2: 0xE, so 0xEE, 0xEC or 0xE0 together
  mov eax, 0xe                                    ; (the Onyx's driver wants 0xF here: anything
  cmp dword [g_fcg], 0                            ; else is an "illegal RM4 board termination",
  je .rm2_ret                                     ; V22:venice.o 0xc06c)
  mov eax, 0xf
.rm2_ret:
  ret
.done4:
  mov eax, 0xf                                    ; Xilinx DONE: vfc, vif, vof, di_ctrl
  ret
.done1:
  mov eax, 8                                      ; Xilinx DONE: vdrc
  ret
.eeprom:                                          ; DG2 EEPROM byte eax
  mov rcx, [dg2_ptr]
  movzx eax, byte [rcx + rax]
  ret

; void mpg_jt_tms(u32 value ecx): the JTAG TMS register written (the chain in regs' R_UBUS2, in
; the MPG's form)
mpg_jt_tms:                                       ; a DR scan: of the DG chain, its IDCODE first;
  cmp ecx, JT_TMS_STAY                            ; of a present RM's, its bits counted from 0
  je .out                                         ; (.jt_rm); staying in it keeps the count
  mov dword [jt_rmpos], -1
  cmp ecx, JT_TMS_DR
  jne .out
  mov eax, [regs + R_UBUS2]
  and eax, 0x7c
  cmp eax, JT_CHAIN_DG
  je .jt_dg
  cmp eax, JT_RM_LAST
  ja .out
  shr eax, 2
  cmp eax, [g_recfg + RECFG_RMS]                  ; (a board the XMAPs report)
  jae .out
  mov dword [jt_rmpos], 0
  jmp .out
.jt_dg:
  mov dword [jt_dr], DG_IDCODE
.out:
  ret

; void mpg_jt_data(u32 value ecx): the JTAG data register written (it is in regs' R_JTDATA): the
; bits go round the chain, and what comes out is in the register
mpg_jt_data:                                      ; DG chain: shift the value in, what comes out
  mov r10d, ecx                                   ; reads back
  mov eax, [regs + R_UBUS2]
  mov ecx, eax
  and ecx, 0x7c
  cmp ecx, JT_CHAIN_DG
  je .jt_dgdata
  mov ecx, [jt_rmpos]
  test ecx, ecx
  jns .jt_rm
  jmp .out                                        ; (other chains: the written value)
.jt_rm:                                           ; a present RM's DR scan (ecx = the bit's number):
  mov edx, 8                                      ; what was written, but the type bits (JT_RMT):
  xor r11d, r11d                                  ; edx = the bits shifted, a byte or one; r11d =
  test eax, JT_SHIFT1                             ; where the first comes out, bit 0 or 7
  jz .jt_rmw
  mov edx, 1
  mov r11d, 7
.jt_rmw:
  mov eax, [regs + R_JTDATA]
  mov r8d, JT_RMT
  sub r8d, ecx                                    ; r8d = the first type bit's place among them
  add ecx, edx
  mov [jt_rmpos], ecx
  mov r10d, [g_recfg + RECFG_RMT]
  sub r10d, 4                                     ; r10d = 1 an RM5, 0 an RM4
  mov r9d, 2
.jt_rmb:
  cmp r8d, edx
  jae .jt_rmn                                     ; (unsigned: before them too)
  lea ecx, [r8 + r11]
  btr eax, ecx
  test r10d, r10d
  jz .jt_rmn
  bts eax, ecx
.jt_rmn:
  inc r8d
  dec r9d
  jnz .jt_rmb
  mov [regs + R_JTDATA], eax
  ret
.jt_dgdata:
  mov edx, [jt_dr]
  test eax, JT_SHIFT1
  jnz .jt_bit
  movzx eax, dl                                   ; a byte: out = the low 8 bits
  shr edx, 8
  movzx ecx, r10b
  shl ecx, 24
  or edx, ecx
  jmp .jt_done
.jt_bit:
  mov eax, edx                                    ; one bit: out in bit 7
  and eax, 1
  shl eax, 7
  shr edx, 1
  mov ecx, r10d
  and ecx, 1
  shl ecx, 31
  or edx, ecx
.jt_done:
  mov [jt_dr], edx
  mov [regs + R_JTDATA], eax
.out:
  ret

; The GE8 EEPROM's writes: an Intel 28F020-style flash (256 KiB), as flashprom (6.2's
; /usr/gfx/ucode/flashprom, IDA: build/ip17/ida62) programs it through the EEPROM window, each
; command written at address 0: 0x40 then the data at its address (program: bits only clear), 0xC0
; and a read back (verify); 0x20, 0x20 (erase: every byte 0xff), then 0xA0 at each address and a
; read back; 0xFF at the end (read the array).  Programming and erasing finish at once here, so
; reads always return the array (the verify and the read-array commands need nothing); the chip ID
; command isn't modelled (flashprom never reads it).  The array lasts the run only: the next run
; starts from the -G image again.  INFERRED from flashprom; the chip's part number is a GUESS.
;   The real chip needs 10 us for a byte and 10 ms to erase, and flashprom waits for it by its own
; clock.  From the write that starts it to the next one g_fl_wait says so: flashprom has to find a
; CPU of the real one's speed then (host/b2r.asm cpu_hold).
; void mpg_ee_write(u32 address ecx, u32 byte edx)
mpg_ee_write:
  mov r8d, ecx
  movzx eax, dl
  mov ecx, [fl_state]
  mov dword [fl_state], 0
  and dword [g_fl_wait], 0
  cmp ecx, 1
  je .ee_program
  cmp ecx, 2
  je .ee_erase
  cmp eax, 0x40
  jne .ee_n40
  mov dword [fl_state], 1                         ; program setup: the next write is data
  jmp .out
.ee_n40:
  cmp eax, 0x20
  jne .out
  mov dword [fl_state], 2                         ; erase setup
  jmp .out
.ee_program:
  mov rdx, [mpg_eeprom_ptr]
  and [rdx + r8], al
  jmp .ee_wait
.ee_erase:
  cmp eax, 0x20                                   ; (the erase confirm: anything else aborts)
  jne .out
  mov rdx, [mpg_eeprom_ptr]
  mov ecx, EEPROM_SIZE / 8
  mov rax, -1
.ee_fill:
  mov [rdx + rcx*8 - 8], rax
  dec ecx
  jnz .ee_fill
.ee_wait:
  mov dword [g_fl_wait], FL_WAIT
.out:
  ret

; u32 mpg_count(): the GE's word count as the host reads it, the ping's answer included: with the pipe
; thread (docs/re-threads.md) every queued FIFO store has run, then the GE's queued stores
mpg_count:
  cmp dword [g_pipe_threaded], 0
  je .have
  sub rsp, 40
  call pipe_sync
  call odma_run
  call pipe_unlock
  add rsp, 40
.have:
  mov eax, [regs + R_ODMA_COUNT]
  ret

; void mpg_gef_clear(): the host took the GEF message, having read it (the header): the queue runs
; again at the run loop's next look (mpg_service)
mpg_gef_clear:
  cmp dword [gef_wait], 0
  je .ret
  mov dword [release], 1
.ret:
  ret

; reg_find(ecx = offset) -> rax = its regtab entry, 0 if it has none.  Clobbers rdx.
reg_find:
  lea rax, [regtab]
.next:
  mov edx, [rax]
  cmp edx, -1
  je .none
  cmp edx, ecx
  je .found
  add rax, 16
  jmp .next
.none:
  xor eax, eax
.found:
  ret

; regs_reset(): RESET: every register in regtab to its reset value under its reset mask
mpg_regs_reset:
regs_reset:
  lea rax, [regtab]
  lea r8, [regs]
.next:
  mov ecx, [rax]
  cmp ecx, -1
  je .done
  mov edx, [rax + 12]                             ; reset mask
  andn r9d, edx, [r8 + rcx]
  and edx, [rax + 8]                              ; reset value
  or r9d, edx
  mov [r8 + rcx], r9d
  add rax, 16
  jmp .next
.done:
  mov dword [vc_valid], 0
  mov dword [tw_left], 0
  ret

; u64 mpg_read(node_t *rcx, u32 pa edx): value | latency << 32.  pa is in slot 12 or 13, pipe 0's
; board or pipe 1's
mpg_read:
  FIELD eax, edx, 22, 1                           ; the pipe
  PIPE_ENTER rax
  push rbx
  push rsi
  push rdi
  sub rsp, 56
  mov rbx, rcx
  mov esi, edx
  test rbp, rbp
  jz .absent
  cmp dword [present], 0
  je .absent
  mov edi, edx                                    ; offset within the slot
  and edi, PA_MPDEV_SIZE - 1
  cmp edi, REG_SPACE                              ; (pstat: register reads by register)
  jae .not_reg
  inc qword [g_ps + CS_RD]
  mov eax, edi
  shr eax, 2
  mov r10, [g_ps_rd_ptr]
  inc dword [r10 + rax*4]
.not_reg:
  cmp edi, R_BOARD_ID
  je .id
  cmp edi, R_MPG_ID
  je .mpg_id
  cmp edi, R_EEPROM
  je .eeprom
  cmp edi, R_VCRSTATUS
  je .vcrstatus
  cmp edi, R_UBUS_STATUS
  je .ubus_status
  cmp edi, R_3WAY_COUNT
  je .tw_count
  cmp edi, REG_SPACE
  jae .unknown_zero
  cmp edi, R_ODMA_COUNT
  jne .plain
  call mpg_count                                  ; (-H: the ping's answer must be in)
.plain:
  mov ecx, edi
  call reg_find
  lea rcx, [regs]                                 ; what was written
  mov ecx, [rcx + rdi]
  test rax, rax
  mov eax, ecx
  jnz .dev                                        ; a known register
  jmp .unknown                                    ; unmodelled
.id:
  cmp dword [g_family], FAMILY_IP17               ; (the IP17's IRIX 6.2)
  jne .id_known
  FIELD edx, esi, 22, 1                           ; IRIX's driver finding a pipe: what goes with it is
  mov rcx, rbx                                    ; put right in its code (sys/irixfix.asm)
  call ip17_irixfix_board
.id_known:
  mov eax, BOARD_ID
  jmp .dev
.tw_count:
  cmp dword [g_family], FAMILY_IP17               ; (and on the IP17 the RMP's latches that go
  jne .tw_count2                                  ; with it)
  FIELD r9d, esi, 22, 1
  call p3way_pick
.tw_count2:
  mov eax, [tw_left]
  and eax, 0x3f
  jmp .dev
.mpg_id:
  mov eax, 1
  jmp .dev
.eeprom:
  mov eax, [regs + R_UBUS2]
  and eax, 3
  shl eax, 8
  or eax, [regs + R_UBUS1]
  shl eax, 8
  or eax, [regs + R_UBUS0]
  mov rcx, [mpg_eeprom_ptr]
  movzx eax, byte [rcx + rax]
  jmp .dev
.vcrstatus:
  mov eax, [vc_valid]
  or eax, 2                                       ; FIFO not full
  jmp .dev
.ubus_status:
  mov eax, UBUS_STATUS
  jmp .dev
.unknown_zero:
  xor eax, eax
.unknown:
  mov [rsp + 32], eax
  test dword [g_trace], TRACE_UNKNOWN
  jz .traced
  mov rcx, rbx
  mov edx, LOGK_READ
  mov r8d, esi
  mov r9d, eax
  call node_log_access
  jmp .traced
.dev:
  mov [rsp + 32], eax
  test dword [g_trace], TRACE_DEV
  jz .traced
  mov rcx, rbx
  mov edx, LOGK_READ | LOGK_DEV
  mov r8d, esi
  mov r9d, eax
  call node_log_access
.traced:
  mov ecx, edi
  and ecx, 0xffffff
  or ecx, TK_RREAD << 28 | 0xf << 24
  mov edx, [rsp + 32]
  call trace
  mov eax, [rsp + 32]
  jmp .out
.absent:                                          ; no board: an empty slot
  mov rcx, rbx
  mov edx, 5                                      ; IOEACK, like rd_absent in node.asm
  mov r8d, esi
  call node_bus_error
  test dword [g_trace], TRACE_UNKNOWN
  jz .absent_quiet
  mov rcx, rbx
  mov edx, LOGK_READ
  mov r8d, esi
  xor r9d, r9d
  call node_log_access
.absent_quiet:
  xor eax, eax
.out:
  mov rdx, [g_io_lat]
  or rax, rdx
  add rsp, 56
  pop rdi
  pop rsi
  pop rbx
  PIPE_LEAVE
  ret

; void mpg_write(node_t *rcx, u32 pa edx, u32 data r8d, u32 be r9d): as mpg_read
mpg_write:
  FIELD eax, edx, 22, 1
  PIPE_ENTER rax
  push rbx
  push rsi
  push rdi
  push r12
  push r13
  sub rsp, 40
  mov rbx, rcx
  mov esi, edx
  mov r12d, r8d
  mov r13d, r9d
  test rbp, rbp
  jz .absent
  cmp dword [present], 0
  je .absent
  mov dword [g_idle_active], 1                    ; the guest is busy (dev_wait: see the extern)
  mov edi, edx
  and edi, PA_MPDEV_SIZE - 1
  ; the device trace
  test dword [g_trace], TRACE_DEV
  jz .notrace
  mov rcx, rbx
  mov edx, r13d
  shl edx, 8
  or edx, LOGK_WRITE | LOGK_DEV
  mov r8d, esi
  mov r9d, r12d
  call node_log_access
.notrace:
  cmp edi, REG_SPACE
  jb .reg
  cmp edi, FIFO_END
  jb .fifo
  ; above the FIFO: nothing known
  test dword [g_trace], TRACE_UNKNOWN
  jz .out
  mov rcx, rbx
  mov edx, r13d
  shl edx, 8
  or edx, LOGK_WRITE
  mov r8d, esi
  mov r9d, r12d
  call node_log_access
  jmp .out

.fifo:
  inc qword [g_ps + CS_DIRECT]                    ; (pstat)
  lea ecx, [rdi - REG_SPACE]
  mov edx, r12d
  call idma_take                                  ; (privileged-hi 0xFF and its config: IDMA)
  test eax, eax
  jnz .out
  lea ecx, [rdi - REG_SPACE]
  mov eax, r13d
  shl eax, 24
  or ecx, eax
  or ecx, TK_FIFO << 28
  mov edx, r12d
  call trace
  lea ecx, [rdi - REG_SPACE]                      ; the CP and GE (gfx/pipe.asm)
  mov edx, r12d
  call pipe_fifo
  jmp .out

.reg:
  inc qword [g_ps + CS_WR]                        ; (pstat: register writes by register)
  mov eax, edi
  shr eax, 2
  mov r10, [g_ps_wr_ptr]
  inc dword [r10 + rax*4]
  mov ecx, edi
  mov eax, r13d
  shl eax, 24
  or ecx, eax
  or ecx, TK_RWRITE << 28
  mov edx, r12d
  call trace
  cmp edi, R_EEPROM
  je .eewrite
  ; a known register: the enabled bytes (r3k_be_mask is a table), then the writable bits
  mov ecx, edi
  call reg_find
  test rax, rax
  jz .storage
  lea r10, [r3k_be_mask]
  mov edx, r13d
  and edx, 15
  mov edx, [r10 + rdx*4]
  mov r11d, r12d
  and r11d, edx
  lea rcx, [regs]
  andn edx, edx, [rcx + rdi]
  or edx, r11d
  and edx, [rax + 4]
  mov [rcx + rdi], edx
  cmp edi, R_RESET
  je .reset
  cmp edi, R_GEF_CLEAR
  je .gef_clear
  cmp edi, R_VCWDATA
  je .vcwdata
  cmp edi, R_VCWFIFO
  je .vcwdata
  cmp edi, R_VCRTRIGGER
  je .vcrtrigger
  cmp edi, R_VCRADDR
  je .vcraddr
  cmp edi, R_JTTMS
  je .jt_tms
  cmp edi, R_JTDATA
  je .jt_data
  cmp edi, R_3WAY_COUNT
  je .tw_count
  jmp .out
.tw_count:                                        ; what is left of a 3-way transfer, given back
  mov eax, [regs + R_3WAY_COUNT]                  ; with the pipe to the process that was sending it
  mov [tw_left], eax
  cmp dword [g_family], FAMILY_IP17               ; (and on the IP17 the RMP's latches that go
  jne .out                                        ; with it)
  FIELD r9d, esi, 22, 1
  call p3way_pick
  jmp .out
.jt_tms:
  mov ecx, r12d
  call mpg_jt_tms
  jmp .out
.jt_data:
  mov ecx, r12d
  call mpg_jt_data
  jmp .out
.eewrite:
  mov ecx, [regs + R_UBUS2]                       ; ADDR2[1:0]:ADDR1:ADDR0, as the reads
  and ecx, 3
  shl ecx, 8
  or ecx, [regs + R_UBUS1]
  shl ecx, 8
  or ecx, [regs + R_UBUS0]
  mov edx, r12d
  call mpg_ee_write
  jmp .out
.storage:                                         ; storage, logged as unknown
  lea r10, [r3k_be_mask]
  mov eax, r13d
  and eax, 15
  mov eax, [r10 + rax*4]
  mov r11d, r12d
  and r11d, eax
  lea rcx, [regs]
  andn eax, eax, [rcx + rdi]
  or eax, r11d
  mov [rcx + rdi], eax
  test dword [g_trace], TRACE_UNKNOWN
  jz .out
  mov rcx, rbx
  mov edx, r13d
  shl edx, 8
  or edx, LOGK_WRITE
  mov r8d, esi
  mov r9d, r12d
  call node_log_access
  jmp .out
.reset:
  test r12d, 1
  jz .out                                         ; (released)
  call pipe_sync                                  ; (-H: the pipe idle first)
  call regs_reset
  call odma_reset
  call pipe_reset
  call irixcur_reset                              ; (a kernel starting: IRIX's cursor looked for
  call pipe_unlock                                ; again when it moves: sys/irixcur.asm)
  jmp .out
.gef_clear:
  call mpg_gef_clear
  jmp .out
.vcwdata:
  movzx ecx, word [regs + R_VCWADDR]
  mov edx, r12d
  call mpg_vc_write
  jmp .out
.vcrtrigger:                                      ; (any value written)
  call pipe_lock
  mov ecx, [regs + R_VCRADDR]
  call vc_read
  mov [regs + R_VCRDATA], eax
  call pipe_unlock
  mov dword [vc_valid], 1
  mov ecx, [regs + R_VCRADDR]
  and ecx, 0xffffff
  or ecx, TK_VCREAD << 28 | 0xf << 24
  mov edx, [regs + R_VCRDATA]
  call trace
  jmp .out
.vcraddr:                                         ; a new read's address: the last read's data
  mov dword [vc_valid], 0                         ; is no longer valid (see the header)
  jmp .out

.absent:                                          ; no board: an empty slot
  mov rcx, rbx
  mov edx, 4                                      ; IOWACK, like wr_absent in node.asm
  mov r8d, esi
  call node_bus_error
  test dword [g_trace], TRACE_UNKNOWN
  jz .out
  mov rcx, rbx
  mov edx, r13d
  shl edx, 8
  or edx, LOGK_WRITE
  mov r8d, esi
  mov r9d, r12d
  call node_log_access
.out:
  add rsp, 40
  pop r13
  pop r12
  pop rdi
  pop rsi
  pop rbx
  PIPE_LEAVE
  ret

; ── pstat: the device path's time ───────────────────────────────────────────────────────────────
; int mpg_read_t(node_t *, u32 pa, u32 nwords, u32 *dst), int mpg_write_t(node_t *, u32 pa, u32
; data, u32 be, u64 cycle), void mpg_3way_t(node_t *, u32 pa, u32 halfword, u32 end): sys/node.asm's
; ways in to mpg_read, mpg_write and mpg_3way.  Each counts the access (CS_DEVN) and times one in
; PS_CALLS, so the reports can say what share of the cores' runs the MPG's accesses take
; (sampled: two rdtsc on every access would cost about as much as the cheaper accesses
; themselves, INFERRED).  The sample is the whole call, the FIFO ring's store or the pipe_sync
; wait included.
mpg_read_t:
  PS_TIMED mpg_read, CS_DEVN
mpg_3way_t:
  PS_TIMED mpg_3way, CS_DEVN
mpg_write_t:
  PS_TIMED mpg_write, CS_DEVN

; ps_timed: PS_TIMED's sample (sys/pstat.inc; sys/node.asm's bus callbacks too): function rax, whose
; arguments are all in place, is called and its time added to counter r10
ps_timed:
  push rbx
  push rsi
  push rdi
  sub rsp, 48
  mov rbx, r10
  mov dword [rbx + 8], PS_CALLS - 1
  mov rdi, rax
  mov rax, [rsp + 48 + 24 + 40]                   ; the fifth argument (a write's), passed on
  mov [rsp + 32], rax
  mov rsi, rdx                                    ; (PS_TSC clobbers rdx)
  PS_TSC
  mov rdx, rsi
  mov rsi, rax
  call rdi
  mov rdi, rax
  PS_TSC
  sub rax, rsi
  add [rbx], rax
  mov rax, rdi
  add rsp, 48
  pop rdi
  pop rsi
  pop rbx
  ret

PIPE_STATE_FITS PS_MPG
