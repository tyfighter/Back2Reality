"""
mkmanual.py - typeset docs/manual as a PDF in the page design of Silicon Graphics' 1994 manuals

    python tools/manual/mkmanual.py [-o OUT.pdf]     typeset; checks references on the way
    python tools/manual/mkmanual.py --fix            also write the numbers, the texts of the cross
                                                     references, the figures and README.md back
                                                     into docs/manual

docs/manual/book.txt lists the parts and chapters. The chapters are Markdown that reads well on
GitHub; what the PDF needs beyond that stands in HTML comments and anchors:

    <!-- ix FIFO: high-water mark; water marks -->   index entries for the block that follows
                                                     (ENTRY: SUBENTRY; "MPG -> Word" for a "see")
    <!-- table w=54,80,* tight wide -->              the next table: column widths in points, small
                                                     line pitch, use of the whole frame's width
    <!-- wide --> before a listing                   it may start at the frame's left edge
    <!-- page -->                                    start a new page
    <a id="tab-NAME"></a>**Table 3-1** Title         a caption, above its table or below its figure
    [](03-mpg.md#interrupts)                         a cross reference; --fix writes its text
    [](03-mpg.md#)                                   the chapter's number without its title

Measurements come from the Multi-Channel Option Programmer's Guide (1994): the text column is 333
points wide and hangs right in a frame of 504, heads of the first level hang left of it, the body
is 10 on 12 points, 24 points from paragraph to paragraph.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pdf                                      # noqa: E402
import figures                                  # noqa: E402
from ttf import Font                            # noqa: E402

DOCS = os.path.normpath(os.path.join(HERE, '../../docs/manual'))
FONTDIR = os.environ.get('MANUAL_FONTS', 'C:/Windows/Fonts')
FONTS = {'P': 'pala', 'PB': 'palab', 'PI': 'palai', 'PBI': 'palabi', 'HB': 'arialbd',
         'HBI': 'arialbi', 'C': 'cour', 'CB': 'courbd', 'CI': 'couri', 'CBI': 'courbi'}
FALLBACK = 'HB'                                 # arrows and the diamond

COL, TW, FW = 171, 333, 504                     # text column in the frame, its width, the frame's
LEFT = (63, 45)                                 # the frame's left edge: right-hand, left-hand page
TOP, BOTTOM = 632, 133                          # first and last baseline
WORDS = ('zero one two three four five six seven eight nine ten').title().split()


# -- Markdown -------------------------------------------------------------------------------------

INLINE = re.compile(r'(?P<tick>`+)(?P<code>.+?)(?P=tick)|\*\*(?P<b>.+?)\*\*(?!\*)|'
                    r'\*(?P<i>[^*\s](?:[^*]*[^*\s])?)\*|\[(?P<t>[^\]]*)\]\((?P<href>[^)\s]+)\)|'
                    r'<(?P<ss>sup|sub)>(?P<sst>.*?)</(?P=ss)>|(?P<br><br/?>)|'
                    r'<a id="(?P<a>[^"]+)"></a>|\\(?P<esc>[\\`*_{}\[\]()#+.!|<>-])|'
                    r'&(?P<ent>nbsp|lt|gt|amp);', re.S)
GENERATED = re.compile(r'^(“|Chapter |Appendix |Table |Figure |$)')
UNIT = re.compile(r'(?<=\d) (?=(?:[kMG]?Hz|[KMG]B|ms|µs|ns|mm|V)\b|× \d)|'  # spaces that stay
                  r'(?<=\d ×) (?=\d)|(?<=\d\xa0×) (?=\d)')


def plain(s):
    """a heading's or caption's text without its markup"""
    s = re.sub(r'<a id="[^"]+"></a>', '', s)
    s = re.sub(r'\[([^\]]*)\]\([^)]*\)', r'\1', s)
    s = re.sub(r'<br/?>', ' ', s)
    s = re.sub(r'</?su[bp]>', '', s)
    s = re.sub(r'\*\*|`|(?<!\w)\*|\*(?!\w)', '', s)
    return s.replace('\\', '').replace('&nbsp;', '\xa0').strip()


def slug(s):
    """GitHub's anchor for a heading"""
    s = re.sub(r'[^\w\- ]', '', plain(s).lower())
    return s.replace(' ', '-')


def quotes(s, prev):
    """straight quotation marks turned by what stands before them"""
    o = []
    for c in s:
        opens = prev in ' \n\xa0([—–“‘/' or prev == ''
        if c == '"':
            c = '“' if opens else '”'
        elif c == "'":
            c = '‘' if opens else '’'
        o.append(c)
        prev = c
    return ''.join(o), prev


class Bad(Exception):
    pass


def blocks(lines, at=0):
    """a chapter's lines as a list of blocks (kind, ...)"""
    out, i, n = [], 0, len(lines)
    opts = None
    start = re.compile(r'\s*$|#{1,4} |```|\||!\[|>|<!--|[*-] |\d+\. |<a id="(tab|fig)-|\*\*(Table|'
                       r'Figure)\b')
    while i < n:
        s = lines[i].rstrip()
        if not s.strip():
            i += 1
        elif s.startswith('<!--'):
            j = i
            while '-->' not in lines[j]:
                j += 1
            c = ' '.join(x.strip() for x in lines[i:j + 1])[4:].split('-->')[0].strip()
            i = j + 1
            word = c.split(' ')[0]
            if word == 'ix':
                out.append(('ix', [e.strip() for e in c[3:].split(';') if e.strip()]))
            elif word in ('table', 'wide'):
                opts = c
            elif word == 'page':
                out.append(('page',))
        elif re.match(r'#{1,4} ', s):
            lv = len(s) - len(s.lstrip('#'))
            out.append(('h', lv, s[lv:].strip()))
            i += 1
        elif s.startswith('```'):
            j = i + 1
            while not lines[j].startswith('```'):
                j += 1
            out.append(('code', [x.rstrip('\n') for x in lines[i + 1:j]], opts or ''))
            opts = None
            i = j + 1
        elif s.startswith('|'):
            rows = []
            while i < n and lines[i].startswith('|'):
                r = re.split(r'(?<!\\)\|', lines[i].strip().strip('|') if
                             not lines[i].rstrip().endswith('\\|') else lines[i].strip()[1:])
                rows.append([c.strip() for c in r])
                i += 1
            if not re.match(r'^:?-+:?$', rows[1][0]):
                raise Bad('line %d: a table without its rule' % (at + i))
            out.append(('table', rows[0], rows[2:], opts or ''))
            opts = None
        elif s.startswith('!['):
            m = re.match(r'!\[[^\]]*\]\((?:figures/)?([\w-]+)\.svg\)', s)
            out.append(('fig', m.group(1)))
            i += 1
        elif re.match(r'(<a id="[^"]+"></a>)?\*\*(Table|Figure)\b[^*]*\*\*', s):
            j = i + 1
            while j < n and lines[j].strip() and not start.match(lines[j]):
                j += 1
            t = ' '.join(x.strip() for x in lines[i:j])
            m = re.match(r'(?:<a id="([^"]+)"></a>)?\*\*(Table|Figure)\b[^*]*\*\*\s*(.*)', t)
            out.append(('cap', m.group(2), m.group(1), m.group(3)))
            i = j
        elif s.startswith('>'):
            j = i
            while j < n and lines[j].startswith('>'):
                j += 1
            t = ' '.join(x[1:].strip() for x in lines[i:j])
            m = re.match(r'\*\*(\w+):\*\*\s*(.*)', t, re.S)
            out.append(('note', m.group(1), m.group(2)))
            i = j
        elif re.match(r'([*-]|\d+\.) ', s):
            num = s[0].isdigit()
            items = []
            while i < n and re.match(r'\d+\. ' if num else r'[*-] ', lines[i]):
                m = re.match(r'(\d+\.|[*-]) +', lines[i])
                w = m.end()
                it = [lines[i][w:]]
                i += 1
                while i < n and (not lines[i].strip() or lines[i].startswith(' ')):
                    it.append(lines[i][w:] if lines[i][:w].strip() == '' else lines[i].lstrip())
                    i += 1
                items.append(blocks(it, at + i))
            out.append(('ol' if num else 'ul', items))
        else:
            j = i + 1
            while j < n and not start.match(lines[j]):
                j += 1
            out.append(('p', ' '.join(x.strip() for x in lines[i:j])))
            i = j
    return out


# -- lines on their way to a page ------------------------------------------------------------------

class Line:
    """something with a baseline: skip is the distance from the baseline before it, top how far
    below the page's first baseline it stands when it comes first, depth what it holds below its
    baseline; keep forbids a page break after it"""
    __slots__ = ('skip', 'top', 'depth', 'keep', 'ops', 'marks', 'cont', 'tab', 'page')

    def __init__(self, skip, ops, top=0, depth=0, keep=False):
        self.skip, self.ops, self.top, self.depth, self.keep = skip, ops, top, depth, keep
        self.marks, self.cont, self.tab, self.page = [], None, None, False


class Group(list):
    """lines that stay together and may move to the top of the next page: a figure, a table"""


def height(ls, first):
    y = 0
    for i, l in enumerate(ls):
        y += (l.top if first and not i else l.skip) + l.depth
    return y


# -- the book --------------------------------------------------------------------------------------

class Book:
    def __init__(self):
        self.f = {k: Font('%s/%s.ttf' % (FONTDIR, v)) for k, v in FONTS.items()}
        self.wc = {}
        self.refs, self.warn = {}, []
        self.used = set()
        self.figs = {}
        self.read()

    def width(self, s, f, size):
        k = (s, f)
        if k not in self.wc:
            self.wc[k] = self.f[f].width(s)
        return self.wc[k] * size / 1000

    # -- reading -----------------------------------------------------------------------------------

    def read(self):
        self.meta, self.parts, kind, part = {}, [], 'chapter', None
        self.files = []                         # (file, kind, number, title, blocks, part)
        nch = nap = npt = 0
        for l in open(DOCS + '/book.txt', encoding='utf-8'):
            l = l.rstrip()
            if not l or l.startswith('#'):
                continue
            w, _, rest = l.strip().partition(' ')
            if w == 'part':
                npt += 1
                part = (npt, rest)
                self.parts.append(part)
            elif w in ('appendixes', 'front', 'back'):
                kind, part = {'appendixes': 'appendix', 'front': 'front', 'back': 'back'}[w], None
            elif w == 'chapters':
                kind = 'chapter'
            elif w.endswith('.md'):
                if kind == 'chapter':
                    nch += 1
                elif kind == 'appendix':
                    nap += 1
                no = {'chapter': str(nch), 'appendix': chr(64 + nap)}.get(kind, '')
                src = open(DOCS + '/' + w, encoding='utf-8').read().split('\n')
                try:
                    b = blocks(src)
                except Bad as e:
                    sys.exit('%s: %s' % (w, e))
                assert b[0][:2] == ('h', 1), w + ' does not begin with its title'
                title = re.sub(r'^(Chapter \w+|Appendix \w+)[.:] *', '', b[0][2])
                self.files.append((w, kind, no, title, b[1:], part))
            else:
                self.meta[w] = rest
        for w, kind, no, title, b, _ in self.files:
            self.number(w, kind, no, title, b)

    def number(self, w, kind, no, title, b):
        """the targets of cross references in one file"""
        name = {'chapter': 'Chapter ', 'appendix': 'Appendix '}.get(kind, '')
        self.refs[w] = ['chapter', name + no if name else '', plain(title), '?']
        nt = nf = 0
        seen = {}
        self.captions = getattr(self, 'captions', {})

        def walk(bs):
            nonlocal nt, nf
            for x in bs:
                if x[0] == 'h':
                    s = slug(x[2])
                    seen[s] = seen.get(s, -1) + 1
                    if seen[s]:
                        s += '-%d' % seen[s]
                    self.refs[w + '#' + s] = ['section', '', plain(x[2]), '?']
                elif x[0] == 'cap':
                    if x[1] == 'Table':
                        nt += 1
                    else:
                        nf += 1
                    n = nt if x[1] == 'Table' else nf
                    lab = '%s %s-%d' % (x[1], no, n) if no else '%s %s' % (x[1], roman(n))
                    self.captions.setdefault(w, []).append((x[2], lab))
                    if x[2]:
                        self.refs[w + '#' + x[2]] = [x[1].lower(), lab, plain(x[3]), '?']
                elif x[0] in ('ul', 'ol'):
                    for it in x[1]:
                        walk(it)
        walk(b)

    def reference(self, href, w):
        """the text of a cross reference, in the source's form and in print"""
        key = w + href if href.startswith('#') else href
        short = key.endswith('#')               # FILE.md#: "Chapter 3" without the title
        key = key.rstrip('#')
        if key not in self.refs:
            self.warn.append('%s: no such place: %s' % (w, href))
            return None, '??', None
        kind, no, title, page = self.refs[key]
        self.used.add(key)
        if kind == 'section':
            return '“%s”' % title, '“%s” on page\xa0%s' % (title, page), key
        if kind == 'chapter':
            t = no if short and no else '%s, “%s”' % (no, title) if no else '“%s”' % title
            return t, t.replace(' ', '\xa0', 1) if no else t, key
        return no, no.replace(' ', '\xa0'), key

    # -- inline text: runs (string, font, size, rise, link) ----------------------------------------

    def runs(self, s, w, size=10, fam='P', bold=False, ital=False, link=None, code=True):
        out, self._prev = [], ''

        def style(b, i, c):
            k = ('C' if c else fam) + ('B' if b and fam + 'B' in FONTS else '') + ('I' if i else '')
            return k if k in FONTS else fam

        def put(t, b, i, c=False, rise=0, sz=None, ln=None):
            if c and code:
                t = t.replace(' ', '\xa0') if len(t) < 24 else t
            else:
                t, self._prev = quotes(t, self._prev)
                t = UNIT.sub('\xa0', t)
                c = False
            f = style(b, i, c)
            sz = sz or (size * .9 if c else size)
            for q in re.split(r'([^\x00-\xff–—‘’“”†‡•…−×≤≥≠√∞πµ′″∂ΔΣ≈∧∨]+)', t):
                if not q:
                    continue
                g = f if all(self.f[f].has(x) or x in '\n\xa0' for x in q) else FALLBACK
                if g is FALLBACK and f != g and not all(self.f[g].has(x) for x in q):
                    self.warn.append('%s: no glyph for %r' % (w, q))
                out.append((q, g, sz, rise, ln))
            if c:
                self._prev = 'x'

        def walk(t, b, i, ln):
            p = 0
            for m in INLINE.finditer(t):
                put(t[p:m.start()], b, i, ln=ln)
                p = m.end()
                g = m.groupdict()
                if g['code'] is not None:
                    put(g['code'], b, i, True, ln=ln)
                elif g['b'] is not None:
                    walk(g['b'], True, i, ln)
                elif g['i'] is not None:
                    walk(g['i'], b, not i, ln)
                elif g['href'] is not None:
                    if '://' in g['href'] or g['href'].startswith('../'):
                        walk(g['t'], b, i, ln)
                    else:
                        _, txt, key = self.reference(g['href'], w)
                        walk(txt if GENERATED.match(g['t']) else g['t'], b, i, key)
                elif g['ss'] is not None:
                    for k, part in enumerate(g['sst'].split('*')):      # *n* is italic here too
                        put(part, b, i != (k % 2 == 1), rise=3.2 if g['ss'] == 'sup' else -1.8,
                            sz=size * .72, ln=ln)
                elif g['br'] is not None:
                    put('\n', b, i)
                elif g['esc'] is not None:
                    put(g['esc'], b, i, ln=ln)
                elif g['ent'] is not None:
                    put({'nbsp': '\xa0', 'lt': '<', 'gt': '>', 'amp': '&'}[g['ent']], b, i, ln=ln)
            put(t[p:], b, i, ln=ln)
        walk(s, bold, ital, link)
        return out

    def wrap(self, runs, width, first=None):
        """break runs into lines of (string, font, size, rise, link) with nothing wider"""
        atoms, word = [], []

        def close():
            if word:
                atoms.append(('w', word[:], sum(self.width(a[0], a[1], a[2]) for a in word)))
                word.clear()
        for s, f, size, rise, link in runs:
            for part in re.split(r'( +|\n)', s):
                if part == '\n':
                    close()
                    atoms.append(('br',))
                elif part.isspace() and part != '\xa0' and part:
                    close()
                    atoms.append(('sp', (' ', f, size, rise, link), self.width(' ', f, size)))
                elif part:
                    pcs = re.findall(r'.+?(?:(?<=\w[-/])(?=\w\w)|(?<=[—])|(?<=[A-Za-z][|,])(?=\w)|$)', part) \
                        if len(part) > 9 or '—' in part else [part]
                    if f[0] == 'C':
                        pcs = [part]
                    for q in pcs:
                        word.append((q, f, size, rise, link))
                        if q is not pcs[-1]:
                            close()
        close()
        lines, cur, wd, gap, av = [], [], 0, None, first or width

        def emit():
            nonlocal cur, wd, av
            m = []
            for a in cur:
                if m and m[-1][1:] == a[1:]:
                    m[-1] = (m[-1][0] + a[0],) + a[1:]
                else:
                    m.append(a)
            lines.append(m)
            cur, wd, av = [], 0, width
        for a in atoms:
            if a[0] == 'br':
                emit()
                gap = None
            elif a[0] == 'sp':
                gap = a if cur else None
            else:
                need = a[2] + (gap[2] if gap else 0)
                if cur and wd + need > av + .05:
                    emit()
                    gap = None
                if not cur and a[2] > av + .05:     # one long word: cut where it can be cut
                    for q in self.cut(a[1], av):
                        if cur:
                            emit()
                        cur, wd = q, sum(self.width(x[0], x[1], x[2]) for x in q)
                    continue
                if gap:
                    cur.append(gap[1])
                    wd += gap[2]
                    gap = None
                cur += a[1]
                wd += a[2]
        if cur or not lines:
            emit()
        return lines

    def cut(self, word, av):
        out, cur, wd = [], [], 0
        for s, f, size, rise, link in word:
            while s:
                n = len(s)
                while n > 1 and wd + self.width(s[:n], f, size) > av:
                    n -= 1
                if n < len(s):
                    k = max(s.rfind(c, 0, n) for c in '_/.,-|()= \xa0')
                    if k > 4:
                        n = k + 1
                cur.append((s[:n], f, size, rise, link))
                s = s[n:]
                if s:
                    out.append(cur)
                    cur, wd = [], 0
                else:
                    wd += self.width(cur[-1][0], f, size)
        return out + [cur]

    def ops(self, line, dx):
        """a wrapped line's drawing operations, from dx of the text column"""
        o = []
        for s, f, size, rise, link in line:
            s = s.replace('\xa0', ' ')
            wd = self.width(s, f, size)
            o.append(('t', dx, f, size, rise, s, link, wd))
            dx += wd
        return o

    def lwidth(self, line):
        return sum(self.width(s.replace('\xa0', ' '), f, z) for s, f, z, _, _ in line)

    # -- blocks to lines ---------------------------------------------------------------------------

    def para(self, runs, skip=24, lead=12, dx=0, width=TW, first=None, keep=False):
        w = self.wrap(runs, width, first)
        out = [Line(lead if i else skip, self.ops(l, dx)) for i, l in enumerate(w)]
        if len(out) > 1:
            out[0].keep = out[-2].keep = True
        if w[0] and w[0][0][1] == 'CB':     # a message stays with the first line of its explanation
            for l in out[:next((i for i, l in enumerate(w) if l and l[0][1] == 'PI'), 0)]:
                l.keep = True
        out[-1].keep = keep
        return out

    def flow(self, bs, w, dx=0, skip=24, size=10):
        """the lines of a chapter's blocks; returns a list of Line and Group"""
        out, marks, after, cap = [], [], None, None

        def add(ls):
            nonlocal marks, after
            if not ls:
                return
            f = ls[0]
            if isinstance(f, Group):
                f = f[0]
            elif after is not None:
                f.skip = after
            after = None
            f.marks[:0] = marks
            marks = []
            out.extend(ls)
        for k, b in enumerate(bs):
            kind = b[0]
            nxt = bs[k + 1][0] if k + 1 < len(bs) else ''
            if kind == 'ix':
                marks += [('ix', e) for e in b[1]]
            elif kind == 'page':
                l = Line(0, [])
                l.page = True
                out.append(l)
            elif kind == 'h':
                lv, t = b[1], b[2]
                r = self.runs(t, w, {2: 12, 3: 11, 4: 9}[lv], 'HB', code=False)
                x, width = (-COL, FW) if lv == 2 else (0, TW)
                ls = self.para(r, {2: 41.33, 3: 34, 4: 24}[lv], 14 if lv == 2 else 12.5, x, width,
                               keep=True)
                for l in ls:
                    l.keep = True
                s = slug(t)
                n = self._seen[s] = self._seen.get(s, -1) + 1
                ls[0].marks.append(('h', lv, plain(t), w + '#' + s + ('-%d' % n if n else '')))
                after = None
                add(ls)
                after = 13 if lv == 4 and w == 'glossary.md' else {2: 25.67, 3: 24.5, 4: 23.67}[lv]
            elif kind == 'p':
                ls = self.para(self.runs(b[1], w, size), skip, dx=dx, width=TW - dx)
                if nxt in ('ul', 'ol', 'code', 'table', 'fig', 'cap') and b[1].rstrip().endswith(':'):
                    ls[-1].keep = True
                add(ls)
            elif kind in ('ul', 'ol'):
                for j, it in enumerate(b[1]):
                    ls = self.flow(it, w, dx + 18, 24 if dx == 0 else 18, size)
                    if not ls:
                        continue
                    mark = '%d.' % (j + 1) if kind == 'ol' else '•' if dx == 0 else '–'
                    first = ls[0]
                    if not isinstance(first, Group):
                        first.ops.insert(0, ('t', dx, 'P', size, 0, mark, None,
                                             self.width(mark, 'P', size)))
                        first.skip = 18
                    if j == 0 and out and isinstance(out[-1], Line) and len(b[1]) > 1:
                        out[-1].keep = True
                    add(ls)
            elif kind == 'note':
                add(self.note(b, w, dx))
            elif kind == 'code':
                x = -COL if 'wide' in b[2] else dx
                room = TW - x
                wide = max([len(l) for l in b[1]] + [1])
                z = 9
                while wide * z * .6001 > room and z > 6.5:
                    z -= .25
                if wide * z * .6001 > room:
                    self.warn.append('%s: a listing is %d characters wide' % (w, wide))
                ls = []
                for l in b[1]:
                    o = [('t', x, 'C', z, 0, l, None, self.width(l, 'C', z))] if l.strip() else []
                    ls.append(Line(z * 11 / 9 if ls else 17.33, o))
                for l in ls[:2] + ls[-2:-1]:
                    l.keep = True
                if len(ls) <= 12:
                    for l in ls[:-1]:
                        l.keep = True
                ls[-1].keep = False
                if out and isinstance(out[-1], Line):
                    out[-1].keep = True
                add(ls)
                after = 23.67
            elif kind == 'cap':
                if b[1] == 'Table':
                    cap = b
                else:                           # a figure's caption follows its picture
                    g = out[-1]
                    fdx, fw = self._figat
                    no = self._cap(w)
                    g += self.caption(b, w, no, 18, fdx, max(fw, TW) - 54)
                    for l in g[:-1]:
                        l.keep = True
                    g[0].marks.append(('cap', b[1], no, plain(b[3]), w, b[2]))
                    after = 28
            elif kind == 'table':
                assert cap, w + ': a table without a caption: ' + str(b[1])
                add(self.table(b, cap, w))
                cap = None
                after = 30
            elif kind == 'fig':
                fig = self.figure(b[1], w)
                x = 0 if fig.w <= TW + .5 else -COL
                self._figat = (x, fig.w)
                g = Group([Line(fig.h + 15, [('fig', x, fig)], top=fig.h - 8)])
                add([g])
        return out

    def _cap(self, w):
        """a caption's number, by the order of the captions in the file"""
        c = self.captions[w]
        i = self._capno[w] = self._capno.get(w, -1) + 1
        return c[i][1]

    def caption(self, b, w, no, skip, dx=0, width=TW - 54, cont=False):
        lab = no + (' (continued)' if cont else '')
        lw = self.width(lab, 'HB', 9)
        ind = max(54, lw + 9)
        t = self.para(self.runs(b[3], w, 9), skip, 11, dx + ind, width + 54 - ind)
        t[0].ops.insert(0, ('t', dx, 'HB', 9, 0, lab, None, lw))
        return t

    def note(self, b, w, dx):
        lab = b[1] + ':'
        z = 9.5 if b[1] == 'Note' else 10
        lw = self.width(lab, 'HB', z) + 4
        r = self.runs(b[2], w)
        for room in (0, 11):
            ls = self.wrap(r, TW - dx - room, TW - dx - lw - room)
            if self.lwidth(ls[-1]) + (lw if len(ls) == 1 else 0) < TW - dx - 9:
                break
        out = [Line(12 if i else 24, self.ops(l, dx + (0 if i else lw))) for i, l in enumerate(ls)]
        out[0].ops.insert(0, ('t', dx, 'HB', z, 0, lab, None, lw))
        d = self.width('♦', 'HB', 7)
        out[-1].ops.append(('t', TW - d, 'HB', 7, 0, '♦', None, d))
        for l in out[:-1]:
            l.keep = len(out) < 8 or l is out[0] or l is out[-2]
        return out

    def figure(self, name, w):
        if name not in self.figs:
            f = figures.FIGURES.get(name)
            if not f:
                sys.exit('%s: no figure named %s' % (w, name))
            self.figs[name] = f()
            if self.figs[name].w > FW + .5:
                self.warn.append('figure %s is %d points wide' % (name, self.figs[name].w))
        return self.figs[name]

    def fit(self, cells, span, hd, least, most, full, gap):
        """column widths for a table that is too wide: each step widens the column that saves the
        most lines for its points"""
        n = len(least)
        rows = [[self.pieces(c) for c in r] for r, sp in zip(cells + [hd], span + [False]) if not sp]

        def lines(ps, av):
            k = 1
            for p in ps:
                x = 0
                for wd, gp in p:
                    if x and x + gp + wd > av + .05:
                        k, x = k + 1, wd
                    else:
                        x += (gp if x else 0) + wd
                k += p is not ps[-1]
            return k

        def cost(j, w):
            """the table's height if column j were w wide; a little for every cell's own lines"""
            c = 0
            for i, r in enumerate(rows):
                v = lines(r[j], w - gap)
                c += max(v, other[i][j]) + .1 * v
            return c
        cols = least[:]
        free = full - sum(cols)
        if free <= 0:
            return cols[:-1] + [max(cols[-1], full - sum(cols[:-1]))]
        while free > .5:
            now = [[lines(r[j], cols[j] - gap) for j in range(n)] for r in rows]
            other = [[max([v for k, v in enumerate(r) if k != j] + [1]) for j in range(n)] for r in now]
            best = None
            for j in range(n):
                c0, top = cost(j, cols[j]), min(cols[j] + free, most[j])
                if top <= cols[j] or cost(j, top) >= c0 - .01:
                    continue
                lo, hi = cols[j], top           # the least width at which anything is saved
                while hi - lo > .5:
                    mid = (lo + hi) / 2
                    if cost(j, mid) < c0 - .01:
                        hi = mid
                    else:
                        lo = mid
                for x in (hi, top):
                    g = (c0 - cost(j, x)) / (x - cols[j])
                    if best is None or g > best[0]:
                        best = (g, j, x)
            if not best:
                break
            free -= best[2] - cols[best[1]]
            cols[best[1]] = best[2]
        wide = max(range(n), key=lambda j: most[j] - cols[j])
        cols[wide if most[wide] > cols[wide] else -1] += max(0, free)
        return cols

    def pieces(self, runs):
        """a cell as paragraphs of (word width, width of the space before it)"""
        out, gp = [[]], 0
        for s, f, size, _, _ in runs:
            for q in re.split(r'( +|\n)', s):
                if q == '\n':
                    out.append([])
                    gp = 0
                elif q.isspace() and q != '\xa0' and q:
                    gp = self.width(' ', f, size)
                elif q:
                    wd = self.width(q.replace('\xa0', ' '), f, size)
                    if gp or not out[-1]:
                        out[-1].append((wd, gp))
                    else:
                        out[-1][-1] = (out[-1][-1][0] + wd, out[-1][-1][1])
                    gp = 0
        return out

    def table(self, b, cap, w):
        _, head, rows, opt = b
        n = len(head)
        for r in rows:
            if len(r) != n:
                sys.exit('%s: a row of %d cells in a table of %d: %s' % (w, len(r), n, r))
        tight, wide = 'tight' in opt, 'wide' in opt
        m = re.search(r'w=([\d.,*]+)', opt)
        z = 9
        cells = [[self.runs(c, w, z) for c in r] for r in rows]
        hd = [self.runs(c, w, 8, 'HB', code=False) for c in head]
        span = [all(not c for c in r[1:]) and r[0].startswith('**') for r in rows]
        nat = lambda c: max([sum(a + b for a, b in p) for p in self.pieces(c)] + [0])
        long = lambda c: max([self.width(p.replace('\xa0', ' '), f, zz) for s, f, zz, _, _ in c
                              for p in re.split(r'[ \n]', s)] + [0])
        GAP = 9
        full = FW if wide else TW
        most = [max([nat(hd[j])] + [nat(r[j]) for r, sp in zip(cells, span) if not sp]) + GAP
                for j in range(n)]
        least = [max([long(hd[j])] + [long(r[j]) for r, sp in zip(cells, span) if not sp]) + GAP
                 for j in range(n)]
        if m:
            cols = [None if c == '*' else float(c) for c in m.group(1).split(',')]
            assert len(cols) == n, w + ': widths for %d columns, not %d: %s' % (len(cols), n, head)
            rest = full - sum(c or 0 for c in cols)
            stars = cols.count(None)
            cols = [rest / stars if c is None else c for c in cols]
        elif sum(most) <= full:
            cols = most[:-1] + [full - sum(most[:-1])]
        else:
            cols = self.fit(cells, span, hd, least, most, full, GAP)
        total = sum(cols)
        if total > FW + .5:
            self.warn.append('%s: a table is %d points wide: %s' % (w, total, head))
        x0 = min(0, TW - total)
        xs = [x0 + sum(cols[:j]) for j in range(n)]
        for j in range(n):
            if least[j] - GAP > cols[j] + .5:
                self.warn.append('%s: table "%s", column %d needs %d points, has %d' % (
                    w, plain(cap[3])[:40], j + 1, least[j] - GAP, cols[j]))

        def row(cs, skip, lead, rule=None, width=None):
            ls = [self.wrap(c, (width or cols[j]) - GAP) for j, c in enumerate(cs)]
            deep = max(len(l) for l in ls)
            o = []
            for j, l in enumerate(ls):
                for i, q in enumerate(l):
                    for op in self.ops(q, xs[j]):
                        o.append(op[:4] + (op[4] - i * lead,) + op[5:])
            return Line(skip, o, depth=(deep - 1) * lead)

        ident = object()
        capno = self._cap(w)

        def header(cont):
            c = self.caption(cap, w, capno, 26, x0, max(total, TW) - 54, cont)
            h = row(hd, 20.33, 10)
            h.ops += [('rule', x0, x0 + total, 11.33), ('rule', x0, x0 + total, -h.depth - 6.67)]
            h.tab = ident
            for l in c + [h]:
                l.keep = True
            return c + [h]
        ls = header(False)
        ls[0].marks.append(('cap', 'Table', capno, plain(cap[3]), w, cap[2]))
        pitch, lead = (12.6, 10) if tight else (19, 10.5)
        first = True
        for i, c in enumerate(cells):
            sk = (18.67 if not tight else 17.5) if first else pitch
            if span[i]:
                l = row([c[0]], sk if first else pitch + 3, lead, width=total)
                l.keep = True
            else:
                l = row(c, sk, lead)
            l.tab, l.cont = ident, (lambda: header(True)) if not first else None
            first = False
            ls.append(l)
        body = ls[-len(cells):]
        if len(body) > 3:
            body[0].keep = body[-2].keep = True
        self._tabend[ident] = (x0, x0 + total, 7 if not tight else 5)
        if height(ls, True) < 250 and 'fixed' not in opt:
            for l in ls[:-1]:
                l.keep = True
            return [Group(ls)]
        return ls

    # -- pages -------------------------------------------------------------------------------------

    def newpage(self, right=None):
        """the next page; right=True: a right-hand page, a blank one before it if need be"""
        if right and len(self.doc.pages) % 2:
            self.doc.pages.append(pdf.Page())
            self.kinds.append(None)
        self.doc.pages.append(pdf.Page())
        self.kinds.append({'head': None, 'sect': None})
        return self.doc.pages[-1]

    def left(self):
        return LEFT[(len(self.doc.pages) - 1) % 2]

    def label(self):
        """the present page's printed number"""
        n = len(self.doc.pages)
        if self.body is None:
            return roman(n)
        return str(n - self.body)

    def put(self, page, ops, y):
        x = self.left() + COL
        for o in ops:
            if o[0] == 't':
                _, dx, f, size, rise, s, link, wd = o
                page.show(self.f[f], f, size, x + dx, y + rise, s)
                if link:
                    page.links.append((x + dx, y - 3, x + dx + wd, y + 8, link))
            elif o[0] == 'rule':
                page.line(x + o[1], y + o[3], x + o[2], y + o[3], .6)
            elif o[0] == 'fig':
                o[2].draw(page, self.f, x + o[1], y + o[2].h)

    def mark(self, l, y):
        """labels, index entries and headings that stand on a line"""
        page, no = self.doc.pages[-1], self.label()
        at = len(self.doc.pages) - 1
        for m in l.marks:
            if m[0] == 'ix':
                self.index.append((m[1], no, at))
                page.dests['ix%d' % at] = 792
            elif m[0] == 'h':
                self.newrefs[m[3]] = no
                page.dests[m[3]] = y + 16
                self.toc.append((m[1], m[2], no, m[3]))
                self.doc.outline.append((m[1], m[2], at, y + 16))
                if m[1] == 2:
                    k = self.kinds[-1]
                    if not k['new']:
                        k['sect'], k['new'] = m[2], True
                    self.sect = m[2]
            elif m[0] == 'cap':
                key = m[4] + '#' + (m[5] or m[2])
                self.newrefs[key] = no
                page.dests[key] = y + l.skip + 4
                self.lists[m[1]].append((m[2], m[3], no, key))

    def paginate(self, seq, y0, head):
        """lay lines on pages; the first page is there already and its first baseline is y0"""
        page = self.doc.pages[-1]
        i, queue, top = 0, [], y0               # queue: (group, its index in seq) for the next page
        n = len(seq)
        self.kinds[-1].update(head=head, sect=self.sect, new=False)

        def finish(placed):
            for k, (l, y) in enumerate(placed):
                self.put(page, l.ops, y)
                self.mark(l, y)
                if l.tab is not None and (k + 1 == len(placed) or placed[k + 1][0].tab is not l.tab):
                    a, b, d = self._tabend[l.tab]
                    self.put(page, [('rule', a, b, 0)], y - l.depth - d)
        while i < n or queue:
            placed, y, moved = [], None, None
            where = []                          # for a placed line: its index in seq, or None

            def place(l, idx, least=0):
                nonlocal y
                sk = max(l.skip, 30 if moved and placed[-1:] == [moved] else least)
                ny = top - l.top if y is None else y - sk
                if ny - l.depth < BOTTOM - .01:
                    return False
                placed.append((l, ny))
                where.append(idx)
                y = ny - l.depth
                return True

            def group(g):
                """a whole group, or nothing of it"""
                nonlocal y
                keep = (len(placed), y)
                for l in g:
                    if not place(l, None):
                        del placed[keep[0]:], where[keep[0]:]
                        y = keep[1]
                        return False
                return True
            while queue:
                if not group(queue[0][0]):
                    if not placed:
                        self.warn.append('a figure or table taller than its page: ' + head)
                        for l in queue[0][0]:
                            place(l, None)
                        queue.pop(0)
                    break
                queue.pop(0)
                moved = placed[-1]
            start = i
            full = bool(queue)
            while i < n and not full:
                l = seq[i]
                if isinstance(l, Group):
                    if queue or not group(l):
                        queue.append((l, i))
                    i += 1
                    continue
                if l.page:
                    if placed or queue:
                        i += 1
                        break
                    i += 1
                    continue
                least = 0
                if l.cont and all(x is None for x in where):
                    for c in l.cont():
                        place(c, None)
                    least = 17.5
                # a long table doesn't overtake the tables and figures that wait for the next page
                late = queue and any(m[0] == 'cap' for m in l.marks)
                if not late and place(l, i, least):
                    i += 1
                    continue
                j = len(placed)                 # back to where a break is allowed
                while j and placed[j - 1][0].keep:
                    j -= 1
                if j and j < len(placed):
                    i = where[j]
                    del placed[j:], where[j:]
                    queue = [q for q in queue if q[1] < i]      # (one behind it is met again)
                elif not j and not late:
                    self.warn.append('%s: a page of lines that must not be parted' % head)
                break
            if not placed and i == start and not queue:
                raise Bad('nothing fits on a page: ' + head)
            finish(placed)
            if i < n or queue:
                page = self.newpage()
                self.kinds[-1].update(head=head, sect=self.sect, new=False)
                top = TOP
        return page

    def opening(self, no, title, key, level=1):
        """a chapter's first page"""
        page = self.newpage(right=True)
        x = self.left()
        c = x + COL
        self.sect = plain(title)
        if no:
            y = (683.89, 674.94, 678.46, 45.75, 655.5, 531.5)
            page.show(self.f['PI'], 'PI', 10, c, y[0], no)
        else:
            y = (0, 673.99, 677.45, 43.57, 658.84, 545.84)
        page.line(x, y[1], x + FW, y[1], .36)
        page.rect(c, y[2] - 3, y[3], 3)
        for i, l in enumerate(self.wrap(self.runs(title, '', 16, code=False), TW)):
            for o in self.ops(l, 0):
                page.show(self.f[o[2]], o[2], o[3], c + o[1], y[4] - 19 * i, o[5])
        at = len(self.doc.pages) - 1
        page.dests[key] = 792
        self.newrefs[key] = self.label()
        t = plain(title)
        self.doc.outline.append((level, '%s. %s' % (no, t) if no else t, at, 792))
        return y[5]

    def furniture(self):
        """running heads and page numbers"""
        for i, (p, k) in enumerate(zip(self.doc.pages, self.kinds)):
            if not k or k.get('bare'):
                continue
            x = LEFT[i % 2]
            no = str(i + 1 - self.body) if self.body is not None and i >= self.body else roman(i + 1)
            w = self.width(no, 'HB', 9)
            p.show(self.f['HB'], 'HB', 9, x if i % 2 else x + FW - w, 109.2, no)
            if k.get('open') or not k['head']:
                continue
            s = plain(k['head'] if i % 2 else k['sect'] or k['head'])
            s = quotes(s, '')[0]
            w = self.width(s, 'P', 9)
            p.show(self.f['P'], 'P', 9, x if i % 2 else x + FW - w, 679.44, s)
            p.line(x, 675, x + FW, 675, .36)

    # -- the whole ---------------------------------------------------------------------------------

    def build(self):
        self.doc = pdf.Doc({'Title': self.meta['title'], 'Subject': self.meta['subject'],
                            'Author': self.meta['author'], 'Creator': 'tools/manual/mkmanual.py'})
        for f in self.f.values():
            f.new, f.uni = {0: 0}, {}
        self.doc.fonts = self.f
        self.kinds, self.body = [], None
        self.toc, self.index, self.lists = [], [], {'Table': [], 'Figure': []}
        self.newrefs, self._seen, self._capno, self._tabend = {}, {}, {}, {}
        self.sect, self.warn = '', []
        self.cover()
        self.legal()
        front = len(self.doc.pages)
        self.contents()
        for f in self.files:
            if f[1] == 'front':
                self.chapter(f)
        # the numbered pages begin on a right-hand page
        if len(self.doc.pages) % 2:
            self.doc.pages.append(pdf.Page())
            self.kinds.append(None)
        self.body = len(self.doc.pages)
        self.front = front
        part = None
        for f in self.files:
            if f[1] == 'front':
                continue
            if f[5] != part and f[5]:
                part = f[5]
                self.partpage(part)
            elif f[1] == 'appendix' and part != 'A':
                part = 'A'
            self.chapter(f)
        self.indexpages()
        self.furniture()
        self.doc.labels = [(0, 'r', 1), (self.body, 'D', 1)]
        return self.newrefs

    def chapter(self, f):
        w, kind, no, title, b, _ = f
        name = {'chapter': 'Chapter ' + no, 'appendix': 'Appendix ' + no}.get(kind, '')
        y = self.opening(name, title, w)
        self.kinds[-1]['open'] = True
        self.toc.append((1, plain(title), self.label(), w, no if name else '', kind, f[5]))
        self._seen = {}
        self.paginate(self.flow(b, w), y, plain(title))

    def cover(self):
        p = self.newpage()
        self.kinds[-1]['bare'] = True
        c = self.left() + COL
        for i, l in enumerate(self.wrap(self.runs(self.meta['title'], '', 20), TW)):
            for o in self.ops(l, 0):
                p.show(self.f[o[2]], o[2], o[3], c + o[1], 601 - 24 * i, o[5])
        y = 601 - 24 * (i + 1) - 6
        for l in self.wrap(self.runs(self.meta['subtitle'], '', 11), TW):
            for o in self.ops(l, 0):
                p.show(self.f[o[2]], o[2], o[3], c + o[1], y, o[5])
            y -= 14
        p.show(self.f['P'], 'P', 10, c, 180, 'Document Number ' + self.meta['number'])
        self.doc.outline.append((1, 'Cover', 0, 792))

    def legal(self):
        p = self.newpage()
        self.kinds[-1]['bare'] = True
        x = self.left()
        c, y = x + COL, 660
        for b in blocks(open(DOCS + '/legal.md', encoding='utf-8').read().split('\n')):
            if b[0] == 'h':
                y -= 6
                p.show(self.f['HB'], 'HB', 8, c, y, plain(b[2]))
                y -= 12
                continue
            for l in self.wrap(self.runs(b[1], 'legal.md', 8), TW):
                for o in self.ops(l, 0):
                    p.show(self.f[o[2]], o[2], o[3], c + o[1], y + o[4], o[5])
                y -= 10
            y -= 8
        for i, s in enumerate((self.meta['title'], 'Document Number ' + self.meta['number'])):
            p.show(self.f['P'], 'P', 8, c, 133 - 10 * i, s)

    def contents(self):
        """contents and the lists of figures and tables, from the pass before"""
        old = getattr(self, 'old', None)
        y = self.opening('', 'Contents', 'contents')
        self.kinds[-1]['open'] = True
        ls = []

        def entry(txt, pg, key, dx, skip, font='P', num='', keep=False, size=10):
            r = [(txt + '\xa0\xa0\xa0\xa0' + pg, font, size, 0, key)]
            t = self.wrap(r, TW - dx - 18)
            for i, q in enumerate(t):
                ls.append(Line(12 if i else skip, self.ops(q, dx + (18 if i else 0)), keep=keep))
            if num:
                ls[-len(t)].ops.insert(0, ('t', -27, font, size, 0, num, None, 0))
        part = None
        for t in (old.toc if old else []):
            if t[0] == 1:
                if t[6] != part and t[6]:
                    part = t[6]
                    lab = 'Part %s' % (WORDS[part[0]] if part[0] < 11 else part[0])
                    ls.append(Line(38, [('t', -COL, 'HB', 10, 0, lab, 'part%d' % part[0], 50),
                                        ('t', 0, 'HB', 10, 0, part[1], 'part%d' % part[0], 200)],
                                   keep=True))
                    sk = 24
                else:
                    sk = 32
                txt = quotes(t[1], '')[0]
                entry(txt, t[2], t[3], 0, sk, 'PB', t[4] + '.' if t[4] else '', keep=True)
            elif t[0] in (2, 3):
                entry(quotes(t[1], '')[0], t[2], t[3], 18 * (t[0] - 1), 15 if t[0] == 2 else 13)
        if old and old.index:
            entry('Index', old.newrefs.get('index', '?'), 'index', 0, 32, 'PB')
        for l in ls[-2:]:
            l.keep = False
        self.paginate(ls or [Line(24, [])], y, 'Contents')
        for name in ('Figure', 'Table'):
            y = self.opening('', name + 's', 'list' + name)
            self.kinds[-1]['open'] = True
            self.toc.append((1, name + 's', self.label(), 'list' + name, '', 'front', None))
            ls = []
            for no, title, pg, key in (old.lists[name] if old else []):
                r = [(quotes(title, '')[0] + '\xa0\xa0\xa0\xa0' + pg, 'P', 10, 0, key)]
                for i, q in enumerate(self.wrap(r, TW - 72)):
                    ls.append(Line(12 if i else 15, self.ops(q, 72)))
                    if not i:
                        ls[-1].ops.insert(0, ('t', 0, 'HB', 9, 0, no, key, 50))
            self.paginate(ls or [Line(24, [])], y, name + 's')

    def partpage(self, part):
        p = self.newpage(right=True)
        k = self.kinds[-1]
        k['bare'] = True
        x = self.left()
        c = x + COL
        p.line(x, 674.94, x + FW, 674.94, .36)
        p.rect(c, 675.46, 45.75, 3)
        lab = 'PART ' + (WORDS[part[0]].upper() if part[0] < 11 else str(part[0]))
        p.show(self.f['HB'], 'HB', 10, c, 683.89, lab)
        p.show(self.f['P'], 'P', 20, c, 650, part[1])
        p.dests['part%d' % part[0]] = 792
        self.newrefs['part%d' % part[0]] = self.label()
        self.doc.outline.append((0, '%s: %s' % (lab.title(), part[1]), len(self.doc.pages) - 1, 792))
        y = 560
        for f in self.files:
            if f[5] == part:
                s = 'Chapter %s' % f[2]
                p.show(self.f['HB'], 'HB', 9, c, y, s)
                for q in self.wrap(self.runs(f[3], f[0], 10, link=f[0]), TW - 72):
                    self.put(p, [o[:1] + (o[1] + 72,) + o[2:] for o in self.ops(q, 0)], y)
                    y -= 12
                y -= 8

    def indexpages(self):
        if not self.index:
            return
        tree = {}
        see = {}
        for e, no, at in self.index:
            if '->' in e:
                a, b = (q.strip() for q in e.split('->'))
                see.setdefault(a, set()).add(b)
                continue
            a, _, b = (q.strip() for q in e.partition(': '))
            t = tree.setdefault(a, {}).setdefault(b, [])
            if (no, at) not in t:
                t.append((no, at))
        order = lambda s: (re.sub(r'[^a-z0-9 ]', '', plain(s).lower()), s)
        key = lambda s: order(s)[0][:1].upper() if order(s)[0][:1].isalpha() else '0'
        y = self.opening('', 'Index', 'index')
        self.kinds[-1]['open'] = True
        self.kinds[-1].update(head='Index', sect='Index')
        self.newrefs['index'] = self.label()
        w = (FW - 24) / 2
        rows, letter = [], None

        def add(txt, pages, dx, skip, tail=''):
            r = self.runs(txt, 'index')
            for i, (no, at) in enumerate(pages):
                r.append((', ', 'P', 10, 0, None))
                r.append((no, 'P', 10, 0, 'ix%d' % at))
            if tail:
                r += self.runs(tail, 'index')
            for i, l in enumerate(self.wrap(r, w - dx - 18, w - dx)):
                rows.append((12 if i else skip, self.ops(l, dx + (18 if i else 0)), None))
        for a in sorted(set(tree) | set(see), key=order):
            k = key(a)
            if k != letter:
                letter = k
                rows.append((26, [('t', 0, 'HB', 10, 0, {'0': 'Symbols and numbers'}.get(k, k),
                                   None, 0)], 'letter'))
            subs = tree.get(a, {})
            tail = ''.join(' *See* ' + b for b in sorted(see[a])) if a in see else ''
            if tail:
                tail = '.' + tail if not subs else '. *See also* ' + tail[7:]
            add(a, subs.get('', []), 0, 14, tail)
            for b in sorted(q for q in subs if q):
                add(b, subs[b], 9, 12)
        page, col, i = self.doc.pages[-1], 0, 0
        while i < len(rows):
            yy = None
            while i < len(rows):
                sk, ops, kind = rows[i]
                ny = y if yy is None else yy - sk
                need = 28 if kind else 0
                if ny - need < BOTTOM:
                    break
                x0 = self.left() + (270 if col else 0)
                for o in ops:
                    _, dx, f, size, rise, s, link, wd = o
                    page.show(self.f[f], f, size, x0 + dx, ny + rise, s)
                    if link:
                        page.links.append((x0 + dx, ny - 3, x0 + dx + wd, ny + 8, link))
                yy = ny
                i += 1
            if col and i < len(rows):
                page = self.newpage()
                self.kinds[-1].update(head='Index', sect='Index')
                y, col = TOP, 0
            else:
                col = 1


def roman(n):
    o = ''
    for v, s in ((100, 'c'), (90, 'xc'), (50, 'l'), (40, 'xl'), (10, 'x'), (9, 'ix'), (5, 'v'),
                 (4, 'iv'), (1, 'i')):
        while n >= v:
            o, n = o + s, n - v
    return o


# -- writing the numbers back ----------------------------------------------------------------------

def fix(book):
    """numbers, reference texts, figures and the contents page of docs/manual"""
    changed = 0
    for w, kind, no, title, _, _ in book.files:
        p = DOCS + '/' + w
        s = old = open(p, encoding='utf-8', newline='').read()
        if no:
            s = re.sub(r'^# .*', lambda m: '# %s %s. %s' % (kind.title(), no, title), s, count=1)
        caps = iter(book.captions.get(w, []))
        s = re.sub(r'(?m)^((?:<a id="[^"]+"></a>)?)\*\*(Table|Figure)\b[^*]*\*\*',
                   lambda m: '%s**%s**' % (m.group(1), next(caps)[1]), s)

        def link(m):
            t, href = m.group(1), m.group(2)
            if '://' in href or href.startswith('../') or not GENERATED.match(t):
                return m.group(0)
            r = book.reference(href, w)[0]
            return '[%s](%s)' % (r, href) if r and r != ' '.join(t.split()) else m.group(0)
        s = re.sub(r'(?<!!)\[([^\]]*)\]\(([^)\s]+)\)', link, s)
        nf = [0]

        def alt(m):
            nf[0] += 1
            return '![Figure %s-%d](figures/%s.svg)' % (no, nf[0], m.group(1))
        s = re.sub(r'(?m)^!\[[^\]]*\]\((?:figures/)?([\w-]+)\.svg\)', alt, s)
        if s != old:
            open(p, 'w', encoding='utf-8', newline='').write(s)
            changed += 1
    os.makedirs(DOCS + '/figures', exist_ok=True)
    want = {}
    for name, f in book.figs.items():
        want[name + '.svg'] = f.svg()
    for name, s in want.items():
        p = DOCS + '/figures/' + name
        if not os.path.exists(p) or open(p, encoding='utf-8', newline='').read() != s:
            open(p, 'w', encoding='utf-8', newline='').write(s)
            changed += 1
    for name in os.listdir(DOCS + '/figures'):
        if name not in want:
            print('figures/%s belongs to no chapter' % name)
    o = ['# ' + book.meta['title'], '', book.meta['subtitle'], '',
         'The typeset manual is [%s](%s).' % (book.meta['pdf'], book.meta['pdf']),
         '`python tools/manual/mkmanual.py --fix` makes it from the chapters below, and also this '
         'page.', '[book.txt](book.txt) lists the chapters; '
         '[mkmanual.py](../../tools/manual/mkmanual.py) says how they are', 'marked up.', '']
    part = None
    for w, kind, no, title, _, pt in book.files:
        if pt != part and pt:
            o += ['', '## Part %s: %s' % (WORDS[pt[0]], pt[1]), '']
        elif kind != 'chapter' and part is not None and pt is None:
            o += ['', '## Appendixes and glossary', '']
        part = pt
        o.append('* [%s%s](%s)' % ('%s %s. ' % (kind.title(), no) if no else '', plain(title), w))
    s = '\n'.join(o) + '\n'
    p = DOCS + '/README.md'
    if not os.path.exists(p) or open(p, encoding='utf-8', newline='').read() != s:
        open(p, 'w', encoding='utf-8', newline='').write(s)
        changed += 1
    return changed


def main():
    a = sys.argv[1:]
    book = Book()
    out = a[a.index('-o') + 1] if '-o' in a else DOCS + '/' + book.meta['pdf']

    class Old:
        pass
    book.old = None
    for n in range(8):
        r = book.build()
        o = Old()
        o.toc, o.lists, o.index, o.newrefs = book.toc, book.lists, book.index, r
        same = book.old is not None and book.old.newrefs == r and book.old.toc == book.toc
        book.old = o
        for k, v in r.items():
            if k in book.refs:
                book.refs[k][3] = v
        if same:
            break
    else:
        print('the page numbers do not settle')
    bad = book.doc.save(out)
    for x in sorted(set(book.warn)):
        print('warning:', x)
    for x in sorted(bad):
        print('warning: a link to nowhere:', x)
    for w, *_ in book.files:
        for k, v in book.refs.items():
            if v[0] in ('table', 'figure') and k.startswith(w + '#') and k not in book.used:
                print('warning: %s: the text does not mention %s (%s)' % (w, v[1], v[2]))
    if '--fix' in a:
        print('%d files written in docs/manual' % fix(book))
    print('%s: %d pages, %d tables, %d figures, %d index entries, %d passes, %.1f MB' % (
        out, len(book.doc.pages), len(book.lists['Table']), len(book.lists['Figure']),
        len(set(book.index)), n + 1, os.path.getsize(out) / 1e6))


if __name__ == '__main__':
    main()
