r"""
venicefiles.py - every RealityEngine ("venice") file in the IRIX collection, by version, with every
product and patch that carries it.  So "which releases and boards run this file, and which patches
change it?" is a lookup here, not a new search of the collection each time.

    python -I tools/re/venicefiles.py build      the map: OUT/inventory.json and OUT/SUMMARY.md, from
                                                 the catalogue only (16 s)
    python -I tools/re/venicefiles.py show REGEX  every version and place of the paths REGEX matches
    python -I tools/re/venicefiles.py extract [--kind KIND ...] [--path REGEX]
                                                 those files' versions out of the collection,
                                                 each checked against the .idb's size and sum, into
                                                 OUT/files/<sha256[:12]>/<name>; OUT/extracted.json
    python -I tools/re/venicefiles.py kernel     every extracted kernel driver (venice.a) against the
                                                 code sys/irixcur.asm's layouts were read from:
                                                 OUT/KERNEL.md
    (--db build/irixsw.db, --out build/re/venice: the defaults, under the checkout this file is in)

Why: Ty, 2026-11-29 ("It would be worth finding *everything* related to venice across all
supported systems and IRIX versions rather than having to check each time"), after the cursor's
kernel layouts (sys/irixcur.asm) had been checked against each RE driver patch by hand.

Which files:
  - every .idb line whose mach() names GFXBOARD=VENICE: SGI's own tag for a file inst installs only
    on a RealityEngine system (the microcode, video formats, Xilinx bitstreams, GL libraries, the X
    server, gfx tools, diags, RE-only demo data), alone or with other boards' tags;
  - every line whose path or source path names the RE (NAMED): the kernel driver, tagged by CPUBOARD
    instead, its headers and master.d entry, examples, which install on every system.
"venice" is SGI's name for the family: the RealityEngine and VTX on the Power Series and the Crimson
(the MPG), RealityEngine2 and VTX on Onyx and Challenge (the FCG).  SUBGR and CPUBOARD in mach() tell
the boards apart; the GL libraries are per board under usr/gfx/arch (IP17REC, IP19REV, IP21RET,
IP25RES and their 32 / 64 forms).

A version is a path's distinct (size, sum): the .idb's own size and BSD checksum (sum -r).  Each lists
its places: product, version number, release, subsystem, mach() (and the product's sha1 and .idb
line, for extract).  The release is what the product's description names (eoe, eoe1, gl_dev: ", 5.3",
", 6.5.13m"; a patch: "for IRIX 6.2"); other products take the release of the eoe or eoe1 nearest
their version number (x_eoe's and dev's descriptions name the X and compiler versions); a patch that
names none, its number's range (docs/irix-software.md).  The microcode's own survey, with its
command-table comparisons, is build/re/ucode_versions/REPORT.md (2026-11-27); extract's reading of
image archives follows that survey's extract.py.

The catalogue (tools/irixsw, build/irixsw.db) is the collection as last scanned: run `irixsw.py scan`
after adding to it, then build again.
"""
import argparse, bisect, collections, hashlib, io, json, os, re, sqlite3, struct, sys, zlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import ROOT

NAMED = re.compile(r'(?i:venice|realityengine)|(^|/)fcg[^/]*$|/(RE|RE2|RES|RET|REV|VENICE)/'
                   r'|IP\d+REV?(/|$)')
TAG = 'GFXBOARD=VENICE'

KINDS = [                                            # (name, path regex), first match wins
    ('kernel',        r'^(usr/cpu/sysgen|usr/sysgen|var/sysgen)/'),
    ('man pages',     r'/(catman|man)/'),
    ('video formats', r'/vof/'),
    ('FPGA',          r'/xilinx/'),
    ('microcode',     r'\.u$'),
    ('headers',       r'^usr/include/'),
    ('X server',      r'(^|/)X11/|/Xsgi$'),
    ('GL libraries',  r'^usr/gfx/arch/[^/]+/[^/]+\.so'),
    ('libraries',     r'(^|/)lib(32|64)?/[^/]+\.(so|a)(\.[0-9]+)?$|^var/arch/'),
    ('gfx files',     r'^usr/gfx/'),
    ('diags',         r'(^|/)diags/'),
    ('demos',         r'^usr/demos/'),
    ('examples',      r'4Dgifts|/examples/'),
    ('programs',      r'^(usr/)?(s?bin|etc|lib)/'),
    ('other',         r''),
]
KIND_RX = [(n, re.compile(r)) for n, r in KINDS]

PATCH_RANGES = ((1011000000, 1012000000, '5.2'), (1021000000, 1030000000, '5.3'),
                (1101000000, 1130000000, '6.0.x'), (1222000000, 1230000000, '6.1'),
                (1232000000, 1240000000, '6.2'), (1253000000, 1254000000, '6.3'),
                (1259000000, 1260000000, '6.3'), (1263000000, 1264000000, '6.4'),
                (1269000000, 1270000000, '6.2-6.4'), (1279999000, 1280000000, '6.2-6.5'))

def kind(path):
    return next(n for n, r in KIND_RX if r.search(path))

def attr(line, k):
    m = re.search(r'(?:^|\s)' + k + r'\(([^)]*)\)', line)
    return m.group(1) if m else None

def boards(mach):
    b = sorted(set(re.findall(r'(?:SUBGR|CPUBOARD)=(\w+)', mach or '')))
    return ' '.join(b) or 'any'

def release_key(r):
    """Releases in order: 4.0.5F < 5.3 < 6.5 < 6.5.2m < 6.5.10f (numbers, then the letters)."""
    m = re.match(r'(\d+)\.(\d+)(?:\.(\d+))?(?:\.(\d+))?([A-Za-z]*)', r or '')
    if not m:
        return (99, 0, 0, 0, r or '')
    return tuple(int(x or 0) for x in m.groups()[:4]) + (m.group(5),)

# ── build ────────────────────────────────────────────────────────────────────────────────────────

def load(db_path):
    db = sqlite3.connect('file:%s?mode=ro' % db_path, uri=True)
    info = {}
    for name, ver, desc, sha1 in db.execute('select name, version, desc, sha1 from products'):
        info[sha1] = (name, ver, desc or '')
    ref = {}                                         # the releases eoe, eoe1 and gl_dev name
    for name, ver, desc in info.values():
        if name in ('eoe', 'eoe1', 'gl_dev'):
            m = re.search(r',\s*(\d\.\d(?:\.\d+)*[A-Za-z]*)', desc)
            if m:
                ref[ver] = m.group(1)
    refv = sorted(ref)

    def release(name, ver, desc):
        m = re.search(r'\bIRIX\s+(\d\.\d(?:\.\d+)*[A-Za-z]*)', desc)
        if m:
            return m.group(1)
        if ver in ref:
            return ref[ver]
        if name.startswith('patchSG'):
            for lo, hi, r in PATCH_RANGES:
                if lo <= ver < hi:
                    return r
            return '?'
        i = bisect.bisect_left(refv, ver)
        near = refv[max(0, i - 1):i + 1]
        if not near:
            return '?'
        v = min(near, key=lambda v: abs(v - ver))
        return ref[v] if abs(v - ver) < 1000000 else '?'

    files = collections.defaultdict(lambda: collections.defaultdict(list))
    for sha1, blob in db.execute('select sha1, data from idbs'):
        if sha1 not in info:
            continue
        name, ver, desc = info[sha1]
        rel = None
        for line in zlib.decompress(blob).decode('latin-1').splitlines():
            f = line.split()
            if len(f) < 7 or f[0] not in ('f', 'l', 'd'):
                continue
            mach = attr(line, 'mach')
            tagged = mach is not None and TAG in mach
            if not tagged and not (NAMED.search(f[4]) or NAMED.search(f[5])):
                continue
            if rel is None:
                rel = release(name, ver, desc)
            sub = next((x for x in f[6:] if x.count('.') == 2 and '(' not in x), None)
            key = (f[0], attr(line, 'size'), attr(line, 'sum')) if f[0] == 'f' else \
                  (f[0], None, attr(line, 'symval'))
            files[f[4]][key].append({'product': name, 'version': ver, 'release': rel, 'sub': sub,
                                     'mach': mach, 'tagged': tagged, 'src': f[5], 'sha1': sha1,
                                     'line': line})
    return files

def build(a):
    files = load(a.db)
    inv = []
    for path in sorted(files):
        vers = []
        for (typ, size, sm), places in files[path].items():
            seen, uniq = set(), []
            for p in sorted(places, key=lambda p: (p['version'], p['product'])):
                k = (p['product'], p['version'], p['sub'], p['mach'])
                if k not in seen:
                    seen.add(k)
                    uniq.append(p)
            vers.append({'type': typ, 'size': int(size) if size else None, 'sum': sm,
                         'first': min(p['version'] for p in uniq), 'places': uniq})
        vers.sort(key=lambda v: v['first'])
        inv.append({'path': path, 'kind': kind(path), 'versions': vers})
    os.makedirs(a.out, exist_ok=True)
    with open(os.path.join(a.out, 'inventory.json'), 'w', encoding='utf-8') as fp:
        json.dump(inv, fp, indent=1)
    with open(os.path.join(a.out, 'SUMMARY.md'), 'w', encoding='utf-8', newline='\n') as fp:
        summary(inv, fp)
    print('%d paths, %d versions: %s' % (len(inv), sum(len(e['versions']) for e in inv),
                                         os.path.join(a.out, 'SUMMARY.md')))

def summary(inv, fp):
    w = lambda s='': fp.write(s + '\n')
    w('# The RealityEngine ("venice") files in the IRIX collection')
    w()
    w('Made by tools/re/venicefiles.py from build/irixsw.db (the catalogue).  A version is a path\'s')
    w('distinct (size, sum) from the .idb; bytes count each version once.  inventory.json has every')
    w('version\'s places; `venicefiles.py show REGEX` prints them.')
    w()
    kinds = collections.OrderedDict((n, [0, 0, 0, set(), set()]) for n, _ in KINDS)
    rels = collections.defaultdict(set)
    for e in inv:
        c = kinds[e['kind']]
        c[0] += 1
        c[1] += len(e['versions'])
        for v in e['versions']:
            c[2] += v['size'] or 0
            for p in v['places']:
                c[3].add(p['release'])
                c[4].update(boards(p['mach']).split())
                rels[p['release']].add(e['path'])
    w('## By kind')
    w()
    w('| kind | paths | versions | bytes | releases | boards (SUBGR / CPUBOARD) |')
    w('|---|---:|---:|---:|---|---|')
    for n, (np_, nv, nb, rs, bs) in kinds.items():
        if np_:
            rs = sorted(rs, key=release_key)
            w('| %s | %d | %d | %s | %s .. %s (%d) | %s |' % (n, np_, nv, format(nb, ','), rs[0], rs[-1],
                                                           len(rs), ' '.join(sorted(bs))))
    w()
    first = collections.Counter()
    for e in inv:
        for v in e['versions']:
            first[min(v['places'], key=lambda p: p['version'])['release']] += 1
    w('## By release')
    w()
    w('Paths the release\'s products and patches carry, and versions seen there first (new or changed).')
    w()
    w('| release | paths | versions first seen |')
    w('|---|---:|---:|')
    for r in sorted(rels, key=release_key):
        w('| %s | %d | %d |' % (r, len(rels[r]), first[r]))
    w()
    w('## The kernel driver and its files')
    w()
    for e in inv:
        if e['kind'] != 'kernel':
            continue
        w('- `%s`: %d versions' % (e['path'], len(e['versions'])))
        for v in e['versions']:
            where = sorted({'%s %s' % (p['product'], p['release']) for p in v['places']},
                           key=lambda s: release_key(s.split()[-1]))
            w('  - %s bytes, sum %s: %s' % (format(v['size'] or 0, ','), v['sum'],
                                            ', '.join(where[:12]) + (' ...' if len(where) > 12 else '')))
    w()

def show(a):
    inv = json.load(open(os.path.join(a.out, 'inventory.json'), encoding='utf-8'))
    rx = re.compile(a.regex)
    for e in inv:
        if not rx.search(e['path']):
            continue
        print('%s  [%s]' % (e['path'], e['kind']))
        for v in e['versions']:
            print('  %s %s bytes, sum %s' % (v['type'], format(v['size'] or 0, ','), v['sum']))
            for p in v['places']:
                print('    %-16s %10d %-8s %-36s %s' % (p['product'], p['version'], p['release'],
                                                       p['sub'] or '', p['mach'] or ''))

# ── extract ──────────────────────────────────────────────────────────────────────────────────────
# An image archive (eoe1.sw, patchSG0000918.eoe1_sw ...) is a header and then one record per 'f'
# line of the .idb naming that image, in the .idb's order: a 2-byte big-endian path length, the
# path, then a compress(1) stream of cmpsize bytes, or size raw bytes when cmpsize is absent or 0.
# So a record's offset is the first record's (found in the archive's head) plus the records before
# it (6.3 and later also give it as off()).

def bsd_sum(d):
    c = 0
    for b in d:
        c = (c >> 1) + ((c & 1) << 15)
        c = (c + b) & 0xffff
    return c

def image_of(line):
    """eoe1.sw.unix -> sw (archive eoe1.sw); patchSG0000918.eoe1_sw.unix -> eoe1_sw."""
    sub = next(x for x in line.split()[6:] if x.count('.') == 2 and '(' not in x)
    return sub.split('.')[1]

def extract(a):
    sys.path.insert(0, os.path.join(ROOT, 'tools', 'irixsw'))
    import media
    inv = json.load(open(os.path.join(a.out, 'inventory.json'), encoding='utf-8'))
    rx = re.compile(a.path) if a.path else None
    done_path = os.path.join(a.out, 'extracted.json')
    done = json.load(open(done_path, encoding='utf-8')) if os.path.exists(done_path) else []
    have = {(d['path'], d['size'], d['sum']) for d in done if d.get('sha256')}
    # the versions to take, each from the product that can give the most of them
    todo = []
    for e in inv:
        if e['kind'] not in a.kind or (rx and not rx.search(e['path'])):
            continue
        for v in e['versions']:
            if v['type'] == 'f' and (e['path'], v['size'], v['sum']) not in have:
                todo.append((e, v))
    freq = collections.Counter(p['sha1'] for e, v in todo for p in {p['sha1']: p for p in v['places']}.values())
    want = collections.defaultdict(dict)             # product sha1 -> {.idb line: (entry, version, place)}
    for e, v in todo:
        p = max(v['places'], key=lambda p: (freq[p['sha1']], -p['version']))
        want[p['sha1']][p['line']] = (e, v, p)
    print('%d versions to extract from %d products' % (len(todo), len(want)))
    db = sqlite3.connect('file:%s?mode=ro' % a.db, uri=True)
    store_dir = os.path.join(a.out, 'files')
    jobs = collections.defaultdict(list)             # top -> [(archive loc, sha1, copy loc, lines)]
    for sha1, lines in want.items():
        idb = zlib.decompress(db.execute('select data from idbs where sha1 = ?', (sha1,)).fetchone()[0])
        flines = [l for l in idb.decode('latin-1').splitlines()
                  if l.split() and l.split()[0] == 'f' and len(l.split()) >= 7]
        byimg = collections.defaultdict(list)
        for l in flines:
            try:
                byimg[image_of(l)].append(l)
            except StopIteration:
                pass
        imgs = {img: ls for img, ls in byimg.items() if set(ls) & set(lines)}
        copies = db.execute('select id, top, loc, members from products where sha1 = ?', (sha1,)).fetchall()
        for rid, top, loc, members in sorted(copies, key=lambda c: (c[2].count('!'), len(c[2]))):
            names = [m for m, _ in json.loads(members)]
            arch = {img: next((m for m in names if m.endswith('.' + img)), None) for img in imgs}
            if all(arch.values()):
                break
        d = loc.rsplit('/', 1)[0]
        for img, ls in imgs.items():
            if arch[img] is None:
                print('NO ARCHIVE for image %s at %s' % (img, loc))
                continue
            jobs[top].append((d + '/' + arch[img], sha1, loc, ls))
    results = list(done)

    def store(data, name):
        h = hashlib.sha256(data).hexdigest()
        p = os.path.join(store_dir, h[:12], name)
        if not os.path.exists(p):
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, 'wb') as f:
                f.write(data)
        return h

    def handle(ent, job):
        aloc, sha1, loc, lines = job
        with ent.open() as f:
            head = f.read(256)
        first = lines[0].split()[4]
        i = head.find(first.encode())
        if i < 2:
            print('ERROR %s: first record %s not in the head' % (aloc, first))
            return
        off, recs = i - 2, []
        for l in lines:
            path = l.split()[4]
            size, cs = int(attr(l, 'size')), int(attr(l, 'cmpsize') or 0)
            n = cs if cs else size
            if l in want[sha1]:
                recs.append((off, path, n, bool(cs), l))
            off += 2 + len(path) + n
        f = ent.open()
        pos = 0
        try:
            for o, path, n, cmp_, l in recs:
                if ent.seekable:
                    f.seek(o)
                else:
                    while pos < o:
                        k = len(f.read(min(1 << 20, o - pos)))
                        if not k:
                            raise IOError('short archive')
                        pos += k
                hdr = f.read(2 + len(path))
                body = f.read(n)
                pos = o + len(hdr) + len(body)
                e, v, p = want[sha1][l]
                rec = {'path': path, 'size': v['size'], 'sum': v['sum'], 'product': p['product'],
                       'version': p['version'], 'release': p['release'], 'copy': loc, 'archive': aloc}
                err = None
                if hdr[2:] != path.encode():
                    err = 'no record at %d' % o
                else:
                    data = media._decompress(io.BytesIO(body), 'compress').read() if cmp_ else body
                    if len(data) != v['size']:
                        err = 'size %d, not %d' % (len(data), v['size'])
                    elif v['sum'] is not None and bsd_sum(data) != int(v['sum']):
                        err = 'sum %d, not %s' % (bsd_sum(data), v['sum'])
                if err:
                    rec['error'] = err
                    print('  ERROR %s %s: %s' % (p['product'], path, err))
                else:
                    rec['sha256'] = store(data, path.rsplit('/', 1)[-1])
                results.append(rec)
        finally:
            f.close()
        print('%-20s %4d files from %s' % (os.path.basename(aloc), len(recs), aloc))
        sys.stdout.flush()

    for top, tj in jobs.items():
        bylocs = collections.defaultdict(list)
        for j in tj:
            bylocs[j[0]].append(j)
        if '!' not in next(iter(bylocs)):
            for aloc, js in bylocs.items():
                ent = media.file_entry(aloc)
                for j in js:
                    handle(ent, j)
        else:
            prefixes = {l[:m.start()] for l in bylocs for m in re.finditer('!', l)}
            got = set()

            def walk(it):
                for ent in it:
                    if ent.loc in bylocs:
                        for j in bylocs[ent.loc]:
                            handle(ent, j)
                        got.add(ent.loc)
                    elif ent.loc in prefixes:
                        _, sub = media.open_container(ent)
                        if sub is not None:
                            walk(sub)
                    if got >= set(bylocs):
                        return
            try:
                _, it = media.open_container(media.file_entry(top))
                walk(it)
            except Exception as ex:
                print('ERROR reading %s: %s' % (top, ex))
            for l in bylocs:
                if l not in got:
                    print('MISSING archive', l)
        with open(done_path, 'w', encoding='utf-8') as fp:
            json.dump(results, fp, indent=1)
    with open(done_path, 'w', encoding='utf-8') as fp:
        json.dump(results, fp, indent=1)
    ok = [r for r in results if 'sha256' in r]
    print('%d versions extracted (%d files), %d errors' % (len(ok), len({r['sha256'] for r in ok}),
                                                          len(results) - len(ok)))

# ── kernel: the driver versions against sys/irixcur.asm's layouts ──────────────────────────────
# Each layout was read from one kernel (sys/irixcur.asm's header).  A driver version has a layout's
# code when every block below is in its archive word for word but for the fields the link fills in:
# a jal's target, and an immediate that is 0 in the archive's .o (a %hi, %lo or %gp_rel relocation)
# where the instruction is a lui, or its base register is $gp or one such a lui loaded.  A struct
# offset that moved would differ with both immediates nonzero, so it isn't taken for a link field.

LAYOUTS = (                                           # (the kernels: in build/, beside the catalogue)
    ('5.3', 're918/unix', (                           # IRIX 5.3's IP5 kernel (the 4D/480's /unix)
        ('the position stored (VenPositionCursor)', 0x80137230, 0x801372B0, 0x80137290),
        ('the retrace: formula and load', 0x80140760, 0x80140960, 0x80140820))),
    ('6.2', 'ip17/ida62/unix62', (                    # IRIX 6.2's IP17 kernel (the 6.2 CD's /unix)
        ('the position stored', 0x80178AE4, 0x80178B4C, 0x80178B04),
        ('the retrace: pointers', 0x80184014, 0x80184068, 0x80184038),
        ('the retrace: +0x588 test, +0x61C', 0x801848D8, 0x80184908, 0x801848E4),
        ('the retrace: formula and load', 0x80184B0C, 0x80184CB8, 0x80184B0C),
        ('the setup: register pointers', 0x80185F2C, 0x80185FB4, 0x80185F2C))),
)

def kernel_words(path):
    k = open(path, 'rb').read()
    secs = []
    if k[:4] == b'\x7fELF':
        phoff, = struct.unpack_from('>I', k, 28)
        phentsize, phnum = struct.unpack_from('>HH', k, 42)
        for i in range(phnum):
            t, off, va, pa, fsz = struct.unpack_from('>5I', k, phoff + i * phentsize)
            if t == 1:
                secs.append((va, fsz, off))
    else:                                            # ECOFF: the section headers
        nscns, = struct.unpack_from('>H', k, 2)
        opthdr, = struct.unpack_from('>H', k, 16)
        for i in range(nscns):
            o = 20 + opthdr + 40 * i
            paddr, vaddr, size, scnptr = struct.unpack_from('>4I', k, o + 8)
            if scnptr:
                secs.append((vaddr, size, scnptr))

    def kw(va):
        for v, sz, p in secs:
            if v <= va < v + sz:
                return struct.unpack_from('>I', k, p + va - v)[0]
        raise KeyError(hex(va))
    return kw

def has_layout(arc, kw, blocks):
    """(True, '') when every block is in the archive but for link fields; else (False, why)."""
    for title, s, e, anchor in blocks:
        piece = b''.join(struct.pack('>I', kw(anchor + 4 * i)) for i in range(8))
        a = arc.find(piece)
        if a < 0:
            return False, title + ': not there'
        if arc.find(piece, a + 1) >= 0:
            return False, title + ': twice'
        base = a - (anchor - s)
        hi = {28}                                    # $gp, and the registers a relocated lui loads
        for va in range(s, e, 4):
            x = kw(va)
            y, = struct.unpack_from('>I', arc, base + va - s)
            if x == y:
                continue
            op, rs, rt = x >> 26, (x >> 21) & 31, (x >> 16) & 31
            if op == 3 and y >> 26 == 3:
                continue                             # jal: the target
            if (x ^ y) >> 16 == 0 and y & 0xffff == 0 and (op == 15 or (op not in (0, 2, 3) and rs in hi)):
                if op == 15:
                    hi.add(rt)
                continue
            return False, '%s: %08x is %08x' % (title, va, y)
    return True, ''

def obj_format(arc):
    """The archive's object files: ECOFF (magic 0x0160, MIPSEB: 5.x and 6.1's), ELF32 or ELF64."""
    kinds, o = set(), 8
    while arc[:8] == b'!<arch>\n' and o + 60 <= len(arc):
        size = int(arc[o + 48:o + 58].split()[0])
        m = arc[o + 60:o + 65]
        if m[:4] == b'\x7fELF':
            kinds.add('ELF32' if m[4] == 1 else 'ELF64')
        elif m[:2] in (b'\x01\x60', b'\x01\x62'):
            kinds.add('ECOFF')
        o += 60 + size + (size & 1)
    return '/'.join(sorted(kinds)) or '?'

def kernel(a):
    inv = json.load(open(os.path.join(a.out, 'inventory.json'), encoding='utf-8'))
    ex = json.load(open(os.path.join(a.out, 'extracted.json'), encoding='utf-8'))
    got = {(r['path'], r['size'], r['sum']): r['sha256'] for r in ex if 'sha256' in r}
    refs = [(n, kernel_words(os.path.join(os.path.dirname(os.path.abspath(a.db)), p)), b)
            for n, p, b in LAYOUTS]
    rows = []
    for e in inv:
        if not re.search(r'sysgen/IP\d+boot/venice\.a$', e['path']):
            continue
        for v in e['versions']:
            h = got.get((e['path'], v['size'], v['sum']))
            rels = sorted({p['release'] for p in v['places']}, key=release_key)
            prods = sorted({p['product'] for p in v['places'] if p['product'].startswith('patchSG')})
            if h is None:
                rows.append((e['path'], rels, prods, v['size'], None, 'not extracted'))
                continue
            arc = open(os.path.join(a.out, 'files', h[:12], 'venice.a'), 'rb').read()
            cls = obj_format(arc)
            found = [n for n, kw, blocks in refs if has_layout(arc, kw, blocks)[0]]
            rows.append((e['path'], rels, prods, v['size'], cls, ', '.join(found) or '-'))
    out = os.path.join(a.out, 'KERNEL.md')
    with open(out, 'w', encoding='utf-8', newline='\n') as fp:
        fp.write('# The RealityEngine kernel driver against sys/irixcur.asm\'s layouts\n\n')
        fp.write('Made by tools/re/venicefiles.py kernel: each version of usr/cpu/sysgen/IPnnboot/venice.a\n'
                 'in the collection; "layout" names the irixcur layout whose code it has word for word\n'
                 '(but for link fields), "-" none.\n\n')
        fp.write('| board | releases | patches | bytes | objects | layout |\n|---|---|---|---:|---|---|\n')
        for path, rels, prods, size, cls, lay in sorted(rows, key=lambda r: (r[0], release_key(r[1][0]), r[3])):
            board = re.search(r'(IP\d+)boot', path).group(1)
            fp.write('| %s | %s | %s | %s | %s | %s |\n' % (board, ' '.join(rels), ' '.join(p[7:] for p in prods),
                                                          format(size or 0, ','), cls or '', lay))
    n = collections.Counter(r[5] for r in rows)
    print('%d driver versions: %s -> %s' % (len(rows), dict(n), out))

def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--db', default=os.path.join(ROOT, 'build', 'irixsw.db'))
    ap.add_argument('--out', default=os.path.join(ROOT, 'build', 're', 'venice'))
    sp = ap.add_subparsers(dest='cmd', required=True)
    sp.add_parser('build')
    s = sp.add_parser('show')
    s.add_argument('regex')
    x = sp.add_parser('extract')
    x.add_argument('--kind', action='append', choices=[n for n, _ in KINDS])
    x.add_argument('--path')
    sp.add_parser('kernel')
    a = ap.parse_args()
    if a.cmd == 'extract' and not a.kind:
        a.kind = ['kernel']
    {'build': build, 'show': show, 'extract': extract, 'kernel': kernel}[a.cmd](a)

if __name__ == '__main__':
    main()
