# IDAPython: dump every function's disassembly (with comments) to a text file: "@@ ea name" per
# function, then "ea insn" lines; a $zero-based (absolute) operand gets its address appended as
# "  ;@hex", whatever IDA shows for it (Ty's struct names): fifoscan.py reads these.
#   set PYTHONPATH=tools/re/ida/pyshim
#   idat -A [-pmipsb -o<new>.idb] "-Stools/re/ida/idadis.py out.dis" <db.idb | binary>
import idc, idautils, ida_funcs, ida_auto, ida_bytes, ida_segment
ida_auto.auto_wait()
out = open(idc.ARGV[1], "w", encoding="utf-8")
for ea in idautils.Functions():
    f = ida_funcs.get_func(ea)
    out.write("\n@@ %08x %s\n" % (ea, idc.get_func_name(ea)))
    c = idc.get_func_cmt(ea, False) or idc.get_func_cmt(ea, True)
    if c: out.write(";; " + c.replace("\n", "\n;; ") + "\n")
    for h in idautils.Heads(f.start_ea, f.end_ea):
        if ida_bytes.is_code(ida_bytes.get_flags(h)):
            t = idc.GetDisasm(h)
            # a $zero-based (absolute) address: its value, whatever IDA shows (struct names)
            if "($zero)" in t and idc.get_operand_type(h, 1) == idc.o_displ:
                t += "  ;@%x" % (idc.get_operand_value(h, 1) & 0xffffffff)
            out.write("%08x %s\n" % (h, t))
out.close()
idc.qexit(0)
