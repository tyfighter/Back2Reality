# IDAPython: every code head as "ea<TAB>disasm<TAB>targets" (targets: IDA's non-flow code refs,
# comma-separated hex), for rebuilding executed paths.  Usage:
#   set PYTHONPATH=tools/re/ida/pyshim
#   idat -A "-Sidaflow.py out.txt" db.idb
import idc, idautils, ida_auto, ida_bytes, ida_segment
ida_auto.auto_wait()
out = open(idc.ARGV[1], "w", encoding="utf-8")
seg = ida_segment.get_first_seg()
while seg:
    ea = seg.start_ea
    while ea < seg.end_ea and ea != idc.BADADDR:
        f = ida_bytes.get_flags(ea)
        if ida_bytes.is_code(f):
            t = idc.GetDisasm(ea).replace("\t", " ")
            refs = [r for r in idautils.CodeRefsFrom(ea, 0)]
            out.write("%08x\t%s\t%s\n" % (ea, t, ",".join("%x" % r for r in refs)))
        ea = idc.next_head(ea, seg.end_ea)
    seg = ida_segment.get_next_seg(seg.start_ea)
out.close()
idc.qexit(0)
