# cmdmap.py: the RealityEngine command map, from the senders down to the raster (docs/re/).
#
#   python cmdmap.py log [NAME ...]        repipe --cmdlog over traces (default: cmdmap.TRACES)
#                                          -> build/re/cmdlog/NAME.txt, and rerast --survey of its
#                                          raster stream -> NAME.survey (the coverage page)
#   python cmdmap.py docs [--out docs/re]  merge the logs and the static scans, write the pages; four
#                                          raw lists (ge-state, cp-state, other-images, coverage)
#                                          go to build/re/cmdlog/ instead
#
# Two halves meet at the FIFO tag:
#   - Who sends what, statically: fifoscan.py over IDA listings of the senders (libGLcore.so for
#     OpenGL, libgl.so for IRIS GL, the X server's re.so, gfxinit), in tools/re/cmdmap/*.scan.json;
#     Ty's names for the user FIFO's tags (venice_fifo_t in their libGLcore IDB, dumped by
#     ida/idastructs.py; the struct alone kept as tools/re/cmdmap/libGLcore.structs.json):
#     docs/re/README.md "Regenerating".
#   - SGI's names, also in tools/re/cmdmap/: the CP commands' (cp_sgi_names.json: RE2's
#     fcg_xcpcmds.h through RE2's numbering, INFERRED) and the GE commands' for the ge.u the pages
#     describe (ge_sgi_names.json: IRIX 6.0's gecmds.h carried to that build by matched routines,
#     INFERRED), from build/re/ucode_versions' cp15_sgi_names.json and ge.json (2026-11-27).
#   - What a command does, dynamically: repipe --cmdlog (repipe/cmdlog.c) over recorded traces.
#     For each (CP image, tag, CP handler): the FIFO words the handler took, the CP registers it
#     changed, the GE packets it sent (command, slots, one GE or all), the GE memory the GEs
#     wrote, the GEF registers and output stores, and the Triangle Bus registers and passthrough
#     addresses that came out.
# The GE command is resolved to its ge.u routine through ge.u's own dispatch: the GE reads the
# command from 0x2000 and calls the word at 0xFFF15240 + command (ge.u FFE62C60: r19 = 0xFFF15240,
# stored at GEF RAM 0x3824; ld.l [r19 + r18], r16; calli r16).
#
# "Specific" state: a GE word (or CP register) that few tags write says more about a command than
# one every command writes (the GE stack, the vertex buffers).  Each address carries the number of
# tags that write it over the whole corpus; the command pages list a command's addresses written by
# at most SPECIFIC tags, the GE state page lists every address with its writers.
import sys, os, re, json, glob, struct, subprocess, collections, ast, hashlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import ROOT, exe
# build/re: the traces, the logs (cmdlog/) and the microcode (ucode/).  CMDMAP_BUILD names another
# (a worktree's copy of this script, run against the main checkout's build/re)
BUILD = os.environ.get('CMDMAP_BUILD') or os.path.join(ROOT, 'build', 're')
LOGDIR = os.path.join(BUILD, 'cmdlog')
SCANDIR = os.path.join(ROOT, 'tools', 're', 'cmdmap')
# the corpus (corpus.txt) and the other traces that send something the corpus doesn't.  The traces of
# ten more logs are gone: bt3, nt1, nt2, tex1, gl7, x7, ep2, idma1, odma1, kbd2.  Their logs stay in
# build/re/cmdlog, which docs merges whole, so the pages still cite them.
TRACES = ['prom', 'promG', 'wm1', 'xt5', 'click6', 'ov2', 'ov3', 'ov5', 'survey9', 'ep4', 'ideas1',
          'bt2']
SPECIFIC = 4
GE_TABLE = 0xFFF15240

REGION = ['u.lo', 'u.hi', 'p.lo', 'p.hi']
def tagname(t): return '%s %02X' % (REGION[t >> 8], t & 0xff)
def anchor(t): return '%s-%02x' % (REGION[t >> 8].replace('.', ''), t & 0xff)

# ---- the CP's register names (cpdis.py's REG table) ----
def cp_regnames():
    s = open(os.path.join(ROOT, 'tools', 're', 'cpdis.py'), encoding='utf-8').read()
    i = s.index('\nREG = {') + 7; j = s.index('}', i)      # (no braces inside it)
    return ast.literal_eval(re.sub(r'#[^\n]*', '', s[i:j + 1]))

# ---- ge.u (an i860 COFF: big-endian headers, little-endian words) ----
def load_coff(path):
    d = open(path, 'rb').read()
    nscns = struct.unpack('>H', d[2:4])[0]; opt = struct.unpack('>H', d[16:18])[0]
    secs = []
    for i in range(nscns):
        o = 20 + opt + 40 * i
        name = d[o:o + 8].rstrip(b'\0').decode()
        va, size, ptr = struct.unpack('>III', d[o + 12:o + 24])
        secs.append((name, va, size, ptr))
    return d, secs

def ge_word(coff, a):
    d, secs = coff
    for name, va, size, ptr in secs:
        if va <= a < va + size and ptr: return struct.unpack('<I', d[ptr + a - va:ptr + a - va + 4])[0]
    return None

# ---- the logs ----
def parse_log(path):
    keys = {}; tables = {}; k = None
    for line in open(path):
        f = line.split()
        if not f: continue
        if f[0] == 'key':
            k = {'image': f[1], 'tag': int(f[2], 16), 'pc': int(f[3], 16), 'count': int(f[5]), 'idx': int(f[7], 16),
                 'inband': int(f[9]), 'fed': int(f[11]), 'state': set(), 'words': collections.Counter(), 'sample': [],
                 'cpreg': {}, 'pkt': {}, 'gemem': set(), 'gefreg': set(), 'gefout': set(), 'tb': set(), 'pt': set(),
                 'ptbits': collections.Counter()}
            keys[(k['image'], k['tag'], k['pc'])] = k
        elif f[0] == 'table':
            tables[f[1]] = {'words': int(f[3]), 'default': int(f[5], 16), 'ent': {}}; k = None; tab = tables[f[1]]
        elif f[0] == 'ent':
            for e in f[1:]:
                i, p = e.split(':'); tab['ent'][int(i, 16)] = int(p, 16)
        elif k is None: continue
        elif f[0] == 'state': k['state'] |= {int(x, 16) for x in f[1:]}
        elif f[0] == 'words':
            for x in f[1:]:
                n, c = x.split(':'); k['words'][n] += int(c)
        elif f[0] == 'sample': k['sample'] = f[1:]
        elif f[0] == 'cpreg':
            for x in f[1:]:
                r, v = x.split('='); k['cpreg'][int(r, 16)] = int(v, 16)
        elif f[0] == 'pkt':
            cmd, mask, who, cnt = int(f[1], 16), int(f[3], 16), f[4], int(f[6])
            p = k['pkt'].setdefault((cmd, who), [0, 0]); p[0] |= mask; p[1] += cnt
        elif f[0] == 'gemem':
            for x in f[1:]:
                a, _, b = x.partition('-'); a = int(a, 16); b = int(b, 16) if b else a
                k['gemem'].update(range(a, b + 4, 4))
        elif f[0] in ('gefreg', 'gefout', 'tb', 'pt'): k[f[0]] |= {int(x, 16) for x in f[1:]}
        elif f[0] == 'ptbits':
            for x in f[1:]:
                a, b = x.split(':'); k['ptbits'][int(a, 16)] |= int(b, 16)
    return keys, tables

def merge(logs):
    keys = {}; tables = {}; seen = collections.defaultdict(set); imgtraces = collections.defaultdict(set)
    for name, path in logs:
        ks, ts = parse_log(path)
        tables.update(ts)
        for kk, k in ks.items():
            seen[kk].add(name); imgtraces[k['image']].add(name)
            if kk not in keys: keys[kk] = k; continue
            m = keys[kk]
            for f in ('count', 'inband', 'fed'): m[f] += k[f]
            m['state'] |= k['state']; m['words'] += k['words']
            m['cpreg'].update(k['cpreg'])
            for p, (mask, cnt) in k['pkt'].items():
                q = m['pkt'].setdefault(p, [0, 0]); q[0] |= mask; q[1] += cnt
            for f in ('gemem', 'gefreg', 'gefout', 'tb', 'pt'): m[f] |= k[f]
            for a, b in k['ptbits'].items(): m['ptbits'][a] |= b
    for kk in keys: keys[kk]['traces'] = sorted(seen[kk])
    return keys, tables, imgtraces

def image_names(imgtraces, keys):
    # Every trace boots through the PROM, so the textport ucode is the image the PROM traces
    # have; cp.u is the one with the most commands in the X and GL traces; the rest are the
    # diagnostics' images (or cp.u's RAM after something rewrote part of it)
    names = {}
    tport = {i for i, tr in imgtraces.items() if 'prom' in tr}
    for i in tport: names[i] = 'textport'
    n = collections.Counter(k[0] for k, v in keys.items() if set(v['traces']) & {'wm1', 'bt2', 'ideas1', 'xt5'})
    main = max((i for i in n if i not in tport), key=lambda i: n[i], default=None)
    if main: names[main] = 'cp.u'
    for i in imgtraces:
        if i not in names: names[i] = 'image %s (%s)' % (i, ', '.join(sorted(imgtraces[i])[:4]))
    return names

# ---- the static scans ----
def api_name(kind, fn):
    if kind == 'libGLcore':
        if fn.startswith('__glvenim_'): return 'gl' + fn[len('__glvenim_'):]
        return None
    if kind == 'libgl':
        if fn.startswith('gl_i_'): return fn[len('gl_i_'):]
        return None
    if kind == 'xserver':
        return fn if fn.startswith('ven') and not fn.startswith('ven_') else None
    if kind == 'gfxinit':                       # (fcg_*: RE2's FCG, another map; not here)
        return fn if not fn.startswith(('sub_', 'fcg_')) else None
    return None

def load_scans():
    scans = {}
    for kind, file in (('libGLcore', 'libGLcore.scan.json'), ('libgl', 'libgl.scan.json'),
                       ('xserver', 're.so.scan.json'), ('gfxinit', 'gfxinit.scan.json')):
        p = os.path.join(SCANDIR, file)
        if os.path.exists(p): scans[kind] = json.load(open(p))['functions']
    return scans

def expand(funcs, fn, kind, depth=2, seen=None):
    """A function's commands in order, its helpers' (not API entries) included, depth levels down."""
    seen = seen or set(); seen.add(fn)
    f = funcs.get(fn)
    if not f: return []
    out = [(fn, c) for c in f['cmds']]
    if depth:
        for callee in f['calls']:
            if callee in seen or callee not in funcs or api_name(kind, callee): continue
            out += expand(funcs, callee, kind, depth - 1, seen)
    return out

def ty_names():
    p = os.path.join(SCANDIR, 'libGLcore.structs.json')
    if not os.path.exists(p): return {}
    for s in json.load(open(p))['structs']:
        if s['name'] == 'venice_fifo_t':
            return {m['off'] >> 3: m['name'] for m in s['members']
                    if not re.fullmatch(r'(x|pad)[0-9a-f]{3}', m['name']) and m['off'] & 7 == 0 and m['off']}
    return {}

def sgi_names():
    """SGI's names, from tools/re/cmdmap/ (each file's "source" says where from): the CP commands'
    by tag, the GE commands' (only when build/re/ucode/ge.u is the build they were matched to: its
    SHA-256), the MPG-side registers and the GEF output's conversion codes.  Empty where a file is
    missing."""
    def load(f):
        p = os.path.join(SCANDIR, f)
        return json.load(open(p, encoding='utf-8')) if os.path.exists(p) else None
    def keyed(d): return {int(k, 16): v for k, v in d.items()}
    cp, ge, gef = load('cp_sgi_names.json'), load('ge_sgi_names.json'), load('gef_sgi_names.json')
    gen = {}
    geu = os.path.join(BUILD, 'ucode', 'ge.u')
    if ge and os.path.exists(geu) and hashlib.sha256(open(geu, 'rb').read()).hexdigest() == ge['sha256']:
        gen = keyed(ge['names'])
    return {'cp': keyed(cp['names']) if cp else {}, 'ge': gen,
            'mpg': keyed(gef['mpg']) if gef else {}, 'conv': keyed(gef['conv']) if gef else {}}

def sgi_gefout(vals, sgi):
    """A GEF output line's codes and MPG-side registers by SGI's names: the code is the address's
    bits 15:10, GEF_OUTREGS_SEND (bit 5 here) and GEF_OUTREGS_CONV (4:0); ge_gef.h."""
    codes = sorted({v >> 8 & 0xff for v in vals})
    regs = sorted({v & 0x7f for v in vals if v >> 16})
    parts = []
    named = ['%02X %s `%s`' % (c, 'send' if c & 0x20 else 'hold', sgi['conv'][c & 0x1f])
             for c in codes if c & 0x1f in sgi['conv']]
    if named: parts.append('codes ' + ', '.join(named))
    named = ['%02X `%s`' % (r, sgi['mpg'][r]) for r in regs if r in sgi['mpg']]
    if named: parts.append('MPG side ' + ', '.join(named))
    return '; '.join(parts)

# ---- writing ----
def ranges(addrs, step=4):
    out = []; a = sorted(addrs)
    i = 0
    while i < len(a):
        j = i
        while j + 1 < len(a) and a[j + 1] == a[j] + step: j += 1
        out.append((a[i], a[j])); i = j + 1
    return out

def fmt_ranges(addrs, step=4, limit=12):
    rs = ranges(addrs, step)
    s = ', '.join('%X' % a if a == b else '%X-%X' % (a, b) for a, b in rs[:limit])
    if len(rs) > limit: s += ', ... (%d ranges)' % len(rs)
    return s

def words_str(c):
    tot = sum(c.values())
    items = sorted(c.items(), key=lambda kv: -kv[1])
    return ', '.join('%s (%d%%)' % (n, round(100 * v / tot)) if len(items) > 1 else n for n, v in items[:5]) + (' ...' if len(items) > 5 else '')

def gefout_str(v):
    side, code, reg = v >> 16, v >> 8 & 0xff, v & 0x7f
    return '%s %02X/%02X' % ('mpg' if side else 'tb', reg, code)

def tb_str(v):
    return ('mpg %02X' if v >> 8 else '%02X') % (v & 0xff)

def main_docs(argv):
    out = argv[argv.index('--out') + 1] if '--out' in argv else os.path.join(ROOT, 'docs', 're')
    os.makedirs(out, exist_ok=True)
    logs = [(os.path.basename(p)[:-4], p) for p in sorted(glob.glob(os.path.join(LOGDIR, '*.txt')))]
    keys, tables, imgtraces = merge(logs)
    for tab in tables.values():
        # the table's length is its smallest handler address (in uops: two entries a word; cp.c),
        # and a handler most of a 256-entry block shares is that block's fallback (the hi regions'
        # 2400 beside the table's own 24C3)
        tab['size'] = 2 * min([tab['default']] + list(tab['ent'].values()))
        tab['bad'] = set()
        for b in range(0, tab['size'], 256):
            c = collections.Counter(tab['ent'].get(b + i, tab['default']) for i in range(256))
            h, n = c.most_common(1)[0]
            if n > 64: tab['bad'].add(h)
    names = image_names(imgtraces, keys)
    main_img = next((i for i, n in names.items() if n == 'cp.u'), None)
    regn = cp_regnames()
    geu = os.path.join(BUILD, 'ucode', 'ge.u')
    coff = load_coff(geu) if os.path.exists(geu) else None
    def gehandler(cmd):                         # (only a table index that lands in .text)
        if not coff or cmd >= 0x4000 or cmd & 3: return None
        h = ge_word(coff, GE_TABLE + cmd)
        return h if h is not None and 0xFFE600C0 <= h < 0xFFE600C0 + 0xAF980 else None
    scans = load_scans()
    tyn = ty_names()
    sgi = sgi_names()

    # senders per tag
    senders = collections.defaultdict(list)      # tag -> [(kind, api, fn, words, approx)]
    for kind, funcs in scans.items():
        for fn, f in funcs.items():
            api = api_name(kind, fn)
            for c in f['cmds']:
                if c['tag'] == '3way' or c['tag'] == 0: continue
                senders[c['tag']].append((kind, api, fn, c['words'], c['approx']))

    # the main image's keys by tag; writers per GE word / CP register (over the main image)
    bytag = collections.defaultdict(list)
    gewriters = collections.defaultdict(set); regwriters = collections.defaultdict(set)
    for (img, tag, pc), k in keys.items():
        if img != main_img: continue
        bytag[tag].append(k)
        for a in k['gemem']: gewriters[a].add(tag)
        for r in k['cpreg']: regwriters[r].add(tag)
    tab = tables.get(main_img)
    accepted = set()
    if tab:
        # state 0's entries (u.lo: 0-FF; u.hi, p.lo, p.hi: 4000-43FF); a region whose entries mostly
        # share one handler has that as its own "bad command" (the hi regions' is 2400, not the
        # table's 24C3), so it doesn't count either
        for base, tag0 in ((0, 0), (0x4100, 0x100), (0x4200, 0x200), (0x4300, 0x300)):
            ent = [tab['ent'].get(base + i, tab['default']) for i in range(256)]
            common, n = collections.Counter(ent).most_common(1)[0]
            for i, h in enumerate(ent):
                if h != tab['default'] and not (n > 64 and h == common): accepted.add(tag0 + i)
    alltags = sorted(set(bytag) | {t for t in senders if t < 0x400} | accepted)

    write_commands(out, alltags, bytag, senders, tab, regn, gehandler, gewriters, regwriters, tyn, names, main_img, sgi)
    write_apis(out, scans, bytag, tyn, gehandler, gewriters, sgi)
    write_gestate(out, gewriters, keys, main_img)
    write_cpstate(out, regwriters, regn)
    write_others(out, keys, names, main_img, tables)
    write_coverage(out, keys, names, main_img, senders)
    print('wrote %s: %d tags (%d seen in traces), %d keys, %d traces' % (out, len(alltags), len(bytag), len(keys), len(logs)))

def state_handlers(tab, t):
    """A tag's handler in every CP state (register 0x1D: bits 5:0 pick u.lo's 256-entry block,
    bits 9:6 the other regions' 1024-entry block; re-cp.md), states with the same handler merged,
    the fallback handlers (the table's, and its region's common one) as "bad"."""
    if t < 0x100: idxs = [(s, s << 8 | t) for s in range(64)]
    else: idxs = [(s, 0x4000 | s << 10 | t) for s in range(16)]
    by = collections.OrderedDict()
    for s, i in idxs:
        if i >= tab['size']: break
        h = tab['ent'].get(i, tab['default'])
        if h == tab['default'] or h in tab['bad']: h = None
        by.setdefault(h, []).append(s)
    parts = []
    for h, ss in by.items():
        st = ('state ' if len(ss) == 1 else 'states ') + ', '.join('%02X' % s for s in ss) if len(ss) <= 8 else '%d other states' % len(ss)
        parts.append('%s %s' % ('bad command in' if h is None else '%04X in' % h, st))
    return '; '.join(parts) + ('.' if parts else '')

def write_commands(out, alltags, bytag, senders, tab, regn, gehandler, gewriters, regwriters, tyn, names, main_img, sgi):
    L = ['# RealityEngine FIFO commands (cp.u)', '',
         'Generated by [cmdmap.py](../../tools/re/cmdmap.py) (`python tools/re/cmdmap.py docs`); edit the generator, not',
         'this page. How the columns are found and what they mean: [README.md](README.md).', '']
    L.append('| Tag | Ty\'s name | SGI\'s name | Senders | Words | CP handler | GE commands | Raster |')
    L.append('|---|---|---|---|---|---|---|---|')
    for t in alltags:
        ks = bytag.get(t, [])
        snd = senders.get(t, [])
        apis = sorted({a for kind, a, fn, w, ap in snd if a})
        sn = ', '.join(apis[:4]) + (' +%d' % (len(apis) - 4) if len(apis) > 4 else '')
        wc = collections.Counter()
        for k in ks: wc += k['words']
        handlers = sorted({'%04X' % k['pc'] for k in ks})
        if not handlers and tab:
            h = tab['ent'].get(t if t < 0x100 else 0x4000 | t)
            if h is not None: handlers = ['%04X' % h]
        pk = sorted({c for k in ks for (c, who) in k['pkt']})
        pt = sorted({p for k in ks for p in k['pt']})
        L.append('| [%s](#%s) | %s | %s | %s | %s | %s | %s | %s |' % (
            tagname(t), anchor(t), tyn.get(t, '') if t < 0x200 else '', sgi['cp'].get(t, ''), sn or '',
            words_str(wc) if wc else '',
            ' '.join(handlers), ' '.join('%X' % c for c in pk[:4]) + (' ...' if len(pk) > 4 else ''),
            ' '.join('%04X' % p for p in pt[:4]) + (' ...' if len(pt) > 4 else '')))
    L.append('')
    for t in alltags:
        ks = bytag.get(t, []); snd = senders.get(t, [])
        L.append('## %s' % tagname(t)); L.append('')
        L.append('Tag 0x%03X, FIFO offset 0x%04X (user FIFO at 0x4000 in the GL libraries\' map).%s%s' % (
            t, t << 3, (' Ty\'s name: `%s`.' % tyn[t]) if t in tyn and t < 0x200 else '',
            (' SGI\'s name: `%s`.' % sgi['cp'][t]) if t in sgi['cp'] else ''))
        L.append('')
        if snd:
            by = collections.defaultdict(list)
            for kind, api, fn, w, ap in snd: by[kind].append((api or fn, fn, w, ap))
            for kind in ('libGLcore', 'libgl', 'xserver', 'gfxinit'):
                if kind not in by: continue
                items = sorted(set(by[kind]))
                txt = ', '.join('`%s`%s (%s%d)' % (a, '' if a == fn else ' [%s]' % fn if not fn.startswith(('__glvenim_', 'gl_i_')) else '', '~' if ap else '', w) for a, fn, w, ap in items[:24])
                if len(items) > 24: txt += ', ... (%d)' % len(items)
                L.append('- **%s:** %s' % ({'libGLcore': 'OpenGL', 'libgl': 'IRIS GL', 'xserver': 'X server', 'gfxinit': 'gfxinit'}[kind], txt))
            L.append('')
        if tab:                                 # its handler in each CP state that has one of its own
            L.append('CP dispatch: ' + state_handlers(tab, t)); L.append('')
        if t == 0x3F7:                          # (repipe/pipe.c ucode_load; sys/mpg.asm)
            L.append("The CP ucode load: what does it in the hardware isn't modelled, so the model and the "
                     'emulator take it before the CP (address, count, words into the CP RAM), and it has '
                     'no handler here.'); L.append('')
        if not ks:
            L.append('Not seen in the traces.'); L.append(''); continue
        for k in sorted(ks, key=lambda k: -k['count']):
            L.append('**CP handler %04X** (dispatch index %04X; state%s %s): %d times in %s%s%s.' % (
                k['pc'], k['idx'], 's' if len(k['state']) > 1 else '', ' '.join('%02X' % s for s in sorted(k['state'])),
                k['count'], ', '.join(k['traces']), ', %d in-band' % k['inband'] if k['inband'] else '',
                ', %d fed back by the GEs' % k['fed'] if k['fed'] else ''))
            L.append('')
            L.append('- Words: %s; first seen: `%s`' % (words_str(k['words']), ' '.join(k['sample'])))
            if k['cpreg']:
                L.append('- CP registers changed: ' + ', '.join('%s%s' % (regn.get(r, '%02X' % r), '' if len(regwriters[r]) > SPECIFIC else ' (specific)') for r in sorted(k['cpreg'])))
            for (cmd, who), (mask, cnt) in sorted(k['pkt'].items()):
                h = gehandler(cmd)
                L.append('- GE command %X%s to %s, slots %s, %d times%s' % (
                         cmd, (' (`%s`)' % sgi['ge'][cmd]) if cmd in sgi['ge'] else '',
                         'all GEs' if who == 'all' else 'one GE',
                         fmt_ranges([i for i in range(32) if mask >> i & 1], 1), cnt, ' -> ge.u %08X' % h if h else ''))
            spec = {a for a in k['gemem'] if len(gewriters[a]) <= SPECIFIC}
            if spec: L.append('- GE state (written by at most %d tags): %s' % (SPECIFIC, fmt_ranges(spec)))
            if k['gemem'] - spec: L.append('- GE memory also written: %d words (shared with other commands)' % len(k['gemem'] - spec))
            if k['gefreg']: L.append('- GEF registers: ' + ', '.join('%X' % a for a in sorted(k['gefreg'])))
            if k['gefout']:
                L.append('- GEF output (side reg/code): ' + ', '.join(gefout_str(v) for v in sorted(k['gefout'])))
                named = sgi_gefout(k['gefout'], sgi)
                if named: L.append('- ... by SGI\'s names: ' + named)
            if k['tb']: L.append('- Triangle Bus: ' + ', '.join(tb_str(v) for v in sorted(k['tb'])))
            if k['pt']: L.append('- Passthroughs: ' + ', '.join('%04X' % p for p in sorted(k['pt'])))
            L.append('')
    open(os.path.join(out, 'commands.md'), 'w', encoding='utf-8', newline='\n').write('\n'.join(L) + '\n')

def tag_summary(t, bytag, gehandler, gewriters, sgi):
    """A command's stages in brief, over its keys: CP handlers, GE commands (-> ge.u routines),
    its specific GE state, the passthroughs."""
    ks = bytag.get(t, [])
    if not ks: return '', '', '', ''
    cp = ' '.join(sorted({'%04X' % k['pc'] for k in ks}))
    ge = []
    for c in sorted({c for k in ks for (c, who) in k['pkt']}):
        h = gehandler(c)
        ge.append('%X%s%s' % (c, ' %s' % sgi['ge'][c] if c in sgi['ge'] else '', '->%08X' % h if h else ''))
    spec = {a for k in ks for a in k['gemem'] if len(gewriters[a]) <= SPECIFIC}
    pt = sorted({p for k in ks for p in k['pt']})
    return cp, ' '.join(ge[:3]) + (' ...' if len(ge) > 3 else ''), fmt_ranges(spec, limit=3),         ' '.join('%04X' % p for p in pt[:4]) + (' ...' if len(pt) > 4 else '')

def write_apis(out, scans, bytag, tyn, gehandler, gewriters, sgi):
    titles = {'libGLcore': ('opengl.md', 'OpenGL (libGLcore.so, `__glvenim_*`)', 'OpenGL call'),
              'libgl': ('irisgl.md', 'IRIS GL (libgl.so, `gl_i_*`)', 'IRIS GL call'),
              'xserver': ('xserver.md', 'The X server (re.so)', 'Function'),
              'gfxinit': ('gfxinit.md', 'gfxinit', 'Function')}
    for kind, funcs in scans.items():
        file, title, col = titles[kind]
        L = ['# %s -> FIFO commands' % title, '',
             'Generated by [cmdmap.py](../../tools/re/cmdmap.py) from an IDA listing of the binary; how: [README.md](README.md).',
             'Each command is the tag the function stores and the words it stores with it, in listing order',
             '(`~`: a branch falls inside the run, so the count is the fall-through path\'s). Helpers the',
             'function calls (not themselves API entries) are followed two levels down, marked `via`.',
             "The other columns are the first command's (the rest: follow its link): the CP handler, the GE",
             'commands it sends (-> the ge.u routine), the GE memory only it and at most %d other tags write,' % (SPECIFIC - 1),
             'and the passthroughs that came out, as the traces show them; empty when no trace sent it.', '',
             '| %s | Commands (tag: words) | CP handler | GE commands | GE state | Passthroughs |' % col, '|---|---|---|---|---|---|']
        apis = sorted({(api_name(kind, fn), fn) for fn in funcs if api_name(kind, fn)})
        for api, fn in apis:
            cmds = expand(funcs, fn, kind)
            if not cmds: continue
            seq = []; last = None
            for src, c in cmds:
                if c['tag'] == '3way': s = '3-way'
                elif c['tag'] == 0: s = 'in-band%s' % (' (%s)' % tagname(c['const'] & 0x3ff) if c.get('const') is not None and c['const'] < 0x400 else '')
                else: s = '[%s%s](commands.md#%s)' % (tagname(c['tag']), ' ' + sgi['cp'][c['tag']] if c['tag'] in sgi['cp'] else '',
                                                        anchor(c['tag']))
                s += ': %s%d' % ('~' if c['approx'] else '', c['words'])
                if src != fn: s += ' via `%s`' % src
                if s != last: seq.append(s)
                last = s
            first = next((c['tag'] for src, c in cmds if c['tag'] not in ('3way', 0)), None)
            cp, ge, st, pt = tag_summary(first, bytag, gehandler, gewriters, sgi) if first is not None else ('', '', '', '')
            L.append('| `%s` | %s | %s | %s | %s | %s |' % (api, ', '.join(seq[:16]) + (' ... (%d)' % len(seq) if len(seq) > 16 else ''), cp, ge, st, pt))
        internal = sorted(fn for fn, f in funcs.items() if f['cmds'] and not api_name(kind, fn) and not fn.startswith('fcg_'))
        if internal:
            L += ['', '## Other functions that store to the FIFO', '',
                  ', '.join('`%s` (%s)' % (fn, ' '.join(sorted({tagname(c['tag']) for c in funcs[fn]['cmds'] if c['tag'] not in ('3way', 0)})) or 'data') for fn in internal)]
        open(os.path.join(out, file), 'w', encoding='utf-8', newline='\n').write('\n'.join(L) + '\n')

def strided(addrs, limit=24):
    """Address ranges, a run with a constant stride (4, 8, 16 ...) as one: A-B or A-B/8."""
    a = sorted(addrs); out = []; i = 0
    while i < len(a):
        j = i
        if i + 1 < len(a):
            st = a[i + 1] - a[i]
            while j + 1 < len(a) and a[j + 1] - a[j] == st: j += 1
            if j == i + 1 and st != 4: j = i            # (two words a stride apart: two entries)
        if j == i: out.append('%X' % a[i])
        else: out.append('%X-%X%s' % (a[i], a[j], '' if a[i + 1] - a[i] == 4 else '/%X' % (a[i + 1] - a[i])))
        i = j + 1
    return ', '.join(out[:limit]) + (', ... (%d more)' % (len(out) - limit) if len(out) > limit else '')

def write_gestate(out, gewriters, keys, main_img):
    L = ['# GE memory by the commands that write it (cp.u, ge.u)', '',
         'Generated by [cmdmap.py](../../tools/re/cmdmap.py) from repipe --cmdlog over the trace corpus. Every GE word',
         "(DRAM at 0xFFE00000+, GEF RAM below 0x8000) a command's GE work wrote, grouped by the set of tags that",
         'write it, the sets with fewest writers first: those words are state that belongs to those commands;',
         'words many commands write are scratch (the stack, the vertex buffers). `A-B/8`: every 8th byte.', '',
         '| Tags writing them | Words | Addresses |', '|---|---|---|']
    sets = collections.defaultdict(list)
    for a in sorted(gewriters): sets[frozenset(gewriters[a])].append(a)
    for w, addrs in sorted(sets.items(), key=lambda kv: (len(kv[0]), kv[1][0])):
        tags = sorted(w)
        s = ', '.join('[%s](commands.md#%s)' % (tagname(t), anchor(t)) for t in tags[:10])
        if len(tags) > 10: s += ', ... (%d tags)' % len(tags)
        L.append('| %s | %d | %s |' % (s, len(addrs), strided(addrs)))
    open(os.path.join(LOGDIR, 'ge-state.md'), 'w', encoding='utf-8', newline='\n').write('\n'.join(L) + '\n')

def write_cpstate(out, regwriters, regn):
    L = ['# CP registers by the commands that change them (cp.u)', '',
         'Generated by [cmdmap.py](../../tools/re/cmdmap.py): a register counts as changed by a command when its value',
         'differs between the command\'s dispatch and the next one. Names: [cpdis.py](../../tools/re/cpdis.py).', '',
         '| Register | Tags changing it |', '|---|---|']
    for r in sorted(regwriters):
        tags = sorted(regwriters[r])
        s = ', '.join('[%s](commands.md#%s)' % (tagname(t), anchor(t)) for t in tags[:16])
        if len(tags) > 16: s += ', ... (%d tags)' % len(tags)
        L.append('| %02X %s | %s |' % (r, regn.get(r, ''), s))
    open(os.path.join(LOGDIR, 'cp-state.md'), 'w', encoding='utf-8', newline='\n').write('\n'.join(L) + '\n')

def write_others(out, keys, names, main_img, tables):
    L = ['# Commands to the other CP images (textport, diagnostics)', '',
         'Generated by [cmdmap.py](../../tools/re/cmdmap.py). The PROM\'s textport ucode and the diagnostics\' CP images',
         'number their commands differently from cp.u; their commands as the traces send them.', '']
    for img in sorted({k[0] for k in keys if k[0] != main_img}):
        L += ['## %s (%s words)' % (names.get(img, img), tables[img]['words'] if img in tables else '?'), '',
              '| Tag | CP handler | Count | Words | GE commands | Passthroughs | Traces |', '|---|---|---|---|---|---|---|']
        for (i, t, pc), k in sorted(keys.items()):
            if i != img: continue
            L.append('| %s | %04X | %d | %s | %s | %s | %s |' % (tagname(t), pc, k['count'], words_str(k['words']),
                     ' '.join('%X' % c for c, w in sorted(k['pkt'])), ' '.join('%04X' % p for p in sorted(k['pt'])[:6]), ', '.join(k['traces'][:4])))
        L.append('')
    open(os.path.join(LOGDIR, 'other-images.md'), 'w', encoding='utf-8', newline='\n').write('\n'.join(L) + '\n')

def parse_survey(path):
    """rerast --survey: what the raster model read, and what it was written (count, values)."""
    rd = set(); wr = {}
    for line in open(path):
        t = line.split()
        if not t: continue
        if t[0] == 'read': rd.add((t[1], int(t[2], 16)))
        elif t[0] == 'wrote' and t[1] == 'reg': wr[('reg', int(t[2], 16))] = (int(t[3]), 0, [])
        elif t[0] == 'wrote' and t[1] == 'pt': wr[('pt', int(t[2], 16))] = (int(t[3]), int(t[4]), [int(v, 16) for v in t[5:]])
    return rd, wr

def write_coverage(out, keys, names, main_img, senders):
    # What reaches the raster that the raster model doesn't use.  Two views:
    #   - addresses: a passthrough the model never reads (rerast --survey; the glyph rows and the
    #     fill trigger are acted on without a read, gefsurvey.py's lists);
    #   - bits: the bits of each passthrough that the drawing commands change (repipe --cmdlog's
    #     ptbits), since a register the model reads can still carry fields it ignores - GL's
    #     blend function, for one, lands in registers the model reads for other fields.
    # The bulk senders (more than 64 passthroughs in one command: the context activation p.hi 16,
    # the window setup u.hi C0) and the other CP images (the textport) write nearly everything,
    # so they are kept apart: "drawing commands" are the rest.
    import gefsurvey
    surveys = sorted(glob.glob(os.path.join(LOGDIR, '*.survey')))
    if not surveys: return
    read = {('reg', r) for r in gefsurvey.HANDLED} | {('pt', r) for r in gefsurvey.PT_HANDLED}
    wr = {}; wtr = collections.defaultdict(set)
    for p in surveys:
        name = os.path.basename(p)[:-7]
        rd, w = parse_survey(p)
        read |= rd
        for k, (n, nv, vals) in w.items():
            m = wr.setdefault(k, [0, set(), False]); m[0] += n; wtr[k].add(name)
            m[1].update(vals); m[2] = m[2] or nv > 8
    bulk = {(img, t) for (img, t, pc), k in keys.items() if img != main_img or len(k['pt']) > 64}
    sent = collections.defaultdict(set)         # passthrough -> (image, tag) that sent it
    bits = collections.defaultdict(collections.Counter)    # passthrough -> tag -> bits changed
    for (img, t, pc), k in keys.items():
        for a in k['pt']: sent[a].add((img, t))
        if (img, t) not in bulk:
            for a, b in k['ptbits'].items(): bits[a][t] |= b
    def api(t, n=3):
        apis = sorted({ap for kind, ap, fn, w_, x in senders.get(t, []) if ap})
        return ' (%s)' % ', '.join(apis[:n]) + (' ...' if len(apis) > n else '') if apis else ''
    def link(t): return '[%s](commands.md#%s)' % (tagname(t), anchor(t))
    def who(a, drawing_only=False):
        out_ = []
        for img, t in sorted(sent.get(a, ()), key=lambda x: (x[0] != main_img, x[1])):
            if drawing_only and (img, t) in bulk: continue
            if img == main_img: out_.append(link(t) + api(t))
            else: out_.append('%s %s' % (names.get(img, img).split(' (')[0], tagname(t)))
        return out_
    def drawn(a): return any((img, t) not in bulk for img, t in sent.get(a, ()))
    unread = sorted(a for (kind, a) in wr if kind == 'pt' and ('pt', a) not in read)
    nread = sum(1 for (kind, a) in wr if kind == 'pt' and ('pt', a) in read)
    blocks = []                                 # consecutive addresses sent by the same commands
    for a in unread:
        s_ = frozenset(sent.get(a, ()))
        if blocks and blocks[-1][1] == a - 1 and blocks[-1][2] == s_: blocks[-1][1] = a
        else: blocks.append([a, a, s_])
    rows = []
    for a, b, s_ in blocks:
        ks = [('pt', x) for x in range(a, b + 1)]
        n = sum(wr[k][0] for k in ks); vals = set().union(*[wr[k][1] for k in ks]); many = any(wr[k][2] for k in ks)
        rows.append((n, a, b, vals, many, set().union(*[wtr[k] for k in ks])))
    def vstr(vals, many):
        v = sorted(vals)
        return ' '.join('%X' % x for x in v[:4]) + (' ... (%d)' % len(v) if len(v) > 4 else '') + ('+' if many else '')
    def astr(a, b): return '%04X' % a if a == b else '%04X-%04X' % (a, b)
    L = ["# What reaches the raster that the model doesn't use", '',
         'Generated by [cmdmap.py](../../tools/re/cmdmap.py) from `rerast --survey` over the raster streams of the',
         "command map's traces (what the raster model, [raster.c](../../tools/re/repipe/raster.c), reads) and",
         "repipe --cmdlog (which commands write each passthrough, and which of its bits they change). The bulk",
         'senders (more than 64 passthroughs in one command: p.hi 16, the context activation; u.hi C0, a',
         "window's setup) and the textport write nearly everything, so the tables separate them out:",
         '"drawing commands" are all the others.', '',
         '%d passthrough addresses were written over %d traces; the model reads %d of them.' % (
             sum(1 for k in wr if k[0] == 'pt'), len(surveys), nread), '',
         '## Bits the drawing commands change', '',
         'Every passthrough a drawing command changes, with the bits each command changed (the XOR of the',
         "values it wrote against the ones before, over the corpus). Fields here that the model ignores",
         'are its gaps, even in registers it reads: compare with [re-raster.md](../re-raster.md#passthrough-register-map).', '',
         '| Passthrough | Read by the model | Bits changed | By |', '|---|---|---|---|']
    for a in sorted(bits):
        bt = bits[a]; allb = 0
        for b in bt.values(): allb |= b
        by = ', '.join('%s %08X' % (link(t) + api(t, 2), b) for t, b in sorted(bt.items(), key=lambda kv: kv[0]))
        L.append('| %04X | %s | %08X | %s |' % (a, 'yes' if ('pt', a) in read else '**no**', allb, by))
    L += ['', '## Unread passthroughs the drawing commands write', '',
          'Runs of addresses the model never reads, sent by the same commands, most often written first;',
          '"values": the distinct values seen (the first 8 of each address; `+`: an address had more).', '',
          '| Passthroughs | Writes | Values | Traces | Sent by (drawing commands) |', '|---|---|---|---|---|']
    rest = []
    for n, a, b, vals, many, trs in sorted(rows, key=lambda r: (-r[0], r[1])):
        if not drawn(a): rest.append((n, a, b, vals, many, trs)); continue
        sb = who(a, True)
        L.append('| %s | %d | %s | %d | %s |' % (astr(a, b), n, vstr(vals, many), len(trs), ', '.join(sb[:6]) + (', ... (%d)' % len(sb) if len(sb) > 6 else '')))
    L += ['', '## Unread passthroughs only the bulk senders write', '',
          '| Passthroughs | Writes | Values | Sent by |', '|---|---|---|---|']
    for n, a, b, vals, many, trs in sorted(rest, key=lambda r: r[1]):
        L.append('| %s | %d | %s | %s |' % (astr(a, b), n, vstr(vals, many), ', '.join(who(a)[:4])))
    ur = sorted(r for (kind, r) in wr if kind == 'reg' and ('reg', r) not in read)
    L += ['', '## Triangle Bus registers written but not read', '',
          ', '.join('%02X (%d writes)' % (r, wr[('reg', r)][0]) for r in ur) or 'None.']
    open(os.path.join(LOGDIR, 'coverage.md'), 'w', encoding='utf-8', newline='\n').write('\n'.join(L) + '\n')

def main_log(argv):
    os.makedirs(LOGDIR, exist_ok=True)
    for name in argv or TRACES:
        tr = os.path.join(BUILD, name + '.mpgtrace')
        if not os.path.exists(tr): print('%s: no trace' % name); continue
        rast = os.path.join(LOGDIR, name + '.rast'); png = os.path.join(LOGDIR, name + '.png')
        r = subprocess.run([exe('repipe'), tr, '-', '--cmdlog', os.path.join(LOGDIR, name + '.txt'), '--rast', rast], capture_output=True, text=True)
        print('%s: %s' % (name, (r.stdout.strip().splitlines() or ['?'])[-1] if r.returncode == 0 else 'failed ' + r.stderr[-200:]))
        # what the raster model read and what it was written (rerast --survey): the coverage page
        if r.returncode == 0:
            sv = subprocess.run([exe('rerast'), rast, png, '--survey'], capture_output=True, text=True)
            open(os.path.join(LOGDIR, name + '.survey'), 'w').write(sv.stdout)
        for f in (rast, png):
            if os.path.exists(f): os.remove(f)

if __name__ == '__main__':
    if len(sys.argv) < 2 or sys.argv[1] not in ('log', 'docs'): print(__doc__ if __doc__ else 'cmdmap.py log|docs'); sys.exit(1)
    (main_log if sys.argv[1] == 'log' else main_docs)(sys.argv[2:])
