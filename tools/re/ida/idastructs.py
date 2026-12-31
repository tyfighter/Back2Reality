# IDAPython (IDA 8.3): dump a database's structs (members, types, comments, the cross-references
# to each member), enums and functions to JSON.  cmdmap.py reads Ty's venice_fifo_t from
# libGLcore_IP7RE.idb's dump (Ty's names for the user FIFO's tags).
#   set PYTHONPATH=tools/re/ida/pyshim      (IDA 8.3's IDAPython needs `imp`; see pyshim/imp.py)
#   idat -A "-Stools/re/ida/idastructs.py out.json" db.idb
import json, idc, idaapi, idautils, ida_struct, ida_enum, ida_funcs, ida_bytes, ida_typeinf, ida_auto

ida_auto.auto_wait()
out_path = idc.ARGV[1] if len(idc.ARGV) > 1 else "dump.json"

def fname(ea):
    f = ida_funcs.get_func(ea)
    return (idc.get_func_name(f.start_ea), f.start_ea) if f else (None, None)

structs = []
for idx in range(ida_struct.get_struc_qty()):
    sid = ida_struct.get_struc_by_idx(idx)
    s = ida_struct.get_struc(sid)
    st = {"name": ida_struct.get_struc_name(sid), "size": ida_struct.get_struc_size(sid),
          "cmt": ida_struct.get_struc_cmt(sid, False) or ida_struct.get_struc_cmt(sid, True), "members": []}
    for i in range(s.memqty):
        m = s.get_member(i)
        tif = ida_typeinf.tinfo_t()
        ty = str(tif) if ida_struct.get_member_tinfo(tif, m) else ""
        xr = []
        for x in idautils.XrefsTo(m.id):
            fn, fs = fname(x.frm)
            xr.append({"ea": x.frm, "func": fn, "insn": idc.GetDisasm(x.frm)})
        st["members"].append({"off": m.soff, "name": ida_struct.get_member_name(m.id),
            "size": ida_struct.get_member_size(m), "type": ty,
            "cmt": ida_struct.get_member_cmt(m.id, False) or "", "rcmt": ida_struct.get_member_cmt(m.id, True) or "",
            "xrefs": xr})
    structs.append(st)

enums = []
for i in range(ida_enum.get_enum_qty()):
    e = ida_enum.getn_enum(i)
    vals = []
    def cb(v, mask=None):
        pass
    c = ida_enum.get_first_enum_member(e)
    seen = set()
    while c != idaapi.BADADDR and c not in seen:
        seen.add(c)
        serial = 0
        cid = ida_enum.get_enum_member(e, c, serial, -1)
        while cid != idaapi.BADADDR:
            vals.append({"name": ida_enum.get_enum_member_name(cid), "val": c, "cmt": ida_enum.get_enum_member_cmt(cid, False) or ""})
            serial += 1
            cid = ida_enum.get_enum_member(e, c, serial, -1)
        n = ida_enum.get_next_enum_member(e, c)
        if n == c: break
        c = n
    enums.append({"name": ida_enum.get_enum_name(e), "vals": vals})

funcs = []
for ea in idautils.Functions():
    f = ida_funcs.get_func(ea)
    funcs.append({"ea": ea, "end": f.end_ea, "name": idc.get_func_name(ea),
                  "cmt": (idc.get_func_cmt(ea, False) or "") + (idc.get_func_cmt(ea, True) or ""),
                  "type": idc.get_type(ea) or ""})

json.dump({"structs": structs, "enums": enums, "funcs": funcs}, open(out_path, "w"), indent=1)
idc.qexit(0)
