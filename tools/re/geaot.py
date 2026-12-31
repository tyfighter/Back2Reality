# geaot.py -- the GE code as a static image, for profiling (docs/re-ge.md "Profiling the GEs")
#
#   python tools/re/geaot.py image DUMP OUT.asm   a run's translations (b2r -j DUMP) as NASM:
#                                                 OUT.asm, and OUT.tab (the blocks, for report)
#   python tools/re/geaot.py report OUT.tab COUNTS  the image's counts (b2r_aot -k COUNTS)
#   python tools/re/geaot.py dll DUMP OUT.asm     the same blocks for IDA (build.ps1 -AotDll): OUT.asm,
#                                                 OUT.def (every block exported) and OUT_ida.py
#
# The image has every block the run's JIT still held at exit, byte for byte as translated, with a
# global symbol per block (ge_<handler>_<pc>_<mode>: the GE command whose ge.u routine holds the
# block, from docs/re/commands.md, else IDA's function name), one source line per i860 unit (its
# words and IDA's disassembly of them as the comment), and an execution counter per block (an inc
# before its first byte: the blocks' jumps are all relative and inside the block, so the bytes
# work anywhere).  build.ps1 -Aot assembles it with -g and links it in gfx/geaot_none.asm's place;
# gfx/i860jit.asm takes a block from it when its words still match DRAM (aot_find).  A dump made
# without g_ge_log has the packet slots inline: run its image without the log too.
#
# The text comes from IDA's listing of ge.u with the i860xp module: build/re/ge_u.lst and
# ge_u.funcs.txt (idat -A -pi860xp "-Stools/re/ida/coff_dump.idc build/re/ge_u sweep" ge.u).
# GEAOT_IDA=PREFIX names another listing, PREFIX.lst and PREFIX.funcs.txt: patch 0918's ge.u is
# build/re918/ge_u (2026-11-07), the base 5.3 one build/re/ge_u (its .lst is no longer kept: the
# idat line above makes it again).  The listing must be the run's ge.u's: image and dll compare
# IDA's text with the dump's nop and fnop words and warn otherwise.
#
# The DLL (dll, docs/re-ge.md "The GE code in IDA") is the image without its counters, the
# bytes the JIT's own: a global symbol per block, each exported by name, so IDA names the blocks
# from the export table or the PDB.  OUT_ida.py, run in IDA on it, adds what a PDB can't carry:
# each block a function of its own bounds, above each run of x64 code the i860 unit it implements,
# and the bases by name (rbx ge_t, r15 the helper table: structs ge_t, ge_val, ge_lval and
# helpers_t; ge_t's offsets come from NASM, the table geaot_ge_t in the DLL).
#
# Dump format (i860jit.asm ge_aot_dump): "GEAOTD1\0", u32 blocks, then per block {u32 pc, mode,
# units, bytes}, the units {u32 host offset, pc, word, core word, pair}, the code, padded to 4.
# Counts format (ge_aot_report): "GEAOTC1\0", u64 dispatches into the image, u64 into the JIT's
# arena, u64 blocks, then a u64 per block in the table's order.
import os, re, struct, sys, bisect, json

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))

def read_dump(path):
    d = open(path, 'rb').read()
    assert d[:8] == b'GEAOTD1\0', 'not a GE translation dump'
    n, = struct.unpack_from('<I', d, 8); o = 12; blocks = []
    for _ in range(n):
        pc, mode, nu, ln = struct.unpack_from('<4I', d, o); o += 16
        units = [struct.unpack_from('<5I', d, o + 20 * i) for i in range(nu)]; o += 20 * nu
        code = d[o:o + ln]; o = (o + ln + 3) & ~3
        blocks.append({'pc': pc, 'mode': mode, 'units': units, 'code': code})
    return blocks

def read_lst():
    """IDA's disassembly by address, the functions (start, end, name), and the labels (address,
    name): IDA leaves much of ge.u's threaded code outside functions, so a block outside one is
    named by the nearest label at or below it."""
    dis, funcs, labels = {}, [], []
    ida = os.environ.get('GEAOT_IDA') or os.path.join(ROOT, 'build', 're', 'ge_u')
    lst = ida + '.lst'
    if os.path.exists(lst):
        rx = re.compile(r'^\.text:([0-9A-F]{8})\s+(\S.*)$')
        rl = re.compile(r'^\.text:([0-9A-F]{8}) ([A-Za-z_$.@?][\w$.@?]*):')
        for line in open(lst, encoding='latin-1'):
            ml = rl.match(line)
            if ml: labels.append((int(ml.group(1), 16), ml.group(2))); continue
            m = rx.match(line.rstrip())
            if m and not m.group(2).startswith(('//', ';')):
                t = re.sub(r'\s+', ' ', m.group(2).split(' //')[0].split(' ;')[0]).strip()
                if t and not t.endswith(':') and int(m.group(1), 16) not in dis: dis[int(m.group(1), 16)] = t
    fl = ida + '.funcs.txt'
    if os.path.exists(fl):
        for line in open(fl):
            a, b, name = line.split(None, 2); funcs.append((int(a, 16), int(b, 16), name.strip()))
    funcs.sort(); labels.sort()
    return dis, funcs, labels

def read_handlers():
    """ge.u routine -> the GE command and the FIFO command behind it (docs/re/commands.md).  Those
    addresses are the base 5.3 ge.u's, so another listing (GEAOT_IDA) gets IDA's names only."""
    h = {}; tag = name = None
    if os.environ.get('GEAOT_IDA'): return h
    p = os.path.join(ROOT, 'docs', 're', 'commands.md')
    if not os.path.exists(p): return h
    for line in open(p, encoding='utf-8'):
        m = re.match(r'^## (u\.lo|u\.hi|p\.lo|p\.hi) ([0-9A-F]{2})', line)
        if m: tag = m.group(1).replace('.', '') + m.group(2); name = None; continue
        m = re.search(r"Ty's name: `([^`]+)`", line)
        if m: name = m.group(1); continue
        m = re.match(r'^- GE command ([0-9A-F]+) .* -> ge\.u ([0-9A-F]{8})', line)
        if m and tag:
            a = int(m.group(2), 16)
            h.setdefault(a, 'cmd%s_%s' % (m.group(1), name or tag))
    return h

def ident(s): return re.sub(r'[^A-Za-z0-9_]', '_', s)

def named(dump):
    """The dump's blocks in (pc, mode) order, each given its symbol, ge.u function and handler
    ('sym', 'func', 'handler'), and IDA's text by address."""
    blocks = sorted(read_dump(dump), key=lambda b: (b['pc'], b['mode']))
    dis, funcs, labels = read_lst(); handlers = read_handlers()
    starts = [f[0] for f in funcs]; lstarts = [l[0] for l in labels]
    def owner(pc):
        i = bisect.bisect_right(starts, pc) - 1
        f = funcs[i] if i >= 0 and funcs[i][0] <= pc < funcs[i][1] else None
        if f: start, name = f[0], f[2]
        else:                                     # (outside IDA's functions: the nearest label)
            j = bisect.bisect_right(lstarts, pc) - 1
            start, name = labels[j] if j >= 0 else (pc, 'ge')
        # the handler: a GE command whose routine starts there (the nearest routine below
        # mislabelled whole ranges)
        return name, handlers.get(start)
    for b in blocks:
        b['func'], b['handler'] = owner(b['pc'])
        b['sym'] = 'ge_%s_%08X_%x' % (ident(b['handler'] or b['func']), b['pc'], b['mode'])
    return blocks, dis

def unit_line(dis, pc, w0, w1, pair):
    """An i860 unit as its source line shows it: its words, and IDA's text (a dual pair's both)."""
    text = dis.get(pc, '?')
    if pair: text = '%s ;; %s' % (text, dis.get(pc + 4, '?'))
    return ('%08x %08x' % (w0, w1)) if pair else ('%08x' % w0), text

def check_listing(blocks, dis):
    """The listing is the run's ge.u's when IDA says nop / fnop wherever the dump's words are those
    (0xA0000000, 0xB0000000; ideas1 on the base listing: all 1346, on 0918's: 188).  A warning
    otherwise: GEAOT_IDA names the other listing."""
    agree = n = 0
    for b in blocks:
        for (off, pc, w0, w1, pair) in b['units']:
            for a, x in ((pc, w0),) + (((pc + 4, w1),) if pair else ()):
                if x in (0xA0000000, 0xB0000000):
                    t = dis.get(a, '').split()
                    n += 1; agree += bool(t) and t[0] == ('nop' if x == 0xA0000000 else 'fnop')
    if n and agree < 0.95 * n:
        print('geaot: WARNING: the listing (%s) says nop / fnop at only %d of the dump\'s %d: another ge.u\'s?'
              ' (GEAOT_IDA)' % (os.environ.get('GEAOT_IDA') or 'build/re/ge_u', agree, n))
    return agree, n

def image(dump, out):
    blocks, dis = named(dump)
    check_listing(blocks, dis)
    w = []; tab = []
    w.append('; %s - generated by tools/re/geaot.py from %s: the GE code as a static image, for\n'
             '; profiling (docs/re-ge.md "Profiling the GEs").  A global symbol per translated\n'
             '; block, a source line per i860 unit (its words, IDA\'s disassembly), an execution\n'
             '; counter per block.  Not part of the ordinary builds.\n' % (os.path.basename(out), os.path.basename(dump)))
    w.append('default rel\nbits 64\nglobal g_aot_n, g_aot_tab, g_aot_lo, g_aot_hi, g_aot_cnt\n\nsection .text\nalign 16\ng_aot_lo:\n')
    for k, b in enumerate(blocks):
        fn, hn, sym = b['func'], b['handler'], b['sym']
        tab.append({'pc': b['pc'], 'mode': b['mode'], 'sym': sym, 'func': fn, 'handler': hn, 'units': len(b['units']), 'bytes': len(b['code'])})
        w.append('\nglobal %s\n%s:   ; %s%s, mode %x, %d units\n' % (sym, sym, fn, (' (%s)' % hn) if hn else '', b['mode'], len(b['units'])))
        w.append('  inc qword [g_aot_cnt + %d]\n' % (8 * k))
        us = b['units']
        for i, (off, pc, w0, w1, pair) in enumerate(us):
            end = us[i + 1][0] if i + 1 < len(us) else len(b['code'])
            words, text = unit_line(dis, pc, w0, w1, pair)
            w.append('; %08X  %s  %s\n' % (pc, words, text))
            chunk = b['code'][off:end]
            if not chunk: continue
            for c in range(0, len(chunk), 32):
                w.append('  db ' + ','.join('0x%02x' % x for x in chunk[c:c + 32]) + '\n')
    w.append('g_aot_hi:\n\nsection .rdata\nalign 8\ng_aot_n: dd %d, 0\ng_aot_tab:\n' % len(blocks))
    for k, b in enumerate(blocks):
        w.append('  dd 0x%08x, 0x%x, %d, %d\n  dq aot_u%d, %s\n' % (b['pc'], b['mode'], len(b['units']), k, k, tab[k]['sym']))
    for k, b in enumerate(blocks):
        w.append('aot_u%d:\n' % k)
        for (off, pc, w0, w1, pair) in b['units']:
            w.append('  dd 0x%08x, 0x%08x, 0x%08x, %d\n' % (pc, w0, w1, pair))
    w.append('\nsection .bss\nalignb 8\ng_aot_cnt: resq %d\n' % max(len(blocks), 1))
    open(out, 'w', newline='\n').write(''.join(w))
    json.dump(tab, open(os.path.splitext(out)[0] + '.tab', 'w'), indent=0)
    print('geaot: %d blocks, %d bytes of code, %d units -> %s' % (len(blocks), sum(len(b['code']) for b in blocks),
          sum(len(b['units']) for b in blocks), out))

def ge_t_fields():
    """gfx.inc's struc ge_t, in order: (field, its bytes when its line gives them as a number, else
    0: the DLL's geaot_ge_t has NASM's offsets, so the IDA script takes the rest from those)."""
    out = []; on = False
    for line in open(os.path.join(ROOT, 'gfx', 'gfx.inc'), encoding='utf-8', errors='replace'):
        if re.match(r'^struc ge_t\b', line): on = True; continue
        if on and line.startswith('endstruc'): break
        m = re.match(r'^\s+\.(\w+):\s+res([bwdq])\s+([^;]+)', line) if on else None
        if m:
            k = m.group(3).strip()
            out.append((m.group(1), int(k) * {'b': 1, 'w': 2, 'd': 4, 'q': 8}[m.group(2)] if k.isdigit() else 0))
    return out

def helper_names():
    """i860jit.asm's helper table, the one r15 holds in translated code, in slot order."""
    for line in open(os.path.join(ROOT, 'gfx', 'i860jit.asm'), encoding='utf-8', errors='replace'):
        m = re.match(r'^helpers:\s+dq\s+([^;]+)', line)
        if m: return [h.strip() for h in m.group(1).split(',')]
    return []

def dll(dump, out):
    blocks, dis = named(dump)
    agree, nops = check_listing(blocks, dis)
    base = os.path.splitext(out)[0]; name = os.path.basename(base)
    fields = ge_t_fields(); helpers = helper_names()
    listing = os.environ.get('GEAOT_IDA') or 'build/re/ge_u'
    w = ['; %s - generated by tools/re/geaot.py from %s, for IDA (build.ps1 -AotDll; docs/re-ge.md "Speed"\n'
         '; "The GE code in IDA"): every block the run\'s JIT held at exit, its bytes as translated (no\n'
         '; counters), a global symbol each (exported: %s.def), a source line per i860 unit.\n'
         % (os.path.basename(out), os.path.basename(dump), name)]
    w.append('default rel\nbits 64\n%include "gfx.inc"                                ; (ge_t, for geaot_ge_t)\n\nsection .text\n')
    for b in blocks:
        w.append('\nglobal %s\n%s:   ; %s%s, mode %x, %d units\n' % (b['sym'], b['sym'], b['func'],
                 (' (%s)' % b['handler']) if b['handler'] else '', b['mode'], len(b['units'])))
        us = b['units']
        for i, (off, pc, w0, w1, pair) in enumerate(us):
            end = us[i + 1][0] if i + 1 < len(us) else len(b['code'])
            words, text = unit_line(dis, pc, w0, w1, pair)
            w.append('; %08X  %s  %s\n' % (pc, words, text))
            chunk = b['code'][off:end]
            for c in range(0, len(chunk), 32):
                w.append('  db ' + ','.join('0x%02x' % x for x in chunk[c:c + 32]) + '\n')
    w.append('\nsection .rdata\nalign 4\nglobal geaot_ge_t\n'
             'geaot_ge_t:                                       ; ge_t\'s field offsets as NASM lays out\n'
             '                                                  ; gfx.inc, in %s_ida.py\'s GE_T order, then\n'
             '                                                  ; ge_t_size, ge_val_size, ge_lval_size\n' % name)
    for f, _ in fields: w.append('  dd ge_t.%s\n' % f)
    w.append('  dd ge_t_size, ge_val_size, ge_lval_size\n')
    open(out, 'w', newline='\n').write(''.join(w))
    open(base + '.def', 'w', newline='\n').write('LIBRARY %s\nEXPORTS\n' % name +
                                                 ''.join('  %s\n' % b['sym'] for b in blocks) + '  geaot_ge_t DATA\n')
    data = [(b['sym'], len(b['code']), b['pc'], b['mode'], b['func'], b['handler'] or '',
             [(off,) + (pc,) + unit_line(dis, pc, w0, w1, pair) for (off, pc, w0, w1, pair) in b['units']]) for b in blocks]
    note = ['GE code from %s: %d blocks, %d units, %d bytes, as gfx/i860jit.asm translated them.' % (os.path.basename(dump),
            len(blocks), sum(len(b['units']) for b in blocks), sum(len(b['code']) for b in blocks)),
            'i860 text: %s.lst (IDA i860xp); it says nop / fnop at %d of the dump\'s %d.' % (listing, agree, nops),
            'Blocks: ge_<GE command or ge.u function>_<i860 pc>_<mode>.  Above each run of x64 code, the i860',
            'unit it implements: pc, word(s), text.  rbx = the GE (ge_t; the i860\'s r16 is ge_t.r_16), r15 =',
            'the helper table (helpers_t), r12 = host DRAM - 0xFFE00000 ([r12+rax]: the i860\'s address rax).']
    s = IDA_SCRIPT
    for k, v in (('@NAME@', name), ('@DUMP@', os.path.basename(dump)), ('@LISTING@', listing),
                 ('@GE_T@', repr(fields)), ('@HELPERS@', repr(helpers)), ('@NOTE@', repr(note)),
                 ('@BLOCKS@', '[\n' + ''.join('  %r,\n' % (d,) for d in data) + ']')):
        s = s.replace(k, v)
    open(base + '_ida.py', 'w', newline='\n').write(s)
    print('geaot: %d blocks, %d bytes of code, %d units -> %s, %s.def, %s_ida.py; i860 text from %s (nop / fnop %d of %d)'
          % (len(blocks), sum(len(b['code']) for b in blocks), sum(len(b['units']) for b in blocks), out, name, name, listing, agree, nops))

# The IDA script dll writes (IDA 8.3 IDAPython), its data in place of the @...@ markers.
IDA_SCRIPT = r'''# @NAME@_ida.py - generated by tools/re/geaot.py from @DUMP@ for @NAME@.dll (IDA 8.3 IDAPython;
# docs/re-ge.md "The GE code in IDA").  Open the DLL in IDA (its exports and @NAME@.pdb name
# every block), let the analysis finish, then File > Script file... this.  It:
#   - makes each block a function with its own bounds (they run back to back in .text);
#   - puts above each run of x64 code the i860 unit it implements (pc, word(s) and the i860xp
#     module's text from @LISTING@.lst), and a function comment on each block;
#   - adds the structs ge_t, ge_val, ge_lval (gfx/gfx.inc; ge_t's offsets read from the DLL's
#     geaot_ge_t, which NASM laid out) and helpers_t (gfx/i860jit.asm helpers), and shows every
#     [rbx...] operand as a ge_t field and every [r15...] as a helper: rbx is the GE's ge_t, r15
#     its helper table.  r12 is the host's DRAM less 0xFFE00000: [r12+rax] is the i860's rax.
#     The i860's r16 is ge_t.r_16, f2 ge_t.f_2 (IDA keeps the names r8-r15 for x64's).
# Running it again redoes all of it.
import idautils, idc, ida_auto, ida_funcs, ida_idaapi

BADADDR = ida_idaapi.BADADDR
GE_T = @GE_T@
HELPERS = @HELPERS@
CR = ['fir', 'psr', 'dirbase', 'db', 'fsr', 'epsr', 'bear', 'ccr', 'p0', 'p1', 'p2', 'p3']
NOTE = @NOTE@
# (symbol, bytes, i860 pc, mode, ge.u function, handler, [(offset, i860 pc, words, text), ...])
BLOCKS = @BLOCKS@

def struct(name, members):
    sid = idc.get_struc_id(name)
    if sid != BADADDR: idc.del_struc(sid)
    sid = idc.add_struc(BADADDR, name, 0)
    for m, off, size, tid in members:
        if tid is not None: fl = idc.FF_STRUCT | idc.FF_DATA
        else: fl, tid = {8: idc.FF_QWORD, 4: idc.FF_DWORD}.get(size, idc.FF_BYTE) | idc.FF_DATA, -1
        r = idc.add_struc_member(sid, m, off, fl, tid, size)
        if r: print('%s.%s at %#x (%d bytes): add_struc_member %d' % (name, m, off, size, r))
    return sid

def structs():
    t = idc.get_name_ea_simple('geaot_ge_t')
    if t == BADADDR: raise RuntimeError('no geaot_ge_t: not a geaot DLL?')
    offs = [idc.get_wide_dword(t + 4 * i) for i in range(len(GE_T) + 3)]
    size, vsz, lsz = offs[-3:]
    gv = struct('ge_val', [('bits', 0, 8, None), ('kind', 8, 4, None)] + ([('pad', 12, vsz - 12, None)] if vsz > 12 else []))
    gl = struct('ge_lval', [('w%d' % k, 4 * k, 4, None) for k in range(4)] + [('n', 16, 4, None)] +
                ([('pad', 20, lsz - 20, None)] if lsz > 20 else []))
    ms = []
    for i, (f, decl) in enumerate(GE_T):
        off = offs[i]; n = decl or ((offs[i + 1] if i + 1 < len(GE_T) else size) - off)
        if f in ('r', 'f', 'snap_r', 'snap_f'): ms += [('%s_%d' % (f, k), off + 4 * k, 4, None) for k in range(n // 4)]
        elif f == 'cr': ms += [(CR[k] if k < len(CR) else 'cr%d' % k, off + 4 * k, 4, None) for k in range(n // 4)]
        elif f == 'junk': ms += [('junk%d' % k, off + 8 * k, 8, None) for k in range(n // 8)]
        elif f in ('kr', 'ki', 't', 'apipe', 'mpipe', 'gpipe') and n and n % vsz == 0: ms.append((f, off, n, gv))
        elif f == 'lpipe' and n and n % lsz == 0: ms.append((f, off, n, gl))
        elif n: ms.append((f, off, n, None))
    return struct('ge_t', ms), struct('helpers_t', [(h, 8 * k, 8, None) for k, h in enumerate(HELPERS)])

def main():
    ida_auto.auto_wait()
    gt, hp = structs()
    for f in list(idautils.Functions()): ida_funcs.del_func(f)
    eas = {}
    for b in BLOCKS:
        ea = idc.get_name_ea_simple(b[0])
        if ea == BADADDR: print('no symbol', b[0]); continue
        eas[b[0]] = ea
        idc.create_insn(ea)
    made = 0
    for sym, nb, pc, mode, fn, hn, units in BLOCKS:
        if sym in eas: made += bool(ida_funcs.add_func(eas[sym], eas[sym] + nb))
    ida_auto.auto_wait()
    lines = ops = 0
    for k, (sym, nb, pc, mode, fn, hn, units) in enumerate(BLOCKS):
        ea = eas.get(sym)
        if ea is None: continue
        idc.set_func_cmt(ea, 'ge.u %s%s: i860 %08X, mode %x, %d units, %d bytes of x64'
                         % (fn, ' (%s)' % hn if hn else '', pc, mode, len(units), nb), 0)
        at = {}
        if k == 0: at[ea] = list(NOTE) + ['']
        for off, upc, words, text in units:
            at.setdefault(ea + off, []).append('%08X  %s  %s' % (upc, words, text))
        for a, ls in at.items():
            for j, s in enumerate(ls): idc.update_extra_cmt(a, idc.E_PREV + j, s)
            lines += len(ls)
        for h in idautils.Heads(ea, ea + nb):
            if not idc.is_code(idc.get_full_flags(h)): continue
            for n in range(3):
                if idc.get_operand_type(h, n) not in (idc.o_displ, idc.o_phrase): continue
                s = idc.print_operand(h, n)
                if '[rbx' in s: ops += bool(idc.op_stroff(h, n, gt, 0))
                elif '[r15' in s: ops += bool(idc.op_stroff(h, n, hp, 0))
    print('@NAME@: %d blocks, %d functions made, %d i860 lines, %d operands named (ge_t, helpers_t)'
          % (len(BLOCKS), made, lines, ops))
    return made, lines, ops

RESULT = main()
'''

def report(tabp, counts, top=40):
    tab = json.load(open(tabp))
    d = open(counts, 'rb').read()
    assert d[:8] == b'GEAOTC1\0', 'not an image count file'
    img, jit, n = struct.unpack_from('<3Q', d, 8)
    c = struct.unpack_from('<%dQ' % n, d, 32)
    tot = img + jit
    print('dispatches: %d into the image, %d into the JIT (%.2f%%)' % (img, jit, 100 * jit / tot if tot else 0))
    rows = sorted(((c[k], k) for k in range(n)), reverse=True)
    print('%14s %6s %6s  %s' % ('executions', 'units', 'bytes', 'block'))
    for v, k in rows[:top]:
        t = tab[k]
        print('%14d %6d %6d  %s' % (v, t['units'], t['bytes'], t['sym']))
    by = {}
    for k in range(n): by[tab[k]['handler'] or tab[k]['func']] = by.get(tab[k]['handler'] or tab[k]['func'], 0) + c[k]
    print('\nby handler / function (block executions):')
    for name, v in sorted(by.items(), key=lambda x: -x[1])[:25]: print('%14d  %s' % (v, name))

if __name__ == '__main__':
    if len(sys.argv) >= 4 and sys.argv[1] == 'image': image(sys.argv[2], sys.argv[3])
    elif len(sys.argv) >= 4 and sys.argv[1] == 'report': report(sys.argv[2], sys.argv[3])
    elif len(sys.argv) >= 4 and sys.argv[1] == 'dll': dll(sys.argv[2], sys.argv[3])
    else: sys.exit('usage: geaot.py image DUMP OUT.asm | report OUT.tab COUNTS | dll DUMP OUT.asm')
