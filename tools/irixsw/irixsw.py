"""
irixsw.py - catalogue a collection of IRIX software and work out what will install where

    python tools/irixsw/irixsw.py [--db FILE] COMMAND ...

    scan PATH...           find every inst product in directories, CD images and archives
                           (nested to any depth) and record it; unchanged sources are skipped
                           on a rescan.  --skip GLOB (repeatable), --rescan, --no-idb
    list [REGEX]           products by name: versions, dates, descriptions, how many copies
    show NAME[@VERSION]    one product: images, subsystems, rules, where its copies are
    which REGEX            the products whose files (from their .idb) match a path
    hwvars                 the hardware variables and values the products' rules test
    compilers TARGET       the compiler products of the collection, newest first, and whether
                           each will install on TARGET (prerequisites checked against what TARGET
                           has installed, or what the collection can add without changing IRIX),
                           then the compiler phases (cfe, fec, mfef77, be.so...) and who ships them
    patches TARGET         the newest patches that apply to TARGET's installed software (bases,
                           supersession, incompatibilities, files another installed product owns);
                           --out writes them as a fetch list
    runcheck TARGET SPEC.. will the products' programs run on TARGET: their DSOs, interface
                           versions, symbols and instruction set against TARGET's libraries
    report TARGET --out D  compilers.txt, patches.txt and patches.specs in D
    fetch --out DIR SPEC.. copy products into one distribution directory DIR, from wherever
                           their copies are
    parse FILE...          parse product description files directly (format checks)

TARGET is the output of `versions -n` from the IRIX system (--versions FILE), plus its
hardware: --hinv FILE (`hinv` output) and/or --hw VAR=VALUE,... (CPUBOARD, CPUARCH, GFXBOARD,
SUBGR, MODE), plus --assume SPEC (repeatable): products, subsystems (PROD.IMAGE.SUB@VERSION) or
patches taken as installed, to check a plan before carrying it out.  A SPEC is NAME,
NAME@VERSION, #ID or @FILE (one per line, # comments; tools/irixsw/plans/ has checked ones).
docs/irix-software.md describes the process this serves.

The catalogue is SQLite (default build/irixsw.db).  It keeps each product description file's
bytes, so a better parser never needs a rescan; queries parse them as they go.
"""
import argparse
import collections
import fnmatch
import hashlib
import io
import json
import os
import re
import sqlite3
import sys
import time
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media
import pd

DEFAULT_DB = 'build/irixsw.db'
MAX_PD = 4 << 20                # product descriptions are a few KB; anything bigger isn't one
MAX_IDB = 64 << 20
SNIFF_MIN = 1 << 20             # files this big with no telling extension get their head read
DIST_EXT = re.compile(r'\.(idb|sw\d*|man|books|hdr|src|data|demo|lib\d*|dat|gifts|eoe_\w+)$', re.I)

SCHEMA = """
create table if not exists sources(top text primary key, size integer, mtime real,
    scanned real, products integer, error text);
create table if not exists products(id integer primary key, top text, loc text, dir text,
    name text, version integer, desc text, date integer, header text, level integer,
    sha1 text, raw blob, members text);
create index if not exists products_name on products(name);
create index if not exists products_sha1 on products(sha1);
create index if not exists products_top on products(top);
create table if not exists idbs(sha1 text primary key, data blob);
create table if not exists errors(top text, loc text, error text);
"""

# ---------------------------------------------------------------- the catalogue

class Catalog:
    def __init__(self, path):
        d = os.path.dirname(path)
        if d:
            os.makedirs(d, exist_ok=True)
        self.db = sqlite3.connect(path, timeout=60)
        self.db.execute('pragma journal_mode=wal')          # queries can run while a scan writes
        self.db.executescript(SCHEMA)
        self._parsed = {}

    def source_unchanged(self, top, size, mtime):
        """Seen before, same size and time, and read without errors (a source with errors, its
        own or inside it, is read again: a newer irixsw may get further)."""
        r = self.db.execute('select size, mtime, error from sources where top = ?', (top,)).fetchone()
        if r is None or r[0] != size or abs((r[1] or 0) - mtime) >= 2 or r[2]:
            return False
        return not self.db.execute('select 1 from errors where top = ? limit 1', (top,)).fetchone()

    def forget(self, top):
        """Before a source is read again: drop what it gave, and its record, so a scan stopped
        half-way through it reads it again next time."""
        self.db.execute('delete from products where top = ?', (top,))
        self.db.execute('delete from errors where top = ?', (top,))
        self.db.execute('delete from sources where top = ?', (top,))
        self.db.commit()

    def add_source(self, top, size, mtime, n, error=None):
        self.db.execute('insert or replace into sources values (?, ?, ?, ?, ?, ?)',
                        (top, size, mtime, time.time(), n, error))

    def add_product(self, top, loc, raw, p, members, idb):
        sha1 = hashlib.sha1(raw).hexdigest()
        d = loc.rsplit('/', 1)[0]
        self.db.execute('insert into products(top, loc, dir, name, version, desc, date, header, '
                        'level, sha1, raw, members) values (?,?,?,?,?,?,?,?,?,?,?,?)',
                        (top, loc, d, p['name'], pd.version(p), p['desc'], p['date'], p['header'],
                         p['level'], sha1, zlib.compress(raw), json.dumps(members)))
        if idb is not None:
            self.db.execute('insert or ignore into idbs values (?, ?)', (sha1, zlib.compress(idb)))

    def add_error(self, top, loc, err):
        self.db.execute('insert into errors values (?, ?, ?)', (top, loc, str(err)[:500]))

    def commit(self):
        self.db.commit()

    def rows(self, where='1', args=()):
        return self.db.execute('select id, top, loc, name, version, desc, date, header, level, sha1, '
                               'members from products where ' + where + ' order by name, version',
                               args).fetchall()

    def parsed(self, sha1):
        p = self._parsed.get(sha1)
        if p is None:
            raw = self.db.execute('select raw from products where sha1 = ? limit 1', (sha1,)).fetchone()[0]
            p = self._parsed[sha1] = pd.parse(zlib.decompress(raw))
        return p

    def distinct(self, where='1', args=()):
        """One record per distinct product description (by content), with all its locations."""
        out = collections.OrderedDict()
        for r in self.rows(where, args):
            rid, top, loc, name, ver, desc, date, hdr, lvl, sha1, members = r
            e = out.get(sha1)
            if e is None:
                e = out[sha1] = {'name': name, 'version': ver, 'desc': desc, 'date': date,
                                 'header': hdr, 'sha1': sha1, 'locs': []}
            e['locs'].append((rid, loc, json.loads(members)))
        return list(out.values())

# ---------------------------------------------------------------- scanning

class Scanner:
    def __init__(self, cat, skip=(), rescan=False, idb=True, verbose=False):
        self.cat, self.skip, self.rescan, self.idb, self.verbose = cat, skip, rescan, idb, verbose
        self.nprod = 0
        self.t0 = self.beat = time.time()
        # a scan that was killed leaves its temporary copies (decompressed images: up to 16 GB)
        import tempfile
        tmpdir = tempfile.gettempdir()
        for n in os.listdir(tmpdir):
            p = os.path.join(tmpdir, n)
            try:
                if n.startswith('irixsw_') and time.time() - os.path.getmtime(p) > 3600:
                    os.unlink(p)
            except OSError:
                pass

    def skipped(self, path):
        return any(fnmatch.fnmatch(path, g) or fnmatch.fnmatch(path.rsplit('/', 1)[-1], g)
                   for g in self.skip)

    def log(self, msg):
        print('[%6.0fs] %s' % (time.time() - self.t0, msg), flush=True)

    # -- roots

    def scan_root(self, root):
        root = root.replace('\\', '/')
        # keep a drive's root a root: "I:/" (not "I:", which is the drive's current directory)
        root = root[:2] + '/' if re.match(r'^[A-Za-z]:/*$', root) else root.rstrip('/')
        if os.path.isfile(root):
            self.scan_top(media.file_entry(root))
            return
        ndirs = 0
        for d, files in media.list_dir(root, skip=self.skipped):
            ndirs += 1
            if ndirs % 500 == 0:
                self.log('%d directories, %d products so far; at %s' % (ndirs, self.nprod, d))
            names = {e.name for e in files}
            for e in files:
                if self.skipped(e.loc):
                    continue
                if is_pd_candidate(e.name, e.size) and e.name + '.idb' in names:
                    self.scan_loose_product(e, files)
                elif self.container_candidate(e):
                    self.scan_top(e)
            self.cat.commit()

    def container_candidate(self, e):
        n = e.name.lower()
        if DIST_EXT.search(n):
            return False
        if n.endswith(media.ARCHIVE_EXT + media.IMAGE_EXT) or n.endswith(('.tar.gz', '.tar.bz2', '.tar.z', '.tar.xz')):
            return True
        return e.size is not None and e.size >= SNIFF_MIN and '.' not in n[-6:]

    def scan_loose_product(self, e, siblings):
        top = e.loc
        if not self.rescan and self.cat.source_unchanged(top, e.size, e.mtime):
            return
        self.cat.forget(top)
        n = 0
        try:
            raw = e.read(MAX_PD + 1)
            p = pd.parse(raw)
            members = [[s.name, s.size] for s in siblings if s.name.startswith(e.name + '.')]
            idb = None
            if self.idb:
                ie = next((s for s in siblings if s.name == e.name + '.idb'), None)
                if ie is not None and ie.size <= MAX_IDB:
                    idb = ie.read()
            self.cat.add_product(top, e.loc, raw, p, [[e.name, e.size]] + members, idb)
            n = 1
            self.nprod += 1
            self.cat.add_source(top, e.size, e.mtime, 1)
        except Exception as ex:
            self.cat.add_error(top, e.loc, ex)
            self.cat.add_source(top, e.size, e.mtime, 0, str(ex)[:200])
        return n

    def scan_top(self, e):
        """A container file at the top level (not inside another container)."""
        top = e.loc
        if not self.rescan and self.cat.source_unchanged(top, e.size, e.mtime):
            return
        self.cat.forget(top)
        before = self.nprod
        t = time.time()
        err = None
        if (e.size or 0) >= 200 << 20:
            self.log('%s (%d MB) ...' % (top, e.size >> 20))
        self.beat = time.time()
        try:
            kind, it = media.open_container(e)
            if kind is None:
                self.cat.add_source(top, e.size, e.mtime, 0)
                return
            self.scan_entries(top, it, 1)
        except Exception as ex:
            err = '%s: %s' % (type(ex).__name__, ex)
            self.cat.add_error(top, top, err)
        n = self.nprod - before
        self.cat.add_source(top, e.size, e.mtime, n, err)
        self.cat.commit()
        if n or err or self.verbose or time.time() - t > 30:
            self.log('%s: %d products%s (%.0f s)' % (top, n, ' - ERROR ' + err if err else '', time.time() - t))

    def scan_entries(self, top, entries, depth):
        """Every Entry of one container.  Product descriptions and .idb files are read as they go
        past (a tar stream can't come back); nested containers are scanned in place."""
        pds = {}                                     # dir -> {name: (raw, Entry)}
        idbs = {}                                    # dir -> {name: bytes}
        listing = collections.defaultdict(list)      # dir -> [(name, size)]
        for e in entries:
            if time.time() - self.beat > 60:
                self.beat = time.time()
                self.log('  ... %s' % short_loc(e.loc, 150))
            d, name = e.loc.rsplit('/', 1)
            listing[d].append((name, e.size))
            low = name.lower()
            # a small member of a stream: read it once, so everything below can open it again
            if not e.seekable and (e.size or 0) <= (MAX_IDB if low.endswith('.idb') else MAX_PD):
                data = e.read()
                e = media.Entry(e.loc, e.name, len(data), e.mtime,
                                (lambda data=data: io.BytesIO(data)), True)
            if is_pd_candidate(name, e.size):
                raw = e.read(MAX_PD + 1)
                # (an installed system's /var/inst records start pd001 too, in another layout)
                if raw[:5] == b'pd001' and '/var/inst/' not in e.loc:
                    pds.setdefault(d, {})[name] = raw
                    continue
            if self.idb and low.endswith('.idb') and (e.size or 0) <= MAX_IDB:
                idbs.setdefault(d, {})[name[:-4]] = e.read()
                continue
            if depth < 6 and self.container_candidate(e):
                try:
                    kind, it = media.open_container(e)
                    if kind:
                        self.scan_entries(top, it, depth + 1)
                except Exception as ex:
                    self.cat.add_error(top, e.loc, '%s: %s' % (type(ex).__name__, ex))
        for d, prods in pds.items():
            names = listing[d]
            for name, raw in prods.items():
                loc = d + '/' + name
                try:
                    p = pd.parse(raw)
                except pd.Bad as ex:
                    self.cat.add_error(top, loc, ex)
                    continue
                members = [[n, s] for n, s in names if n == name or n.startswith(name + '.')]
                self.cat.add_product(top, loc, raw, p, members, idbs.get(d, {}).get(name))
                self.nprod += 1

def is_pd_candidate(name, size):
    return '.' not in name and size is not None and 21 <= size <= MAX_PD

# ---------------------------------------------------------------- the target system

class Target:
    """What `versions -n` says is installed, and the hardware."""

    def __init__(self, versions, hinv=None, hw=None):
        self.subs = collections.defaultdict(set)       # product.image.subsystem -> versions
        self.prods = collections.defaultdict(set)
        for line in open(versions, encoding='latin-1'):
            m = re.match(r'^[IRP]\s+(\S+)\s+(\d+)\s', line)
            if not m or not line.startswith('I'):
                continue
            name, ver = m.group(1), int(m.group(2))
            if name.count('.') == 2:
                self.subs[name].add(ver)
            elif '.' not in name:
                self.prods[name].add(ver)
        self.hw = {}
        if hinv:
            self.hw.update(hw_from_hinv(open(hinv, encoding='latin-1').read()))
        for kv in (hw or '').replace(',', ' ').split():
            k, _, v = kv.partition('=')
            self.hw[k.upper()] = v

    def has(self, prod, img, sub, lo, hi):
        if '*' in prod or '?' in prod or '*' in img or '*' in sub:
            pat = re.compile(fnmatch.translate('%s.%s.%s' % (prod, img, sub)))
            return any(pat.match(n) and any(lo <= v <= hi for v in vs) for n, vs in self.subs.items())
        return any(lo <= v <= hi for v in self.subs.get('%s.%s.%s' % (prod, img, sub), ()))

def hw_from_hinv(text):
    hw = {}
    m = re.search(r'\bIP(\d+)\b', text)
    if m:
        hw['CPUBOARD'] = 'IP' + m.group(1)
    m = re.search(r'CPU: MIPS (R\d+)', text)
    if m:
        arch = m.group(1)
        hw['CPUARCH'] = {'R4400': 'R4000', 'R4600': 'R4000', 'R4700': 'R4000'}.get(arch, arch)
    for pat, gfx in ((r'RealityEngine|Reality Engine|VENICE', 'VENICE'), (r'InfiniteReality', 'KONA'),
                     (r'Indy 24-bit|Newport|XL', 'NEWPORT'), (r'Impact', 'MGRAS'), (r'Elan|Express', 'EXPRESS'),
                     (r'Light', 'LIGHT'), (r'O2|CRM', 'CRIME')):
        if re.search(pat, text):
            hw['GFXBOARD'] = gfx
            break
    return hw

# ---------------------------------------------------------------- rules

PATCH = re.compile(r'^patchSG\d+$')
DOCS = re.compile(r'^usr/(share/(catman|man|Insight|doc)|relnotes|catman)/')

def rule_name(r):
    return '%s.%s.%s' % r[:3]

def patch_bases(s):
    """A patch subsystem's bases: the REPLACES rules with a negative low version, which is how a
    patch names what it patches.  -A .. B means base versions A through B: an exact build
    (eoe.hdr.lib -1232792137 .. 1232792137) or a release's range (dev.man.irix_lib -1232792133 ..
    1239999900, which inst applied to DevLibs' 1233356913).  Several rules: any one will do.
    Returned as ordinary rules (product, image, subsystem, A, B)."""
    return [(r[0], r[1], r[2], (1 << 32) - r[3], r[4]) for r in s['replaces'] if r[3] >= 0x80000000]

def update_bases(s, full):
    """An IRIX 6.5-style update's base: the attribute 'b<low> <high>' (MIPSpro 7.4.4m's c_fe.sw.c
    has 'b1278640010 1278640010': it goes on top of 7.4, 1278640010).  INFERRED from the 6.5
    media (with 's' and 'F' beside it, meanings not known); as rules on the same subsystem."""
    out = []
    for a in s['attrs']:
        m = re.match(r'^b(\d+)\s+(\d+)$', a)
        if m:
            prod, img, sub = full.split('.')
            out.append((prod, img, sub, int(m.group(1)), int(m.group(2))))
    return out

def requirements(s, full=None):
    """A subsystem's prerequisite sets, with a patch's base or an update's base folded in:
    (any base) and (any set)."""
    bases = patch_bases(s) + (update_bases(s, full) if full else [])
    if not bases:
        return s['prereq']
    return [[b] + st for b in bases for st in (s['prereq'] or [[]])]

def superseded_patches(s):
    """The earlier patches a patch subsystem replaces: patchSGnnnnnnn.<image>.<subsystem> rules."""
    return {r[0] for r in s['replaces'] if PATCH.match(r[0]) and r[3] < 0x80000000}

def fmt_rule(r):
    lo, hi = r[3], r[4]
    if hi in (pd.MAXV, 1410065407, 0xffffffff):
        rng = '>= %d' % lo if lo else 'any'
    elif lo == hi:
        rng = '= %d' % lo
    else:
        rng = '%d..%d' % (lo, hi)
    return '%s %s' % (rule_name(r), rng)

def is_default(s, hw):
    """A subsystem inst would select by itself: required, or default and (on newer media) its
    D<expression> holds on this hardware (e.g. the 64-bit libraries: DMODE=64bit)."""
    if s['flags'] & 1:
        return True
    if not s['flags'] & 2:
        return False
    if hw:
        try:
            return all(pd.machine(e, hw) for k, e in pd.subsystem_rules(s['attrs']) if k == 'D')
        except pd.Bad:
            return True
    return True

def hw_ok(p, im, s, hw):
    """The product, image and subsystem hardware rules against hw (missing hw: always ok)."""
    if not hw:
        return True
    try:
        for e in pd.machine_rules(p['attrs']) + pd.machine_rules(im['attrs']):
            if not pd.machine(e, hw):
                return False
        for kind, e in pd.subsystem_rules(s['attrs']):
            if kind == 'R' and not pd.machine(e, hw):
                return False
    except pd.Bad:
        return True
    return True

class Resolver:
    """Which subsystems of the collection could be installed on a target.

    Start from what's installed; repeatedly add any subsystem of the collection one of whose
    prerequisite sets is met by what's in so far, until nothing changes.  Products the target has
    installed are pinned (only the installed version counts) unless their names match `upgrade`:
    so IRIX itself never moves to another release, but a compiler can.  Different versions of one
    subsystem may both end up "in": this answers "could it install", not "install all of this".

    A subsystem also stands in for the ones its UPDATES rules name, at its own version: inst
    accepted Fortran 7.1's compiler, which needs ftn77_eoe.sw.lib >= 1233370535, on a system with
    no ftn77_eoe but ftn_eoe.sw.lib 1235539210, which updates ftn77_eoe.sw.lib (2026-11-14)."""

    def __init__(self, cat, target, upgrade=None):
        self.t = target
        self.avail = collections.defaultdict(set)
        self.globs = {}
        pinned = {n for n in target.prods if not (upgrade and re.match(upgrade, n))}
        nodes = []
        known = self.known = {}                      # (product, version) -> parsed description
        for e in cat.distinct():
            try:
                p = cat.parsed(e['sha1'])
            except pd.Bad:
                continue
            for im in p['images']:
                known.setdefault((p['name'], im['version']), p)
            if e['name'] in pinned:
                continue
            for im, s, full in pd.subsystems(p):
                if not hw_ok(p, im, s, target.hw):
                    continue
                nodes.append((full, im['version'], requirements(s, full), s['updates']))
        # what's installed, and what its descriptions (if the collection has them) say it updates
        for n, vs in target.subs.items():
            prod, img, sub = n.split('.')
            for v in vs:
                ups = []
                p = known.get((prod, v))
                if p:
                    for im, s, full in pd.subsystems(p):
                        if full == n:
                            ups = s['updates']
                self.add(n, v, ups)
        pending = nodes
        while True:
            left = []
            for full, ver, pre, ups in pending:
                if ver in self.avail.get(full, ()):
                    continue
                if not pre or any(all(self.met(r) for r in st) for st in pre):
                    self.add(full, ver, ups)
                else:
                    left.append((full, ver, pre, ups))
            if len(left) == len(pending):
                break
            pending = left

    def add(self, full, ver, updates):
        self.avail[full].add(ver)
        for r in updates:
            if not any(c in r[0] + r[1] + r[2] for c in '*?'):
                self.avail[rule_name(r)].add(ver)

    def met(self, r):
        prod, img, sub, lo, hi = r
        if '*' in prod or '?' in prod or '*' in img or '*' in sub:
            key = '%s.%s.%s' % (prod, img, sub)
            pat = self.globs.get(key) or self.globs.setdefault(key, re.compile(fnmatch.translate(key)))
            return any(pat.match(n) and any(lo <= v <= hi for v in vs) for n, vs in self.avail.items())
        return any(lo <= v <= hi for v in self.avail.get('%s.%s.%s' % (prod, img, sub), ()))

    def installed_rules(self):
        """(installed subsystem, its description's subsystem dict) for what the collection knows."""
        for n, vs in self.t.subs.items():
            prod = n.split('.')[0]
            for v in vs:
                p = self.known.get((prod, v))
                if p:
                    for im, s, full in pd.subsystems(p):
                        if full == n:
                            yield n, s

    def why_not(self, p, im, s):
        """The unmet rules of a subsystem's closest prerequisite set."""
        best = None
        for st in requirements(s, '%s.%s.%s' % (p['name'], im['name'], s['name'])):
            miss = [r for r in st if not self.met(r)]
            if best is None or len(miss) < len(best):
                best = miss
        return best or []

# ---------------------------------------------------------------- queries

def fmt_date(t):
    return time.strftime('%Y-%m-%d', time.gmtime(t)) if t else '?'

def short_loc(loc, width=110):
    return loc if len(loc) <= width else '...' + loc[-(width - 3):]

def cmd_list(cat, a):
    rx = re.compile(a.regex or '.', re.I)
    for e in cat.distinct():
        if rx.search(e['name']) or (a.desc and rx.search(e['desc'])):
            print('%-22s %10d %s  %-60s %3d x  %s' % (e['name'], e['version'], fmt_date(e['date']),
                                                       e['desc'][:60], len(e['locs']),
                                                       short_loc(e['locs'][0][1], 70)))

def pick(cat, spec):
    """Products matching NAME, NAME@VERSION or #ID (newest first)."""
    if spec.startswith('#'):
        return cat.distinct('id = ?', (int(spec[1:]),))
    name, _, ver = spec.partition('@')
    if ver:
        return cat.distinct('name = ? and version = ?', (name, int(ver)))
    return sorted(cat.distinct('name = ?', (name,)), key=lambda e: -e['version'])

def cmd_show(cat, a):
    for e in pick(cat, a.spec):
        p = cat.parsed(e['sha1'])
        print('%s %d  %s  (%s, level %d, %s)' % (p['name'], e['version'], p['desc'], p['header'],
                                                  p['level'], fmt_date(p['date'])))
        for at in p['attrs']:
            print('  attribute %r' % at)
        for im in p['images']:
            print('  image %-8s %d order %d  %s %s' % (im['name'], im['version'], im['order'],
                                                      im['desc'], im['attrs'] or ''))
            for s in im['subsys']:
                fl = ''.join(c for c, b in (('R', 1), ('D', 2), ('P', 0x400)) if s['flags'] & b)
                print('    %-28s %-3s %s' % (s['name'], fl, s['desc']))
                for i, st in enumerate(s['prereq']):
                    print('      prereq %s: %s' % ('or' if i else '  ', ', '.join(fmt_rule(r) for r in st)))
                if s['incompat']:
                    print('      incompat: %s' % ', '.join(fmt_rule(r) for r in s['incompat']))
                if a.replaces and s['replaces']:
                    print('      replaces: %s' % ', '.join(fmt_rule(r) for r in s['replaces']))
                if a.replaces and s['updates']:
                    print('      updates: %s' % ', '.join(fmt_rule(r) for r in s['updates']))
                for at in s['attrs']:
                    if at[:1] != 'T':
                        print('      attribute %r' % at)
        print('  %d copies:' % len(e['locs']))
        for rid, loc, members in e['locs']:
            print('    #%d %s  (%d files, %d bytes)' % (rid, loc, len(members), sum(m[1] or 0 for m in members)))
        print()

def cmd_which(cat, a):
    rx = re.compile(a.regex)
    names = {}
    for rid, name, ver, sha1 in cat.db.execute('select id, name, version, sha1 from products'):
        names.setdefault(sha1, (name, ver, rid))
    for sha1, blob in cat.db.execute('select sha1, data from idbs'):
        if sha1 not in names:
            continue
        name, ver, rid = names[sha1]
        for line in zlib.decompress(blob).decode('latin-1').splitlines():
            f = line.split()
            if len(f) >= 7 and rx.search(f[4]):
                print('%-22s %10d #%-6d %-36s %s %s' % (name, ver, rid, f[6], f[0], f[4]))

def cmd_hwvars(cat, a):
    vals = collections.defaultdict(collections.Counter)
    for e in cat.distinct():
        try:
            p = cat.parsed(e['sha1'])
        except pd.Bad:
            continue
        exprs = pd.machine_rules(p['attrs'])
        for im in p['images']:
            exprs += pd.machine_rules(im['attrs'])
            for s in im['subsys']:
                exprs += [x for _, x in pd.subsystem_rules(s['attrs'])]
        for x in exprs:
            for var, op, val in re.findall(r'([A-Z][A-Z0-9_]*)\s*(!?=)\s*([^\s()|&]+)', x):
                vals[var][val] += 1
    for var in sorted(vals):
        print('%-10s %s' % (var, ', '.join('%s (%d)' % kv for kv in sorted(vals[var].items()))))

COMPILERS = (r'^(compiler_(dev|eoe)|c_(dev|fe|eoe)|c\+\+_(dev|fe|eoe)|ftn(77|90|95)?_(dev|fe|eoe)'
             r'|ada\w*|gnat\w*|pascal\w*|cobol\w*|fw_(gcc|egcs|g77|gpp)\w*|gcc\w*|egcs\w*)$')

def load_target(a, cat=None):
    """The target, plus --assume: products taken as installed (their default subsystems, at their
    versions; an older version of the same product goes, as inst would replace it), so a plan can
    be checked before it's carried out - e.g. the patches for the compilers about to go in."""
    t = Target(a.versions, a.hinv, a.hw)
    for spec in expand_specs(getattr(a, 'assume', None) or []):
        m = re.match(r'^([^.@]+)\.([^.@]+)\.([^.@]+)(?:@(\d+))?$', spec)
        if m:                                       # one subsystem: PROD.IMAGE.SUB[@VERSION]
            es = pick(cat, m.group(1) + ('@' + m.group(4) if m.group(4) else ''))
            if es:
                v = pd.version(cat.parsed(es[0]['sha1']))
                t.subs['%s.%s.%s' % m.groups()[:3]].add(v)
                print('assuming %s.%s.%s %d is installed' % (m.group(1), m.group(2), m.group(3), v))
            else:
                print('--assume: nothing matches %s' % spec)
            continue
        es = pick(cat, spec)
        if not es:
            print('--assume: nothing matches %s' % spec)
            continue
        p = cat.parsed(es[0]['sha1'])
        for n in [n for n in t.subs if n.split('.')[0] == p['name']]:
            del t.subs[n]
        t.prods[p['name']] = {pd.version(p)}
        for im, s, full in pd.subsystems(p):
            if PATCH.match(p['name']):               # a patch: what it patches here (never "default")
                if any(t.has(*b) for b in patch_bases(s)):
                    t.subs[full].add(im['version'])
            elif is_default(s, t.hw):
                t.subs[full].add(im['version'])
        print('assuming %s %d (%s) is installed' % (p['name'], pd.version(p), p['desc']))
    return t

def expand_specs(specs):
    out = []
    for spec in specs:                               # @FILE: one spec per line
        if spec.startswith('@'):
            out += [l.strip() for l in open(spec[1:]) if l.strip() and not l.startswith('#')]
        else:
            out.append(spec)
    return out

def cmd_compilers(cat, a):
    t = load_target(a, cat)
    rx = re.compile(a.family or COMPILERS)
    res = Resolver(cat, t, upgrade=a.family or COMPILERS)
    fams = collections.defaultdict(list)
    for e in cat.distinct():
        if rx.match(e['name']):
            fams[e['name']].append(e)
    best = {}
    for name in sorted(fams):
        inst = sorted(t.prods.get(name, ()))
        print('%s%s' % (name, '   (installed: %s)' % ', '.join(map(str, inst)) if inst else ''))
        seen = set()
        for e in sorted(fams[name], key=lambda e: -e['version']):
            if (e['version'], e['desc']) in seen:
                continue
            seen.add((e['version'], e['desc']))
            try:
                p = cat.parsed(e['sha1'])
            except pd.Bad as ex:
                print('    %10d  unreadable: %s' % (e['version'], ex))
                continue
            blocked = []
            for im, s, full in pd.subsystems(p):
                if not is_default(s, t.hw) or not hw_ok(p, im, s, t.hw):
                    continue
                if im['version'] not in res.avail.get(full, ()):
                    blocked.append((full, res.why_not(p, im, s)))
            ok = not blocked
            if ok and name not in best:
                best[name] = e
            print('    %s %10d %s  %-48s %2d copies  %s' % ('OK ' if ok else 'no ', e['version'],
                  fmt_date(e['date']), e['desc'][:48], len(e['locs']), short_loc(e['locs'][0][1], 60)))
            if not ok and a.why:
                for full, miss in blocked[:3]:
                    print('            %s needs %s' % (full, '; '.join(fmt_rule(r) for r in miss) or '?'))
    print('\nNewest that will install:')
    for name, e in sorted(best.items()):
        print('  %-14s %10d  %s  #%d %s' % (name, e['version'], e['desc'], e['locs'][0][0], e['locs'][0][1]))
    phases(cat, t, res)

# The files that do the compiling.  From MIPSpro 7.2 on, c_dev / ftn77_dev / c++_dev hold only the
# drivers, headers and libraries; the front ends are separate products (c_fe, ftn77_fe, c++_fe)
# and a front end must write the WHIRL revision the back end reads (7.1 0.28, 7.2.1 0.29,
# 7.3 0.31), which the products' prerequisites don't always say (7.1's c_dev.sw.c takes any
# compiler_dev >= 7.1).  docs/irix-software.md has the details.
PHASES = [
    ('C front end, o32', r'^usr/lib/cfe$'),
    ('C front end, n32/64', r'^usr/lib(32|64)/cmplrs/fec$'),
    ('C++ front end, o32', r'^usr/lib/(DCC/edgcpfe|c\+\+/cfront)$'),
    ('C++ front end, n32/64', r'^usr/lib(32|64)/cmplrs/fecc$'),
    ('Fortran 77 front end, o32', r'^usr/lib/fcom$'),
    ('Fortran 77 front end, n32/64', r'^usr/lib(32|64)/cmplrs/mfef77$'),
    ('Fortran 90 front end', r'^usr/lib(32|64)/cmplrs/(mfef90|f90)$'),
    ('back end, o32 (ucode)', r'^usr/lib/(ugen|uopt)$'),
    ('back end, n32/64 (WHIRL)', r'^usr/lib32/cmplrs/be\.so$'),
]

def phases(cat, t, res):
    rx = [(label, re.compile(p)) for label, p in PHASES]
    found = collections.defaultdict(dict)            # label -> (name, version, subsystem) -> entry
    names = {e['sha1']: e for e in cat.distinct()}
    for sha1, blob in cat.db.execute('select sha1, data from idbs'):
        e = names.get(sha1)
        if e is None:
            continue
        for line in zlib.decompress(blob).decode('latin-1').splitlines():
            f = line.split()
            if len(f) < 7 or f[0] != 'f':
                continue
            for label, r in rx:
                if r.match(f[4]):
                    found[label][(e['name'], e['version'], f[6])] = e
    if not found:
        print('\n(no .idb data in the catalogue: scan without --no-idb to see the compiler phases)')
        return
    print('\nCompiler phases: the products that ship each (OK = will install on the target):')
    for label, _ in PHASES:
        print('  %s' % label)
        for (name, ver, sub), e in sorted(found[label].items(), key=lambda kv: -kv[0][1])[:8]:
            have = ver in t.subs.get(sub, ())
            ok = have or ver in res.avail.get(sub, ())
            print('    %-9s %-22s %10d  %-38s %s' % ('installed' if have else 'OK' if ok else 'no',
                                                     name, ver, sub, e['desc'][:60]))

def cmd_patches(cat, a):
    """Patches for what the target has installed.

    A patch applies when one of its subsystems' bases (patch_bases) is installed at a version in
    range, its other prerequisites can be met (by installed software or other patches) and its
    hardware rules hold.  Of the applicable ones, a patch another applicable patch replaces is
    dropped (chains followed); the rest is the set to install, newest revision of each."""
    t = load_target(a, cat)
    res = Resolver(cat, t, upgrade=r'^patchSG\d+$')
    inst_patch = {n: vs for n, vs in t.prods.items() if PATCH.match(n)}
    cands = {}                       # name -> (entry, parsed, [(subsystem, [bases])])
    for e in cat.distinct(r"name like 'patchSG%'"):
        try:
            p = cat.parsed(e['sha1'])
        except pd.Bad:
            continue
        subs = []
        for im, s, full in pd.subsystems(p):
            if not hw_ok(p, im, s, t.hw):
                continue
            bases = sorted({rule_name(b) for b in patch_bases(s) if t.has(*b)})
            if bases and im['version'] in res.avail.get(full, ()):
                subs.append((full, bases))
        if subs:
            old = cands.get(p['name'])
            if old is None or e['version'] > old[0]['version']:
                cands[p['name']] = (e, p, subs)
    if a.exclude:
        rx = re.compile(a.exclude, re.I)
        cands = {n: c for n, c in cands.items() if not (rx.search(n) or rx.search(c[1]['desc']))}
    superseded = collections.defaultdict(set)      # old patch -> the candidates that replace it
    for name, (e, p, subs) in cands.items():
        for im, s, full in pd.subsystems(p):
            for old in superseded_patches(s):
                if old != name:
                    superseded[old].add(name)
    want = sorted(n for n in cands if not (superseded.get(n, set()) & set(cands)))
    # incompatibilities: with what's installed (both directions: the patch's rules, and the rules
    # of the installed subsystems the collection has descriptions for), then between the chosen
    # ones, newest patch number first; a patch is no conflict for what it replaces
    inst_rules = [(n, r) for n, s in res.installed_rules() for r in s['incompat']]

    def matches(r, full, ver):
        return fnmatch.fnmatchcase(full, rule_name(r)) and r[3] <= ver <= r[4]

    def subs_of(name):
        e, p, _ = cands[name]
        return [(full, im['version'], s) for im, s, full in pd.subsystems(p)]
    # files: a patch must not write over a file another installed product owns.  SGI's rules let
    # MIPSpro 7.1's patchSG0001653 onto DF 1.2's 7.3 ftn77_dev.sw.ftn77 (its base range runs to
    # the 6.2 ceiling), and its 7.1 mfef77 then replaced ftn77_fe 7.3's: n32 f77 broke (WHIRL
    # 0.28 against 7.3's 0.31), 2026-11-15.  So the installed products' files (their .idb in the
    # catalogue) are owned, and a patch's file whose owner isn't one of its bases is a conflict.
    import elfcheck
    sha_of = {(e['name'], e['version']): e['sha1'] for e in cat.distinct()}
    idb_cache = {}

    def idb_text(sha1):
        if sha1 not in idb_cache:
            row = cat.db.execute('select data from idbs where sha1 = ?', (sha1,)).fetchone()
            idb_cache[sha1] = zlib.decompress(row[0]).decode('latin-1') if row else ''
        return idb_cache[sha1]
    owner = {}                                       # path -> installed (non-patch) subsystem
    for n, vs in t.subs.items():
        prod = n.split('.')[0]
        if PATCH.match(prod):
            continue
        for v in vs:
            sha1 = sha_of.get((prod, v))
            if sha1:
                for path, sub, *_ in elfcheck.idb_files(idb_text(sha1), {n}):
                    owner.setdefault(path, n)
    conflicts = {}
    notes = {}
    chosen = []
    for name in sorted(want, reverse=True):
        mine = subs_of(name)
        repl = set().union(*(superseded_patches(s) for _, _, s in mine)) | {name}
        why = []
        # the subsystems that will go in (their base is installed) and their bases' products
        going = {full: {b.split('.')[0] for b in bs} for full, bs in cands[name][2]}
        for path, sub, *_ in elfcheck.idb_files(idb_text(cands[name][0]['sha1'])):
            o = owner.get(path)
            if sub in going and o and o.split('.')[0] not in going[sub]:
                if DOCS.match(path):                 # an older man page: noted, not a conflict
                    notes.setdefault(name, []).append('writes %s of %s' % (path, o))
                else:
                    why.append('would write over %s of installed %s' % (path, o))
        for full, ver, s in mine:
            for r in s['incompat']:
                if r[0] not in repl and t.has(*r):
                    why.append('installed %s' % rule_name(r))
            for owner_, r in inst_rules:
                if owner_.split('.')[0] not in repl and matches(r, full, ver):
                    why.append('installed %s' % owner_)
        for other in chosen:
            for full, ver, s in mine:
                for ofull, over, os_ in subs_of(other):
                    if any(matches(r, ofull, over) for r in s['incompat']) or \
                       any(matches(r, full, ver) for r in os_['incompat']):
                        why.append(other)
        if why:
            conflicts[name] = sorted(set(why))
        else:
            chosen.append(name)
    want = sorted(chosen)
    new = [n for n in want if n not in inst_patch]
    upd = [n for n in want if n in inst_patch and cands[n][0]['version'] not in inst_patch[n]]
    print('%d patches in the collection apply to what is installed; %d are not replaced by another '
          'of them; %d of those are installed, %d at an older revision, %d new.'
          % (len(cands), len(want), len(want) - len(new) - len(upd), len(upd), len(new)))
    gone = sorted(n for n in inst_patch if superseded.get(n, set()) & set(want))
    if gone:
        print('Installed patches a newer one replaces: %s' % ', '.join(gone))
    print()
    for name in want:
        e, p, subs = cands[name]
        mark = 'NEW' if name in new else 'newer rev' if name in upd else 'installed'
        if not a.all and mark == 'installed':
            continue
        print('%-15s %-9s %s' % (name, mark, p['desc'][:96]))
        if a.verbose:
            print('    from    %s' % e['locs'][0][1])
            print('    patches %s' % ', '.join(sorted({b for _, bs in subs for b in bs})))
            olds = sorted(o for o, by in superseded.items() if name in by)
            if olds:
                print('    replaces %s' % ', '.join(olds))
    if notes:
        print('\nNotes (documentation another product now owns, written over by the patch):')
        for name in sorted(n for n in notes if n in want):
            print('%-15s %s' % (name, '; '.join(sorted(set(notes[name]))[:3])))
    if conflicts:
        print('\nLeft out for incompatibilities (with installed software, or a newer patch chosen above):')
        for name in sorted(conflicts):
            print('%-15s %s\n    conflicts with %s' % (name, cands[name][1]['desc'][:96],
                                                       ', '.join(conflicts[name][:6])))
    if a.out:
        with open(a.out, 'w') as f:
            for name in new + upd:
                f.write('%s@%d\n' % (name, cands[name][0]['version']))
        print('\nwrote %d patch specs (for fetch) to %s' % (len(new) + len(upd), a.out))

# ---------------------------------------------------------------- fetch

def cmd_fetch(cat, a):
    es = []
    for spec in expand_specs(a.specs):               # @FILE: one per line (patches --out)
        found = pick(cat, spec)
        if not found:
            print('nothing matches', spec)
        else:
            es.append(found[0])
    fetch_products(cat, es, lambda e: a.out)

def fetch_products(cat, es, outdir_of, quiet=False):
    """Copy each product's distribution files (its description, .idb and image archives) from its
    least nested copy into outdir_of(entry).  Returns {sha1: directory}."""
    wanted = {}                                      # loc of a file -> output path
    tops = collections.defaultdict(set)
    dirs = {}
    for e in es:
        rid, loc, members = min(e['locs'], key=lambda l: (l[1].count('!'), len(l[1])))
        top = cat.db.execute('select top from products where id = ?', (rid,)).fetchone()[0]
        d = loc.rsplit('/', 1)[0]
        out = dirs[e['sha1']] = outdir_of(e)
        os.makedirs(out, exist_ok=True)
        # (a product file renamed in its copy, like MIPSpro 7.4.1m's c_fe_741m, keeps its name)
        for name, size in members:
            wanted[d + '/' + name] = os.path.join(out, name)
            tops[top].add(d + '/' + name)
        if not quiet:
            print('%s %d from %s (%d files)' % (e['name'], e['version'], loc, len(members)))
    got = set()
    for top, locs in tops.items():
        prefixes = {l[:i] for l in locs for i in [m.start() for m in re.finditer('!', l)]}
        if '!' not in next(iter(locs)):
            for l in locs:
                copy_entry(media.file_entry(l), wanted[l])
                got.add(l)
            continue
        _, it = media.open_container(media.file_entry(top))
        fetch_walk(it, locs, prefixes, wanted, got)
    for l in wanted:
        if l not in got:
            print('MISSING', l)
    if not quiet:
        print('%d of %d files' % (len(got), len(wanted)))
    return dirs

def fetch_walk(it, locs, prefixes, wanted, got):
    """Copy the entries in locs out of a container, opening only the nested containers on the
    way to them; stops once all of this source's files are out."""
    for e in it:
        if e.loc in locs:
            copy_entry(e, wanted[e.loc])
            got.add(e.loc)
        elif e.loc in prefixes:
            _, sub = media.open_container(e)
            if sub is not None:
                fetch_walk(sub, locs, prefixes, wanted, got)
        if locs <= got:
            break

# ---------------------------------------------------------------- will it run

def cmd_runcheck(cat, a):
    """Check the programs of products (SPECs) against the DSOs the target would give them: those
    of its installed products and patches (the newest that ships each path), and those of the
    SPECs themselves.  Prints what rld would refuse.  Products go to --work (default
    build/run/irixsw_work) to be read; their ELF files are checked."""
    import elfcheck
    t = load_target(a, cat)
    work = a.work
    cands = []
    for spec in expand_specs(a.specs):
        found = pick(cat, spec)
        if found:
            cands.append(found[0])
        else:
            print('nothing matches', spec)
    # path -> providers among the installed products (and the candidates)
    names = {}
    for e in cat.distinct():
        names[e['sha1']] = e
    installed_sha = {}
    for e in names.values():
        p_vers = t.prods.get(e['name'], set())
        if e['version'] in p_vers:
            installed_sha[e['sha1']] = e
    cand_sha = {e['sha1'] for e in cands}
    providers = collections.defaultdict(list)        # path -> [(version, entry, idb line fields)]
    links = {}                                       # path -> target (for this hardware)
    for sha1, blob in cat.db.execute('select sha1, data from idbs'):
        e = installed_sha.get(sha1) or (names.get(sha1) if sha1 in cand_sha else None)
        if e is None:
            continue
        text = zlib.decompress(blob).decode('latin-1')
        for path, sub, img, size, cmp_ in elfcheck.idb_files(text):
            if sha1 in cand_sha or t.subs.get(sub):
                providers[path].append((1 << 40 if sha1 in cand_sha else e['version'], e, sub, img, size, cmp_))
        for path, sub, target, mach in elfcheck.idb_links(text):
            if not (sha1 in cand_sha or t.subs.get(sub)):
                continue
            try:
                ok = mach is None or not t.hw or pd.machine(mach, t.hw)
            except pd.Bad:
                ok = True
            if ok:
                links[path] = target

    def resolve(path):
        for _ in range(8):                           # a link to a link ...
            if path in providers or path not in links:
                return path
            path = links[path]
        return path
    dirs = fetch_products(cat, cands, lambda e: os.path.join(work, '%s@%d' % (e['name'], e['version'])), quiet=True)
    loaded = {}

    def load(e, img, path, size, cmp_):
        d = os.path.join(work, '%s@%d' % (e['name'], e['version']))
        if e['sha1'] not in dirs and not os.path.exists(d):
            dirs.update(fetch_products(cat, [e], lambda _: d, quiet=True))
        key = (d, img)
        if key not in loaded:
            arch = os.path.join(d, '%s.%s' % (e['name'], img))
            if not os.path.exists(arch):          # a renamed copy: NAME_xyz.sw
                arch = next((os.path.join(d, f) for f in os.listdir(d) if f.endswith('.' + img)), arch)
            loaded[key] = open(arch, 'rb').read() if os.path.exists(arch) else b''
        return elfcheck.extract(loaded[key], path, size, cmp_)
    # the candidates' programs
    progs = []
    for e in cands:
        idb = os.path.join(dirs[e['sha1']], next(f for f in os.listdir(dirs[e['sha1']]) if f.endswith('.idb')))
        p = cat.parsed(e['sha1'])
        default = {full for im, s, full in pd.subsystems(p) if is_default(s, t.hw)}
        for path, sub, img, size, cmp_ in elfcheck.idb_files(open(idb, encoding='latin-1').read(), default):
            if size < 64 or not re.search(r'(^|/)(bin|cmplrs|lib\w*)/', path):
                continue
            data = load(e, img, path, size, cmp_)
            if data and data[:4] == b'\x7fELF':
                try:
                    elf = elfcheck.Elf(data)
                except Exception as ex:
                    print('%s %d %s: unreadable ELF (%s)' % (e['name'], e['version'], path, ex))
                    continue
                if elf.type in (elfcheck.ET_EXEC, elfcheck.ET_DYN):    # programs and DSOs, not .o
                    progs.append((e, path, elf))
    # the DSOs they need, from the newest provider of each path
    dsos = {}
    for e, path, elf in progs:
        for need in elf.needed:
            for d in elfcheck.search_dirs(elf, path):
                p = d + need
                real = resolve(p)
                if p in dsos or real not in providers:
                    continue
                ver, pe, sub, img, size, cmp_ = max(providers[real], key=lambda x: x[0])
                data = load(pe, img, real, size, cmp_)
                if data and data[:4] == b'\x7fELF':
                    dsos[p] = elfcheck.Elf(data)
                    dsos[p].source = '%s %d%s' % (pe['name'], pe['version'], '' if real == p else ' (%s)' % real)
    bad = 0
    by_dir = collections.defaultdict(set)            # symbols the programs and plugins of each
    for e, path, elf in progs:                       # directory define (be loads cg.so, lno.so...)
        by_dir[path.rsplit('/', 1)[0]] |= elf.defined
    for e, path, elf in progs:
        arch = t.hw.get('CPUARCH', '').upper()
        max_isa = 3 if arch in ('R4000', 'R4400', 'R4600', 'R4700') else 4 if arch else None
        probs = elfcheck.check(elf, dsos, max_isa, path, by_dir.get(path.rsplit('/', 1)[0], set()))
        if probs or a.verbose:
            print('%-24s %-44s %-4s %s' % ('%s %d' % (e['name'], e['version']), path, elf.abi,
                                          '; '.join(probs) or 'ok'))
        bad += bool(probs)
    print('%d programs and DSOs checked, %d with problems; libraries from: %s' % (
        len(progs), bad, ', '.join(sorted({'%s %s' % (p, d.source) for p, d in dsos.items()})[:12])))

def copy_entry(e, dst):
    with e.open() as src, open(dst, 'wb') as f:
        while True:
            b = src.read(1 << 20)
            if not b:
                break
            f.write(b)

# ---------------------------------------------------------------- main

def cmd_scan(cat, a):
    sc = Scanner(cat, skip=a.skip or (), rescan=a.rescan, idb=not a.no_idb, verbose=a.verbose)
    for root in a.paths:
        sc.log('scanning %s' % root)
        sc.scan_root(root)
        cat.commit()
    n = cat.db.execute('select count(*), count(distinct sha1) from products').fetchone()
    errs = cat.db.execute('select count(*) from errors').fetchone()[0]
    sc.log('done: %d products found this run; catalogue %d copies of %d distinct; %d errors'
           % (sc.nprod, n[0], n[1], errs))

def cmd_report(cat, a):
    """The standard reports for a target, as files in --out: compilers.txt (with what blocks
    each version), patches.txt (verbose) and patches.specs (the new patches, for fetch @FILE)."""
    import contextlib
    os.makedirs(a.out, exist_ok=True)
    jobs = [('compilers.txt', cmd_compilers, dict(family=None, why=True)),
            ('patches.txt', cmd_patches, dict(out=os.path.join(a.out, 'patches.specs'), all=False,
                                              exclude=a.exclude, verbose=True))]
    for name, fn, extra in jobs:
        ns = argparse.Namespace(**vars(a))
        for k, v in extra.items():
            setattr(ns, k, v)
        with open(os.path.join(a.out, name), 'w') as f, contextlib.redirect_stdout(f):
            fn(cat, ns)
        print('wrote', os.path.join(a.out, name))

def cmd_parse(cat, a):
    for f in a.files:
        try:
            p = pd.parse(open(f, 'rb').read())
            print('ok   %s %s %d %s' % (f, p['name'], pd.version(p), p['desc']))
        except Exception as ex:
            print('FAIL %s: %s' % (f, ex))

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[1])
    ap.add_argument('--db', default=DEFAULT_DB)
    sp = ap.add_subparsers(dest='cmd', required=True)
    s = sp.add_parser('scan')
    s.add_argument('paths', nargs='+')
    s.add_argument('--skip', action='append')
    s.add_argument('--rescan', action='store_true')
    s.add_argument('--no-idb', action='store_true')
    s.add_argument('-v', '--verbose', action='store_true')
    s = sp.add_parser('list')
    s.add_argument('regex', nargs='?')
    s.add_argument('--desc', action='store_true', help='match descriptions too')
    s = sp.add_parser('show')
    s.add_argument('spec')
    s.add_argument('--replaces', action='store_true')
    s = sp.add_parser('which')
    s.add_argument('regex')
    sp.add_parser('hwvars')
    for name in ('compilers', 'patches', 'runcheck', 'report'):
        s = sp.add_parser(name)
        s.add_argument('--versions', required=True, help='`versions -n` output of the target')
        s.add_argument('--hinv', help='`hinv` output of the target')
        s.add_argument('--hw', help='VAR=VALUE,... (overrides --hinv)')
        s.add_argument('--assume', action='append', metavar='SPEC',
                       help='take this product (NAME, NAME@VERSION, #ID, @FILE) as installed')
        s.add_argument('-v', '--verbose', action='store_true')
        if name == 'runcheck':
            s.add_argument('specs', nargs='+')
            s.add_argument('--work', default='build/run/irixsw_work')
        elif name == 'report':
            s.add_argument('--out', required=True, help='directory for the report files')
            s.add_argument('--exclude', help='patches to leave out (name or description regex)')
        elif name == 'compilers':
            s.add_argument('--family', help='product name regex (default: the compilers)')
            s.add_argument('--why', action='store_true', help='say what blocks each version')
        else:
            s.add_argument('--out', help='write the new patches as NAME@VERSION lines (for fetch @FILE)')
            s.add_argument('--all', action='store_true', help='list the installed ones too')
            s.add_argument('--exclude', help='leave out patches whose name or description matches')
    s = sp.add_parser('fetch')
    s.add_argument('--out', required=True)
    s.add_argument('specs', nargs='+')
    s = sp.add_parser('parse')
    s.add_argument('files', nargs='+')
    a = ap.parse_args(argv)
    cat = Catalog(a.db)
    globals()['cmd_' + a.cmd](cat, a)
    cat.commit()

if __name__ == '__main__':
    main()
