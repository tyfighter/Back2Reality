"""
pd.py - IRIX inst product description ("spec") files

A distribution directory holds, for each product NAME, the product description file NAME (it
starts "pd001"), the installation database NAME.idb (one text line per file) and one archive per
image, NAME.sw, NAME.man, NAME.sw32, ... .  inst reads the description to learn the product's
images, their versions, the subsystems and every rule between subsystems.

Format.  Reverse-engineered 2026-11-14 from 612 files of IRIX 4.0.5, 5.3, 6.2 and 6.5 media: with
the layout below every one of them is read to its last byte, and every field this module calls
"zero" was zero in all of them (it raises if one isn't, so new media show where the layout grows).
Nothing here comes from SGI documentation; the field names are this module's.

    Big-endian.  str  = u16 length + that many bytes (no terminator).
                 rule = str product, str image, str subsystem, u32 low, u32 high
                        (an inclusive version range; the product may be a glob such as "patch*"
                        or "*"; maxint is written 2147483647 or 9999999999 truncated, 1410065407)

    header    "pd001" "V" ddd "P" dd       the gendist release (V405 ... V630; IRIX 6.5's own
                                           tools write V650) and a format number
              8 bytes 00 07 c4 00 01 07 c3 00  (constant)
              u8 level                     5 ... 9: which optional fields follow
    product   str name, str description, u16 flags, u32 date (Unix time),
              [level >= 7] u32 zero,
              u16 n, n str attributes      (see below),
              u16 n, n images
    image     u16 flags, str name, str description, u16 (always 2), u16 install order,
              u32 version                  (every subsystem of the image has this version),
              [level 5] u32 zero, u32 zero;  [level 8, 9] u32 zero,
              u16 n, n str attributes,
              u16 n, n subsystems
    subsystem u16 flags                    0x0001 required, 0x0002 installed by default,
                                           0x0400 a patch's subsystem,
              str name, str description, str expression (selects the subsystem's lines in
              the .idb, e.g. "c_dev.sw.c" or "x_eoe.sw.Server || RELNOTES"),
              u16 zero, u16 zero,
              u16 n, n rules               REPLACES: installing this removes those (older
                                           versions of itself, earlier patches, renamed products)
              u16 n, n prerequisite sets   each: u16 m, m rules.  Every rule of a set must be met
                                           (by installed software or software going in with it);
                                           any one set will do,
              [level >= 6] u16 zero,
              u16 n, n rules               INCOMPATIBLE with these,
              [level >= 8] u16 zero, u16 n, n str attributes,
              [level >= 9] u16 n, n rules  UPDATES (GUESS): the subsystems this one takes the files
                                           of, e.g. compiler_eoe.hdr.internal lists
                                           compiler_dev.hdr.internal

    Attributes are strings whose first character says what they are, on newer media:
        m<expression>   product or image: install only on hardware where the expression holds
        D<expression>   subsystem: installed by default only where it holds (GUESS)
        R<expression>   subsystem: installed only where it holds (GUESS)
        T<path>\\x01<sizes>...   subsystem: disk space by directory
        P<date>_<version>, I, d<host>:<tree>   build information
    Older media write a product's hardware rule bare: "CPUBOARD=IP19 CPUBOARD=IP21",
    "(GFXBOARD=EXPRESS) || (GFXBOARD=LIGHT)".  Expressions: VAR=VALUE, VAR!=VALUE, ||, &&, !,
    parentheses; terms side by side mean OR (machine()).
"""
import re
import struct

MAXV = 0x7fffffff

class Bad(Exception):
    pass

class _R:
    __slots__ = ('d', 'p')

    def __init__(self, d, p=0):
        self.d, self.p = d, p

    def u8(self):
        v = self.d[self.p]
        self.p += 1
        return v

    def u16(self):
        v = struct.unpack_from('>H', self.d, self.p)[0]
        self.p += 2
        return v

    def u32(self):
        v = struct.unpack_from('>I', self.d, self.p)[0]
        self.p += 4
        return v

    def str(self):
        n = self.u16()
        if self.p + n > len(self.d):
            raise Bad('string of %d bytes at %#x runs past the end' % (n, self.p - 2))
        v = self.d[self.p:self.p + n]
        self.p += n
        return v.decode('latin-1')

    def zero(self, what):
        at = self.p
        v = self.u16()
        if v:
            raise Bad('%s is %d at %#x (a field this parser has only seen as zero)' % (what, v, at))

def _rule(r):
    return (r.str(), r.str(), r.str(), r.u32(), r.u32())

def _rules(r):
    return [_rule(r) for _ in range(r.u16())]

def _attrs(r):
    return [r.str() for _ in range(r.u16())]

def _subsystem(r, lvl):
    s = {'flags': r.u16(), 'name': r.str(), 'desc': r.str(), 'exp': r.str()}
    r.zero('subsystem field 1')
    r.zero('subsystem field 2')
    s['replaces'] = _rules(r)
    s['prereq'] = [_rules(r) for _ in range(r.u16())]
    if lvl >= 6:
        r.zero('subsystem field 3')
    s['incompat'] = _rules(r)
    s['attrs'] = []
    s['updates'] = []
    if lvl >= 8:
        r.zero('subsystem field 4')
        s['attrs'] = _attrs(r)
    if lvl >= 9:
        s['updates'] = _rules(r)
    return s

def _image(r, lvl):
    i = {'flags': r.u16(), 'name': r.str(), 'desc': r.str()}
    r.u16()                                     # always 2
    i['order'] = r.u16()
    i['version'] = r.u32()
    if lvl == 5:
        r.u32(), r.u32()
    elif lvl >= 8:
        r.u32()
    i['attrs'] = _attrs(r)
    i['subsys'] = [_subsystem(r, lvl) for _ in range(r.u16())]
    return i

def parse(d):
    """The product description in bytes d, as a dict; raises Bad if d isn't one this reads."""
    if d[:5] != b'pd001' or len(d) < 21:
        raise Bad('not a product description')
    try:
        r = _R(d, 20)
        lvl = r.u8()
        if not 5 <= lvl <= 9:
            raise Bad('level %d' % lvl)
        p = {'header': d[:12].decode('latin-1'), 'level': lvl}
        p['name'] = r.str()
        p['desc'] = r.str()
        p['flags'] = r.u16()
        p['date'] = r.u32()
        if lvl >= 7:
            r.u32()
        p['attrs'] = _attrs(r)
        p['images'] = [_image(r, lvl) for _ in range(r.u16())]
    except (struct.error, IndexError):
        raise Bad('ends early')
    if r.p != len(d) and d[r.p:].strip(b'\r\n\0 '):
        # (a newline or NUL padding after the end is let go: nekoware's neko_wv2 ends in '\n')
        raise Bad('%d bytes left over' % (len(d) - r.p))
    return p

def version(p):
    """A product's version: its images' highest (they are normally all the same)."""
    return max((i['version'] for i in p['images']), default=0)

# ---- attributes and hardware expressions ----

_BARE = re.compile(r'^[(!]*\s*[A-Z][A-Z0-9_]*\s*!?=')

def machine_rules(attrs):
    """The hardware expressions among a product's or image's attributes."""
    out = []
    for a in attrs:
        if a[:1] == 'm' and len(a) > 1 and (a[1] in '(!' or a[1].isupper()):
            out.append(a[1:])
        elif _BARE.match(a):
            out.append(a)
    return out

def subsystem_rules(attrs):
    """(kind, expression) for a subsystem's D / R hardware attributes."""
    return [(a[0], a[1:]) for a in attrs if a[:1] in ('D', 'R') and _BARE.match(a[1:])]

_TOK = re.compile(r'\s*(\|\||&&|!=|=|!|\(|\)|[^\s()|&!=]+)')

def machine(expr, hw):
    """Evaluate a hardware expression against hw ({'CPUBOARD': 'IP17', ...}).  A variable hw
    doesn't name matches nothing (so VAR!=X holds).  Returns True / False."""
    toks = [t for t in _TOK.findall(expr) if t.strip()]
    pos = [0]

    def peek():
        return toks[pos[0]] if pos[0] < len(toks) else None

    def take():
        t = peek()
        pos[0] += 1
        return t

    def atom():
        t = take()
        if t == '(':
            v = alt()
            if take() != ')':
                raise Bad('unbalanced ( in %r' % expr)
            return v
        if t == '!':
            return not atom()
        if t is None:
            raise Bad('expression ends early: %r' % expr)
        op = take()
        val = take()
        if op not in ('=', '!=') or val is None:
            raise Bad('bad term in %r' % expr)
        have = hw.get(t)
        eq = have is not None and have.upper() == val.upper()
        return eq if op == '=' else not eq

    def conj():
        v = atom()
        while peek() == '&&':
            take()
            v = atom() and v
        return v

    def alt():
        v = conj()
        while peek() not in (None, ')'):
            if peek() == '||':
                take()
            v = conj() or v                 # side by side = OR, as on old media
        return v

    v = alt()
    if pos[0] != len(toks):
        raise Bad('trailing tokens in %r' % expr)
    return v

def subsystems(p):
    """(image, subsystem) pairs with the full dotted name product.image.subsystem."""
    for im in p['images']:
        for s in im['subsys']:
            yield im, s, '%s.%s.%s' % (p['name'], im['name'], s['name'])
