"""
fig.py - a small drawing board for the manual's figures

A figure is drawn once, in points, with the origin at the top left and y going down; svg() writes it
for the Markdown chapters and mkmanual.py draws the same list of shapes on the PDF's page. The
figures themselves are in figures.py.

Black lines, a few grays, Helvetica-Bold labels: the look of Silicon Graphics' line drawings.
"""

LEAD = 1.2                                      # a label's line pitch, in font sizes
FONTS = {'HB': 'font-weight="bold"', 'HBI': 'font-weight="bold" font-style="italic"',
         'C': '', 'P': '', 'PI': 'font-style="italic"'}
FAMILY = {'H': 'Helvetica, Arial, sans-serif', 'C': "'Courier New', Courier, monospace",
          'P': "Palatino, 'Palatino Linotype', 'Book Antiqua', serif"}


class Fig:
    def __init__(self, w, h):
        self.w, self.h, self.ops = w, h, []

    # -- shapes ------------------------------------------------------------------------------------

    def path(self, pts, w=.6, dash=None, fill=None, close=False, gray=0, round=False):
        self.ops.append(('path', [tuple(p) for p in pts], w, dash, fill, close, gray, round))

    def line(self, *xy, w=.6, dash=None, arrow='', gray=0, size=4.5):
        """a line through x1, y1, x2, y2, ...; arrow: '>' at its end, '<' at its start"""
        pts = list(zip(xy[::2], xy[1::2]))
        cut = lambda a, b: self._head(a, b, size, gray)
        if '<' in arrow:
            pts[0] = cut(pts[1], pts[0])
        if '>' in arrow:
            pts[-1] = cut(pts[-2], pts[-1])
        self.path(pts, w=w, dash=dash, gray=gray)

    def _head(self, a, b, size, gray):
        dx, dy = b[0] - a[0], b[1] - a[1]
        n = (dx * dx + dy * dy) ** .5 or 1
        dx, dy = dx / n, dy / n
        q, r = (b[0] - size * dx, b[1] - size * dy), size * .38
        self.path([b, (q[0] - r * dy, q[1] + r * dx), (q[0] + r * dy, q[1] - r * dx)], w=0,
                  fill=gray, close=True)
        return q

    def rect(self, x, y, w, h, fill=None, lw=.6, dash=None, gray=0):
        self.path([(x, y), (x + w, y), (x + w, y + h), (x, y + h)], w=lw, dash=dash, fill=fill,
                  close=True, gray=gray)

    def rrect(self, x, y, w, h, r=6, fill=None, lw=.6, dash=None):
        k = r * .4477
        self.path([(x + r, y), (x + w - r, y), (x + w - k, y, x + w, y + k, x + w, y + r),
                   (x + w, y + h - r), (x + w, y + h - k, x + w - k, y + h, x + w - r, y + h),
                   (x + r, y + h), (x + k, y + h, x, y + h - k, x, y + h - r), (x, y + r),
                   (x, y + k, x + k, y, x + r, y)], w=lw, fill=fill, close=True, dash=dash)

    def oval(self, cx, cy, rx, ry=None, fill=None, lw=.6, dash=None):
        ry = ry or rx
        a, b = rx * .5523, ry * .5523
        self.path([(cx + rx, cy), (cx + rx, cy + b, cx + a, cy + ry, cx, cy + ry),
                   (cx - a, cy + ry, cx - rx, cy + b, cx - rx, cy),
                   (cx - rx, cy - b, cx - a, cy - ry, cx, cy - ry),
                   (cx + a, cy - ry, cx + rx, cy - b, cx + rx, cy)], w=lw, fill=fill, close=True,
                  dash=dash)

    def text(self, x, y, s, size=8, font='HB', a='s', gray=0):
        """a label; y is its baseline; a: 's' starts at x, 'm' is centred on it, 'e' ends there"""
        for i, t in enumerate(str(s).split('\n')):
            self.ops.append(('text', x, y + i * size * LEAD, t, size, font, a, gray))

    def box(self, x, y, w, h, s='', fill=None, size=8, font='HB', lw=.6, dash=None, r=0, a='m'):
        """a rectangle with a label in its middle"""
        (self.rrect(x, y, w, h, r, fill, lw, dash) if r else
         self.rect(x, y, w, h, fill, lw, dash))
        n = s.count('\n') + 1
        base = y + h / 2 + size * .36 - (n - 1) * size * LEAD / 2
        self.text(x + w / 2 if a == 'm' else x + 5, base, s, size, font, a)

    def bus(self, x1, y1, x2, y2, t=7, s='', arrow='', size=8, fill=1):
        """a wide arrow or bar for a bus, horizontal or vertical"""
        across = y1 == y2
        a, b, m = (x1, x2, y1) if across else (y1, y2, x1)
        h = t * .9
        pts = [(a, m - t / 2)] if '<' not in arrow else [(a, m), (a + h, m - t), (a + h, m - t / 2)]
        pts += [(b, m - t / 2), (b, m + t / 2)] if '>' not in arrow else \
            [(b - h, m - t / 2), (b - h, m - t), (b, m), (b - h, m + t), (b - h, m + t / 2)]
        pts += [(a, m + t / 2)] if '<' not in arrow else [(a + h, m + t / 2), (a + h, m + t)]
        self.path(pts if across else [(q, p) for p, q in pts], fill=fill, close=True)
        if s:
            self.text((x1 + x2) / 2, y1 - t - 3, s, size, a='m')

    def brace(self, x, y1, y2, s='', side=1, size=8):
        """a square bracket beside a span of rows, with a label"""
        self.line(x, y1, x + 5 * side, y1, x + 5 * side, y2, x, y2)
        self.text(x + 9 * side, (y1 + y2) / 2 + size * .36 - s.count('\n') * size * LEAD / 2, s,
                  size, a='s' if side > 0 else 'e')

    # -- pictures that recur -----------------------------------------------------------------------

    def bits(self, x, y, w, fields, top=31, h=17, size=7, ends=True, low=0, gray='reserved'):
        """a register or word: fields are (high, low, name); the bit numbers stand above"""
        n = top - low + 1
        at = lambda b: x + w * (top + 1 - b) / n       # the left edge of the cell above bit b - 1
        for hi, lo, name in fields:
            l, r = at(hi + 1), at(lo)
            empty = name in ('', '-')
            self.rect(l, y, r - l, h, fill=.88 if empty else None)
            if not empty:
                k = name.count('\n') + 1
                self.text((l + r) / 2, y + h / 2 + size * .36 - (k - 1) * size * .55,
                          name, size, a='m')
            if ends:
                if hi == lo:
                    self.text((l + r) / 2, y - 3, hi, 6, a='m')
                elif r - l < 16:
                    self.text((l + r) / 2, y - 3, '%d:%d' % (hi, lo), 5.5, a='m')
                else:
                    self.text(l + 1.5, y - 3, hi, 6)
                    self.text(r - 1.5, y - 3, lo, 6, a='e')

    def stack(self, x, y, w, rows, size=8, fill=None):
        """boxes one under another: rows are (height, label[, gray])"""
        for r in rows:
            self.box(x, y, w, r[0], r[1], fill=r[2] if len(r) > 2 else fill, size=size)
            y += r[0]
        return y

    # -- output ------------------------------------------------------------------------------------

    def svg(self):
        n = lambda v: ('%.2f' % v).rstrip('0').rstrip('.')
        g = lambda v: 'none' if v is None else '#%02x%02x%02x' % ((round(255 * v),) * 3)
        o = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %s %s" width="%s" height="%s">' % (
            n(self.w), n(self.h), n(self.w * 1.5), n(self.h * 1.5)),
            '<rect width="100%" height="100%" fill="#ffffff"/>']
        for op in self.ops:
            if op[0] == 'path':
                _, pts, w, dash, fill, close, gray, rnd = op
                d = ''.join(('C' if len(p) == 6 else 'L' if i else 'M') + ' '.join(n(v) for v in p)
                            for i, p in enumerate(pts))
                o.append('<path d="%s%s" fill="%s"%s%s%s/>' % (
                    d, 'Z' if close else '', g(fill),
                    ' stroke="%s" stroke-width="%s"' % (g(gray), n(w)) if w else '',
                    ' stroke-dasharray="%s"' % ' '.join(n(v) for v in dash) if dash else '',
                    ' stroke-linecap="round"' if rnd else ''))
            else:
                _, x, y, s, size, font, a, gray = op
                s = s.replace('&', '&amp;').replace('<', '&lt;')
                o.append('<text x="%s" y="%s" font-family="%s" font-size="%s" %s%s%s>%s</text>' % (
                    n(x), n(y), FAMILY[font[0]], n(size), FONTS[font],
                    {'s': '', 'm': ' text-anchor="middle"', 'e': ' text-anchor="end"'}[a],
                    ' fill="%s"' % g(gray) if gray else '', s))
        return '\n'.join(o + ['</svg>', ''])

    def draw(self, page, fonts, x, y):
        """onto a PDF page, the figure's top left corner at x, y"""
        for op in self.ops:
            if op[0] == 'path':
                _, pts, w, dash, fill, close, gray, rnd = op
                page.path([tuple(v + x if i % 2 == 0 else y - v for i, v in enumerate(p))
                           for p in pts], w=w, dash=dash, fill=fill, close=close, gray=gray,
                          round=rnd)
            else:
                _, tx, ty, s, size, font, a, gray = op
                f = fonts[font]
                wd = f.width(s) * size / 1000
                tx -= {'s': 0, 'm': wd / 2, 'e': wd}[a]
                page.show(f, font, size, x + tx, y - ty, s, gray)
