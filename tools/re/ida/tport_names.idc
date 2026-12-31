// Names and comments for the GE8prom.u textport GE code (tport_ge.idb), IRIX 5.3's image (patch
// 918's is the same program at other addresses: its text is 0x20 bytes shorter).
// Everything here is inferred from the code; register meanings follow the
// RE diags' tables (GEFRegs, MPGGEFRegs, PGGEFRegs).  GUESS marks guesses.
// What the program does as a whole: docs/re-ge.md "The textport's GE code" (2026-11-30).
// The textport's state is a struct at *0xFFE29220 (0xFFE82710, bss); e = it + 0xC holds the
// window (x0, y0, rows, columns), the cursor, the escape parser, the attribute and the 40 line
// pointers (e + 0x1C), each line a length byte, a changed byte and 80 halfwords (attr << 8 | ch).
#include <idc.idc>
static nm(ea, n, c) { set_name(ea, n, SN_NOWARN); if (c != "") set_func_cmt(ea, c, 1); }
static main()
{
  nm(0xFFE20000, "pb_bootstrap_count", "Word 0 of the GE text = bootstrap length (14); words 1..14 are the bootstrap\nthat GE_BOOTSTRAP puts in the packet buffer.  It copies [0xBC] words from 0xC0 to [0xB8], then jumps to [0xB8].");
  nm(0xFFE20040, "start", "Entry (GE_GOTO = text + 0x40).  sp = 0xFFFDDFF8; GE DRAM is 0xFFE00000-0xFFFFFFFF (2 MiB).");
  nm(0xFFE200DC, "install_trap_vector", "Copies 7 words to 0xFFFFFF00, the i860 trap vector.");
  nm(0xFFE20320, "trap_report", "The trap handler: the registers through printf (a stub in this image).");
  nm(0xFFE205E0, "ge_init", "Clears the bss (0xFFE3FE60-0xFFEA5360: every session starts afresh), then the page tables.");
  nm(0xFFE20E40, "ge_cmd_loop", "Reads the GE command from 0x2000 (GEF Command) and dispatches.\nThe command is the immediate of the CP's `WR.I.26 [01]` that ends each packet.\nPacket data slot [n] (CP WR.D [n]) reads at 0x2080 + 4n.");
  nm(0xFFE219C8, "cmd_0000_raster_init", "GE command 0 (sent by CP GE_INIT, p_hi 02).");
  nm(0xFFE21088, "raster_init_regs", "Mode registers 0x42-0x50 + 60 passthrough (0x7F) fst.d pairs.");
  nm(0xFFE21E60, "mpg_reg74", "fst.d to 0x20183A0 = MPG-side reg 0x74 (diags: End Packet).");
  nm(0xFFE22188, "set_scissor", "set_scissor(x0, x1, y0, y1): 0x45 / 0x4D, taking 1 off x1 and y1, which the setup passes\ninclusive (xres - 1, yres - 1): the screen's last column and top row are outside.");
  nm(0xFFE223C8, "cmd_04F0_tport_setup", "p_hi 06: six words (mode, xres, yres, pixel_depth, tiles_per_line, console).\nMode 0: the raster (0x8001, 0x418B, 0x418C) and set_scissor; any mode: tport_init.");
  nm(0xFFE22528, "cmd_051C_rect", "fill_rect(x0, y0, x1, y1) from slots 0-3 (no trace sends it).");
  nm(0xFFE22590, "cmd_0518_point", "plot(x, y) (no trace sends it).");
  nm(0xFFE225D8, "cmd_0524_move", "moveto(x, y) (no trace sends it).");
  nm(0xFFE22620, "cmd_0520_mapcolor", "palette_set(i, r, g, b) (no trace sends it).");
  nm(0xFFE22688, "cmd_0528_color", "set_colour(i) (no trace sends it).");
  nm(0xFFE226C8, "cmd_04F4_tport_char", "p_hi 07: one character in slot [00] -> tport_write(&ch, 1).");
  nm(0xFFE22708, "cmd_03FC_bitmap", "A bitmap from the packet through tbus_fill_b (no trace sends it).");
  nm(0xFFE22840, "printf", "printf(format, ...): a stub here, it returns at once (the error commands 0x4E4 / 0x4E8 /\n0x4EC and trap_report call it).");
  nm(0xFFE229F0, "cmd_04DC_ping", "p_hi 08: slot [00] -> 0x2018318 = MPG-side reg 0x63 (G_ODMA_COUNT), on each GE.\nThe PROM sends ~ODMA_COUNT and checks that it reads back.");
  nm(0xFFE228A8, "tbus_zero_wstu", "Writes W/S/T/U and their slopes (0x25-0x34, format 0xE000).");
  nm(0xFFE22A40, "hex2", "Two hex digits, one an int (no caller found).");
  nm(0xFFE22B78, "contrast_index", "contrast_index(r, g, b): 0 (black) when r2 + g2 + b2 > the same of 255 - each, else 12 (grey).");
  nm(0xFFE22C58, "palette_gradient", "palette_gradient(tp, r0, g0, b0, r1, g1, b1): entries 16-30 from the first colour by\n(first - second) / 15 a step, 31 the second.");
  nm(0xFFE22D78, "palette_init", "0-7 the eight combinations of full R, G, B; 8 (0x40, 0, 0x40), the screen; 12 (0xC8,\n0xC8, 0xC8), the text; 9-11 black, the layouts' backgrounds; 16-31 (0x60, 0x60, 0x70) to 8.");
  nm(0xFFE22F00, "tp_layout", "The window centred on the screen (x0, y0), the logo's place, the cursor home, the 40\nline buffers empty, redraw = 2 (the frame too).");
  nm(0xFFE23100, "tp_font", "tp_font(tp, layout): 0x4702 80 x 40 cells of 9 x 16, 0x4703 80 x 20 of 9 x 20 with key caps,\n0x4704 as 0x4702 with background 11; the rows and columns cut to fit the screen.");
  nm(0xFFE23360, "tp_logo_rle", "'Silicon Graphics Computer Systems': the run-length table at 0xFFE29224 ([0xFFE30288]\nwords, each bits 7:4 + 1 pixels of colour 16 + bits 3:0) from (logo_x, logo_y), a row up\nonce a row is past 372 pixels.");
  nm(0xFFE23528, "tp_clear", "The screen in colour 8, tp_layout, and with console set both logos.");
  nm(0xFFE235B8, "tp_glyph", "tp_glyph(tp, ch): the font table at 0xFFE310EC (8 bytes a code: the rows' offset into\n0xFFE3028C, w, h, x and y origin, advance) through glyph_draw at the pen.");
  nm(0xFFE236C0, "rect_outline", "rect_outline(tp, x0, y0, x1, y1): four one-pixel fills.");
  nm(0xFFE23748, "tp_refresh", "After every character: each changed line (or all, with redraw) cleared and redrawn from\nits buffer, the cursor (a green cell, its character over it), the frame when redraw = 2.");
  nm(0xFFE23C70, "tp_scroll_down", "tp_scroll_down(tp, top, bottom): a blank line at top; the lines top-bottom marked changed.");
  nm(0xFFE23D78, "tp_scroll_up", "tp_scroll_up(tp, top, bottom): a blank line at bottom; the lines top-bottom marked changed.");
  nm(0xFFE23E80, "tp_linefeed", "The cursor down a row, scrolling at the bottom.");
  nm(0xFFE23F30, "tp_putc", "A printable character into the cursor's line (padded with spaces), drawn at once unless\nthe line waits for tp_refresh; wraps after the last column.");
  nm(0xFFE24308, "tp_param", "tp_param(tp, i): CSI parameter i, -1 past the last.");
  nm(0xFFE24380, "tp_cup", "tp_cup(tp, row, col): the cursor to (row, col), 1-based, clamped.");
  nm(0xFFE24470, "tp_csi", "CSI's final character: A B C D (one cell, whatever the parameter), H, J (any: the whole\nscreen), K, L, M, h / l 25 (cursor on / off), h 32-34 (the layouts), m 0 / 4 / 7.");
  nm(0xFFE24A88, "tp_rindex", "ESC M: the cursor up a row, scrolling down at the top.");
  nm(0xFFE24B18, "tp_esc", "The character after ESC: D (tp_linefeed), M (tp_rindex), anything else nothing.");
  nm(0xFFE24BB0, "tp_ctrl", "Control characters (table at 0xFFE31914): ^A / ^F a key cap's ends (20-row layout only),\nBS (deletes to the end of the line), TAB, LF (also CR), CR.");
  nm(0xFFE24DB8, "tport_init", "tport_init(w, h, console): palette_init, tp_font 0x4702, tp_clear, tp_refresh.");
  nm(0xFFE24E58, "tport_write", "tport_write(buf, len): the console's string writer: NUL skipped, printable 0x20-0x7F and\n0xA0-0xFF to tp_putc, ESC [ params ; ... to tp_csi, ESC x to tp_esc, others to tp_ctrl;\ntp_refresh after each.");
  nm(0xFFE250A0, "palette_set", "palette_set(i, r, g, b): 0xFFE3FE80[i] = r << 16 | g << 8 | b.");
  nm(0xFFE25108, "set_colour", "set_colour(i): the palette index fills and glyphs use (0xFFE40280).");
  nm(0xFFE25140, "fill_rect", "fill_rect(x0, y0, x1, y1): ordered, in the palette colour, through tbus_rect.");
  nm(0xFFE251F0, "tbus_rect", "A rectangle's raster words: 0x8000.., the colour (8 bits << 4), 0x4190-0x4194.");
  nm(0xFFE255C0, "plot", "plot(x, y): a one-pixel fill.");
  nm(0xFFE25618, "glyph_draw", "glyph_draw(desc): tbus_fill_a at (pen x - x origin, pen y - y origin), then the pen advances.");
  nm(0xFFE256B0, "moveto", "moveto(x, y): the pen (0xFFE40294, 0xFFE40290).");
  nm(0xFFE256F8, "tbus_fill_a", "tbus_fill_a(x, y, w, h, rows): a glyph: its colour (tbus_color_setup), 0x4182 / 0x4183 = (-x) & 31 /\n(-y) & 31, the edges from the even pixel at or left of (x, y), rows 0x4140 + i, XY_Point.");
  nm(0xFFE25F10, "tbus_fill_b", "Same register set as tbus_fill_a (cmd_03FC_bitmap's).");
  nm(0xFFE25B60, "tbus_color_setup", "The glyph colour from the palette (c x 4095 / 255): colour / Z start + slopes 0x15-0x24,\nthresholds 0x09/0x0A, COVG 0x46.");
  nm(0xFFE26400, "unpackbits", "unpackbits(src, dst, n): b < 0x80: b + 1 bytes as they are; else 0x100 - b of the next byte.");
  nm(0xFFE26570, "tp_logo_image", "The 640 x 212 'RealityEngine' image: three planes unpacked once (0xFFE319C0, 0xFFE367AF,\n0xFFE3B0E4), drawn by tbus_image at x = w - 640 .. w - 1, rows 0 .. 211.");
  nm(0xFFE26628, "tbus_image", "tbus_image(x0, x1, y0, y1): XY Image (0x03) a row + Load Data (0x49, fst.d), each pixel\nthe three planes' bytes << 8.");
  nm(0xFFE26880, "memzero", "memzero(dst, n).");
  nm(0xFFE26980, "sdiv", "r22 = r22 / r23, signed (hand-written dual-mode frcp + Newton).");
  set_cmt(0xFFE20E50, "0x2000 = GEF Command register (diags GEFRegs)", 0);
  qexit(0);
}
