# fifoscan.py: find the RealityEngine FIFO commands a MIPS binary sends, from an IDA listing.
#
#   python fifoscan.py listing.dis out.json [--kind libgl|libGLcore|xserver|gfxinit|kernel]
#
# --kind (default libgl) only labels the output ("kind" in out.json): every pattern below is tried
# on every listing.
#
# The listing is ida/idadis.py's (one "@@ ea name" line per function, then "ea insn" lines; a
# $zero-based operand carries its address as "  ;@hex").  What a FIFO store looks like depends on
# the sender (venice_map_t in Ty's libGLcore IDB; venice.h for the kernel):
#   - libGLcore (OpenGL) and libgl (IRIS GL) map the pipe at user address 0x2000 and store
#     absolutely: sw $r, 0x4A60($zero).  0x2000-0x3FFF is the 3-way window (venice_map_t
#     threeway), 0x4000-0x4FFF the user FIFO (user_fifo: offset = tag << 3, so 0x4A60 is tag
#     0x14C, u.hi 4C, IRIS GL's stencil), 0x5000-0x5FFF the privileged FIFO.  libGLcore's array
#     paths also store through venice_fifo_base (0x15A8 in its per-thread page, value 0x4000).
#   - The X server (re.so) keeps the user FIFO's address in its screen private (offset 8): the
#     pointer is followed through registers and stack slots, and sw $r, 0x6F0($fifo) is tag 0xDE.
#   - gfxinit keeps the user FIFO's address in gfxvaddr: sw $a0, 0x1820($t6) is the privileged
#     FIFO's tag 0x304, p.hi 04 (GE_GOTO, mpg_cp_ge_goto).
#   - The kernel's venice_pipe0_addr is the MPG's register base (0x510 the FIFO level, 0x740 the
#     JTAG register); no FIFO store through it was found, so the kernel's commands come only from
#     the traces (docs/re/README.md "Open questions").
# A command is a store to tag != 0 and the data stores after it (tag 0) up to the next command;
# its word count is that run's, counted straight through the listing (`approx` when a branch
# falls inside the run: the count holds for the fall-through path).  Data stores with no command
# before them in the function are kept as a run of tag 0: OpenGL sends commands in-band, the
# first data word carrying the tag in its low 10 bits (the constant, when one was loaded, is kept).
# The calls each function makes are kept too, so the API pages can include their helpers' commands.
import sys, re, json

INSN = re.compile(r'^([0-9a-f]{8}) (\S+)\s*(.*?)\s*(?:;@([0-9a-f]+))?\s*$')
STORE_W = {'sw': 1, 'swc1': 1, 'sdc1': 2, 'sd': 2, 'sh': 1, 'sb': 1}
REG = r'\$[a-z0-9]+'

def functions(path):
    name = ea = None; body = []
    for line in open(path, encoding='utf-8', errors='replace'):
        line = line.rstrip('\n')
        if line.startswith('@@ '):
            if name: yield ea, name, body
            _, e, name = line.split(' ', 2); ea = int(e, 16); body = []
        elif name and line and not line.startswith(';;'):
            m = INSN.match(line)
            if m: body.append((int(m.group(1), 16), m.group(2), m.group(3), int(m.group(4), 16) if m.group(4) else None))
    if name: yield ea, name, body

def ops(s):
    s = s.split('#')[0].split(' ; ')[0]
    return [o.strip() for o in s.split(',')]

def base_off(op):
    # "0x6F0($t9)", "0x60+var_8($sp)", "venice.user_fifo.x($zero)" -> (offset or None, base)
    m = re.match(r'^(.*)\((' + REG + r')\)$', op)
    if not m: return None, None
    t = m.group(1).strip()
    try: off = int(t, 0) if t else 0
    except ValueError: off = None
    return off, m.group(2)

def classify(a):
    if 0x2000 <= a < 0x4000: return ('3way', a - 0x2000)
    if 0x4000 <= a < 0x5000: return ('fifo', (a - 0x4000) >> 3)
    if 0x5000 <= a < 0x6000: return ('fifo', 0x200 | ((a - 0x5000) >> 3))
    return (None, None)

def scan(body, kind):
    """The FIFO stores of one function, in listing order: (ea, tag, words, reg, const, branched)."""
    out = []; calls = []
    taint = {}                  # register -> 'spi' | 'spiaddr' | 'spriv' | 'gfxva' | 'fifo'
    slots = set()               # stack slots holding the FIFO pointer
    consts = {}                 # register -> a constant just loaded
    branched = False
    for ea, mn, rest, absa in body:
        o = ops(rest)
        if mn in ('jal', 'jalr', 'jr', 'j') and rest:
            m = re.search(r';\s*(\S+)', rest)
            tgt = m.group(1) if m else (o[0] if mn in ('jal', 'j') else None)
            if tgt and not tgt.startswith('$') and tgt != '$ra': calls.append(tgt)
        if mn.startswith('b') or mn in ('j', 'jr') and o and o[0] != '$ra':
            branched = True
        if mn in STORE_W and len(o) == 2:
            off, b = base_off(o[1])
            a = None
            if b == '$zero' and absa is not None: a = absa
            elif b in taint and taint[b] == 'fifo' and off is not None: a = 0x4000 + off
            if b == '$sp' and o[0] in taint and taint[o[0]] == 'fifo': slots.add(o[1])
            if a is not None:
                k, v = classify(a)
                if k == 'fifo':
                    out.append({'ea': ea, 'tag': v, 'w': STORE_W[mn], 'reg': o[0],
                                'const': consts.get(o[0]), 'branched': branched})
                    branched = False
                elif k == '3way':
                    out.append({'ea': ea, 'tag': -1, 'w': 1, 'reg': o[0], 'const': None, 'branched': branched, 'off3': v})
            continue
        if not o or not o[0].startswith('$'): continue
        d = o[0]
        # what the destination register now holds (worked out from the sources first: they can
        # be the destination too)
        src_taint = dict(taint); src_consts = dict(consts)
        taint.pop(d, None); consts.pop(d, None)
        if mn == 'li' and len(o) == 2 and o[1] == 'gfxvaddr': taint[d] = 'gfxva'   # gfxinit
        if mn == 'addiu' and src_taint.get(o[1] if len(o) == 3 else d) == 'gfxva': taint[d] = 'gfxva'
        if mn in ('li', 'addiu', 'ori') and len(o) >= 2:
            src = o[1] if mn == 'li' else (o[2] if len(o) > 2 else None)
            if mn == 'li' or (len(o) > 2 and o[1] == '$zero'):
                try: consts[d] = int(src, 0) & 0xffffffff
                except (TypeError, ValueError): pass
        if mn == 'lw' and len(o) == 2:
            off, b = base_off(o[1])
            if b == '$zero' and absa == 0x15a8: taint[d] = 'fifo'           # libGLcore venice_fifo_base
            elif 'venScreenPrivateIndex' in o[1]: taint[d] = 'spi'
            elif b in src_taint and src_taint[b] == 'spiaddr' and off == 0: taint[d] = 'spriv'
            elif b in src_taint and src_taint[b] == 'spriv' and off == 8: taint[d] = 'fifo'
            elif b == '$sp' and o[1] in slots: taint[d] = 'fifo'
            elif b in src_taint and src_taint[b] == 'gfxva': taint[d] = 'fifo'
        elif mn in ('sll',) and len(o) == 3 and src_taint.get(o[1]) == 'spi': taint[d] = 'spi'
        elif mn in ('addu', 'add') and len(o) == 3 and 'spi' in (src_taint.get(o[1]), src_taint.get(o[2])): taint[d] = 'spiaddr'
        elif mn == 'move' and len(o) == 2 and o[1] in src_taint: taint[d] = src_taint[o[1]]
        elif mn == 'move' and len(o) == 2 and o[1] in src_consts: consts[d] = src_consts[o[1]]
    return out, calls

def group(stores):
    """Runs: a command store and the data stores after it."""
    cmds = []; cur = None
    for s in stores:
        if s['tag'] == -1:
            cmds.append({'tag': '3way', 'words': 1, 'ea': s['ea'], 'approx': False}); cur = None; continue
        if s['tag'] != 0 or cur is None:
            cur = {'tag': s['tag'], 'words': s['w'], 'ea': s['ea'], 'approx': False,
                   'inband': s['tag'] == 0, 'const': s['const'] if s['tag'] == 0 else None}
            cmds.append(cur)
        else:
            cur['words'] += s['w']
            if s['branched']: cur['approx'] = True
    return cmds

def main(argv):
    src, out = argv[0], argv[1]
    kind = argv[argv.index('--kind') + 1] if '--kind' in argv else 'libgl'
    res = {}
    for ea, name, body in functions(src):
        st, calls = scan(body, kind)
        cmds = group(st)
        if cmds or calls:
            res[name] = {'ea': ea, 'cmds': cmds, 'calls': sorted(set(calls))}
    json.dump({'kind': kind, 'source': src, 'functions': res}, open(out, 'w'), indent=0)
    n = sum(1 for f in res.values() if f['cmds'])
    tags = {c['tag'] for f in res.values() for c in f['cmds']}
    print('%s: %d functions store to the FIFO, %d tags' % (src, n, len(tags)))

if __name__ == '__main__':
    main(sys.argv[1:])
