// Headless: map an SGI RealityEngine GE ucode file (i860 COFF, magic 0x014D,
// big-endian headers, little-endian code) into the database that IDA's binary
// loader created, analyse from the a.out entry, then dump like dump.idc.
// ARGV[1] = output path prefix.  ARGV[2] = "sweep" to also try to disassemble
// every still-unexplored word in .text after the flow pass.
#include <idc.idc>

static rd32(h, pos) { fseek(h, pos, 0); return readlong(h, 1); }
static rd16(h, pos) { fseek(h, pos, 0); return readshort(h, 1); }

static main()
{
  auto out, h, nscns, opthdr, entry, i, o, name, j, c, va, size, scnptr, flags, ea, f, sweep;
  out   = ARGV[1];
  sweep = 0;
  if (ARGV.count > 2) sweep = (ARGV[2] == "sweep");
  h = fopen(get_input_file_path(), "rb");
  if (rd16(h, 0) != 0x14d) { msg("not an i860 COFF\n"); qexit(1); }
  nscns  = rd16(h, 2);
  opthdr = rd16(h, 16);
  entry  = rd32(h, 20 + 16);

  // Drop the flat binary segment.
  for (ea = get_first_seg(); ea != BADADDR; ea = get_first_seg())
    del_segm(ea, SEGMOD_KILL);

  // Little-endian code.
  set_inf_attr(INF_LFLAGS, get_inf_attr(INF_LFLAGS) & ~LFLG_MSF);

  for (i = 0; i < nscns; i++) {
    o = 20 + opthdr + i * 40;
    name = "";
    for (j = 0; j < 8; j++) {
      fseek(h, o + j, 0);
      c = fgetc(h);
      if (c == 0) break;
      name = name + sprintf("%c", c);
    }
    va     = rd32(h, o + 12);
    size   = rd32(h, o + 16);
    scnptr = rd32(h, o + 20);
    flags  = rd32(h, o + 36);
    msg("COFF section %s va %08X size %08X scnptr %08X flags %X\n", name, va, size, scnptr, flags);
    add_segm_ex(va, va + size, 0, 1, saRelPara, scPub, ADDSEG_NOSREG);
    set_segm_name(va, name);
    if (flags & 0x20) {
      set_segm_class(va, "CODE"); set_segm_type(va, SEG_CODE);
      loadfile(h, scnptr, va, size);
    } else if (flags & 0x40) {
      set_segm_class(va, "DATA"); set_segm_type(va, SEG_DATA);
      loadfile(h, scnptr, va, size);
    } else {
      set_segm_class(va, "BSS");  set_segm_type(va, SEG_BSS);
    }
  }
  fclose(h);

  msg("COFF entry %08X\n", entry);
  add_entry(entry, entry, "start", 1);
  auto_wait();

  if (sweep) {
    // Code reached only through indirect jumps/calls: disassemble every
    // still-unexplored, word-aligned .text address and let the flow follow.
    auto s, e, n;
    for (s = get_first_seg(); s != BADADDR; s = get_next_seg(s)) {
      if (get_segm_attr(s, SEGATTR_TYPE) != SEG_CODE) continue;
      e = get_segm_end(s);
      n = 0;
      for (ea = s; ea < e; ea = ea + 4) {
        if (is_unknown(get_full_flags(ea))) {
          if (create_insn(ea)) { n++; auto_wait(); }
        }
      }
      msg("sweep %08X-%08X: %d new instruction starts\n", s, e, n);
    }
    auto_wait();
  }

  f = fopen(out + ".funcs.txt", "w");
  for (ea = get_next_func(0); ea != BADADDR; ea = get_next_func(ea))
    fprintf(f, "%08x %08x %s\n", ea, find_func_end(ea), get_func_name(ea));
  fclose(f);
  f = fopen(out + ".lst", "w");
  gen_file(OFILE_LST, f, get_inf_attr(INF_MIN_EA), get_inf_attr(INF_MAX_EA), 0);
  fclose(f);
  save_database("", 0);
  qexit(0);
}
