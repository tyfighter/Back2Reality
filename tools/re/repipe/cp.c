// cp.c -- RealityEngine Command Processor model (slow, explicit).
//
// Everything here is inferred: from the CP ucode in GE8prom.u and IRIX's cp.u, Ty's cpdisasm
// field layout (cpdisasm's ucsrc.h), the diagnostics' CP2 tests and what the GE code
// expects.  What nothing has exercised is logged; the guesses are marked GUESS.
//
// Input: FIFO entries (tag, data).  The tag is the MPG FIFO address bits: a store to
// MPG + 0x2000 + offset gives tag = offset >> 3 (10 bits: bit 9 privileged page, bit 8
// hi half, bits 7:0 command).  Data words go to offset 0, tag 0.
// Dispatch: tag < 0x100 (user lo) -> table[(state_lo << 8) | cmd]; otherwise
// table[0x4000 | (state_hi << 10) | (region << 8) | cmd] with region = tag bits 9:8.
//
// uops (cpdisasm classes):
//   00 NOP / MOV reg,imm / POP reg / DEC reg / INC reg (saturating 0..0xff: the counters) /
//      FLAGS n (GUESS, fitted to the ide's CP2 Flag Ops alone, X's cp.u has none: FLAGSRC bit n
//      -> FLAGSET bit n & 3, FLAGCLR = FLAGSET's clear low bits, FLAGS 7 -> TEXTURING)
//      (STATE = hi[9:6]:lo[5:0])
//   The mode flags 0x08-0x0f (POLYSMOOTH 0x0b, RGBMODE 0x0c, GLFLAT 0x0d, TEXTURING 0x0f ...)
//   are bits 0-7 of FLAGSRC (0x10) (GUESS): the context save sends FLAGSRC and none of them, the
//   restore POPs FLAGSRC back, and FLAGS 7 pairs bit 7 with TEXTURING.  They are kept apart here;
//   a WR.D of FLAGSRC reads them as its low 8 bits, a MOV or POP of it sets them.
//   01 BR / BEQ reg,val / BNE reg,val, with one delay slot (the GE_INIT loop needs it); .I (bit
//      22): taken, the delay slot is annulled (the ide's CP2 Branch Invalidate)
//   10 WR.I [slot], imm   (SHL16: imm << 16)
//   11 WR.D [slot], POP (bit 18) or register (bits 10:8 = 7 -> src reg bit 7 << 6 | bits 6:1:
//      the context save, p.hi 15, reads [3][00]-[3][0d] and [2][13]/[2][14] with bit 7 set, the
//      registers the restore, p.hi 19, POPs back in the same order); with
//      neither, the next data word without consuming it (a "peek": cpdiags.u's p.hi 36 writes
//      four slots from one word, three peeks then a POP; Xsgi's handlers need it)
//   STOP (bit 29 per cpdisasm's mask) ends the command after one more uop: the next to run (a
//   taken branch's target when the STOP is in its delay slot).
// Names are tools/re/cpdis.py's: registers FLAGSRC 0x10, FLAGCLR 0x11, FLAGSET 0x12, SWMODE
// 0x2a, CVSWAP 0x50, F64SWAP 0x51, CLAMP 0x52, SWEN 0x70, SWBYTE 0x71, SWSEL 0x72; class-00
// ops 8/9/10 SHSWAP / SHCOPY / SHPUSH; WR bit 19 SH, bit 18 ORL.
// WR.x [n] with bit 20 (cpdisasm's OUT) fills GE packet slot n (bit 19, SH: its shadow); .ALL writes every
// GE's packet, otherwise the current GE's; .26 on [01] closes the packet with GE command imm
// (WR.I) or the popped word (WR.D) and sends it; .NEXT (bit 27) moves the current-GE pointer to the next
// GE after the write (GE_INIT's per-GE loop).
// INFERRED from the packet-buffer handlers (p.hi 03/04/05 in GE8prom and cpdiags.u): a WR
// with neither bit 20 nor bit 19 writes a CP latch instead of a slot ("WR.I [00], SHL16,
// 0x6800", drains like "WR.D [00], POP"), and a WR.I with bit 18 ORs the latch into its
// value: "WR.I [00], SHL16, 0x6800; WR.I.26 [01], 18, 0x1f" sends command 0x6800001f (an i860
// `br` the GE executes from its packet buffer), "WR.I [00], SHL16, 0x0100; WR.I [0e], 18, 8"
// puts 0x01000008 in slot 14.
//
// Shadow slots (the ide's CP2 Basic Shadow RAM): a WR with bit 19 also writes the slot's shadow,
// stage 0 (bit 19 without OUT: only the shadow), the closing write of [01] too: the packet's
// command goes into slot 1's shadow (cp.u's vertex handlers close with "WR.I.END [01], OUT, SH,
// 0x0194", and the strip's hand-off to the next GE resends the last two vertices closed by
// "WR.D.END [01], OUT, SH2 / SH1": their commands; without it they went out as command 0, which
// the GE ran as code from its packet buffer: OpenGL's backtrace, 2026-11-01); WR.D sources 4/5/6 (bits 10:8) read stage 0/1/2
// of the slot it writes; SHPUSH shifts the stages (1 -> 2, 0 -> 1), SHCOPY copies 0 -> 1, SHSWAP swaps 1
// and 2 - three vertices for strips (X's cp.u: 3386 WRs with 19 + OUT, 426 with 19 alone, 1404
// reads, 281 SHSWAP-SHPUSH).
//
// WR.D conversion of a FIFO word (POP, or a peek with bits 10:8 = 0), fitted to the RE ide's
// CP2_func conversion tests (ide.diags: the handlers p.hi 36-62 of its CP ucode against the
// tables cvCmpBuf, cv8/16/32/64CmpBuf, cvfCmpBuf, cvdCmpBuf; see conv()).  Bits 17:15 the
// format, 14 signed, 13 normalised, 12:11 which part or the scale:
//   x00  8-bit, byte 12:11 (0 = bits 7:0)       x10  16-bit, half bit 11 (0 = bits 15:0);
//                                                    12/13 = 1/256, 1/4096, both normalised
//   011  32-bit; 12:11 = 1, 1/256, 1/4096, 1/65536, or 13 normalised
//   111  13: the word as it is; 14: a single with denormals flushed; 12: a double, high word
//        first (11 clear: kept in the latch, 11 set: low word -> the single); 14 + 13: its
//        low 16 bits by 12:11 as they are, shifted up 16, ORed into the latch, sign-extended
//   x01  12-bit, field bit 11 (0 = bits 11:0, 1 = 23:12); 13 normalised, no scales
// Integers become singles rounded towards zero.  Normalised (divided by D = 2^n - 1 unsigned,
// 2^(n-1) - 1 signed): 8/16-bit as a 0.24 fixed-point quotient, truncated and one less when
// exact (D -> 1 - 2^-24); 32-bit times 1/D rounded towards zero, rounded again.  Scaled by
// 2^-k (16-bit 1/256, 1/4096; 32-bit 1/256, 1/4096, 1/65536): (|x| + min(|x|, D) / D) / 2^k
// with D = 2^k - 1, in fixed point with 24 fraction bits (so 1 -> 1/255 at k = 8, and 255 up
// -> (|x| + 1) / 256 - a little).  A double too big for a single is infinity, too small
// (signed) zero, an infinity or NaN 0x7fffffff with its sign.
// Three CP registers are modes (the test ucode's p.hi 1F / 20 / 89 POP them): CVSWAP bit 0
// with bit 17 swaps the 8-bit byte order (byte 3 - n) and the 16-bit halves (the 12-bit
// fields: GUESS); F64SWAP bit 0 sends a double low word first; CLAMP bit 0 clamps signed
// normalised results at -1.0.  X's cp.u never writes them.  A raw double (111 + 13 + 12) passes
// both words: the first (11 set) to the latch as usual, the second (11 clear) puts the latched
// word out and its own in TEMP for the next WR.D (GUESS: the ide's p.hi 61).  Words from bits 10:8 = 4/5/6 (not the
// FIFO) are never converted.
//
// A counted stream (2026-11-05): u.hi 5e's header POPs 0x68 = the packets - 1 and 0x69 = the words - 1
// of each, sets PBCOUNT 2 and arms, and its loop of 32-word packets has no way out but PBEND, the
// closing 0x21c.  When the count runs out the CP goes to PBEND, with no command needed (GUESS for the
// mechanism; the words are exact: header + data = (0x68 + 1) x 32 in every download seen).  ge.u needs
// it: a GE counts its share of the chunks, then its loop's last acknowledge takes the next packet,
// whatever that is, as the close (sub_FFEE4EC0: the command word is never looked at).  Going by the next
// user command alone, a GL program switched out straight after the kernel's last p.hi fc, which is when
// it sleeps, left the GEs waiting: the save's 0x0c and the kernel's p.hi 0a went as the close and as
// data, no DEACT message came, and 60 s later the kernel killed every graphics process ("lightweight
// deactivation timed out"; Ty's X, td_live4).  A packet is counted at its first word, a WR.D POP.SW on
// slot 0 not to all GEs, in 0x68 itself, which the context switch saves; streams starting at another
// slot, or to all GEs, go by the rule below as before.
// A POP (or peek) that finds a command entry (tag != 0) at the FIFO head, GUESS fitted to cp.u's
// pixel writes and the kernel's continuations of them (p.hi fc), which this reproduces to the packet:
//   - a privileged command (tag >= 0x200) interrupts the handler: PC (0x38) = the POP's uop,
//     and the command dispatches.  "MOV RESTART, 3" (0x39; two NOPs follow it everywhere)
//     resumes the interrupted handler at that POP; a handler that STOPs drops it.  p.hi fc
//     with word 1 (then 31 filler words) is how the kernel feeds an interrupted pixel stream
//     more data.  What else the handler was in the middle of (the branch whose delay slot the POP
//     is, the pixel unit's place in its columns, rows and words) goes into registers that the
//     context switch saves (suspend, resume; GUESS which bits, 2026-12-23: docs/re-cp.md "The
//     context switch").
//   - a user command ends the loop: with PBEND (0x1b) set, the handler jumps there (it sends
//     the closing packet: 0x21c after the pixels) and PBEND clears (GUESS; cp.u sets it before
//     every such loop); without, the handler is abandoned (logged).  A privileged command's handler
//     that a user command meets goes there only if it set PBEND itself, and is abandoned
//     otherwise (2026-12-23: the kernel ends a new context's activation with p.hi FD and one
//     word; FD's second POP met the context's first command, and PBEND was still the last
//     glReadPixels', whose closing packet halted a GE).  A user command's dispatch
//     unsets it too (a readback row's end keeps it, below; a privileged command interrupting a
//     loop doesn't), unless the handler that ran last set it: X's text sets PBEND in u.hi C2 for
//     the u.lo E1 that follows (GUESS).  A handler that went to its PBEND at a readback row's
//     end hasn't left it for the next command, whose dispatch unsets it (2026-12-07, live run
//     vl2, IRIX 6.2: X's read, u.hi 87 and u.hi FF, had the GEs feed u.hi 83, the copy loop,
//     whose PBEND 0x4f24 is its row end; the kernel's cursor load, u.lo ED, came next with
//     nothing between, kept 0x4f24, jumped there when u.lo EE met its loop's POP and waited for
//     readback for ever).  A privileged command in between (a context switch)
//     makes "the handler that ran last" unknown, and the next user command unsets it (2026-11-02:
//     X's u.lo ED, a cursor load whose loop ends only at the next command, otherwise jumped to
//     the PBEND restored with X's context, a copy's stream end, and waited there for ever; the
//     kernel's "lightweight deactivation timed out").  The textport ping handler,
//     which has no STOP and runs on into the setup handler's code, ends that way.
//
// The context switch (cp.u's p.hi 15 and 19; the kernel's venice_deact_pcx / venice_act_pcx):
// RESTART is the kernel's cp_restart flag (venice_kpcx: "cp restart flag... very important"),
// GUESS: 3 while a handler is suspended by a privileged interrupt (PC its POP), cleared when the
// next command dispatches; so the save (p.hi 15, the interrupting command) sends 3 only for a
// context caught mid-handler.  p.hi FD (cp_pc, cp_restart) is "POP PC; POP RESTART" with no STOP,
// then three NOPs and p.hi 16's code: a POP of RESTART ends the handler, resuming at PC with 3
// (as MOV RESTART, 3 does), going idle otherwise.  Kept 3 for ever (as before), every context
// was saved with 3 and FD fell into p.hi 16's POP; a context saved there came back with PC
// 0x281e, and when a user command met that POP the PBEND rule sent a stale copy's closing packet
// (the restored PBEND) to the GE with the restored slots as its stream: snoop's GE halt
// (docs/re/demos.md).  PC 0 (in the dispatch table, never a POP: traces recorded before this
// carry FD(0, 3)) does not resume.
// p.hi 15 sends the GE the packet slots, the three shadow stages, CP registers, PC and RESTART;
// ge.u writes them to the host (ODMA, the light context: 0x319 then 156 words) and on activation
// the kernel IDMAs them back after a p.hi FC with 31 fillers.  p.hi 19 takes them: every GE's
// slots, the stream command (.26 [02]), how many entries the packet has (.26 [08], which the GE
// kept for it, as the command: docs/re-cp.md), the shadow stages, then the registers the save
// sent.  The kernel stores no p.hi 19 itself: the IDMA'd words arrive at an idle CP, and a data
// word there is taken as a command, its low 10 bits the tag, the words after it its data
// (GUESS: in the trace corpus the only data words an idle CP meets are these 157-word restores,
// each starting 0x319).
//
// The GEs.  The CP builds one packet per GE: a plain WR fills the current GE's, .ALL every GE's;
// .NEXT (bit 27) steps the current GE (after the write; after the send on a .END).  cp.u numbers the
// GEs only for 6, 8 or 12 of them (an image or copy header writes 0..n-1 to slot 0 with .NEXT),
// so images and copies need one of those counts; ge.u then gives GE k rows k, k + n, ...
// The GEs' output is merged in the order the packets were dealt (GUESS, but ge.u needs it: its
// image row handler reads the next command before it writes the row, so each GE finishes its
// row when the closing broadcast arrives - and the broadcast's own output, from the next GE in
// line, restores the raster state).  With each GE run as soon as it is sent a packet, that
// means a packet to all GEs goes to them starting with the oldest GE dealt to since the last
// such packet.  Since 2026-12-08 the output takes turns on the output bus (pipe.c): each GE's
// ENDPKT gives the bus to the next GE, so the GEs' output goes out in the order they were dealt.
//
// When n or more packets were dealt, the next GE in line is that oldest GE: it has a chunk to
// finish and the broadcast's output too.  ge.u's row loop reads the next command, writes its
// chunk, stores Give Bus (0x20183a0), then dispatches what it read, so on the hardware the GE
// must wait for the bus to come round before the broadcast's output goes out (INFERRED from
// the code).  The output bus does that: the GE's broadcast output waits in its queue until the
// other GEs' chunks have gone out.  Before it (and with --nobus) that GE got a packet of its own
// first, GE_END_ACTIVATE (SGI's name for 0x30, gecmds.h; GE_HOLD here until 2026-11-30), whose
// handler in ge.u is empty: it finished the chunk and waited, and took the broadcast last; run
// in one go it had written ge.u's end-of-read block ahead of the other GEs' pending chunks, and
// those rows went to the swapped ODMA set with a count of 0: lost, as black lines where menus
// had been.  That packet was the model's device, not something the CP does (ge.u's 0x30 is an
// empty function, sub_FFE98458, a frame and a return, and no store reaches the GEF), and one of
// ge.u's loops took it for something else: the texture load's chunk loop (0x218, sub_FFE7C800)
// reads the next command before it writes its chunk and takes any but 0x218 as the load's end,
// running 0x21C's handler (sub_FFEE2770) itself, so with the 0x30 first that handler ran twice,
// one ENDPKT too many (read from ge.u's code; IRIX 6.2's texture loads, hx1's replay).
//
// Streams (GUESS, fitted to cp.u's image writes u.hi 8b and copies u.hi 89 / 83 against ge.u):
//   - a WR.D [s], OUT, POP in the raw format (bits 17:13 = 11101, 12 clear) with bit 11 is a
//     stream write: it fills the current GE's next 64-bit entry, slots s + 2k, s + 2k + 1 (k =
//     entries so far); .NEXT on it sends the packet with the stream command (set by WR.I.26 [02],
//     0x2a4; the slot is written too) and steps: cp.u's loops put it on every 16th entry, so the
//     stream goes out in chunks of 16, chunk c to GE c mod n (ge.u starts GE k at position 16 k
//     and skips the other GEs' chunks; the raster gets the chunks back in order, see above).
//   - with bit 9 the entry is the next raster readback word (readback(): a rectangle, row by
//     row); the end of a row jumps to PBEND, which stays set (u.hi 83 counts the rows).  A
//     readback word is a reference to the pixel, not its value: low word 0xfff << 4 | y << 20,
//     high word x << 4 | 0xffe << 20, so the GEF's Load Data conversion (code 0x01: each 16-bit
//     half >> 4) gives the fields 0xfff, y, x, 0xffe; the GE passes copy data through as it is
//     and the raster resolves the pixel at fields 2 and 1 (raster.c).  A host read's GE stage
//     (5.3's ge.u 0xFFE60B98) rearranges the word for the MPG's packer: w0' = w0 >> 16 | w1 <<
//     20, w1' = w1 & 0xFFFF00FF | (w1 >> 4 & 0xF00) | (w1 >> 8 & 0xF000), fields y, x[7:0] << 4,
//     0xE00 | x[11:8] << 4 | x[3:0], 0xFFE: x is in field 2 so that it survives (with 0xFFF
//     there, as until 2026-11-02, every pixel of a read came out the same), and the emulator's
//     packer resolves the pixel (sys/mpg.asm pk_ref).  Field 0 is all ones so that a stage that
//     cuts a pixel's field 0 shows its cut there: OpenGL's colour-index read (IRIX 6.2's ge.u
//     sub_FFEBAC58) ANDs the half with the visual's index mask and shifts it for the byte types,
//     and pk_ref cuts the pixel's index the same way (until 2026-12-04 field 0 was x, and a read
//     came out as x & 0xFF).  The real word's format is not known.
//   - without bit 9 the entry is the next pixel of the unpacker (unpack(); INFERRED 2026-12-03,
//     the order word from libGLcore's table, the rows from X's words):
//     - The bits: the POPped words, through the swap modes, are one stream cut MSB first into
//       pixels of [3][05] (0x65) bits (0 as 8; up to 64, a pixel then spanning words:
//       glDrawPixels' unsigned shorts).  A command's first pixel starts [3][00] (0x60) bits 20:16
//       in, and each row of [3][09] (0x69) + 1 pixels is followed by [3][17] (0x77) bits of pad:
//       u.hi 8B's word 15, X's and GL_UNPACK_ALIGNMENT's.  X's rows are whole words and its pad
//       counts the skip too, so every row starts that far into its first word (toolchest's 18 x 16
//       icon: 80 words of 20-byte rows; every u.hi 8B in the corpus, gt3, qt3 and rec8 fits
//       exactly).  cp.u sets 0x60, 0x61, 0x65 and 0x77 in every handler that streams pixels (u.hi
//       7E and 7F: 0x60 = 0x77 = 0; 8B, 8D: from the FIFO; 5.3's and 6.2's) and reads 0x77
//       nowhere.  Until 2026-12-03 each row started on a new word, and a pixel was 32 bits at
//       most.  [3][08] (0x68) + 1 is the rows: a row end goes on in its word while rows are left
//       and the next pixel is in it (GL rows of 3 bytes); otherwise the next FIFO entry must be
//       data.  The end of a row jumps to PBCONTINUE (0x1c), whose code sends the row's packet and
//       steps, unless the next FIFO entry is a command (then the PBEND rule above).
//       The last row's end jumps to PBEND, which clears, with no command needed: the pixel buffer
//       counts the rows, as it does columns (below).  Every handler that streams pixels takes
//       [3][07]-[3][09], arms it and sets PBCOUNT 3 (cp.u 5.3's and 6.2's, fcg_cp.u 6.5.22's).
//       INFERRED 2026-12-16 from the RealityEngine2's driver (IRIX 6.5.22's venice_idma): after an
//       image it sends p.hi 0A, a message the GEs answer, and nothing more until the answer comes.
//       With the end waiting for a user command, as until then, p.hi 0A went out with each GE's
//       last chunk still to finish, the answer waited for the output bus for ever ("IDMA timed
//       out"), and the kernel reset the pipe.  All of the corpus's 27,000 images have exactly the
//       words their rows need, [3][07] of them.
//       Not armed (p.hi 29, the diagnostics' stream): with the rows done its word's rest is dropped
//       and the stream starts as a new command's.
//     - The slots: the order word, [3][01] (0x61: u.hi 8B's word 10, from libGLcore's format
//       and type table, 5.3's at 0xDB10500), makes the pixel the entry's four 16-bit slots S0-S3
//       (S0, S1 the low word's halves, S2, S3 the high word's), R, G, B and A, or an index in S0.
//       Slot j takes the pixel's bits from 4 x nibble 4 + j in, counted from its first bit (the
//       pixel as it is in memory), converted by the code in nibble j: 6 a byte, b << 8; 0 16 bits
//       as they are; 1 8 bits, v << 4 (an index); 2 1 bit, v << 4 (a bitmap's index: GUESS); 3
//       none, 0; 4 one, 0xffff (GUESS: all ones).  So GL_RGBA bytes 0x64206666 are R, G, B, A at
//       bits 0, 8, 16, 24 from the pixel's first; X's and IRIS GL's ABGR word 0x02466666 the other
//       way round (R in bits 7:0, b << 8: as snoop's zoom had shown, 2026-11-02, and the MPG's
//       packer reads back); GL_RGBA unsigned shorts 0xC8400000 a 64-bit pixel, R its first
//       short; GL_LUMINANCE_ALPHA's 0x40000000 (L, L, L, A); GL_LUMINANCE's 0x00004666 (L, L, L,
//       1); 6.2's GL_RGB 0x64204666 (R, G, B, 1); the one-component entries 0x4336, 0x4363,
//       0x4633, 0x6333 GL_RED's (R, 0, 0, 1), GL_GREEN's, GL_BLUE's and GL_ALPHA's (0, 0, 0, A).
//       An index (0x3332, 0x3331, 0x13330, 0x53330: 1, 8, 16, 32 bits) is its low 12 bits << 4
//       in S0, nothing in S1-S3.  INFERRED from the tables (2026-12-03, docs/re-cp.md "The
//       unpacker"): read so, every entry is GL's format, and ge.u takes S0-S3 as R, G, B and A
//       whatever the format (it drew GL_LUMINANCE_ALPHA read the other way, (L, A, A, A), as
//       (L, A, A)).  5.3's GL_LUMINANCE_ALPHA bytes 0x02226666 come out (A, A, A, L), which
//       6.2's 0x20006666 puts right, and its GL_RGB 0x04203666 with no alpha, which 6.2's code 4
//       puts right.  The signed shorts' and the ints' entries fit no reading (5.3 only; OPEN).
//       Codes not seen (5, 7 up) are taken as 3, logged once.
//
// Columns of POP.SW fields (GUESS, fitted to X's text, u.lo E1, against ge.u's strip handler
// 0x398, which reads slot 0 as the strip's column, counting down to 0, and to OpenGL's texture
// load, u.hi 5F, against ge.u's GE_NOCOPY_TEXLOAD, 0x224): "MOV [0][17], 1" arms the pixel buffer -
// [3][08] (0x68) + 1 columns, the one the handler POPs and its WR.D reads (a source with bit 7,
// below), a column of [3][09] (0x69) + 1 pixels.
// Only with PBCOUNT (0x1a) = 3: the handlers that set it to 3 also set PBCONTINUE, those that
// set 2 (u.hi 5E's textport pixels, u.lo AF ...) end only at PBEND (GUESS: 2 = one run).
// Each plain WR.D POP.SW (not a stream write) takes one field of a pixel (pbfield: the float path,
// the kernel's cp_pixmode_f[7] in venice.h, which u.hi 5F and 8A POP as [3][00], [3][05], [3][06]
// and [3][01]-[3][04]): [3][00] bits 31:28 + 1 fields; field k reads [3][05] byte k bits at the
// stream's place (the FIFO's words after the swap modes, MSB first, across words) and moves it on
// [3][06] byte k bits; byte j of its 32-bit value comes by nibble j of its order word [3][01 + k]:
// code 1 the field's 8 bits from 4 x nibble (4 + j) bits after its first, 3 zero, 4 and 5 [3][00]
// bits 7:0 and 15:8.  INFERRED 2026-12-04 from IRIX 6.2 libGLcore's table (file offset 0x3A544:
// [3][05], [3][06], [3][01]-[3][04] for each format and type): unsigned bytes 0x1111 (x x x x),
// unsigned shorts 0x02021111 (the short twice), 32 bits 0x02461111 (as they are), so u32n makes
// x / (2^n - 1); signed bytes 0x3331 and shorts 0x00023311, the value in the low bits, which cp.u's
// s8n and s16n loops take (u.hi 8A: CTR0 1 s8n, 5 s16n, 7 s32n, 9 f32, the rest u32n); a missing
// alpha 0x5555, 0x3335, 0x3354, 0x5444, 0x5433 by type, with [3][00]'s low half 0xFFFF for the
// unsigned types and 0x3F80 for floats (gt3's and gt4's headers): 0xFFFFFFFF, 0x7F, 0x7FFF,
// 0x7FFFFFFF (taking 0x7FFF for the signed: not seen) and 1.0f; LUMINANCE's [3][06] 0x00080000
// (R and G read B's byte and don't move: (L, L, L, 1)), and libGLcore's fewer internal components
// than the format has as the last field widened over the rest of the pixel (GLQuake's RGB of RGBA
// bytes 0x00100808, B's order word 0x1111: B; GLperf's luminance of RGBA unsigned shorts one
// 64-bit field, 0x02021111: R).  Until then a field was [3][05] bits at most 32 cut from one word,
// its value those bits repeated down to bit 0: the same values for every field seen but those two
// kinds (GLQuake's blue rounded from 16 bits, GLperf's 8192 words taken as 4096 and the rest run
// as commands: gt4's GLperf tex, 2026-12-04, hung with the GEs halted).  The uop that takes a
// column's last field goes on at PBCONTINUE (whose code sends the column's packet and steps), the
// rest of its word dropped, or, after the last column, at PBEND, which clears, with no command
// needed (cp_run, colend).  The pending branch is dropped, as at a readback row's end.
// X's text: one 32-bit field, a word.  E1's header (height, y, glyph width, rows, word columns,
// characters), then [3][07] = all the words, [3][08] = columns - 1, [3][09] = rows - 1: the
// bitmap goes out a column of rows per packet, slot 0 its column.  Every E1 / E2 in wm1, td_sf
// and bt2 has exactly that many words, so its end at the last column changes nothing.
// u.hi 5F (cp_nocopytextureload: glTexImage2D in 0918's libGL; first seen in tex_cube,
// 2026-11-28): 24 words to every GE, then CTR1 = the components, ..., the float path ([3][00] =
// 0x3000ffff, [3][05] = 0x08080808 for RGBA bytes), [3][07] = the words, [3][08] = rows - 1,
// [3][09] = width - 1, [3][0a] = the swap modes; then the texels go to every GE as GE_PIXELS_BROADCAST
// (0x2C4), 32 components a packet (30 with CTR1 = 3), each row's last packet sent at the row's
// end, then GE_PIXEND_BROADCAST (0x2C8).  ge.u's 0x224 handler pops exactly rows x ceil(width x 4 / 32)
// of them for RGBA, then the 0x2C8 (CONFIRMED through this model on tex_cube's 2 x 2, 4 x 4,
// 16 x 16 and 64 x 64 levels).  Taking a word a POP and ending a column at the next POP instead
// sent a quarter of the components and an empty packet after every row of 64: ge.u read on into the
// next level's packets, went back to its loop mid-level, called the cleared GE_PIXELS handler
// (sub_FFEBB7D0, [0x52D4] = 0) and halted, and tex_cube's next glGet waited for ever (rec7).
//
// The model's exceptions (NeedData, RowEnd, RowCont, Abandon) are longjmps out of a step back to
// cp_run, which handles each as described above.
#include "repipe.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { REG_STATE = 0x1d, REG_CTR0 = 0x13, REG_CTR1 = 0x14, REG_PBEND = 0x1b, REG_PBCONTINUE = 0x1c,
       REG_PC = 0x38, REG_RESTART = 0x39, REG_PBARM = 0x17, REG_PBCOL = 0x68, REG_PBCOLS = 0x68,
       REG_PBROWS = 0x69, REG_PBCOUNT = 0x1a, REG_FLAGSRC = 0x10,
       REG_PU0 = 0x53, REG_PU1 = 0x54, REG_PU2 = 0x6c, REG_PU3 = 0x6d, REG_PAD = 0x77 };
enum { X_NEEDDATA = 1, X_ROWEND, X_ROWCONT, X_ABANDON, X_PBDONE };
#define NONE (-1)

typedef struct { uint32_t tag, data; } Entry;
typedef struct { int64_t x0, x1, y, y1, x; int down, kind; } Rect;
typedef struct { uint32_t mask, w[32]; } Pend;

struct CP {
    uint16_t *table; size_t ntable;
    uint32_t *uops; size_t nuops; int base;
    GE **ges; int nge;
    int cur;
    Pend *packets;
    uint32_t reg[128];
    uint32_t latch;
    uint32_t shadow[3][32];
    Entry *fifo; size_t fh, fn, fcap;
    int pc;                                     // NONE: idle
    int has_first; uint32_t first;
    int saved_stop, saved_delay_to, saved_delay_pc;   // the interrupted handler's (NONE: None)
    int intr;                                   // the next dispatch is the interrupting command
    int priv, ipriv;                            // a privileged command's handler runs; the interrupted one's
    int *strm;
    int dealt;
    uint32_t scmd;
    Rect *rb; size_t rbh, rbn, rbcap;
    int rowend;                                 // the uop running took a read-back row's last pixel
    uint32_t uword; int ubits;                  // the unpacker: its word's bits left (at the top),
    uint32_t uskip;                             // bits to drop before the next pixel, pixels of
    int ucol, urows, ustart;                    // the row, rows done, the command's skip to come;
    uint32_t useen;                             // codes taken as 3 / sizes past 64, logged once
    int64_t pbn; int has_pbn;                   // the pixel buffer's column: fields left; armed
    uint32_t fword; int fbits, fk;              // its word being cut (fbits left), the next field
    uint32_t fseen;                             // float-path codes taken as 3 / sizes past 64, logged once
    int colend;                                 // the uop running took the column's last field
    int pbend_new;
    uint32_t dtag;                              // the command dispatched last (REPIPE_PBLOG)
    int stop_after, delay_to, delay_pc;
    jmp_buf jb;
    void (*on_send)(void *, int); void *on_send_ctx;
};

static _Noreturn void raise(CP *c, int x) { longjmp(c->jb, x); }

CP *cp_new(const uint32_t *W, size_t n, GE **ges, int nge)
{
    CP *c = calloc(1, sizeof *c);
    size_t lim = n;
    c->table = malloc(2 * n * sizeof *c->table);
    size_t nt = 0;
    for (size_t i = 0; i < n; i++) {
        if (i >= lim) break;
        c->table[nt++] = W[i] & 0xffff; c->table[nt++] = (uint16_t)(W[i] >> 16);
        if ((W[i] & 0xffff) < lim) lim = W[i] & 0xffff;
        if ((W[i] >> 16) < lim) lim = W[i] >> 16;
    }
    c->ntable = lim * 2 < nt ? lim * 2 : nt;
    c->base = (int)lim;
    c->nuops = n - lim;
    c->uops = malloc((c->nuops + 1) * sizeof *c->uops);
    memcpy(c->uops, W + lim, c->nuops * sizeof *c->uops);
    c->ges = ges; c->nge = nge;
    c->packets = calloc(nge, sizeof *c->packets);
    c->strm = calloc(nge, sizeof *c->strm);
    c->pc = NONE;
    c->saved_stop = c->saved_delay_to = c->saved_delay_pc = NONE;
    c->stop_after = c->delay_to = NONE;
    return c;
}

void cp_free(CP *c)
{
    free(c->table); free(c->uops); free(c->packets); free(c->strm); free(c->fifo); free(c->rb); free(c);
}

void cp_set_on_send(CP *c, void (*f)(void *, int), void *ctx) { c->on_send = f; c->on_send_ctx = ctx; }
int cp_fifo_empty(CP *c) { return c->fn == 0; }
const uint32_t *cp_regs(CP *c) { return c->reg; }

void cp_store(CP *c, uint32_t offset, uint32_t data)
{
    if (c->fn == c->fcap) {
        size_t nc = c->fcap ? 2 * c->fcap : 1024;
        Entry *nf = malloc(nc * sizeof *nf);
        for (size_t i = 0; i < c->fn; i++) nf[i] = c->fifo[(c->fh + i) % c->fcap];
        free(c->fifo); c->fifo = nf; c->fcap = nc; c->fh = 0;
    }
    Entry e = {(offset >> 3) & 0x3ff, data};
    c->fifo[(c->fh + c->fn) % c->fcap] = e; c->fn++;
}
static Entry *head(CP *c) { return &c->fifo[c->fh]; }
static void popleft(CP *c) { c->fh = (c->fh + 1) % c->fcap; c->fn--; }

// cp_readback: the raster read a rectangle for the stream (pipe.c, on 0x4194 = 0xC with 0x4196 =
// 1).  y is signed, the 25-bit field (pipe.c sx25): a read from a row below the screen goes upwards
// (newtoy's 1280 x 406 read from -1 to 404).  Until 2026-12-01 it was the register's whole 32 bits
// here and its bits 11:0 in gfx/cp.asm, so 0xFFF to 404 went down 3,692 rows, the rectangle never
// ran out, and every later read took its rows from it.  kind (pipe.c rdkind) says what the stream's
// entries are: references, or a depth or stencil read's values (rbentry).
void cp_readback(CP *c, int64_t x0, int64_t x1, int64_t y0, int64_t y1, int kind)
{
    if (c->rbn == c->rbcap) {
        size_t nc = c->rbcap ? 2 * c->rbcap : 16;
        Rect *nr = malloc(nc * sizeof *nr);
        for (size_t i = 0; i < c->rbn; i++) nr[i] = c->rb[(c->rbh + i) % c->rbcap];
        free(c->rb); c->rb = nr; c->rbcap = nc; c->rbh = 0;
    }
    Rect r = {x0, x1, y0, y1, x0, y0 > y1, kind};
    c->rb[(c->rbh + c->rbn) % c->rbcap] = r; c->rbn++;
}

static int dispatch(CP *c, uint32_t tag, int inband)
{
    uint32_t s = c->reg[REG_STATE], hi = (s >> 6) & 0xf, lo = s & 0x3f, idx;
    if (tag < 0x100) idx = lo << 8 | tag;
    else idx = 0x4000 | hi << 10 | (tag & 0x3ff);
    if (idx >= c->ntable) halt("cp: dispatch index %x past the table", idx);
    if (cmdlog_on) cmdlog_dispatch(tag, inband, s, idx, c->table[idx], c->first, c->reg);
    return c->table[idx];
}

static uint32_t cpop(CP *c)
{
    if (c->has_first) { c->has_first = 0; if (cmdlog_on) cmdlog_word(c->first); return c->first; }
    if (!c->fn) raise(c, X_NEEDDATA);
    if (head(c)->tag) raise(c, X_ABANDON);
    uint32_t v = head(c)->data; popleft(c);
    if (cmdlog_on) cmdlog_word(v);
    return v;
}
static uint32_t cpeek(CP *c)
{
    if (c->has_first) return c->first;
    if (!c->fn) raise(c, X_NEEDDATA);
    if (head(c)->tag) raise(c, X_ABANDON);
    return head(c)->data;
}

// rbentry: the read-back's next pixel as its 64-bit entry; adv 1 takes it (a POP, or a stream
// write's entry), 0 leaves it for the next access (a PEEK: the texture copies' loops PEEK fields of
// a pixel and POP its last; see rbword).  A reference, but with vals (a stream write's) a depth or
// stencil read's values (pipe.c rdkind), since the GEs compute with them: the depth D as D[31:20] <<
// 52 | D[19:8] << 36 | D[7:0] << 24 and the stencil S as S << 40 (gfx/raster.asm raster_read_entry,
// which takes them from the frame buffer).  The pipe here draws nothing, so they are 0, as getest's
// (no GPU: its vk_read_fb gives none).
static void rbentry(CP *c, int adv, int vals, uint32_t *lo, uint32_t *hi)
{
    if (!c->rbn && !(bus_unstick() && c->rbn)) raise(c, X_NEEDDATA);   // (pipe.c bus_unstick: a
    Rect *r = &c->rb[c->rbh];                                           // read waiting for the bus)
    // A row starts [0x24] pixels in and is [0x25] + 1 pixels long, within the whole 10-pixel leaps
    // the raster reads (bounce's menu tile at 647 as 640..669).  INFERRED: the GE's u.hi 83 gives
    // (leaps - 1, x mod 10) for 0x22 / 0x24, and u.hi 86-89 give width - 1 for 0x25, but no loop in
    // cp.u reads any of the three, so they would be the read-back hardware's.  It fits ge.u, whose
    // rows each take floor(width / 16) + 1 chunks; a row always ends in one more send, so it has to
    // be width long.  With the leaps' count instead, a read of 770 for a width of 767 (a window
    // moved, its right edge clipped) put a chunk of row 0 where ge.u wanted row 1: the row sheared.
    // x0 > x1 reads the row leftwards (X's 0x4194 = 0xE / 0xF, a window moved over itself: raw x
    // 0x7b9, the leap's right end, with an XY_Image from 1279 down).  [0x24] is still counted from
    // the leap's left end: it is the first pixel's x mod 10 either way (source right edges 1239,
    // 1279 and 1254 came with 9, 9 and 4).
    int64_t len = (int64_t)c->reg[0x25] + 1;
    int left = r->x0 > r->x1;
    int64_t done = left ? r->x0 - r->x : r->x - r->x0, span = left ? r->x0 - r->x1 : r->x1 - r->x0;
    if (done > span || done >= len) {
        r->x = r->x0; r->y += r->down ? -1 : 1;
        if (r->down ? (r->y < r->y1) : (r->y > r->y1)) { c->rbh = (c->rbh + 1) % c->rbcap; c->rbn--; }
        raise(c, X_ROWEND);
    }
    int64_t x = (left ? r->x - (r->x0 % 10 + 10) % 10 : r->x) + c->reg[0x24], y = r->y;
    // The row ends with the uop that takes its last pixel: the CP goes to PBEND after that uop
    // (cp_run, rowend), not at the next access.  INFERRED 2026-11-15 from u.hi 83's texture loop:
    // 32 POPs then WR.I.ALL.END 0x2C4, PBEND sending the packet too; ge.u takes 16 packets for a
    // row of 512, so PBEND must send the 16th, not an empty 17th.  X's copies come out the same
    // either way: their 16th entry's .NEXT sends the chunk and PBEND always sends one more
    // (floor(width / 16) + 1, above).
    if (adv) {
        r->x += left ? -1 : 1;
        if (done + 1 > span || done + 1 >= len) c->rowend = 1;
    }
    if (vals && r->kind) { *lo = *hi = 0; return; }
    // (a pixel left of the screen: 0xF00 | x's low 8 bits, past any screen's right edge, so that
    // nothing takes it for one on the screen, and x[3:0] as it is, which a texture copy's texels
    // carry: rbword)
    if (x < 0) x = 0xf00 | (x & 0xff);
    *lo = 0xfffu << 4 | (uint32_t)(y & 0xfff) << 20; *hi = (uint32_t)(x << 4) | 0xffeu << 20;
}
static void rbpop(CP *c, uint32_t *lo, uint32_t *hi) { rbentry(c, 1, 1, lo, hi); }

// rbword: a WR.D whose source has bit 9 (POP or PEEK; not a stream write, above) reads the
// read-back, not the FIFO: one 32-bit word of the pixel's 64-bit entry, for conv to cut its field
// from.  Seen in 6.2's cp.u (2026-11-15) only in u.hi 83's frame-buffer-to-texture loops (0x4DEA
// on; IRIS GL fbsubtexload: shad), which send each pixel's fields to every GE as packets 0x2C4:
//   1 component:  POP u12n sel 0, or with [0][05] set (shad) POP u16n sel 3;
//   2 components: PEEK u12n sel 0, POP u12n sel 3 (luminance, alpha);
//   4 components: PEEK u12n sel 0, 1, 2, POP u12n sel 3.
// So a pixel is one 64-bit entry with four fields, and the selector's bit 1 picks the entry's
// second word (bit 0, as for FIFO words, the field or half within it).  GUESS: the four loops
// are all the evidence, and the read-back's real layout isn't known.  An 8-bit conversion takes
// the first word (none seen).
// The pixels are references here too (rbentry), and the second word's high half, field 3, carries
// the pixel's x[3:0] in its low 4 bits (12-bit field 3 is still 0xFFE).  shad's copy takes that
// half whole (u16n), and ge.u packs it into the texel unchanged (every one of 65,536 values, fed
// through the model 2026-11-15), so a copy's texels say which column they came from: the raster
// stage needs that, as the read it sees is whole 10-pixel leaps and the copy starts [0x24] pixels
// in (raster.c tex_copy, gfx/raster.asm .tc_word).  The 12-bit cuts (the colour copies' loops)
// carry it too, since 2026-12-06: fields 0 and 2 x[3:0] x 0x111 and field 3 0xE00 + x[3:0] x 0x11
// (the word's bits 11:0 and 15:0), which every kind ge.u packs keeps in each slice's low 4 bits
// (RGB_5's R as round(31 v / 4095), all 16 distinct: raster.c tex_copy).  Only this path: the
// streams' entries (X's copies, host reads) are as before.
static uint32_t rbword(CP *c, uint32_t u, int pop)
{
    uint32_t lo, hi;
    rbentry(c, pop, 0, &lo, &hi);
    int f = (u >> 15) & 7, sel = (u >> 11) & 3;
    uint32_t x4 = (hi >> 4) & 15;
    if (f == 1 || f == 5) return sel & 2 ? (hi & 0xffff0000u) | x4 << 16 | x4 * 0x1111u : (lo & ~0xfffu) | x4 * 0x111u;
    if (f != 0 && f != 4 && (sel & 2)) return hi | x4 << 16;
    return lo;
}

static uint32_t bswap(uint32_t x) { return x >> 24 | (x >> 8 & 0xff00) | (x << 8 & 0xff0000) | x << 24; }
static uint32_t cswap(CP *c, uint32_t v)
{
    if (c->reg[0x70] & 1) {
        uint32_t s = c->reg[0x72];
        if (s & 1) { uint32_t r = 0; for (int i = 0; i < 32; i++) r |= ((v >> i) & 1) << (31 - i); v = r; }
        if (s & 2) v = bswap(v);
        if (s & 4) v = (v & 0xffff) << 16 | v >> 16;
    }
    if (c->reg[0x71] & 1) v = bswap(v);
    return v;
}

// The unpacker (see the header).  uneed: the stream has n more bits - its word's and whole data
// words in the FIFO - or raise as cpop would at the first word that isn't there, before anything
// is taken: a pixel can span words, and a retried uop must find the stream as it left it.
static void uneed(CP *c, uint64_t n)
{
    if (n <= (uint64_t)c->ubits) return;
    uint64_t words = (n - (uint64_t)c->ubits + 31) / 32;
    if (c->has_first) words--;
    for (uint64_t i = 0; i < words; i++) {
        if (i >= c->fn) raise(c, X_NEEDDATA);
        if (c->fifo[(c->fh + i) % c->fcap].tag) raise(c, X_ABANDON);
    }
}
// utake: the stream's next n bits (0-32), MSB first; uneed first
static uint32_t utake(CP *c, int sw, uint32_t n)
{
    uint64_t v = 0;
    while (n) {
        if (!c->ubits) { uint32_t w = cpop(c); c->uword = sw ? cswap(c, w) : w; c->ubits = 32; }
        uint32_t k = n < (uint32_t)c->ubits ? n : (uint32_t)c->ubits;
        v = v << k | c->uword >> (32 - k);
        c->uword = k == 32 ? 0 : c->uword << k;
        c->ubits -= (int)k; n -= k;
    }
    return (uint32_t)v;
}

static void unpack(CP *c, int sw, uint32_t *lo, uint32_t *hi)
{
    uint32_t bpp = c->reg[0x65] ? c->reg[0x65] : 8;
    if (bpp > 64) {
        if (!(c->useen & 1u << 16)) fprintf(stderr, "cp: unpacker pixels of 0x%x bits taken as 64\n", bpp);
        c->useen |= 1u << 16; bpp = 64;
    }
    if (c->ustart) { c->uskip = (c->reg[0x60] >> 16) & 0x1f; c->ustart = 0; }
    if ((uint64_t)c->ucol >= (uint64_t)c->reg[0x69] + 1) {          // a row is done
        int more = (uint64_t)c->urows < (uint64_t)c->reg[0x68];
        if (!more && c->has_pbn && c->reg[REG_PBCOUNT] == 3 && c->reg[REG_PBEND]) raise(c, X_PBDONE);   // the
                                                    // image's last: on at PBEND (the header)
        if (!more || (uint64_t)c->uskip + c->reg[0x77] + bpp > (uint64_t)c->ubits) {
            if (!c->fn) raise(c, X_NEEDDATA);       // the next pixel wants a word: data must follow
            if (head(c)->tag) raise(c, X_ABANDON);
        }
        c->ucol = 0;
        if (more) { c->urows++; c->uskip += c->reg[0x77]; }
        else { c->urows = 0; c->ubits = 0; c->uskip = (c->reg[0x60] >> 16) & 0x1f; }
        if (c->reg[REG_PBCONTINUE]) raise(c, X_ROWCONT);   // (GUESS: with no PBCONTINUE set, a row
        // end doesn't jump and the stream goes on: the diagnostics' GEF_ODMA "PB Pixel Regs", p.hi 29)
    }
    uneed(c, (uint64_t)c->uskip + bpp);
    for (; c->uskip; ) { uint32_t k = c->uskip > 32 ? 32 : c->uskip; utake(c, sw, k); c->uskip -= k; }
    uint64_t p = bpp > 32 ? (uint64_t)utake(c, sw, bpp - 32) << 32 : 0;
    p |= utake(c, sw, bpp > 32 ? 32 : bpp);
    c->ucol++;
    uint32_t o = c->reg[0x61], f[4];
    uint64_t r = p << (64 - bpp);                   // the pixel from its first bit, as in memory
    for (int j = 0; j < 4; j++) {                   // slot j: from 4 x nibble 4 + j bits in, by
        uint64_t t = r << ((o >> (16 + 4 * j) & 15) * 4);                   // the code in nibble j
        uint32_t code = o >> (4 * j) & 15;
        if (code == 6) f[j] = (uint32_t)(t >> 56) << 8;             // a byte
        else if (code == 0) f[j] = (uint32_t)(t >> 48);             // 16 bits
        else if (code == 1) f[j] = (uint32_t)(t >> 56) << 4;        // an 8-bit index
        else if (code == 2) f[j] = (uint32_t)(t >> 63) << 4;        // a 1-bit index (GUESS)
        else if (code == 4) f[j] = 0xffff;                          // one (GUESS: all ones)
        else {                                                      // 3: none
            if (code != 3 && !(c->useen & 1u << code)) {
                fprintf(stderr, "cp: unpacker code %u (order word 0x%08x) taken as 3\n", code, o);
                c->useen |= 1u << code;
            }
            f[j] = 0;
        }
    }
    *lo = f[0] | f[1] << 16; *hi = f[2] | f[3] << 16;
}

static void cwrite(CP *c, int slot, uint32_t v, int all, int adv)
{
    if (all) for (int g = 0; g < c->nge; g++) { c->packets[g].w[slot] = v; c->packets[g].mask |= 1u << slot; }
    else { c->packets[c->cur].w[slot] = v; c->packets[c->cur].mask |= 1u << slot; }
    if (adv) c->cur = (c->cur + 1) % c->nge;
}
static void put(CP *c, uint32_t u, int slot, uint32_t v, int all, int adv)
{
    if ((u >> 19) & 1) c->shadow[0][slot] = v;
    if ((u >> 20) & 1) cwrite(c, slot, v, all, adv);
    else if (adv) c->cur = (c->cur + 1) % c->nge;
}
static uint32_t flagsrc(CP *c)
{
    uint32_t v = c->reg[REG_FLAGSRC] & ~0xffu;
    for (int i = 0; i < 8; i++) v |= (c->reg[8 + i] & 1) << i;
    return v;
}
static void flags_set(CP *c, uint32_t v) { for (int i = 0; i < 8; i++) c->reg[8 + i] = (v >> i) & 1; }
static uint32_t swmode(CP *c) { return (c->reg[0x72] & 0xf) << 8 | (c->reg[0x71] & 0xf) << 4 | (c->reg[0x70] & 0xf); }
// A MOV or POP of 0x2a or 0x6a sets all three swap modes at once, in SWMODE's layout (INFERRED
// 2026-11-14): cp.u's image handlers (u.hi 96 / 97 / 26, u.lo FF) POP 0x2a from the user's pixel
// format, its pixel handlers (u.lo AF / B4, u.hi 5F, u.hi F6) and the context restore (p.hi 19)
// POP 0x6a, and the context save reads 0x6a; IRIX 6.2's X server sets 0x6a = 0x101 (SWSEL 1, SWEN
// 1: the bits reversed) before each glyph (u.hi C1) and back to 0 after it, and its glyphs come out
// right only so (the greeter, build/ip17/g62c).  The ide's Special Unpacking writes the fields
// one at a time (0x70-0x72) and reads them back through 0x2a.  Reads of either: swmode.
static void swset(CP *c, uint32_t v) { c->reg[0x70] = v & 0xf; c->reg[0x71] = (v >> 4) & 0xf; c->reg[0x72] = (v >> 8) & 0xf; }

enum { GE_END_ACTIVATE = 0x30 };                // (the header: ge.u's empty command)

static void end_packet(CP *c, uint32_t cmd, int all)
{
    int n = c->nge, targets[32], nt = 0;
    if (all) {
        int d = c->dealt < n ? c->dealt : n;
        int first = ((c->cur - d) % n + n) % n;
        if (c->dealt >= n && !repipe_bus) {     // (the header's GE_END_ACTIVATE: first == cur,
                                                // which goes last; not with the output bus)
            Packet h; memset(&h, 0, sizeof h); h.cmd = GE_END_ACTIVATE; h.defcmd = c->scmd;
            ge_send(c->ges[first], &h);
            if (c->on_send) c->on_send(c->on_send_ctx, first);
            first = (first + 1) % n;
        }
        for (int i = 0; i < n; i++) targets[nt++] = (first + i) % n;
        c->dealt = 0;
    } else { targets[nt++] = c->cur; c->dealt++; }
    if (cmdlog_on) cmdlog_packet(cmd, c->packets[c->cur].mask, all);
    for (int i = 0; i < nt; i++) {
        int g = targets[i];
        Packet p; p.cmd = cmd; p.mask = c->packets[g].mask; p.entries = (uint32_t)c->strm[g]; p.defcmd = c->scmd;
        for (int k = 0; k < 32; k++) p.w[k] = (p.mask >> k & 1) ? c->packets[g].w[k] : 0;
        ge_send(c->ges[g], &p);
        memset(&c->packets[g], 0, sizeof c->packets[g]); c->strm[g] = 0;
        if (c->on_send) c->on_send(c->on_send_ctx, g);
    }
}

// ---- the WR.D conversion (conv, the header's rules): exact, f32z truncates to a single, denormals flushed ----
static int msb128(u128 x) { uint64_t h = (uint64_t)(x >> 64), l = (uint64_t)x; int n = 63; if (h) { while (!(h >> n)) n--; return 64 + n; } while (!(l >> n)) n--; return n; }

static uint32_t f32z_p2(int neg, u128 m, int e)            // f32z(+-m 2^e)
{
    if (m == 0) return 0;
    int t = msb128(m), h = t + e;
    if (h < -126) return neg ? 0x80000000u : 0;
    if (h > 127) return neg ? 0xff800000u : 0x7f800000u;
    uint32_t frac = (uint32_t)(t >= 23 ? m >> (t - 23) : m << (23 - t));
    return (neg ? 0x80000000u : 0) | (uint32_t)(h + 127) << 23 | (frac - (1u << 23));
}
static uint32_t f32z_int(int64_t x) { return x < 0 ? f32z_p2(1, (u128)(uint64_t)-x, 0) : f32z_p2(0, (u128)x, 0); }
static uint32_t f32z_recip(uint64_t D)                       // f32z(1 / D), D > 1
{
    int k = 0; while ((1ull << k) < D) k++;                  // 2^-k <= 1/D < 2^(1-k)
    uint64_t frac = (1ull << (23 + k)) / D;                  // (k <= 32)
    return (uint32_t)(127 - k) << 23 | ((uint32_t)frac - (1u << 23));
}
static void f32v(uint32_t b, int *neg, uint64_t *m, int *e)  // the exact value of single bits b
{
    int ef = (b >> 23) & 0xff;
    *neg = b >> 31;
    if (!ef) { *m = 0; *e = 0; return; }
    *m = (1u << 23) | (b & 0x7fffff); *e = ef - 127 - 23;
}
static uint64_t fixq(uint64_t a, uint64_t d, int bits)     // (a < 2^33, bits <= 24)
{
    uint64_t n = a << bits, m = n / d, r = n % d;
    return r == 0 && m ? m - 1 : m;
}

static uint32_t conv(uint32_t u, uint32_t v, uint32_t latch, int swap, int dswap, int clamp)
{
    int f = (u >> 15) & 7, sgn = (u >> 14) & 1, nrm = (u >> 13) & 1, sel = (u >> 11) & 3;
    if (((u >> 17) & 1) && swap) sel ^= 3;              // (8-bit: 3 - byte; 16-bit: the other half)
    if (f == 7) {
        if (nrm && sgn) {                               // 14 + 13: a 16-bit integer packed
            uint32_t h = v & 0xffff, s = (u >> 11) & 3;     // (12:11 unswapped)
            uint32_t r[4] = {h, h << 16, latch | h, (uint32_t)((int32_t)((h ^ 0x8000) - 0x8000))};
            return r[s];
        }
        if (nrm) return v;
        if (sgn) return !((v >> 23) & 0xff) ? v & 0x80000000u : v;   // flush denormals
        if ((u >> 12) & 1) {
            if (!((u >> 11) & 1)) return v;             // (the high word, latched)
            uint32_t hi = dswap ? v : latch, lo = dswap ? latch : v;
            if (((hi >> 20) & 0x7ff) == 0x7ff) return (hi & 0x80000000u) | 0x7fffffff;   // inf, NaN
            uint64_t b = (uint64_t)hi << 32 | lo; int ef = (int)((b >> 52) & 0x7ff);
            uint64_t m = ef ? (b & 0xfffffffffffffull) | 1ull << 52 : b & 0xfffffffffffffull;
            uint32_t r = f32z_p2((int)(b >> 63), m, ef ? ef - 1075 : -1074);
            return r ? r : hi & 0x80000000u;
        }
        return v;
    }
    int n; int64_t x;
    if (f == 1 || f == 5) { n = 12; x = (v >> (12 * (sel & 1))) & 0xfff; }
    else if (f == 0 || f == 4) { n = 8; x = (v >> (8 * sel)) & 0xff; }
    else if (f == 2 || f == 6) { n = 16; x = (v >> (16 * (sel & 1))) & 0xffff; }
    else { n = 32; x = v; }
    if (sgn && (x >> (n - 1)) & 1) x -= (int64_t)1 << n;
    int b12 = (u >> 12) & 1; uint64_t a = (uint64_t)(x < 0 ? -x : x);
    if (nrm && (n == 8 || n == 12 || (n == 16 && b12))) {        // 8/12/16-bit normalised: a / D
        uint64_t m = fixq(a, sgn ? (1ull << (n - 1)) - 1 : (1ull << n) - 1, 24);   // (-128/127: -1.0079)
        if (clamp && m > (1u << 24)) m = 1u << 24;                  // (-128/127: -1.0)
        return f32z_p2(x < 0, m, -24);
    }
    if (n == 32 && nrm) {                                        // 32-bit: x * 1/D, both truncated
        int na, nb, ea, eb; uint64_t ma, mb;
        f32v(f32z_int(x), &na, &ma, &ea);
        f32v(f32z_recip(sgn ? (1ull << 31) - 1 : (1ull << 32) - 1), &nb, &mb, &eb);
        return f32z_p2(na ^ nb, (u128)ma * mb, ea + eb);
    }
    int k = n == 16 ? (nrm ? 12 : b12 ? 8 : 0) : n == 32 ? (int[]){0, 8, 12, 16}[sel] : 0;
    if (!k) return f32z_int(x);
    // scaled by 2^-k: (|x| + min(|x|, D) / D) / 2^k, D = 2^k - 1, in fixed point with 24 fraction
    // bits (the quotient with 24 - k of them): 1 -> 1/255 at k = 8 but 2^-16 at k = 16, 255 and
    // up -> (|x| + 1) / 256 - 2^-24.  The tables' 0xfffffffe and 0xffffffff at k = 12 are one unit
    // lower than this (not understood).
    uint64_t D = (1ull << k) - 1;
    uint64_t y = (a << (24 - k)) + fixq(a < D ? a : D, D, 24 - k);
    return f32z_p2(x < 0, y, -24);
}

// The pixel buffer's float path (see the header): fields a pixel, [3][00] bits 31:28 + 1 (at most
// 4).  pbword: the stream's i-th data word ahead (0 the next POP's), through the swap modes, left in
// place, or raise as cpop would at the first word that isn't there.
static int pb_fields(CP *c) { int n = (int)(c->reg[0x60] >> 28) + 1; return n > 4 ? 4 : n; }
static uint32_t pbword(CP *c, uint32_t i)
{
    if (c->has_first) { if (!i) return cswap(c, c->first); i--; }
    if (i >= c->fn) raise(c, X_NEEDDATA);
    Entry *e = &c->fifo[(c->fh + i) % c->fcap];
    if (e->tag) raise(c, X_ABANDON);
    return cswap(c, e->data);
}
// pbfield: field k (c->fk) reads [3][05] byte k bits at the stream's place (c->fword's low c->fbits
// bits, then the next words, MSB first) and moves the place on [3][06] byte k bits; every word it
// needs is there before anything is taken (a retried uop finds the stream as it left it).  Its
// value's byte j (bits 8j + 7:8j) by nibble j of the field's order word [3][01 + k]: code 1 the
// field's 8 bits from 4 x nibble (4 + j) bits after its first (bits past its width read as 0:
// GUESS, no table entry reads there), 3 zero, 4 [3][00] bits 7:0, 5 [3][00] bits 15:8 (INFERRED
// 2026-12-04 from IRIX 6.2 libGLcore's float-path table and cp.u's conversions; see the header).
// Sizes past 64 bits are taken as 64 and other codes as 3, each logged once.
static uint32_t pbfield(CP *c)
{
    int k = c->fk;
    uint32_t w = (c->reg[0x65] >> (8 * k)) & 0xff, a = (c->reg[0x66] >> (8 * k)) & 0xff;
    if (w > 64 || a > 64) {
        if (!(c->fseen & 1u << 16))
            fprintf(stderr, "cp: float-path field of 0x%x bits (moving 0x%x) taken as 64%c", w, a, 10);
        c->fseen |= 1u << 16; w = w > 64 ? 64 : w; a = a > 64 ? 64 : a;
    }
    uint32_t need = w > a ? w : a, nb = (uint32_t)c->fbits;
    unsigned __int128 win = nb ? c->fword & (0xffffffffu >> (32 - nb)) : 0;   // the window, nb bits
    for (uint32_t i = 0; nb < need; i++, nb += 32) win = win << 32 | pbword(c, i);
    uint64_t f = w ? (uint64_t)(win >> (nb - w)) << (64 - w) : 0;              // the field, from bit 63
    for (uint32_t left = a; left; ) {                   // the place moves on (no POP can raise now)
        if (!c->fbits) { uint32_t v = cpop(c); c->fword = cswap(c, v); c->fbits = 32; }
        uint32_t t = left < (uint32_t)c->fbits ? left : (uint32_t)c->fbits;
        c->fbits -= (int)t; left -= t;
    }
    c->fk = (k + 1) % pb_fields(c);
    uint32_t o = c->reg[0x61 + k], v = 0;
    for (int j = 0; j < 4; j++) {
        uint32_t code = o >> (4 * j) & 15, off = (o >> (16 + 4 * j) & 15) * 4, b = 0;
        if (code == 1) b = (uint32_t)(f << off >> 56);
        else if (code == 4) b = c->reg[0x60] & 0xff;
        else if (code == 5) b = c->reg[0x60] >> 8 & 0xff;
        else if (code != 3 && !(c->fseen & 1u << code)) {
            fprintf(stderr, "cp: float-path code %u (order word 0x%08x) taken as 3%c", code, o, 10);
            c->fseen |= 1u << code;
        }
        v |= b << (8 * j);
    }
    return v;
}

// pbpair: a plain WR.D POP.SW while [3][0a] bit 21 is set: u.lo AF's two-word rows (glBitmap with
// GL_UNPACK_SKIP_PIXELS not a whole word, libGLcore's __glvenim_ConfigBitmap, which sets bit 21
// exactly when [3][00] bits 20:16, the skip's bits, aren't 0).  The next two data words through the
// swap modes, both there before either is taken (a retried uop finds the stream as it left it),
// and the 32 bits [3][00] bits 20:16 into them.  INFERRED 2026-12-04 (docs/re-cp.md "u.lo AF's
// two-word rows"): cp.u's AF handler takes 28 rows with 28 POP.SW, and libGLcore sends 56 words;
// which of bit 21 and the offset makes the hardware take two is a GUESS (bit 21 here).  Before, a
// word a POP.SW: gt5's GLperf bitmaps left 28 words a tile to run as commands, and the pipe hung.
static uint32_t pbpair(CP *c)
{
    uint64_t w = (uint64_t)pbword(c, 0) << 32 | pbword(c, 1);
    cpop(c); cpop(c);
    return (uint32_t)(w << ((c->reg[0x60] >> 16) & 31) >> 32);
}

// ---- execution ----
// suspend: a privileged command interrupts the handler at a POP.  What it has besides the registers
// goes into the ones that p.hi 15 saves and p.hi 19 restores, since the command may be a context
// switch, and then other contexts' commands run before p.hi FD goes on with it (resume):
//   PC        the POP's uop, bits 31:16 the target of a taken branch in whose delay slot the POP is
//             (6.5.22's fcg_cp.u has 263 such POPs), 0 none;
//   0x53, 0x54, 0x6c, 0x6d   the pixel unit's place in an image.  GUESS: only the save and the restore
//             know these four, so on the hardware they are what the unit counts with; which of them
//             is what isn't known, and the layout here is the model's own: the column's fields left + 1
//             (0 unarmed) | rows unpacked << 16; the row's pixels unpacked | [3][17] << 16 (the pad,
//             which the save leaves out); the word being cut; and bits to drop before the next pixel |
//             bits left in the word << 16 | next field << 22 | no pixel unpacked yet << 24 | the word
//             is a field's << 25 | 1 << 31.
// The packet in progress goes over the switch by way of its GE (CONFIRMED 2026-12-23 in 6.5.22's
// fcg_ge.u and fcg_cp.u): the save ends it with command 0x0C, whose routine sends the packet buffer's 32
// words, GEF_PBDEFCMD (0x01001000) and GEF_PBPIXCNT (0x2010) into the context; the restore puts the
// words into every GE's slots, the default command back with WR.D.ALL.26 [02], and ends with
// WR.I.ALL.26 [08], 0 and WR.D.26 [08], 0x2d, the count POPped into 0x2d before: .26 [08] sets the
// stream entries of a packet, every GE's to none and the current one's to those (SGI's ge_gef.h:
// CP_PBPIXCNT_ADDR 0x28).  Neither .26 [02] nor .26 [08] writes a slot.
// Until 2026-12-23 none of it was kept: an image cut by a context switch went on unarmed, each
// field a word of its own (found by omf hist, four programs with a histogram each: 7 of 2,000
// histograms short by three quarters of what came after the switch).
static void suspend(CP *c)
{
    uint32_t *R = c->reg;
    R[REG_PC] = (uint32_t)c->pc | (c->delay_to != NONE ? (uint32_t)c->delay_to << 16 : 0);
    R[REG_PU0] = (c->has_pbn ? (uint32_t)(c->pbn + 1) & 0xffff : 0) | (uint32_t)c->urows << 16;
    R[REG_PU1] = ((uint32_t)c->ucol & 0xffff) | R[REG_PAD] << 16;
    int field = !c->ubits;
    R[REG_PU2] = field ? c->fword : c->uword;
    R[REG_PU3] = (c->uskip & 0xffff) | (uint32_t)(field ? c->fbits : c->ubits) << 16 | (uint32_t)c->fk << 22
               | (uint32_t)c->ustart << 24 | (uint32_t)field << 25 | 1u << 31;
}
// resume: POP RESTART took 3 (p.hi FD): on at PC with what suspend put away.  Traces recorded before
// 2026-12-23 have nothing there: as before, a counted stream goes on armed and the rest starts afresh
static int resume(CP *c)
{
    uint32_t *R = c->reg, f = R[REG_PU3];
    int pc = (int)(R[REG_PC] & 0xffff), to = (int)(R[REG_PC] >> 16);
    c->stop_after = NONE; c->delay_to = to ? to : NONE; c->delay_pc = pc - 1; c->has_first = 0; c->priv = 0;
    R[REG_PU3] = 0;
    if (f >> 31) {
        c->has_pbn = (R[REG_PU0] & 0xffff) != 0; c->pbn = (int64_t)(R[REG_PU0] & 0xffff) - 1; c->urows = (int)(R[REG_PU0] >> 16);
        c->ucol = (int)(R[REG_PU1] & 0xffff); R[REG_PAD] = R[REG_PU1] >> 16;
        c->uword = c->fword = R[REG_PU2];
        c->uskip = f & 0xffff; c->fk = (int)(f >> 22 & 3); c->ustart = (int)(f >> 24 & 1);
        c->fbits = f >> 25 & 1 ? (int)(f >> 16 & 0x3f) : 0; c->ubits = f >> 25 & 1 ? 0 : (int)(f >> 16 & 0x3f);
    } else if (R[REG_PBCOUNT] == 2) { c->has_pbn = 1; c->pbn = (int64_t)R[REG_PBROWS] + 1; }
    return pc;
}

// entries: WR.26 [08] (suspend, above)
static void entries(CP *c, uint32_t v, int all)
{
    for (int g = 0; g < c->nge; g++) if (all || g == c->cur) c->strm[g] = (int)(v & 31);
}

static void step(CP *c, int pc)
{
    uint32_t u = c->uops[pc - c->base];
    static long steplog = -2, nsteps;           // REPIPE_CPSTEP=K: every step from FIFO command K on,
    if (steplog == -2) steplog = getenv("REPIPE_CPSTEP") ? atol(getenv("REPIPE_CPSTEP")) : -1;   // 3000 at most (debugging)
    if (steplog >= 0 && repipe_cmd >= steplog && nsteps < 3000) { nsteps++; fprintf(stderr, "cp: step %04x %08x%c", pc, u, 10); }
    int cl = u >> 30, nxt = pc + 1;
    if ((0xa2 >> ((u >> 29) & 7)) & 1) c->stop_after = pc;
    if (cl == 0) {
        int op = (u >> 25) & 0xf, r = (u >> 18) & 0x7f; uint32_t imm = u & 0xffff;
        if (op == 1) {
            c->reg[r] = (r == REG_CTR0 || r == REG_CTR1) ? imm & 0xff : imm;
            if ((r & 0x3f) == 0x2a) swset(c, imm);
            if (r == REG_PBEND) c->pbend_new = 1;
            if (r == REG_FLAGSRC) flags_set(c, imm);
            if (r == REG_PBARM && imm) {
                c->reg[REG_PBCOL] = c->reg[REG_PBCOLS]; c->pbn = ((int64_t)c->reg[REG_PBROWS] + 1) * pb_fields(c);
                c->has_pbn = 1; c->fbits = 0; c->fk = 0; c->colend = 0;
                static int pblog = -1;          // REPIPE_PBLOG: each arm's command and float-path
                if (pblog < 0) pblog = getenv("REPIPE_PBLOG") != NULL;   // registers (a census)
                if (pblog) {
                    const uint32_t *R = c->reg;
                    fprintf(stderr, "pb cmd %ld tag %03x count %u 60 %08x 65 %08x 66 %08x 61 %08x 62 %08x 63 %08x 64 %08x"
                            " 67 %x 68 %x 69 %x 6a %x%c", repipe_cmd, c->dtag, R[REG_PBCOUNT], R[0x60], R[0x65], R[0x66],
                            R[0x61], R[0x62], R[0x63], R[0x64], R[0x67], R[0x68], R[0x69], R[0x6a], 10);
                }
            }
            if (r == REG_RESTART && imm == 3) {
                nxt = (int)(c->reg[REG_PC] & 0xffff); c->reg[REG_PU3] = 0;
                c->stop_after = c->saved_stop; c->delay_to = c->saved_delay_to; c->delay_pc = c->saved_delay_pc;
                c->has_first = 0; c->priv = c->ipriv;
            }
        } else if (op == 2) {                           // (CTR0/1 keep 8 bits: GUESS from their
            uint32_t v = cpop(c);                       // saturating at 0xff and u.hi 83's rows - 1 >> 8 in CTR1)
            c->reg[r] = (r == REG_CTR0 || r == REG_CTR1) ? v & 0xff : v;
            if ((r & 0x3f) == 0x2a) swset(c, v);
            if (r == REG_FLAGSRC) flags_set(c, v);
            if (r == REG_RESTART) {                     // p.hi FD: the handler ends, resuming at
                c->stop_after = NONE; c->delay_to = NONE; c->has_first = 0;   // PC with 3 (see the header)
                nxt = v == 3 && (c->reg[REG_PC] & 0xffff) ? resume(c) : NONE;
            }
        } else if (op == 3) { if (c->reg[r]) c->reg[r]--; }     // the counters saturate (0 .. 0xff:
                                                                // the ide's Counter Ops)
        else if (op == 4) { if (c->reg[r] < 0xff) c->reg[r]++; else c->reg[r] = c->reg[r] > 0xff ? 0xff : c->reg[r]; }
        else if (op == 5) {                             // FLAGS n (GUESS: fitted to the ide's CP2
            int nn = r & 7, k = nn & 3; uint32_t *R = c->reg;   // Flag Ops alone)
            R[0x12] = (R[0x12] & ~(1u << k)) | ((R[0x10] >> nn) & 1) << k;
            R[0x11] = ~R[0x12] & 0xf;
            if (nn == 7) R[0x0f] = (R[0x10] >> 7) & 1;
        } else if (op == 8) {                           // the shadow stages: SHSWAP swaps 1 and 2,
                                                        // SHCOPY copies 0 to 1, SHPUSH shifts 1 to 2 and 0 to 1
            uint32_t t[32]; memcpy(t, c->shadow[1], sizeof t); memcpy(c->shadow[1], c->shadow[2], sizeof t); memcpy(c->shadow[2], t, sizeof t);
        } else if (op == 9) memcpy(c->shadow[1], c->shadow[0], sizeof c->shadow[0]);
        else if (op == 10) { memcpy(c->shadow[2], c->shadow[1], sizeof c->shadow[0]); memcpy(c->shadow[1], c->shadow[0], sizeof c->shadow[0]); }
    } else if (cl == 1) {
        int op = (u >> 28) & 3, dst = (u >> 23) & 0x1f; uint32_t val = (u >> 16) & 0x3f; int imm = u & 0xffff;
        int taken = op == 0 || (op == 1 && c->reg[dst] == val) || (op == 2 && c->reg[dst] != val);
        if (op == 3) taken = 0;
        if (taken && ((u >> 22) & 1)) nxt = imm;        // .I: the delay slot annulled
        else if (taken) { c->delay_to = imm; c->delay_pc = pc; }
    } else if (cl == 2) {
        if (u != 0x90000000u && u != 0xb0000000u) {
            int all = (u >> 28) & 1, nxt_ge = (u >> 27) & 1, b26 = (u >> 26) & 1, slot = (u >> 21) & 0x1f;
            uint32_t imm = u & 0xffff;
            if ((u >> 17) & 1) imm <<= 16;
            if ((u >> 18) & 1) imm |= c->latch;
            if (b26 && slot == 1) {
                if ((u >> 19) & 1) c->shadow[0][1] = imm;   // (SH: the command's shadow, see the header)
                end_packet(c, imm, all); if (nxt_ge) c->cur = (c->cur + 1) % c->nge;
            }
            else if (b26 && (slot == 2 || slot == 8)) {   // the stream command; the packet's stream
                if (slot == 2) c->scmd = imm; else entries(c, imm, all);   // entries (suspend); no slot
                if (nxt_ge) c->cur = (c->cur + 1) % c->nge;
            }
            else if (!((u >> 19) & 3)) { c->latch = imm; if (nxt_ge) c->cur = (c->cur + 1) % c->nge; }
            else put(c, u, slot, imm, all, nxt_ge);
        }
    } else {
        int all = (u >> 28) & 1, nxt_ge = (u >> 27) & 1, b26 = (u >> 26) & 1, slot = (u >> 21) & 0x1f;
        if (((u >> 18) & 1) && ((u >> 20) & 1) && ((u >> 11) & 0x7f) == 0x75 && !all) {   // a stream write
            int g = c->cur; uint32_t lo, hi;
            if ((u >> 9) & 1) rbpop(c, &lo, &hi); else unpack(c, (u >> 8) & 1, &lo, &hi);
            int k = slot + 2 * c->strm[g];
            if (k < 31) {                               // (past the packet's 32 slots: dropped,
                c->packets[g].w[k] = lo; c->packets[g].w[k + 1] = hi; c->packets[g].mask |= 3u << k;
                // (uncounted, as gfx/cp.asm)
                c->strm[g]++;
            }
            if (nxt_ge) { end_packet(c, c->scmd, 0); c->cur = (g + 1) % c->nge; }
            c->pc = nxt; return;
        }
        uint32_t v;
        if ((u >> 18) & 1) {
            if (((u >> 8) & 1) && !slot && !all && c->has_pbn && c->reg[REG_PBCOUNT] == 2) {   // a counted
                if (c->reg[REG_PBCOL] == 0xffffffffu) raise(c, X_PBDONE);       // stream's packet (see the
                if (c->has_first || (c->fn && !head(c)->tag)) c->reg[REG_PBCOL]--;   // header; not a POP that
            }                                                                   // will fail: it retries)
            int pb = ((u >> 8) & 1) && c->has_pbn && c->reg[REG_PBCOUNT] == 3;   // a field of the
            if ((u >> 9) & 1) {                                 // pixel buffer's column (see the
                v = rbword(c, u, 1);                            // header; bit 9: the read-back,
                if ((u >> 8) & 1) v = cswap(c, v);              // rbword, none seen with POP.SW)
            } else if (pb) v = pbfield(c);
            else if (((u >> 8) & 1) && (c->reg[0x6a] >> 21 & 1)) v = pbpair(c);   // (u.lo AF's
            // two-word rows)
            else { v = cpop(c); if ((u >> 8) & 1) v = cswap(c, v); }
            if (pb && --c->pbn <= 0) c->colend = 1;             // (cp_run goes on after the uop)
        } else if (((u >> 8) & 7) == 7) {
            int r = (int)((u >> 7 & 1) << 6 | ((u >> 1) & 0x3f));
            if (((u >> 1) & 0x3f) == 0x2a) v = swmode(c);
            else if (r == REG_FLAGSRC) v = flagsrc(c);
            else v = c->reg[r];
        } else if (((u >> 8) & 7) >= 4) v = c->shadow[((u >> 8) & 7) - 4][slot];
        else if ((u >> 9) & 1) v = rbword(c, u, 0);      // PEEK of the read-back (rbword)
        else v = cpeek(c);
        if (((u >> 18) & 1) || !((u >> 8) & 7) || ((u >> 8) & 7) == 2) {
            if (((u >> 11) & 0x7f) == 0x76) { uint32_t t = c->latch; c->reg[0] = v; v = t; }   // a raw
            // double's second word (GUESS, see the header)
            else v = conv(u, v, c->latch, c->reg[0x50] & 1, c->reg[0x51] & 1, c->reg[0x52] & 1);
        }
        if (b26 && slot == 1) {
            if ((u >> 19) & 1) c->shadow[0][1] = v;     // (SH: the command's shadow, see the header)
            end_packet(c, v, all); if (nxt_ge) c->cur = (c->cur + 1) % c->nge;
        }
        else if (b26 && (slot == 2 || slot == 8)) {     // as WR.I: p.hi 19 restores both
            if (slot == 2) c->scmd = v; else entries(c, v, all);
            if (nxt_ge) c->cur = (c->cur + 1) % c->nge;
        }
        else if (!((u >> 19) & 3)) { c->latch = v; if (nxt_ge) c->cur = (c->cur + 1) % c->nge; }
        else put(c, u, slot, v, all, nxt_ge);
    }
    c->pc = nxt;
}

uint64_t cp_run(CP *c)
{
    volatile uint64_t n = 0;
    for (;;) {
        if (c->pc == NONE) {
            if (!c->fn) return n;
            Entry e = *head(c); popleft(c);
            uint32_t tag = e.tag; c->first = e.data; c->has_first = 1;
            if (tag == 0) { tag = c->first & 0x3ff; c->has_first = 0; }   // (a command in-band)
            if (!c->intr) c->reg[REG_RESTART] = 0;      // nothing suspended (see the header)
            c->intr = 0;
            if (tag < 0x200) {                  // a user command: the unpacker starts afresh (its
                // [3][00] skip taken at its first pixel, once the handler has set it), and PBEND is
                // unset (GUESS: cp.u sets it in each handler that uses it, and a readback row's end
                // keeps it; or in the handler just before: X's text, C2 for E1)
                c->ubits = 0; c->uskip = 0; c->ucol = 0; c->urows = 0; c->ustart = 1;
                c->has_pbn = 0; c->colend = 0; c->fbits = 0; c->fk = 0;
                if (!c->pbend_new) c->reg[REG_PBEND] = 0;
                c->pbend_new = 0;
            } else c->pbend_new = 0;            // a privileged command: what ran "just before" the
                                                // next user command is unknown after it (a context
                                                // switch), so that command clears PBEND (snoop's
                                                // run 12: X's u.lo ED, whose loop ends only at a
                                                // user command, kept X's restored PBEND 0x4f15, a
                                                // copy's stream end, and hung there; see the header)
            c->pc = dispatch(c, tag, e.tag == 0);
            c->dtag = tag; c->priv = tag >= 0x200;
            static long log_from = -2;          // REPIPE_CPLOG=K: the dispatches of FIFO commands
            if (log_from == -2) log_from = getenv("REPIPE_CPLOG") ? atol(getenv("REPIPE_CPLOG")) : -1;
            if (log_from >= 0) {                // K .. K + 399, with the state (debugging)
                long lo = log_from;
                if (repipe_cmd >= lo && repipe_cmd < lo + 400)
                    fprintf(stderr, "cp: cmd %ld tag %03x %s state %02x word %08x -> %04x%c", repipe_cmd, tag,
                            e.tag ? "" : "(in-band)", c->reg[REG_STATE], c->first, c->pc, 10);
            }
            c->stop_after = NONE; c->delay_to = NONE;
        }
        int x = setjmp(c->jb);
        if (!x) {
            for (;;) {
                int pc = c->pc;
                step(c, pc); n++;
                if (c->colend) {                // the uop took a pixel-buffer column's last field:
                    c->colend = 0;              // the rest of its word is padding; PBCONTINUE, or
                    c->fbits = 0; c->fk = 0;    // after the last column PBEND, which clears, the
                    int to;                     // pending branch dropped (see the header; neither
                    if (c->reg[REG_PBCOL] == 0) {   // set: on here, as gfx/cp.asm c_colend)
                        to = (int)c->reg[REG_PBEND];
                        c->reg[REG_PBEND] = 0; c->pbend_new = 0; c->has_pbn = 0;
                    } else {
                        c->reg[REG_PBCOL]--;
                        c->pbn = ((int64_t)c->reg[REG_PBROWS] + 1) * pb_fields(c);
                        to = (int)c->reg[REG_PBCONTINUE];
                    }
                    if (to) { c->pc = to; c->stop_after = NONE; c->delay_to = NONE; continue; }
                }
                if (c->rowend) {                // the uop took a read-back row's last pixel (rbentry)
                    c->rowend = 0;
                    Rect *r = &c->rb[c->rbh];
                    r->x = r->x0; r->y += r->down ? -1 : 1;
                    if (r->down ? (r->y < r->y1) : (r->y > r->y1)) { c->rbh = (c->rbh + 1) % c->rbcap; c->rbn--; }
                    c->pc = (int)c->reg[REG_PBEND]; c->stop_after = NONE; c->delay_to = NONE;
                    c->pbend_new = 0;           // (kept for the handler's next rows, not over the
                    continue;                   // next dispatch: see the header)
                }
                // STOP: the command ends after the next uop that runs - the branch target when the
                // STOP is a taken branch's delay slot (cp.u's u.lo 08 in states L16 / L19 / L21:
                // "BEQ CTR0, 9, x; STOP WR.D [00], POP; ...; x: WR.I.END [01], 0x19c"); counted by
                // address (STOP + 1) it ran on into the next handler and left the CP in a state
                // where every command was "bad command order" (OpenGL's backtrace, 2026-11-01)
                if (c->stop_after != NONE && pc != c->stop_after) { c->pc = NONE; break; }
                if (c->delay_to != NONE && pc == c->delay_pc + 1) { c->pc = c->delay_to; c->delay_to = NONE; }
                if (c->pc == NONE) break;
            }
        } else if (x == X_NEEDDATA) return n;
        else if (x == X_ROWEND) { c->pc = (int)c->reg[REG_PBEND]; c->pbend_new = 0; c->stop_after = NONE; c->delay_to = NONE; }
        else if (x == X_ROWCONT) { c->pc = (int)c->reg[REG_PBCONTINUE]; c->stop_after = NONE; c->delay_to = NONE; }
        else if (x == X_PBDONE) {                               // a counted stream's or an image's end
            c->pc = (int)c->reg[REG_PBEND]; c->reg[REG_PBEND] = 0; c->pbend_new = 0; c->has_pbn = 0;
            c->stop_after = NONE; c->delay_to = NONE;
        }
        else {                                                  // Abandon: a command at the head
            if (head(c)->tag >= 0x200) {
                suspend(c); c->reg[REG_RESTART] = 3; c->intr = 1;
                c->saved_stop = c->stop_after != c->pc ? c->stop_after : NONE;
                c->saved_delay_to = c->delay_to; c->saved_delay_pc = c->delay_pc;
                c->ipriv = c->priv; c->pc = NONE;
            } else if (c->reg[REG_PBEND] && (!c->priv || c->pbend_new)) {   // (a privileged
                // command's handler: only a PBEND it set itself; see the header)
                c->pc = (int)c->reg[REG_PBEND]; c->reg[REG_PBEND] = 0;
                c->stop_after = NONE; c->delay_to = NONE;
            } else c->pc = NONE;
        }
    }
}
