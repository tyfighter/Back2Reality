"""
pdf.py - write a PDF file: pages, embedded TrueType fonts, links, an outline and page labels

Used by mkmanual.py; needs nothing but Python. The coordinates are PDF's own: points, the origin at
the bottom left of the page.
"""
import zlib

W, H = 612, 792                                 # US letter


def num(x):
    s = '%.2f' % x
    s = s.rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s


def text(s):
    """a PDF text string"""
    if all(32 <= ord(c) < 127 for c in s):
        return '(' + s.replace('\\', r'\\').replace('(', r'\(').replace(')', r'\)') + ')'
    return '<FEFF' + s.encode('utf-16-be').hex().upper() + '>'


class Page:
    def __init__(self):
        self.ops, self.links, self.dests = [], [], {}

    def line(self, x1, y1, x2, y2, w=.6, dash=None, gray=0):
        self.path([(x1, y1), (x2, y2)], w=w, dash=dash, gray=gray)

    def path(self, pts, w=.6, dash=None, gray=0, fill=None, close=False, round=False):
        """a line through points; a point of six numbers is a curve's two controls and its end"""
        o = ['q', num(w) + ' w', num(gray) + ' G']
        if round:
            o.append('1 J 1 j')
        if dash:
            o.append('[%s] 0 d' % ' '.join(num(d) for d in dash))
        if fill is not None:
            o.append(num(fill) + ' g')
        for i, p in enumerate(pts):
            o.append(' '.join(num(v) for v in p) + (' c' if len(p) == 6 else ' l' if i else ' m'))
        if close:
            o.append('h')
        o.append(('B' if w else 'f') if fill is not None else 'S')
        o.append('Q')
        self.ops.append(' '.join(o))

    def rect(self, x, y, w, h, fill=0):
        self.ops.append('q %s g %s %s %s %s re f Q' % tuple(num(v) for v in (fill, x, y, w, h)))

    def show(self, font, key, size, x, y, s, gray=0):
        """a string in one font, with its pairs kerned"""
        o, run = [], ''
        for i, c in enumerate(s):
            run += '%04X' % font.use(c)
            k = font.pair(c, s[i + 1]) if i + 1 < len(s) else 0
            if k:
                o.append('<%s>%s' % (run, num(-k)))
                run = ''
        if run:
            o.append('<%s>' % run)
        g = '%s g ' % num(gray) if gray else ''
        self.ops.append('%sBT /%s %s Tf %s %s Td [%s] TJ ET%s' % (
            g, key, num(size), num(x), num(y), ''.join(o), ' 0 g' if gray else ''))


class Doc:
    def __init__(self, info):
        self.info, self.pages, self.obj = info, [], [None]
        self.fonts = {}                         # key -> Font
        self.outline = []                       # (level, title, page index, y)
        self.labels = []                        # (page index, style, first number)

    def add(self, body):
        self.obj.append(body if isinstance(body, bytes) else body.encode('latin-1'))
        return len(self.obj) - 1

    def stream(self, d, extra=''):
        z = zlib.compress(d if isinstance(d, bytes) else d.encode('latin-1'), 9)
        return self.add(b'<< /Length %d /Filter /FlateDecode%s >>\nstream\n' % (
            len(z), extra.encode()) + z + b'\nendstream')

    def _font(self, f):
        data = f.subset()
        file = self.stream(data, ' /Length1 %d' % len(data))
        name = 'BACKTO+' + f.name.replace(' ', '')
        k = 1000 / f.upm
        fixed = f.width('i') == f.width('M')
        flags = 4 | (1 if fixed else 0) | (64 if f.italic else 0)
        d = self.add('<< /Type /FontDescriptor /FontName /%s /Flags %d /FontBBox [%s] /ItalicAngle '
                     '%s /Ascent %s /Descent %s /CapHeight %s /StemV %d /FontFile2 %d 0 R >>' % (
                         name, flags, ' '.join(num(v * k) for v in f.bbox), num(f.italic),
                         num(f.asc * k), num(f.desc * k), num(f.cap * k),
                         140 if 'Bold' in f.name else 80, file))
        c = self.add('<< /Type /Font /Subtype /CIDFontType2 /BaseFont /%s /CIDSystemInfo << '
                     '/Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor '
                     '%d 0 R /CIDToGIDMap /Identity /DW 1000 /W [0 [%s]] >>' % (
                         name, d, ' '.join(num(w) for w in f.widths())))
        u = sorted(f.uni.items())
        cm = ['/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << '
              '/Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def /CMapName /U def '
              '/CMapType 2 def 1 begincodespacerange <0000> <FFFF> endcodespacerange']
        for i in range(0, len(u), 100):
            cm.append('%d beginbfchar' % len(u[i:i + 100]))
            cm += ['<%04X> <%s>' % (g, ch.encode('utf-16-be').hex().upper()) for g, ch in
                   u[i:i + 100]]
            cm.append('endbfchar')
        cm.append('endcmap CMapName currentdict /CMap defineresource pop end end')
        m = self.stream('\n'.join(cm))
        return self.add('<< /Type /Font /Subtype /Type0 /BaseFont /%s /Encoding /Identity-H '
                        '/DescendantFonts [%d 0 R] /ToUnicode %d 0 R >>' % (name, c, m))

    def save(self, path):
        content = [self.stream('\n'.join(p.ops)) for p in self.pages]
        fonts = self.add('<< %s >>' % ' '.join('/%s %d 0 R' % (k, self._font(f))
                                               for k, f in sorted(self.fonts.items())
                                               if len(f.new) > 1))
        first = len(self.obj)
        tree = first + len(self.pages)
        num_of = lambda i: first + i
        where = {}
        for i, p in enumerate(self.pages):
            for name, y in p.dests.items():
                where[name] = (i, y)
        dest = lambda i, y: '[%d 0 R /XYZ 0 %s null]' % (num_of(i), num(min(H, y)))
        annots, bad = {}, set()
        for i, p in enumerate(self.pages):
            a = []
            for x1, y1, x2, y2, name in p.links:
                if name not in where:
                    bad.add(name)
                    continue
                a.append('<< /Type /Annot /Subtype /Link /Border [0 0 0] /Rect [%s] /Dest %s >>' % (
                    ' '.join(num(v) for v in (x1, y1, x2, y2)), dest(*where[name])))
            annots[i] = a
        for i, p in enumerate(self.pages):
            self.add('<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %d %d] /Resources << /Font %d 0 '
                     'R >> /Contents %d 0 R%s >>' % (
                         tree, W, H, fonts, content[i],
                         ' /Annots [%s]' % '\n'.join(annots[i]) if annots[i] else ''))
        self.add('<< /Type /Pages /Count %d /Kids [%s] >>' % (
            len(self.pages), ' '.join('%d 0 R' % num_of(i) for i in range(len(self.pages)))))
        out = self._outline(dest)
        labels = ' '.join('%d << /S /%s /St %d >>' % l for l in self.labels)
        cat = self.add('<< /Type /Catalog /Pages %d 0 R /Outlines %d 0 R /PageMode /UseOutlines '
                       '/PageLabels << /Nums [%s] >> /Lang (en-US) >>' % (tree, out, labels))
        info = self.add('<< %s >>' % ' '.join('/%s %s' % (k, text(v))
                                              for k, v in self.info.items()))
        with open(path, 'wb') as f:
            f.write(b'%PDF-1.5\n%\xe2\xe3\xcf\xd3\n')
            pos = [0]
            for i, b in enumerate(self.obj[1:], 1):
                pos.append(f.tell())
                f.write(b'%d 0 obj\n' % i + b + b'\nendobj\n')
            x = f.tell()
            f.write(b'xref\n0 %d\n0000000000 65535 f \n' % len(self.obj))
            for p in pos[1:]:
                f.write(b'%010d 00000 n \n' % p)
            f.write(b'trailer\n<< /Size %d /Root %d 0 R /Info %d 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (
                len(self.obj), cat, info, x))
        return bad

    def _outline(self, dest):
        root = self.add('')
        items = self.outline
        nums = [self.add('') for _ in items]
        kids = {None: []}
        stack = []                              # (level, index)
        parent = []
        for i, (lv, *_) in enumerate(items):
            while stack and stack[-1][0] >= lv:
                stack.pop()
            p = stack[-1][1] if stack else None
            parent.append(p)
            kids.setdefault(p, []).append(i)
            stack.append((lv, i))
        for p, ks in kids.items():
            for j, i in enumerate(ks):
                _, title, page, y = items[i]
                s = '<< /Title %s /Parent %d 0 R /Dest %s' % (
                    text(title), root if p is None else nums[p], dest(page, y))
                if j:
                    s += ' /Prev %d 0 R' % nums[ks[j - 1]]
                if j + 1 < len(ks):
                    s += ' /Next %d 0 R' % nums[ks[j + 1]]
                if i in kids:                   # closed: a negative count
                    s += ' /First %d 0 R /Last %d 0 R /Count -%d' % (
                        nums[kids[i][0]], nums[kids[i][-1]], len(kids[i]))
                self.obj[nums[i]] = (s + ' >>').encode('latin-1')
        k = kids[None]
        self.obj[root] = ('<< /Type /Outlines' + (' /First %d 0 R /Last %d 0 R /Count %d' % (
            nums[k[0]], nums[k[-1]], len(k)) if k else '') + ' >>').encode('latin-1')
        return root
