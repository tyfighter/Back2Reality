"""
figures.py - the manual's figures

Each function draws one figure and returns it (fig.py says how); its name, with - for _, is the name
the chapters use: ![](figures/mpg-block.svg). Up to 333 points wide a figure stands in the text
column, up to 504 it starts at the left edge of the page's frame.
"""
from fig import Fig

FIGURES = {}
SHADE, LIGHT = .82, .93                         # grays: a block that matters, a board's background


def figure(f):
    FIGURES[f.__name__.replace('_', '-')] = f
    return f


# -- 1: the pipe -----------------------------------------------------------------------------------

@figure
def arch_pipe():
    f = Fig(504, 380)
    f.bus(78, 14, 426, 14, t=14, arrow='<>')
    f.text(252, 17, 'MP Bus or FCI', 8, a='m')
    f.rect(78, 40, 348, 134, fill=LIGHT)
    f.text(84, 52, 'Geometry board')
    f.box(178, 48, 148, 24, 'Host interface (MPG or FCG)', fill=1)
    f.box(178, 88, 148, 24, 'Command Processor', fill=1)
    f.line(252, 21, 252, 48, arrow='<>')
    f.line(252, 72, 252, 88, arrow='>')
    xs = [90 + i * 47 for i in range(7)]
    f.line(252, 112, 252, 122)
    f.line(xs[0] + 20, 122, xs[6] + 20, 122)
    for i, x in enumerate(xs):
        if i == 5:
            f.text(x + 20, 148, '. . .', 9, a='m')
            continue
        f.box(x, 132, 40, 18, 'GE %s' % (i if i < 5 else 'n'), size=7.5, fill=1)
        f.box(x, 150, 40, 14, 'GEF', size=7, fill=SHADE)
        f.line(x + 20, 122, x + 20, 132, arrow='>', size=3.5)
        f.line(x + 20, 164, x + 20, 184, arrow='>', size=3.5)
    f.bus(78, 191, 426, 191, t=14)
    f.text(252, 194, 'Triangle Bus', 8, a='m')
    for b in range(2):
        x, d = 78 + b * 180, (3, 2) if b else None
        f.rect(x, 216, 168, 92, fill=LIGHT, dash=d)
        for k in range(5):
            f.box(x + 7 + k * 31, 224, 29, 24, 'FG', size=7, fill=1)
            f.line(x + 21.5 + k * 31, 198, x + 21.5 + k * 31, 224, arrow='>', size=3.5, dash=d)
            f.line(x + 21.5 + k * 31, 248, x + 21.5 + k * 31, 260, arrow='>', size=3.5)
            for q in range(16):
                f.rect(x + 7 + k * 31 + q % 8 * 3.625, 260 + q // 8 * 9, 3.625, 9, fill=SHADE, lw=.35)
        f.text(x + 84, 288, '80 Image Engines', 7, 'P', a='m')
        f.text(x + 84, 301, 'Raster memory board', a='m')
        f.line(x + 84, 308, x + 84, 334, arrow='>', dash=d)
    f.box(78, 334, 348, 26, 'Display generator', fill=LIGHT)
    f.line(252, 360, 252, 374, arrow='>')
    f.text(258, 376, 'Monitor, video outputs', 7, 'P')
    f.text(252, 325, 'Video bus', 7, 'HBI', a='m')
    f.line(426, 270, 452, 270, 452, 100, 326, 100, arrow='>')
    f.text(457, 188, 'Readback\nBus', 7, 'HBI')
    f.line(178, 60, 52, 60, 52, 347, 78, 347, arrow='<>')
    f.text(47, 200, 'Video\ncontrol\nbus', 7, 'HBI', a='e')
    return f


@figure
def arch_flows():
    f = Fig(504, 226)
    names = ('Main memory', 'Host interface', 'Command Processor', 'Geometry Engines',
             'Raster memory', 'Display generator')
    titles = ('Drawing, images,\ntextures', 'Reading pixels', 'Copying pixels', 'Display lists,\nmessages')
    for p, t in enumerate(titles):
        x = p * 131
        for i, n in enumerate(names):
            f.box(x + 14, 4 + i * 32, 84, 18, n, size=7,
                  fill=(1, 1, SHADE, SHADE, 1, 1)[i])
        f.text(x + 56, 205, t, 7.5, 'HBI', a='m')
        c = x + 56
        y = [4 + i * 32 for i in range(6)]
        def down(a, b, at=c, w=1.4):
            for i in range(a, b):
                f.line(at, y[i] + 18, at, y[i + 1], arrow='>', w=w)
        if p == 0:
            down(0, 5)
        elif p == 1:
            f.line(x + 98, y[4] + 9, x + 110, y[4] + 9, x + 110, y[2] + 9, x + 98, y[2] + 9, arrow='>', w=1.4)
            down(2, 3)
            f.line(x + 14, y[3] + 9, x + 4, y[3] + 9, x + 4, y[1] + 9, x + 14, y[1] + 9, arrow='>', w=1.4)
            f.line(c, y[1], c, y[0] + 18, arrow='>', w=1.4)
        elif p == 2:
            f.line(x + 98, y[4] + 9, x + 110, y[4] + 9, x + 110, y[2] + 9, x + 98, y[2] + 9, arrow='>', w=1.4)
            down(2, 4)
        else:
            down(0, 3)
            f.line(x + 14, y[3] + 9, x + 4, y[3] + 9, x + 4, y[1] + 9, x + 14, y[1] + 9, arrow='>', w=1.4)
            f.line(x + 98, y[1] + 9, x + 110, y[1] + 9, x + 110, y[5] + 9, x + 98, y[5] + 9, arrow='>', w=1.4)
            f.line(x + 34, y[1], x + 34, y[0] + 18, arrow='>', w=1.4)
    return f


# -- 2: the boards ---------------------------------------------------------------------------------

@figure
def boards_geometry():
    f = Fig(333, 262)
    f.rect(0, 26, 333, 204, fill=LIGHT)
    f.line(40, 6, 40, 40, arrow='<>')
    f.text(46, 16, 'MP Bus or FCI', 7, 'P')
    f.line(124, 6, 124, 40, arrow='<>')
    f.text(130, 16, 'Video control bus', 7, 'P')
    f.line(296, 6, 296, 76, 124, 76, 124, 86, arrow='>')
    f.text(290, 16, 'Readback Bus', 7, 'P', a='e')
    f.box(14, 40, 136, 26, 'Host interface\n(MPG or FCG)', size=7.5, fill=1)
    f.box(14, 86, 136, 26, 'Command Processor (CP2)', size=7.5, fill=1)
    f.box(196, 40, 60, 26, 'EEPROM\n256 KB', size=7, fill=SHADE)
    f.box(196, 86, 60, 26, 'Microcode\nSRAM', size=7, fill=SHADE)
    f.line(150, 53, 196, 53, arrow='<>')
    f.line(150, 99, 196, 99, arrow='<>')
    f.text(173, 95, '32', 6.5, 'P', a='m')
    f.line(60, 66, 60, 86, arrow='>')
    f.text(64, 79, '32', 6.5, 'P')
    f.line(82, 112, 82, 122)
    f.line(41, 122, 291, 122)
    f.text(86, 119, '48', 6.5, 'P')
    for i, n in enumerate(('0', '1', '2', None, 'n')):
        x = 14 + i * 62.5
        if n is None:
            f.text(x + 27, 160, '. . .', 9, a='m')
            f.text(x + 30, 214, 'Geometry\nEngines', 7.5, a='m')
            continue
        f.line(x + 27, 122, x + 27, 130, arrow='>', size=3.5)
        f.box(x, 130, 54, 20, 'GEF', size=7.5, fill=1)
        f.box(x, 160, 25, 44, 'i860\nXP', size=6.5, fill=1)
        f.box(x + 29, 160, 25, 44, 'DRAM\n2 MB', size=6.5, fill=SHADE)
        f.line(x + 27, 150, x + 27, 155)
        f.line(x + 12.5, 160, x + 12.5, 155, x + 41.5, 155, x + 41.5, 160, arrow='<>', size=2.6)
        f.line(x + 54, 140, x + 58.5, 140, x + 58.5, 236.5, arrow='>', size=3.5)
    f.bus(0, 243, 333, 243, t=13)
    f.text(166.5, 246, 'Triangle Bus', 8, a='m')
    return f


@figure
def boards_raster():
    f = Fig(504, 290)
    f.bus(0, 10, 504, 10, t=13)
    f.text(252, 13, 'Triangle Bus', 8, a='m')
    f.rect(0, 28, 504, 210, fill=LIGHT)
    for c in range(5):
        x = 8 + c * 99
        f.text(x + 46, 41, 'Column ' + 'ABCDE'[c], 7.5, a='m')
        f.line(x + 21, 16.5, x + 21, 48, arrow='>', size=3.5)
        f.box(x, 48, 42, 20, 'PG', size=7.5, fill=1)
        f.box(x + 50, 48, 42, 20, 'TA', size=7.5, fill=1)
        for i in range(8):
            f.box(x + 50 + i * 5.25, 78, 5.25, 18, '', fill=SHADE, lw=.4)
        f.box(x + 50, 106, 42, 20, 'TD', size=7.5, fill=1)
        f.box(x, 106, 42, 20, 'IB', size=7.5, fill=1)
        f.line(x + 42, 58, x + 50, 58, arrow='>', size=2.6)
        f.line(x + 21, 68, x + 21, 106, arrow='>', size=3.5)
        f.line(x + 71, 68, x + 71, 78, arrow='>', size=2.6)
        f.line(x + 71, 96, x + 71, 106, arrow='>', size=2.6)
        f.line(x + 50, 116, x + 42, 116, arrow='>', size=2.6)
        f.line(x + 21, 126, x + 21, 138)
        f.line(x + 10, 138, x + 82, 138)
        for k in range(4):
            q = x + k * 24
            f.line(q + 10, 138, q + 10, 146, arrow='>', size=2.6)
            f.box(q, 146, 20, 30, 'IMP', size=6.5, fill=1)
            for m in range(4):
                f.box(q + m * 5, 184, 5, 24, '', fill=SHADE, lw=.4)
                f.line(q + m * 5 + 2.5, 176, q + m * 5 + 2.5, 184, w=.4)
            f.line(q + 23, 170, q + 23, 226, w=.4)
            f.line(q + 20, 170, q + 23, 170, w=.4)
        f.line(x + 23, 226, x + 95, 226, w=.4)
        f.line(x + 46, 226, x + 46, 252.5, arrow='>', size=3.5)
    f.bus(0, 259, 504, 259, t=13)
    f.text(252, 262, 'Video bus', 8, a='m')
    f.text(0, 282, 'PG, TA, TD, IB: chips of a Fragment Generator.  IMP: chip with four Image Engines.  '
           'Shaded: DRAM', 6.5, 'P')
    return f


@figure
def boards_slots():
    f = Fig(333, 178)
    names = ['MC3', 'CPU', 'IO4', 'VCAM', 'VME', 'VME', 'VME', 'GE10', 'DG2', 'RM 2 or 3', 'RM 1',
             'RM 2 or 3', 'RM 0']
    w = 333 / 13
    for i, n in enumerate(names):
        x = i * w
        g = i > 6
        opt = n in ('RM 2 or 3', 'RM 1') or n == 'VME'
        f.rect(x + 1.5, 16, w - 3, 146, fill=(LIGHT if g else 1), dash=(3, 2) if opt else None)
        f.text(x + w / 2, 11, str(i + 1), 7.5, a='m')
        parts = n.split(' ')
        for k, t in enumerate(parts):
            f.text(x + w / 2, 80 + k * 10, t, 6 if len(t) > 5 else 7, a='m')
    f.text(166.5, 175, 'MC3: memory.  Dashed: optional boards.  Shaded: graphics boards', 6.5, 'P', a='m')
    return f


# -- 3: the MPG ------------------------------------------------------------------------------------

@figure
def mpg_block():
    f = Fig(333, 262)
    f.rect(62, 12, 182, 244, fill=LIGHT)
    f.text(68, 24, 'MPG')
    f.bus(20, 22, 20, 196, t=12)
    f.text(20, 15, 'MP Bus', a='m')
    f.bus(20, 212, 20, 250, t=12)
    f.text(20, 260, 'Sync Bus', a='m')
    left = [(34, 28, 'Slave interface,\nregisters'), (78, 24, 'Input DMA'), (118, 24, 'Output DMA'),
            (158, 24, 'Ubus'), (216, 24, 'Interrupts')]
    for y, h, s in left:
        f.box(76, y, 72, h, s, fill=1)
    f.box(172, 34, 60, 28, 'Upper FIFO', fill=SHADE)
    f.box(172, 118, 60, 24, 'Packer', fill=1)
    f.box(172, 188, 60, 24, 'VC bus\ninterface', fill=1)
    f.box(266, 34, 66, 28, 'Command\nProcessor')
    f.box(266, 110, 66, 40, 'GEF\n(Geometry\nEngines)')
    f.box(266, 156, 66, 28, 'EEPROM, scan\nchains', size=7.5)
    f.box(266, 188, 66, 24, 'DG2 board')
    f.line(26, 48, 76, 48, arrow='<>')
    f.line(148, 48, 172, 48, arrow='>')
    f.line(232, 48, 266, 48, arrow='>')
    f.line(26, 90, 76, 90, arrow='>')
    f.line(148, 90, 202, 90, 202, 62, arrow='>')
    f.line(26, 130, 76, 130, arrow='<')
    f.line(148, 130, 172, 130, arrow='<')
    f.line(232, 130, 266, 130, arrow='<')
    f.line(148, 170, 266, 170, arrow='<>')
    f.line(250, 138, 266, 138)                  # the GEs' own way to the VC bus
    f.line(250, 138, 250, 194, 232, 194, arrow='>')
    f.line(232, 204, 266, 204, arrow='<>')
    f.line(299, 212, 299, 232, 148, 232, arrow='>')
    f.text(184, 229, 'Vertical retrace', 7)
    f.line(26, 228, 76, 228, arrow='<')
    return f


@figure
def mpg_window():
    f = Fig(333, 222)
    f.text(82, 10, 'MP Bus Slot (4 MB)', a='m')
    f.text(262, 10, 'Graphics Process', a='m')
    y = 20
    a = [(44, 'MPG registers\n(8 KB)', '0x0000'), (26, 'User FIFO (4 KB)', '0x2000'),
         (26, 'Privileged FIFO (4 KB)', '0x3000'), (60, 'Not used', '0x4000')]
    at = {}
    for h, s, ad in a:
        f.box(36, y, 92, h, s, fill=SHADE if 'FIFO' in s else .97 if 'Not' in s else None, size=7.5)
        f.text(32, y + 7, ad, 7, 'C', a='e')
        at[s[:4]] = (y, y + h)
        y += h
    f.text(32, y, '0x3FFFFF', 7, 'C', a='e')
    y = 20
    b = [(36, 'Three-way hardware\n(8 KB)', '0x2000'), (26, 'User FIFO', '0x4000'),
         (26, 'Privileged FIFO', '0x5000'), (26, 'MPG registers', '0x6000'),
         (36, 'Return data\n(8 KB of memory)', '0x7000')]
    for h, s, ad in b:
        f.box(216, y, 92, h, s, fill=SHADE if 'FIFO' in s else None, size=7.5)
        f.text(212, y - 2 + 9, ad, 7, 'C', a='e')
        if s[:4] in at:
            p, q = at[s[:4]]
            q = min(q, p + 26)
            for v, z in ((p, y), (q, y + h)):
                f.line(128, v, 186 - 4, z, dash=(2, 2), w=.4)
        y += h
    f.text(212, y, '0x9000', 7, 'C', a='e')
    f.text(82, 192, 'Physical address 0x17000000\n(pipe 0), 0x17400000 (pipe 1)', 7, a='m')
    f.text(262, 192, 'Virtual addresses are the same\nin every graphics process', 7, a='m')
    return f


@figure
def fifo_address():
    f = Fig(333, 62)
    f.bits(30, 14, 270, [(12, 12, 'P'), (11, 11, 'H'), (10, 3, 'Command'), (2, 0, 'Ignored')], top=12)
    f.text(30, 46, 'P', 7.5)
    f.text(42, 46, '0 = user page, 1 = privileged page', 7.5, 'P')
    f.text(30, 58, 'H', 7.5)
    f.text(42, 58, '0 = low region (u.lo, p.lo), 1 = high region (u.hi, p.hi)', 7.5, 'P')
    return f


@figure
def threeway():
    f = Fig(333, 176)
    f.text(0, 12, 'Memory or secondary cache')
    x0, w = 92, 44
    for r, (lab, words) in enumerate((('Address bit 4 = 0', ' 123'), ('Address bit 4 = 1', '4567'))):
        y = 40 + 34 * r
        f.text(0, y + 13, lab, 7.5, 'P')
        for i, c in enumerate(words):
            f.box(x0 + w * i, y, w, 20, 'Word ' + c if c != ' ' else '', fill=None if c != ' ' else .88,
                  size=7.5)
    f.line(x0 + w * 1.5, 22, x0 + w * 1.5, 39, arrow='>')
    f.text(x0 + w * 1.5 + 4, 27, 'Start: word count, command', 7.5)
    f.line(x0 + w * 3.5, 112, x0 + w * 3.5, 95, arrow='>')
    f.text(x0 + w * 3.5 - 4, 109, 'End', 7.5, a='e')
    f.line(x0 + 4 * w, 50, 296, 50, 296, 136, arrow='>')
    f.line(x0 + 4 * w, 84, 288, 84, 288, 136, arrow='>')
    f.text(302, 74, 'MP Bus', 7.5)
    f.text(0, 151, 'Upper FIFO', 8)
    for i in range(7):
        f.box(61 + 34 * i, 138, 34, 20, 'Word %d' % (i + 1), fill=SHADE, size=7)
    f.line(61, 168, 30, 168, arrow='>')
    f.text(66, 170.5, 'To the Command Processor', 7.5, 'P')
    return f


@figure
def threeway_half():
    f = Fig(333, 33)
    f.bits(0, 14, 333, [(15, 8, 'Command'), (7, 7, 'Cont.'), (6, 6, 'Pipe'),
                        (5, 0, 'Word Count – 1')], top=15)
    return f


@figure
def idma_config():
    f = Fig(333, 33)
    f.bits(0, 14, 333, [(31, 31, 'E'), (30, 28, ''), (27, 24, 'CPU'), (23, 16, 'Vector'),
                        (15, 0, 'Number of List Entries')])
    return f


@figure
def intr_config():
    f = Fig(333, 33)
    f.bits(0, 14, 333, [(31, 13, ''), (12, 12, 'E'), (11, 8, 'CPU'), (7, 0, 'Vector')])
    return f


# -- 4: the FCG ------------------------------------------------------------------------------------

@figure
def mpg_packer():
    f = Fig(333, 158)
    f.text(0, 25, 'Pixel', 7.5)
    f.bits(76, 14, 257, [(47, 36, 'Alpha'), (35, 24, 'Blue'), (23, 12, 'Green'), (11, 0, 'Red')], top=47)
    f.box(150, 48, 108, 18, 'Select component', size=7.5, fill=SHADE)
    f.box(150, 76, 108, 18, 'Truncate, widen, mask', size=7.5, fill=SHADE)
    f.box(150, 104, 108, 18, 'Shift into place', size=7.5, fill=SHADE)
    for i in range(4):
        x = 76 + 257 * (i + .5) / 4
        f.line(x, 31, x, 38, w=.5)
    f.line(76 + 257 / 8, 38, 76 + 257 * 7 / 8, 38, w=.5)
    f.line(204, 38, 204, 48, arrow='>')
    f.line(204, 66, 204, 76, arrow='>')
    f.line(204, 94, 204, 104, arrow='>')
    f.line(204, 122, 204, 136, arrow='>')
    for y, s in ((60, 'PACKER_COMP0–COMP3'), (85, 'PACKER_TRUNCPAD, _MASK'),
                 (113, 'PACKER_COMPSIZE, _DIRECTION')):
        f.text(142, y, s, 6, 'C', a='e')
    f.text(0, 147, 'Host word', 7.5)
    f.bits(76, 136, 257, [(31, 24, 'Alpha'), (23, 16, 'Blue'), (15, 8, 'Green'), (7, 0, 'Red')],
           ends=False)
    return f


@figure
def fcg_path():
    f = Fig(333, 214)
    for i in range(2):
        x = 6 + 82 * i
        f.rect(x, 14, 74, 58, fill=LIGHT)
        f.text(x + 5, 25, 'CPU board', 7.5)
        f.box(x + 8, 32, 24, 32, 'CPU', size=7, fill=1)
        f.box(x + 40, 32, 26, 32, 'CC\nchip', size=7, fill=SHADE)
        f.line(x + 32, 48, x + 40, 48, arrow='>', size=3.5)
        f.line(x + 53, 64, x + 53, 84, arrow='<>', size=3.5)
    f.text(174, 46, '...', 10)
    f.box(214, 32, 56, 40, 'Memory\nboard', fill=LIGHT, size=7.5)
    f.line(242, 72, 242, 84, arrow='<>', size=3.5)
    f.bus(2, 90, 330, 90, t=10)
    f.text(166, 93, 'Ebus', 7.5, a='m')
    f.rect(6, 108, 104, 84, fill=LIGHT)
    f.text(11, 120, 'IO4 board', 7.5)
    f.line(34, 95, 34, 128, arrow='<>', size=3.5)
    f.box(14, 128, 40, 28, 'Map RAM,\nIA, ID', size=7, fill=1)
    f.box(66, 128, 36, 28, 'F chip', size=7.5, fill=SHADE)
    f.line(54, 142, 66, 142, arrow='<>', size=3.5)
    f.box(66, 164, 36, 20, 'F chip', size=7.5, fill=1)
    f.line(54, 152, 60, 152, 60, 174, 66, 174, arrow='>', size=3.5)
    f.text(106, 180, '', 7)
    f.line(102, 174, 122, 174, arrow='<>', size=3.5)
    f.text(125, 176.5, 'VME bus', 7.5, 'P')
    f.bus(102, 142, 176, 142, t=6, arrow='<>')
    f.text(140, 133, 'FCI cable', 7.5, a='m')
    f.rect(176, 108, 154, 84, fill=LIGHT)
    f.text(181, 120, 'GE10 board', 7.5)
    f.box(184, 128, 40, 28, 'FCG', fill=SHADE)
    f.box(244, 128, 78, 28, 'Command\nProcessor', fill=1, size=7.5)
    f.line(224, 142, 244, 142, arrow='>', size=3.5)
    f.box(244, 166, 78, 18, '12 Geometry Engines', fill=1, size=7)
    f.line(283, 156, 283, 166, arrow='>', size=3.5)
    f.line(244, 175, 204, 175, 204, 156, arrow='>', size=3.5)
    f.text(168, 208, 'Drawn for an R4400 system. In R10000 systems the processor itself gathers the stores.',
           7.5, 'P', a='m')
    return f


@figure
def gather_address():
    f = Fig(333, 94)
    f.bits(0, 14, 333, [(31, 16, '0x1830'), (15, 15, 'V'), (14, 14, 'P'), (13, 5, 'Command 8:0'),
                        (4, 0, 'Offset')])
    rows = (('V', '0 = fixed length (length from the command mapper), 1 = variable length'),
            ('P', 'Bit 9 of the command: 0 = user commands, 1 = privileged commands'),
            ('Offset', '0xC for a word, 0 for a doubleword'))
    for i, (a, b) in enumerate(rows):
        f.text(0, 48 + 13 * i, a, 7.5)
        f.text(34, 48 + 13 * i, b, 7.5, 'P')
    return f


@figure
def fcg_stream():
    f = Fig(333, 78)
    w, x = 33.3, 0
    cells = (('0x018', 1), ('red', 0), ('green', 0), ('blue', 0), ('0x002', 1), ('x', 0), ('y', 0),
             ('z', 0), ('0x007', 1), ('any', 0))
    for i, (s, c) in enumerate(cells):
        f.box(w * i, 24, w, 20, s, fill=SHADE if c else None, size=7.5)
    for i, n in ((0, 'Color'), (4, 'Vertex'), (8, 'End')):
        f.text(w * i + w / 2, 14, n, 7.5, a='m')
        f.line(w * i + w / 2, 16.5, w * i + w / 2, 24, arrow='>', size=3.5)
    f.line(w, 50, w, 56, 4 * w, 56, 4 * w, 50)
    f.text(2.5 * w, 67, 'mapper[0x18] = 2: three words', 7.5, 'P', a='m')
    f.line(5 * w, 50, 5 * w, 56, 8 * w, 56, 8 * w, 50)
    f.text(6.5 * w, 67, 'mapper[0x02] = 2: three words', 7.5, 'P', a='m')
    return f


@figure
def fcg_cmdword():
    f = Fig(333, 108)
    f.bits(0, 14, 333, [(15, 14, ''), (13, 13, 'N'), (12, 12, 'D'), (11, 11, 'P'), (10, 10, 'V'),
                        (9, 0, 'Command')], top=15)
    rows = (('N', 'State word only: the first data word has not arrived'),
            ('D', 'State word only: an input DMA was running'),
            ('P', 'Privileged: bit 15 of WGDST was set for the store'),
            ('V', 'Variable length: the first data word is the count'))
    for i, (a, b) in enumerate(rows):
        f.text(0, 48 + 13 * i, a, 7.5)
        f.text(16, 48 + 13 * i, b, 7.5, 'P')
    return f


# -- 5: the Command Processor ----------------------------------------------------------------------

@figure
def cp_block():
    f = Fig(333, 212)
    f.rect(60, 12, 196, 178, fill=LIGHT)
    f.text(66, 24, 'Command Processor')
    f.box(0, 36, 44, 34, 'MPG or\nFCG', size=7.5)
    f.box(72, 36, 72, 34, 'Dispatch and\nsequencer', size=7.5, fill=SHADE)
    f.box(172, 36, 72, 34, 'Microcode\nmemory', size=7.5, fill=1)
    f.box(72, 86, 72, 26, 'Registers and\ncounters', size=7.5, fill=1)
    f.box(72, 146, 72, 26, 'Pixel unit', size=7.5, fill=1)
    f.box(172, 86, 72, 26, 'Shadow RAM\n(3 stages)', size=7.5, fill=1)
    f.box(172, 146, 72, 26, 'Converter', size=7.5, fill=SHADE)
    f.line(44, 46, 72, 46, arrow='>')
    f.text(50, 43, 'Tag', 6.5, 'P', a='m')
    f.line(144, 53, 172, 53, arrow='<>')
    f.line(108, 70, 108, 86, arrow='<>')
    f.line(22, 70, 22, 154, 72, 154, arrow='>')
    f.text(26, 151, 'Data', 6.5, 'P')
    f.line(144, 159, 172, 159, arrow='>')
    f.line(108, 146, 108, 129, 160, 129)        # the pixel unit steers the sequencer
    f.line(160, 129, 160, 99, 144, 99, arrow='>')
    f.line(208, 146, 208, 112, arrow='>')
    f.line(244, 99, 270, 99, arrow='>')
    f.line(244, 159, 270, 159, arrow='>')
    f.bus(276, 30, 276, 190, t=12)
    f.text(276, 24, '48 bits', 6.5, 'P', a='m')
    for i, s in enumerate(('GE 0', 'GE 1', 'GE 2', '', 'GE n – 1')):
        y = 36 + 31 * i
        if s:
            f.box(294, y, 39, 20, s, size=7)
            f.line(282, y + 10, 294, y + 10, arrow='>', size=3.5)
        else:
            f.text(313, y + 12, '. . .', 8, a='m')
    f.line(108, 206, 108, 172, arrow='>')
    f.text(113, 206, 'Pixels read back from the raster subsystem', 7, 'P')
    return f


@figure
def cp_dispatch():
    f = Fig(333, 166)
    f.text(0, 8, 'Dispatch state register', 7.5)
    f.bits(111, 22, 222, [(9, 6, 'High State'), (5, 0, 'Low State')], top=9)
    f.text(0, 62, 'Index for the low user region (tag bits 9:8 = 00)', 7.5)
    f.bits(0, 78, 333, [(14, 14, '0'), (13, 8, 'Low State'), (7, 0, 'Command (Tag 7:0)')], top=14)
    f.text(0, 118, 'Index for all other regions', 7.5)
    f.bits(0, 134, 333, [(14, 14, '1'), (13, 10, 'High State'), (9, 8, 'Region'),
                         (7, 0, 'Command (Tag 7:0)')], top=14)
    f.text(0, 163, 'Region = tag bits 9:8: 1 user high, 2 privileged low, 3 privileged high', 7.5, 'P')
    return f


@figure
def cp_mesh():
    f = Fig(333, 128)
    dx, y0, y1 = 21, 24, 60
    def strip(x, first, n, name, fill):
        pt = lambda k: (x + dx * k, y1 if k % 2 else y0)
        for k in range(n - 2):
            f.path([pt(k), pt(k + 1), pt(k + 2)], w=.7, close=True, fill=fill)
        for k in range(n):
            px, py = pt(k)
            f.text(px, py + 10 if k % 2 else py - 4, str(first + k), 7, a='m')
    strip(6, 1, 12, 'a', SHADE)
    f.text(6 + dx * 5.5, 84, 'Geometry Engine k: vertices 1–12', 7.5, a='m')
    f.line(6, 74, 6 + dx * 11, 74, arrow='<>', size=4)
    pt = lambda k: (262 + dx * k * .8, y1 if k % 2 else y0)
    for k in range(2):
        f.path([pt(k), pt(k + 1), pt(k + 2)], w=.7, close=True, fill=.93)
    for k in range(4):
        px, py = pt(k)
        f.text(px, py + 10 if k % 2 else py - 4, str(11 + k), 7, 'HB', a='m')
    f.text(320, 45, '. . .', 8, a='m')
    f.line(262, 74, 326, 74, arrow='>', size=4)
    f.text(294, 84, 'Engine k + 1', 7.5, a='m')
    f.text(0, 106, 'To engine k:', 7.5)
    f.text(62, 106, 'GE_VERTEX1_BGNTMESH, GE_VERTEX2_BGNTMESH, 10 × GE_VERTEX_TMESH,', 6.2, 'C')
    f.text(62, 114, 'GE_ENDTMESH', 6.2, 'C')
    f.text(0, 125, 'To engine k + 1:', 7.5)
    f.text(62, 125, 'GE_VERTEX1_BGNTMESH (11), GE_VERTEX2_BGNTMESH (12), . . .', 6.2, 'C')
    return f


@figure
def cp_order():
    f = Fig(333, 142)
    f.bits(0, 14, 333, [(31, 28, 'A\nOffset'), (27, 24, 'B\nOffset'), (23, 20, 'G\nOffset'),
                        (19, 16, 'R\nOffset'), (15, 12, 'A\nCode'), (11, 8, 'B\nCode'),
                        (7, 4, 'G\nCode'), (3, 0, 'R\nCode')], h=22)
    f.text(0, 47, 'Offsets count units of four bits from the first bit of the pixel.', 7.5, 'P')
    for y, word, name, cells in ((58, '0x64206666', 'RGBA', 'RGBA'), (102, '0x02466666', 'ABGR', 'ABGR')):
        f.text(0, y + 16, word, 8, 'C')
        f.text(0, y + 27, name + ', 8 bits each', 7.5, 'P')
        f.bits(93, y + 10, 240, [(31, 24, cells[0]), (23, 16, cells[1]), (15, 8, cells[2]),
                                 (7, 0, cells[3])], h=16)
        for i in range(4):
            f.text(93 + 60 * i + 30, y + 35, 'offset %d' % (2 * i), 6.5, 'P', a='m')
    return f


@figure
def cp_formats():
    f = Fig(333, 176)
    y = 8
    rows = (('Register instructions', [(31, 30, '00'), (29, 29, 'S'), (28, 25, 'Operation'),
                                       (24, 18, 'Register'), (17, 16, ''), (15, 0, 'Constant')]),
            ('Branch instructions', [(31, 30, '01'), (29, 28, 'Op'), (27, 23, 'Register'), (22, 22, 'I'),
                                     (21, 16, 'Value'), (15, 0, 'Target Address')]),
            ('Write-immediate instructions', [(31, 30, '10'), (29, 29, 'S'), (28, 28, 'A'),
                                              (27, 27, 'N'), (26, 26, 'E'), (25, 21, 'Slot'),
                                              (20, 20, 'O'), (19, 19, 'H'), (18, 18, 'L'), (17, 17, 'U'),
                                              (16, 16, ''), (15, 0, 'Constant')]),
            ('Write-data instructions', [(31, 30, '11'), (29, 29, 'S'), (28, 28, 'A'), (27, 27, 'N'),
                                         (26, 26, 'E'), (25, 21, 'Slot'), (20, 20, 'O'), (19, 19, 'H'),
                                         (18, 18, 'P'), (17, 11, 'Conversion'), (10, 8, 'Source'),
                                         (7, 1, 'Register'), (0, 0, '')]))
    for name, fields in rows:
        f.text(0, y, name, 7.5)
        f.bits(0, y + 13, 333, fields)
        y += 40
    f.text(0, y + 1, 'S = STOP   I = annul   A = .ALL   N = .NEXT   E = .END   O = OUT   H = SH   L = ORL   '
           'U = SHL16   P = POP', 6.6, 'P')
    return f


# -- 6: the Geometry Engines -----------------------------------------------------------------------

@figure
def ge_block():
    f = Fig(333, 206)
    f.rect(58, 14, 214, 168, fill=LIGHT)
    f.text(64, 26, 'Geometry Engine')
    f.box(110, 34, 110, 30, 'i860XP microprocessor\n50 MHz', size=7.5, fill=SHADE)
    f.box(228, 78, 38, 30, 'DRAM\n2 MB', size=7.5, fill=1)
    f.bus(66, 84, 226, 84, t=9)
    f.text(70, 77, '64 bits', 6.5, 'P')
    f.line(165, 64, 165, 79.5, arrow='<>')
    f.rect(66, 100, 154, 74, fill=1)
    f.text(71, 111, 'GEF', 7.5)
    f.box(72, 116, 60, 22, 'Input FIFO', size=7.5)
    f.box(72, 146, 60, 22, 'Packet buffer', size=7.5)
    f.box(154, 116, 60, 22, 'Converter', size=7.5)
    f.box(154, 146, 60, 22, 'Output FIFO', size=7.5)
    f.line(102, 138, 102, 146, arrow='>')
    f.line(132, 157, 143, 157, 143, 88.5, arrow='>')
    f.line(184, 88.5, 184, 116, arrow='>')
    f.line(184, 138, 184, 146, arrow='>')
    f.line(220, 104, 247, 104, 247, 108, arrow='<>', size=3.5)
    f.bus(28, 20, 28, 190, t=12)
    f.text(28, 13, 'Packets', 7.5, a='m')
    f.text(28, 203, '48 bits', 6.5, 'P', a='m')
    f.line(34, 127, 72, 127, arrow='>')
    f.bus(306, 60, 306, 190, t=12)
    f.text(307, 53, 'Triangle Bus', 7.5, a='m')
    f.text(306, 203, '48 bits', 6.5, 'P', a='m')
    f.line(214, 157, 300, 157, arrow='>')
    f.box(287, 10, 46, 24, 'Host\ninterface', size=7.5)
    f.line(278, 157, 278, 22, 287, 22, arrow='>')
    return f


@figure
def ge_memory():
    f = Fig(333, 262)
    f.text(98, 9, 'Virtual Addresses', a='m')
    f.text(268, 9, 'Dynamic Memory (2 MB)', a='m')
    # (height, label, first address, gray, where it is in the dynamic memory)
    v = [(20, 'Trap handler, fast region 1', 'FFFF8000', SHADE, 'fast1'),
         (16, 'Stack', 'FFFD5000', None, 'stack'),
         (24, 'Heap pages, page tables\n(supervisor)', 'FFFB5000', None, 'pool'),
         (30, 'Data', '', None, 'data'),
         (30, 'Text', 'FFE60000', None, 'text'),
         (24, 'Heap, 8 × 256 KB', 'FFC00000', None, 'heap'),
         (18, 'Lookup tables, 64 times', '03400000', SHADE, 'table'),
         (18, 'GEF output addresses', '02000000', .97, ''),
         (18, 'GEF control registers', '01000000', .97, ''),
         (18, 'Fast region 2', '00003000', SHADE, 'low'),
         (12, 'Packet buffer', '00002000', .97, ''),
         (12, 'X server\'s area', '00001000', SHADE, 'low2')]
    y, at = 16, {}
    for h, s, ad, g, k in v:
        f.box(48, y, 100, h, s, size=7, fill=g)
        if ad:
            f.text(44, y + h - 1.5, ad, 6.5, 'C', a='e')
        at[k] = (y, y + h)
        y += h
    p = [(20, 'Variables', 'fast1', 'FFFF8000'), (16, '16 pages', 'table', 'FFFE8000'),
         (14, '10 pages', 'low', 'FFFDE000'), (16, 'Stack', 'stack', 'FFFD5000'),
         (16, '28 pages', 'pool28', ''), (12, 'Page tables', 'ptab', 'FFFB5000'), (30, 'Data', 'data', ''),
         (62, 'Text', 'text', 'FFE60000'), (18, 'Not used', '', ''),
         (18, 'FIFO extension', 'fifo', 'FFE00000')]
    y, to = 16, {}
    for h, s, k, ad in p:
        f.box(222, y, 72, h, s, size=7, fill=SHADE if k in ('fast1', 'table', 'low') else
              .97 if not k else None)
        if ad:
            f.text(298, y + h - 1.5, ad, 6.5, 'C')
        to[k] = (y, y + h)
        y += h
    def link(a, b, w=.4):
        for i in range(2):
            f.line(148, a[i], 222, b[i], dash=(2, 2), w=w)
    link(at['fast1'], to['fast1'])
    link(at['table'], to['table'])
    link((at['low'][0], at['low2'][1]), to['low'])
    m = (to['pool28'][0] + to['pool28'][1]) / 2
    f.line(148, (at['heap'][0] + at['heap'][1]) / 2, 219, m, arrow='>', w=.6, size=4)
    f.text(222, 246, 'Arrow: pages that GE_PAGEKEY\nmaps when they are needed', 6.5, 'P')
    return f


@figure
def ge_stages():
    f = Fig(333, 287)
    f.text(46, 9, 'Template', a='m')
    f.text(160, 9, 'Modules', a='m')
    f.text(286, 9, 'Stage List', a='m')
    rows = (('Clip test', 'clip_test'), ('Faces', ''), ('Normals', ''), ('Lighting', 'light_1_inf'),
            ('Texture generation', ''), ('Texture matrix', ''), ('Color of the back', ''),
            ('Projection', 'project'), ('Fog', ''), ('Pixel grid', ''), ('Depth cueing', ''),
            ('Reciprocal of q', 'inv_q'), ('Dispatch', 'dispatch'), ('Polygon mode', ''),
            ('Setup', 'setup_tri'))
    f.rect(108, 16, 104, 255, fill=LIGHT)
    y, out = 16, 52
    for s, c in rows:
        f.box(0, y, 92, 17, s, size=7)
        f.box(134, y + 2, 52, 13, c or '0', size=6.5, font='C', fill=1 if c else None)
        f.line(92, y + 8.5, 134, y + 8.5, arrow='>', w=.4, size=3.5)
        if c:
            f.box(256, out, 62, 17, c, size=6.5, font='C', fill=SHADE)
            f.line(186, y + 8.5, 256, out + 8.5, arrow='>', w=.6, size=4)
            out += 17
        y += 17
    f.text(160, 281, 'One column of 24', 6.5, 'P', a='m')
    f.line(322, 58, 328, 58, 328, 75, 320, 75, arrow='>', w=.6, size=3.5)
    f.text(287, 165, 'Each stage jumps\nto the next', 6.5, 'P', a='m')
    return f


# -- 7: the GEF ------------------------------------------------------------------------------------

@figure
def gef_block():
    f = Fig(333, 206)
    f.rect(56, 14, 216, 118, fill=LIGHT)
    f.text(62, 26, 'GEF')
    f.box(66, 34, 66, 26, 'Input FIFO\n256 entries', size=7.5, fill=1)
    f.box(66, 86, 66, 30, 'Packet buffer\n32 slots', size=7.5, fill=SHADE)
    f.box(196, 86, 66, 30, 'Converter, output\nregister', size=7.5, fill=SHADE)
    f.box(196, 34, 66, 26, 'Output FIFO\n512 entries', size=7.5, fill=1)
    f.line(99, 60, 99, 86, arrow='>')
    f.line(229, 86, 229, 60, arrow='>')
    f.text(28, 38, 'From the\nCommand\nProcessor', 7.5, a='m')
    f.line(50, 47, 66, 47, arrow='>')
    f.text(304, 34, 'Triangle Bus,\nhost\ninterface', 7.5, a='m')
    f.line(262, 47, 281, 47, arrow='>')
    f.box(136, 38, 56, 34, 'Control and\nstatus\nregisters', size=7, fill=1)
    f.bus(56, 150, 272, 150, t=9)
    f.text(60, 164, 'Processor bus, 64 bits', 6.5, 'P')
    f.line(99, 116, 99, 145.5, arrow='>')
    f.line(229, 145.5, 229, 116, arrow='>')
    f.line(164, 72, 164, 145.5, arrow='<>')
    f.box(132, 170, 66, 22, 'i860XP', size=7.5)
    f.line(165, 154.5, 165, 170, arrow='<>', size=3.5)
    f.box(282, 136, 50, 30, 'Dynamic\nmemory', size=7.5)
    f.line(272, 150, 282, 150, arrow='<>', size=3.5)
    f.line(66, 54, 46, 54, 46, 201, 307, 201, 307, 166, arrow='<>', dash=(2, 2))
    f.text(252, 197, 'Extension of the input FIFO', 6.5, 'P', a='m')
    return f


@figure
def gef_outaddr():
    f = Fig(333, 84)
    f.bits(0, 14, 333, [(31, 24, '0x02'), (23, 17, ''), (16, 16, 'D'), (15, 15, 'S'),
                        (14, 10, 'Conversion'), (9, 3, 'Register'), (2, 2, 'W'), (1, 0, '')])
    rows = (('D', 'Destination: 0 = Triangle Bus (PGS), 1 = host interface (MPG)'),
            ('S', 'SEND: 1 = send the output register after this store, 0 = hold'),
            ('W', 'Selects the word of a 64-bit store'))
    y = 47
    for a, b in rows:
        f.text(0, y, a, 7.5)
        f.text(12, y, b, 7.5, 'P')
        y += 13
    return f


@figure
def gef_build():
    f = Fig(333, 118)
    y = 14
    for i, (name, fields) in enumerate((
            ('HOLD  F14p0S34', [(47, 34, 'y'), (33, 26, ''), (25, 13, ''), (12, 0, '')]),
            ('HOLD  FX9p1p3S13', [(47, 34, 'y'), (33, 26, ''), (25, 13, 'x_last'), (12, 0, '')]),
            ('SEND  FX9p1p3', [(47, 34, 'y'), (33, 26, ''), (25, 13, 'x_last'), (12, 0, 'x_first')]))):
        f.text(0, y + 11, name, 6.5, 'C')
        f.bits(76, y, 257, fields, top=47, ends=not i)
        f.line(204, y + 18, 204, y + 26, arrow='>', size=3.5)
        y += 28
    f.text(204, y + 8, 'Output FIFO, register PG_XY_POINT', 7.5, a='m')
    return f


@figure
def gef_order():
    f = Fig(333, 128)
    # each engine: (start, end of the work, start, end of the output) of the pieces it draws
    x0, k = 58, 1.0
    rows = [('Engine 0', [(0, 62, 'A'), (66, 152, 'D')]), ('Engine 1', [(12, 116, 'B'), (120, 190, 'E')]),
            ('Engine 2', [(24, 70, 'C'), (74, 130, 'F')])]
    y = 16
    for name, work in rows:
        f.text(0, y + 11, name, 7.5)
        for a, b, s in work:
            f.box(x0 + a, y, b - a, 16, s, size=7.5, fill=1)
        f.line(x0, y + 20, 333, y + 20, w=.3, gray=.6)
        y += 24
    f.text(0, y + 11, 'Output bus', 7.5)
    for a, b, s in ((26, 64, 'A'), (64, 118, 'B'), (118, 142, 'C'), (142, 164, 'D'), (164, 192, 'E'),
                    (192, 216, 'F')):
        f.box(x0 + a, y, b - a, 16, s, size=7.5, fill=SHADE)
    f.line(x0 + 70, 80, x0 + 122, 88, arrow='>', dash=(2, 2), w=.5, size=3.5)
    f.text(x0 + 226, 60, 'C waits in the\noutput FIFO', 6.5, 'P')
    f.line(x0 + 222, 62, x0 + 104, 82, w=.4)
    f.line(x0, y + 28, 326, y + 28, arrow='>')
    f.text(326, y + 38, 'Time', 7, 'P', a='e')
    return f


@figure
def gef_outctl():
    f = Fig(333, 72)
    f.bits(0, 14, 333, [(31, 19, ''), (18, 18, 'H'), (17, 17, 'P'), (16, 16, 'M'), (15, 15, ''),
                        (14, 8, 'MPG_DEST_ADR'), (7, 4, ''), (3, 0, 'GEF_NUM')], size=6.5)
    for i, (a, b) in enumerate((('H', 'HOLD_BUS'), ('P', 'PG_DIVERT'), ('M', 'MPG_DIVERT'))):
        f.text(0, 47 + 11.5 * i, a, 7.5)
        f.text(12, 47 + 11.5 * i, b, 7, 'C')
    return f


# -- 8: the Triangle Bus ---------------------------------------------------------------------------

@figure
def tbus_overview():
    f = Fig(333, 172)
    for i, s in enumerate(('GE 0', 'GE 1', 'GE 2', '', 'GE 11')):
        x = 8 + i * 66
        if s:
            f.box(x, 0, 52, 20, s, size=7.5)
            f.box(x, 20, 52, 14, 'GEF', size=7, fill=SHADE)
            f.line(x + 26, 34, x + 26, 55.5, arrow='>')
        else:
            f.text(x + 26, 18, '. . .', 9, a='m')
    f.bus(0, 62, 333, 62, t=13)
    f.text(166.5, 65, 'Triangle Bus', 8, a='m')
    for i in range(4):
        x, d = 2 + i * 84, (2, 2) if i else None
        f.rect(x, 96, 77, 62, fill=LIGHT, dash=d)
        f.line(x + 38.5, 68.5, x + 38.5, 96, arrow='>', dash=d)
        f.text(x + 38.5, 108, 'RM %d' % i, 7.5, a='m')
        for k in range(5):
            f.box(x + 5 + k * 13.6, 114, 12.6, 22, 'FG', size=5.5, fill=SHADE)
        f.text(x + 38.5, 149, '80 Image Engines', 6.5, 'P', a='m')
    f.text(333, 170, 'RM 1, or RM 1 through RM 3, are optional', 6.5, 'P', a='e')
    return f


@figure
def tbus_columns():
    f = Fig(333, 118)
    w = 15.6
    f.text(0, 20, 'x', 7.5, 'HBI')
    f.text(0, 48, 'x\'', 7.5, 'HBI')
    for i in range(20):
        x = 21 + i * w
        g = i // 2 % 5
        f.rect(x, 26, w, 13, fill=(1, .9, .78, .66, .54)[g])
        f.text(x + w / 2, 20, str(i), 6, 'P', a='m')
        f.text(x + w / 2, 48, '%02X' % (i // 10 << 4 | g << 1 | i & 1), 6, 'C', a='m')
        f.text(x + w / 2, 35, 'ABCDE'[g], 7, a='m')
    f.line(21 + 10 * w, 10, 21 + 10 * w, 52, w=1.1)
    f.text(21 + 5 * w, 8, 'Group 0', 7, a='m')
    f.text(21 + 15 * w, 8, 'Group 1', 7, a='m')
    f.bits(21, 76, 312, [(12, 4, 'Group of ten columns, signed'), (3, 1, 'FG'), (0, 0, '')], top=12)
    f.text(0, 87, 'x\'', 7.5, 'HBI')
    f.text(333, 108, 'FG: Fragment Generator, 0 through 4 for A through E.  Bit 0: column of its pair', 6.5, 'P', a='e')
    return f


@figure
def tbus_xy():
    f = Fig(333, 33)
    f.bits(0, 14, 333, [(47, 34, 'y'), (33, 26, ''), (25, 13, 'Last column'), (12, 0, 'First column')], top=47)
    return f


@figure
def tbus_triangle():
    f = Fig(333, 190)
    n, x0, y0, c = 18, 30, 176, 9.0
    for i in range(n + 1):
        f.line(x0 + i * c, y0 - n * c, x0 + i * c, y0, w=.25, gray=.6)
        f.line(x0, y0 - i * c, x0 + n * c, y0 - i * c, w=.25, gray=.6)
    P = lambda x, y: (x0 + x * c, y0 - y * c)
    p, q, r = P(1.6, 2.4), P(10.2, 16.2), P(16.4, 6.0)
    # two of the vertical strips that one Fragment Generator fills
    def at(a, b, x):
        return a[1] + (b[1] - a[1]) * (x - a[0]) / (b[0] - a[0])
    for k in (4, 14):
        xa, xb = P(k, 0)[0], P(k + 2, 0)[0]
        up = (p, q) if k == 4 else (q, r)
        f.path([(xa, at(p, r, xa)), (xb, at(p, r, xb)), (xb, at(*up, xb)), (xa, at(*up, xa))], w=0,
               fill=.8, close=True)
        m = (xa + xb) / 2
        f.line(m, at(p, r, m) - 2, m, at(*up, m) + 3, arrow='>', w=.7)
    f.path([p, q, r], w=1.2, close=True)
    f.line(p[0] + 26, p[1] + 5, p[0] + 74, p[1] - 5.5, arrow='>', w=.9)
    f.rect(*P(1, 3), c, c, fill=0)
    f.text(96, 172, 'E1, the long edge', 7.5)
    f.text(p[0] + 18, 84, 'E2', 8)
    f.text(r[0] - 14, 66, 'E3', 8)
    f.line(12, 184, P(1.5, 2.5)[0], P(1.5, 1.9)[1], arrow='>', w=.5, size=3.5)
    f.text(0, 189, 'First pixel', 6.5, 'P')
    t = 210
    f.text(t, 24, 'Inside the triangle:', 7.5)
    for k, (a, b) in enumerate((('E1', 'has the sign of its slope dE/dy'), ('E2', 'has the opposite sign'),
                                ('E3', 'has the opposite sign'))):
        f.text(t, 40 + 13 * k, a, 7.5)
        f.text(t + 16, 40 + 13 * k, b, 7.5, 'P')
    f.rect(t, 86, 16, 9, fill=.8, lw=.4)
    f.text(t + 22, 93, 'Columns of one Fragment', 7, 'P')
    f.text(t + 22, 102, 'Generator, ten columns apart', 7, 'P')
    return f


@figure
def tbus_line():
    f = Fig(333, 118)
    import math
    x1, y1, x2, y2, h = 40, 84, 236, 34, 13
    s = (y2 - y1) / (x2 - x1)
    g = lambda x: y1 + s * (x - x1)
    f.path([(x1, g(x1) - h), (x2, g(x2) - h), (x2, g(x2) + h), (x1, g(x1) + h)], w=0, fill=.86, close=True)
    for d in (-h, h):
        f.line(x1 - 22, g(x1 - 22) + d, x2 + 22, g(x2 + 22) + d, w=.9)
    for x in (x1, x2):
        f.line(x, g(x) - h - 16, x, g(x) + h + 16, w=.9)
    f.line(x1 + 2, g(x1 + 2), x2 - 2, g(x2 - 2), w=.6, dash=(3, 2))
    f.text(x2 + 26, g(x2 + 22) + h + 3, 'E1', 8)
    f.text(x2 + 26, g(x2 + 22) - h + 1, 'E2', 8)
    f.text(x1, g(x1) - h - 20, 'E3 + E4', 8, a='m')
    f.text(x2, g(x2) - h - 20 + 1, 'E3', 8, a='m')
    y = g(x1) + h + 12
    f.line(x1 + 2, y, x2 - 1, y, w=.5, arrow='<>', size=4)
    f.line(x2, g(x2) + h + 16, x2, y + 3, w=.4, dash=(1.5, 1.5))
    f.text((x1 + x2) / 2, y + 9, 'E4', 8, a='m')
    f.box(286, 60, 47, 30, 'Inside: between\nboth pairs', size=6.5, font='P', fill=.86, lw=0)
    return f


@figure
def tbus_scissor():
    f = Fig(333, 72)
    f.text(0, 25, 'PG_SCISSOR1', 6.5, 'C')
    f.bits(62, 14, 271, [(23, 22, ''), (21, 11, 'Lowest row'), (10, 0, 'Highest row')], top=23)
    f.text(0, 64, 'PG_SCISSOR2', 6.5, 'C')
    f.bits(62, 53, 271, [(23, 12, 'Last column'), (11, 0, 'First column')], top=23)
    return f


@figure
def tbus_pass():
    f = Fig(333, 33)
    f.bits(0, 14, 333, [(47, 32, 'Register address'), (31, 0, 'Value')], top=47)
    return f


# -- 9: the Fragment Generators --------------------------------------------------------------------

@figure
def frag_fg():
    f = Fig(333, 246)
    f.bus(0, 14, 333, 14, t=13)
    f.text(166.5, 17, 'Triangle Bus', 8, a='m')
    f.rect(8, 40, 317, 176, fill=LIGHT)
    f.box(20, 52, 118, 42, 'PG\nEdges, coverage,\nparameters', size=7.5, fill=1)
    f.box(195, 52, 118, 42, 'TA\nPerspective, level of\ndetail, addresses', size=7.5, fill=1)
    for i in range(8):
        f.box(195 + i * 14.75, 116, 14.75, 26, '', fill=SHADE)
    f.text(190, 127, 'Texture\nmemory', 7, a='e')
    f.box(195, 164, 118, 40, 'TD\nFilter, lookup table', size=7.5, fill=1)
    f.box(20, 164, 118, 40, 'IB\nEnvironment, fog,\nalpha test', size=7.5, fill=1)
    f.line(79, 20.5, 79, 52, arrow='>')
    f.text(84, 34, '48', 6.5, 'P')
    f.line(138, 73, 195, 73, arrow='>')
    f.text(166.5, 69, 's, t, r, w', 6.5, 'PI', a='m')
    f.line(79, 94, 79, 164, arrow='>')
    f.text(84, 124, 'Color, alpha,\ndepth,\nsample mask', 6.5, 'P')
    for i in range(8):
        x = 195 + (i + .5) * 14.75
        f.line(x, 94, x, 116, arrow='>', size=3.5, w=.45)
        f.line(x, 142, x, 164, arrow='>', size=3.5, w=.45)
    f.text(190, 155, '8 \u00d7 16', 6.5, 'P', a='e')
    f.line(195, 184, 138, 184, arrow='>')
    f.text(166.5, 180, 'Texel', 6.5, 'P', a='m')
    for i in range(16):
        x = 24 + i * 7.33
        f.line(x, 204, x, 230, arrow='>', size=3, w=.4)
    f.text(20, 241, '16 paths of 4 bits to the Image Engines', 7, 'P')
    return f


@figure
def frag_covgctl():
    f = Fig(333, 33)
    f.bits(0, 14, 333, [(7, 6, ''), (5, 4, 'Polygons'), (3, 2, 'Lines'), (1, 0, 'Points')], top=7)
    return f


def _line_filter(w, soft):
    """the coverage of a smooth line of width w by the distance from its middle"""
    hw = max((w - 1) / 2, 0)

    def c(a):
        v = abs(a) - hw
        if not soft:
            return max(0., 1 - max(v, 0))
        if v <= -.5:
            return 1.
        if v >= 1.5:
            return 0.
        q, u = v + .5, v - .5
        if v <= .5:
            return 1 - q ** 3 + q ** 4 / 2
        return .5 - u + u ** 3 - u ** 4 / 2
    return c


@figure
def frag_filter():
    f = Fig(333, 118)
    for k, w in enumerate((1, 3)):
        x0, y0, sx, sy = 86 + k * 170, 92, 24., 66.
        f.line(x0 - 74, y0, x0 + 76, y0, w=.5)
        f.line(x0, y0, x0, y0 - sy - 10, w=.3, gray=.5)
        f.line(x0 - 74, y0 - sy, x0 + 76, y0 - sy, w=.25, gray=.6)
        if not k:
            f.text(x0 - 77, y0 - sy + 2.5, '1', 7, 'P', a='e')
            f.text(x0 - 77, y0 + 2.5, '0', 7, 'P', a='e')
        for i in range(-3, 4):
            f.line(x0 + i * sx, y0, x0 + i * sx, y0 + 3, w=.4)
            f.text(x0 + i * sx, y0 + 11, '\u2013%d' % -i if i < 0 else i, 6.5, 'P', a='m')
        for soft in (0, 1):
            c = _line_filter(w, soft)
            pts = [(x0 + a * sx, y0 - c(a) * sy) for a in [i / 20 for i in range(-60, 61)]]
            f.path(pts, w=1.1 if not soft else .9, dash=(3, 2) if soft else None)
        f.text(x0, 10, 'Width %d' % w, 7.5, a='m')
    f.line(60, 113.5, 80, 113.5, w=1.1)
    f.text(84, 116, 'Box filter', 7, 'P')
    f.line(146, 113.5, 166, 113.5, w=.9, dash=(3, 2))
    f.text(170, 116, 'Smoother filter', 7, 'P')
    f.text(333, 116, 'Distance in pixels', 7, 'PI', a='e')
    return f


PATTERNS = {4: (0x2F, 0x19, 0x0D, 0x3B),
            8: (0x3F, 0x1A, 0x0C, 0x20, 0x2D, 0x01, 0x16, 0x33),
            16: (0x01, 0x25, 0x14, 0x2B, 0x1A, 0x3E, 0x0F, 0x30, 0x11, 0x2E, 0x0D, 0x32, 0x03, 0x3C,
                 0x1F, 0x20)}


def _places(n):
    s = lambda v: (v & 7) - 8 if v & 4 else v & 7
    return [(s(p) / 8, s(p >> 3) / 8) for p in PATTERNS[n]]


@figure
def frag_patterns():
    f = Fig(333, 118)
    c = 11.5
    for k, n in enumerate((4, 8, 16)):
        x0, y0 = 2 + k * 118.5, 96
        for i in range(9):
            f.line(x0 + i * c, y0 - 8 * c, x0 + i * c, y0, w=.25, gray=.6)
            f.line(x0, y0 - i * c, x0 + 8 * c, y0 - i * c, w=.25, gray=.6)
        f.rect(x0, y0 - 8 * c, 8 * c, 8 * c, lw=1)
        for x, y in _places(n):
            f.oval(x0 + (x + .5) * 8 * c, y0 - (y + .5) * 8 * c, 2.6, fill=0, lw=0)
        f.text(x0 + 4 * c, 112, '%d samples' % n, 7.5, a='m')
    return f


@figure
def frag_mask():
    f = Fig(333, 112)
    c, y0 = 50., 104.
    a, b = -.62, 1.93                                # the edge: y = a x + b, the triangle below it
    f.path([(0, y0 - b * c), (min(b / -a, 4) * c, y0 - max(0, (a * 4 + b)) * c), (0, y0)], w=0,
           fill=.86, close=True)
    if b / -a > 4:
        f.path([(0, y0), (4 * c, y0), (4 * c, y0 - (4 * a + b) * c)], w=0, fill=.86, close=True)
    for i in range(5):
        f.line(i * c, y0 - 2 * c, i * c, y0, w=.5)
    for j in range(3):
        f.line(0, y0 - j * c, 4 * c, y0 - j * c, w=.5)
    f.line(0, y0 - b * c, min(b / -a, 4) * c, y0 - max(0, a * min(b / -a, 4) + b) * c, w=1.2)
    for i in range(4):
        for j in range(2):
            for x, y in _places(4):
                px, py = i + .5 + x, j + .5 + y
                f.oval(px * c, y0 - py * c, 2.6, fill=0 if py < a * px + b else 1, lw=.6)
    t = 216
    f.oval(t + 4, 20, 2.6, fill=0)
    f.text(t + 12, 22.5, 'Sample in the mask', 7.5, 'P')
    f.oval(t + 4, 34, 2.6, fill=1)
    f.text(t + 12, 36.5, 'Sample not in the mask', 7.5, 'P')
    f.rect(t, 44, 8, 8, fill=.86, lw=.4)
    f.text(t + 12, 51, 'Triangle', 7.5, 'P')
    return f


@figure
def frag_levels():
    f = Fig(333, 132)
    banks = (('Bank 0', (0, 2, 4)), ('Bank 1', (1, 3, 5)))
    side = lambda k: 78 / 2 ** k
    for b, (name, ks) in enumerate(banks):
        x = 6 + b * 170
        f.rect(x, 18, 152, 112, fill=LIGHT)
        f.text(x + 76, 11, name, 8, a='m')
        px, py = x + 10, 122
        for k in ks:
            s = side(k) if k < 4 else max(side(k), 4)
            f.rect(px, py - s, s, s, fill=SHADE if k in (0, 1) else 1)
            if k < 2:
                f.text(px + s / 2, py - s / 2 + 3, 'Level %d' % k, 7.5 if not k else 6.5, a='m')
            else:
                f.text(px + s / 2, py - s - 4, k, 7, a='m')
            px += s + 14
    return f


@figure
def frag_texels():
    f = Fig(333, 196)
    # the image and its strips
    f.text(0, 8, 'Texture of W \u00d7 H texels', 7.5)
    x0, y0, w, h = 0, 100, 120, 84
    for i in range(4):
        f.rect(x0 + i * w / 4, y0 - h, w / 4, h, fill=SHADE if i == 0 else 1)
        f.text(x0 + (i + .5) * w / 4, y0 - h / 2 + 3, 'Strip\n%d' % i, 7, a='m')
    f.line(x0, y0 + 7, x0 + w / 4, y0 + 7, arrow='<>', w=.5, size=3.5)
    f.text(x0, y0 + 17, '64 columns', 7, 'P')
    # a strip: row pairs
    sx, sy, sw = 158, 100, 175
    f.text(sx, 8, 'Strip 0', 7.5)
    for j in range(6):
        f.rect(sx, sy - (j + 1) * 14, sw, 14, fill=SHADE if j == 0 else 1)
        f.text(sx + sw / 2, sy - j * 14 - 4.5, 'Rows %d and %d: 64 words' % (2 * j, 2 * j + 1) if j < 5
               else '. . .', 7, 'P', a='m')
    f.line(x0 + w / 4, y0 - h, sx, y0 - 84, w=.35, dash=(2, 2))
    f.line(x0 + w / 4, y0, sx, y0, w=.35, dash=(2, 2))
    # the first texels of a row pair
    gx, gy, cw, ch = 40, 180, 34, 17
    f.line(sx, sy, gx, gy - 2 * ch, w=.35, dash=(2, 2))
    f.line(sx + sw, sy, gx + 8 * cw, gy - 2 * ch, w=.35, dash=(2, 2))
    for r in range(2):
        f.text(gx - 5, gy - r * ch - 6, 'Row %d' % r, 7, 'P', a='e')
        for k in range(4):
            f.rect(gx + 2 * k * cw, gy - (r + 1) * ch, 2 * cw, ch, fill=1, lw=.9)
            f.line(gx + (2 * k + 1) * cw, gy, gx + (2 * k + 1) * cw, gy + 2.5, w=.3)
            f.text(gx + (2 * k + 1) * cw, gy - r * ch - 6, 'Word %d' % (2 * k + r), 7, a='m')
    for k in range(8):
        f.text(gx + (k + .5) * cw, gy + 9, 'Column %d' % k if not k else k, 6.5, 'P', a='m')
    return f


@figure
def frag_ib():
    f = Fig(333, 134)
    y = 52
    f.box(48, y, 74, 34, 'Texture\nenvironment', size=7.5, fill=SHADE)
    f.box(152, y, 50, 34, 'Fog', size=7.5, fill=SHADE)
    f.box(232, y, 50, 34, 'Alpha\ntest', size=7.5, fill=SHADE)
    f.line(0, y + 17, 48, y + 17, arrow='>')
    f.text(0, y + 13, 'Color, alpha', 6.5, 'P')
    f.line(122, y + 17, 152, y + 17, arrow='>')
    f.line(202, y + 17, 232, y + 17, arrow='>')
    f.line(282, y + 17, 333, y + 17, arrow='>')
    f.text(288, y + 13, 'Fragment', 6.5, 'P')
    f.line(70, 24, 70, y, arrow='>')
    f.text(70, 20, 'Texel', 7, a='m')
    f.line(102, 24, 102, y, arrow='>')
    f.text(94, 20, 'Environment color', 7)
    f.box(150, 104, 54, 24, 'Fog table\n512 \u00d7 8', size=6.5, fill=1)
    f.line(177, 104, 177, y + 34, arrow='>')
    f.line(98, 116, 150, 116, arrow='>')
    f.text(94, 118.5, 'Depth', 7, a='e')
    f.line(190, 32, 190, y, arrow='>')
    f.text(194, 38, 'Fog color', 7)
    f.line(257, 104, 257, y + 34, arrow='>')
    f.text(257, 113, 'Reference, function', 7, a='m')
    return f


@figure
def frag_alpha():
    f = Fig(333, 33)
    f.bits(0, 14, 333, [(31, 15, ''), (14, 12, 'Function'), (11, 0, 'Reference')])
    return f


# -- 10: the Image Engines -------------------------------------------------------------------------

@figure
def image_ie():
    f = Fig(333, 152)
    f.box(92, 0, 149, 24, 'Fragment Generator', fill=SHADE)
    xs = (4, 66, 128, 0, 276)
    for i, n in enumerate((0, 1, 2, None, 15)):
        if n is None:
            f.text(231, 66, '. . .', 10, a='m')
            f.text(231, 100, '. . .', 10, a='m')
            continue
        x = xs[i]
        f.line(112 + i * 28, 24, 112 + i * 28, 30, x + 26, 42, x + 26, 52, arrow='>')
        f.box(x, 52, 52, 24, 'Image\nEngine %d' % n, size=7.5, fill=1)
        f.line(x + 26, 76, x + 26, 88, arrow='<>', size=3.5)
        f.box(x, 88, 52, 22, 'DRAM\n256K × 16', size=6.5, fill=LIGHT)
        f.line(x + 46, 76, x + 46, 80, x + 57, 80, x + 57, 130, arrow='>')
    f.text(36, 48, '4 bits', 6.5, 'P')
    f.text(65, 122, '1 bit', 6.5, 'P')
    f.bus(0, 137, 333, 137, t=13)
    f.text(166.5, 140, 'Video bus to the display generator', 7.5, a='m')
    return f


@figure
def image_tile():
    f = Fig(333, 128)
    k, x0, y0 = 3.8, 26, 16
    for g in range(8):
        for p in range(5):
            f.rect(x0 + (g * 10 + 2 * p) * k, y0, 2 * k, 8 * k, fill=SHADE if p == 0 else 1, lw=.35)
        f.rect(x0 + g * 10 * k, y0, 10 * k, 8 * k, lw=.9)
    f.line(x0, y0 - 5, x0 + 80 * k, y0 - 5, arrow='<>', w=.5, size=3.5)
    f.rect(x0 + 32 * k - 25, y0 - 10, 50 + 16 * k, 8, fill=1, lw=0)
    f.text(x0 + 40 * k, y0 - 3, '80 columns', 7, 'P', a='m')
    f.text(x0 - 5, y0 + 4 * k + 2.5, '8 rows', 7, 'P', a='e')
    # one pair of columns, magnified, with the engines' numbers; the lowest row is row 0
    zx, zy, c = 70, 58, 8.2
    for r, e in enumerate((3, 2, 7, 6, 4, 5, 0, 1)):      # group 1 of the table
        y = zy + (7 - r) * c
        for q in range(2):
            f.rect(zx + q * 16, y, 16, c, fill=SHADE, lw=.4)
            f.text(zx + q * 16 + 8, y + 6.3, str(2 * e + q), 6, a='m')
        f.text(zx - 5, y + 6.3, str(r), 6, 'P', a='e')
    f.rect(zx, zy, 32, 8 * c, lw=.9)
    f.text(zx - 14, zy + 4 * c + 2.5, 'Row', 6.5, 'P', a='e')
    f.line(x0 + 10 * k, y0 + 8 * k, zx, zy, w=.35, dash=(2, 2))
    f.line(x0 + 12 * k, y0 + 8 * k, zx + 32, zy, w=.35, dash=(2, 2))
    f.text(zx + 42, zy + 16, 'Two columns of Fragment Generator A in group 1,', 7.5, 'P')
    f.text(zx + 42, zy + 26, 'with the numbers of its Image Engines', 7.5, 'P')
    f.rect(zx + 42, zy + 42, 9, 9, fill=SHADE, lw=.4)
    f.text(zx + 56, zy + 49.5, 'Columns of Fragment Generator A', 7.5, 'P')
    return f


@figure
def image_layouts():
    f = Fig(333, 262)
    k = 3.75
    plan = (('Small pixel', 'one sample', 16,
             ((4, 'Window planes', .82), (3, 'Color buffer 0', 1), (3, 'Color buffer 1', 1),
              (2, 'Depth', .93), (1, '', .7), (3, '', None))),
            ('Medium pixel', '4 samples', 32,
             ((4, 'Window planes', .82), (3, 'Color buffer 0', 1), (3, 'Color buffer 1', 1),
              (12, 'Colors of\n4 samples', 1), (8, 'Depths of\n4 samples', .93), (2, '', None))),
            ('Large pixel', '8 samples', 64,
             ((4, 'Window planes', .82), (3, 'Color buffer 0', 1), (3, 'Color buffer 1', 1),
              (24, 'Colors of\n8 samples', 1), (16, 'Depths of\n8 samples', .93), (14, '', None))))
    for i, (name, sub, n, rows) in enumerate(plan):
        x, y, w = 18 + i * 112, 20, 84
        f.text(x + w / 2, 6, name, 8, a='m')
        f.text(x + w / 2, 15, sub, 7, 'P', a='m')
        word = 0
        for size, s, g in rows:
            f.box(x, y, w, size * k, s, size=6.5, fill=g, lw=.5)
            if g is not None:
                f.text(x - 3, y + 5.2, word, 5.5, a='e')
            elif s == '':
                f.text(x + w / 2, y + size * k / 2 + 2, 'Unused', 6, 'PI', a='m')
            word += size
            y += size * k
        f.rect(x, 20, w, n * k, lw=1)
    f.line(18 + 84, 20 + 12.5 * k, 18 + 90, 20 + 12.5 * k, w=.4)
    f.text(18, 20 + 16 * k + 11, 'Word 12: stencil', 6.5, 'P')
    f.text(18, 20 + 24 * k, 'Each word has 16 bits.', 6.5, 'PI')
    return f


@figure
def image_planes():
    f = Fig(333, 132)
    rows = (('Word 0', [(15, 11, 'Display ID'), (10, 8, 'Overlay ID'), (7, 6, 'Popup'),
                        (5, 2, 'Opaque'), (1, 0, 'O. valid')]),
            ('Word 1', [(15, 10, 'Clip ID'), (9, 8, ''), (7, 0, 'Tags')]),
            ('Word 2', [(15, 12, 'Overlay clip ID'), (11, 9, 'Underlay clip ID'), (8, 8, 'E'),
                        (7, 0, 'Underlay')]),
            ('Word 3', [(15, 8, 'Overlay, buffer 1'), (7, 0, 'Overlay, buffer 0')]))
    for i, (s, b) in enumerate(rows):
        y = 14 + i * 33
        f.text(0, y + 11, s, 7.5)
        f.bits(38, y, 295, b, top=15, size=6.5 if i == 2 else 7)
    return f


@figure
def image_color():
    f = Fig(333, 99)
    for i, (s, b) in enumerate((('First word', [(15, 4, 'Alpha (11:0)'), (3, 0, 'Blue (11:8)')]),
                                ('Second word', [(15, 8, 'Blue (7:0)'), (7, 0, 'Green (11:4)')]),
                                ('Third word', [(15, 12, 'Green (3:0)'), (11, 0, 'Red (11:0)')]))):
        y = 14 + i * 33
        f.text(0, y + 11, s, 7.5)
        f.bits(58, y, 275, b, top=15)
    return f


@figure
def image_ops():
    f = Fig(333, 104)
    names = ('Clip ID\ntest', 'Stencil\ntest', 'Depth\ntest', 'Blending or\nlogical op.', 'Color\nmask')
    x, w, g = 30, 51, 9.5
    f.text(0, 24, 'Fragment', 6.5, 'P')
    f.line(0, 28, x, 28, arrow='>')
    for i, s in enumerate(names):
        f.box(x, 12, w, 32, s, size=7, fill=SHADE)
        if i < 4:
            f.line(x + w, 28, x + w + g, 28, arrow='>', size=4)
            f.line(x + w / 2, 78, x + w / 2, 44, arrow='>' if i in (0, 3) else '<>', w=.5)
        else:
            f.line(x + w / 2, 44, x + w / 2, 78, arrow='<>', w=.5)
        x += w + g
    for i, s in enumerate(('Clip ID', 'Stencil', 'Depth', 'Color', 'Color')):
        f.text(30 + i * (w + g) + w / 2 + 4, 64, s, 6.5, 'P')
    f.box(30, 78, 5 * w + 4 * g, 22, 'Frame buffer memory', fill=LIGHT)
    return f


@figure
def image_mode():
    f = Fig(333, 33)
    f.bits(0, 14, 333, [(31, 30, ''), (29, 24, 'Clip ID'), (23, 21, 'Format'), (20, 18, 'Write'),
                        (17, 16, 'N'), (15, 14, ''), (13, 13, 'Z'), (12, 12, 'S'), (11, 11, 'M'),
                        (10, 7, ''), (6, 2, 'Opaque'), (1, 0, 'C')])
    return f


@figure
def image_tests():
    f = Fig(333, 78)
    f.text(0, 25, '0x8003', 7.5)
    f.bits(42, 14, 291, [(31, 24, 'Mask'), (23, 16, 'Reference'), (15, 12, ''), (11, 9, 'Z pass'),
                         (8, 6, 'Z fail'), (5, 3, 'Fail'), (2, 0, 'Func.')], size=6.5)
    f.text(0, 70, '0x8004', 7.5)
    f.bits(42, 59, 291, [(31, 14, ''), (13, 6, 'Stencil write mask'), (5, 3, 'Depth'), (2, 2, 'W'),
                         (1, 0, '')], size=6.5)
    return f


@figure
def image_samples():
    f = Fig(333, 150)
    for k, (title, mask) in enumerate((('Complete fragment', '1111'), ('Partial fragment', '0110'))):
        y = 14 + k * 76
        f.text(0, y - 5, title, 7.5)
        for i, b in enumerate(mask):
            f.box(0 + i * 13, y + 10, 13, 13, b, size=7, fill=.75 if b == '1' else 1, lw=.5)
        f.text(0, y + 33, 'Mask', 6.5, 'P')
        f.box(100, y, 92, 34, '', fill=1)
        for i, b in enumerate(mask):
            f.rect(106 + i * 20.5, y + 6, 18, 12, fill=SHADE if k and b == '1' else 1, lw=.5)
        f.text(146, y + 29, 'Sample colors', 7, a='m')
        f.box(246, y, 87, 34, 'Color buffer', size=7.5, fill=SHADE)
        if k:
            f.line(52, y + 16.5, 100, y + 16.5, arrow='>')
            f.line(192, y + 16.5, 246, y + 16.5, arrow='>')
            f.text(219, y + 12.5, 'Average', 6.5, 'P', a='m')
        else:
            f.line(52, y + 16.5, 76, y + 16.5, 76, y + 45, 289, y + 45, 289, y + 34, arrow='>')
            f.text(146, y + 42.5, 'Color', 6.5, 'P', a='m')
    f.text(333, 73, 'The pixel is tagged.', 6.5, 'PI', a='e')
    f.text(333, 137, 'The tag is cleared.', 6.5, 'PI', a='e')
    return f


@figure
def image_entry():
    f = Fig(333, 62)
    f.bits(0, 14, 333, [(15, 15, 'L'), (14, 12, 'Operation'), (11, 3, 'Address'), (2, 0, 'Source')],
           top=15)
    at = lambda b: 333 * (15 - b) / 16
    f.line(at(11), 31, at(11), 42, w=.3, dash=(2, 2))
    f.line(at(2), 31, at(2), 42, w=.3, dash=(2, 2))
    f.rect(at(11), 42, at(6) - at(11), 15)
    f.rect(at(6), 42, at(2) - at(6), 15)
    f.text((at(11) + at(6)) / 2, 52, 'Tile', 7, a='m')
    f.text((at(6) + at(2)) / 2, 52, 'Word', 7, a='m')
    f.text(0, 52, 'Small pixels', 7, 'P')
    return f


# -- 11: the display generator ---------------------------------------------------------------------

@figure
def dg2_board():
    f = Fig(504, 226)
    f.text(0, 22, 'Video bus from the', 7, 'P')
    f.text(0, 31, 'raster memory boards', 7, 'P')
    f.bus(0, 48, 108, 48, t=15, arrow='>')
    f.box(120, 18, 88, 48, fill=1)
    f.box(114, 23, 88, 48, fill=1)
    f.box(108, 28, 88, 48, '10 XMAP chips\nwith color maps', fill=SHADE)
    f.line(208, 48, 262, 48, arrow='>')
    f.text(235, 43, '5 pixels', 6.5, 'P', a='m')
    f.box(262, 28, 80, 48, '4 DAC chips\nwith gamma\ntables', fill=SHADE)
    f.line(342, 48, 420, 48, arrow='>')
    f.text(424, 45, 'Red, green, blue', 7, 'P')
    f.text(424, 54, 'Alpha, sync', 7, 'P')
    y, h = 100, 28
    f.line(0, 86, 39, 86, 39, y, arrow='<')
    f.text(2, 82, 'Requests', 6.5, 'P')
    f.box(8, y, 62, h, 'VDRC', fill=LIGHT)
    f.box(108, y, 62, h, 'VOF', fill=LIGHT)
    f.line(139, y, 139, 76, arrow='>')
    f.text(143, 90, 'Timing', 6.5, 'P')
    f.box(184, y, 62, h, 'VIF', fill=LIGHT)
    f.line(184, y + 14, 170, y + 14, arrow='>', size=4)
    f.line(215, 86, 215, y, arrow='>')
    f.text(219, 92, 'Genlock', 6.5, 'P')
    f.box(270, y, 64, h, '2 cursor\nchips', fill=LIGHT)
    f.line(302, y, 302, 76, arrow='>')
    f.box(362, y, 66, h, 'VFC and\nencoder', fill=LIGHT)
    f.line(238, 48, 238, 84, 250, 84)
    f.line(250, 84, 395, 84, 395, y, arrow='>')
    f.line(428, y + 14, 446, y + 14, arrow='>')
    f.text(449, y + 12, 'Composite,', 7, 'P')
    f.text(449, y + 21, 'S-Video', 7, 'P')
    f.bus(0, 156, 504, 156, t=14)
    f.text(252, 159, 'Video control (VC) bus', 7.5, a='m')
    for x in (39, 139, 215, 302, 395):
        f.line(x, y + h, x, 149, arrow='<>', w=.5, size=3.5)
    f.line(108, 66, 90, 66, 90, 149, arrow='<>', w=.5, size=3.5)
    f.line(342, 66, 351, 66, 351, 149, arrow='<>', w=.5, size=3.5)
    f.line(40, 163, 40, 190, arrow='<', w=.5, size=3.5)
    f.text(0, 199, 'From the host interface', 7, 'P')
    f.text(0, 208, 'on the geometry board', 7, 'P')
    f.box(120, 186, 92, 30, 'VC bus controller', fill=SHADE)
    f.line(166, 163, 166, 186, arrow='<>', w=.5, size=3.5)
    f.box(230, 186, 70, 30, 'SRAM\n32K × 32')
    f.line(212, 201, 230, 201, arrow='<>', w=.5, size=3.5)
    f.box(320, 186, 70, 30, 'EEPROM\n8K × 8')
    f.line(355, 163, 355, 186, arrow='<>', w=.5, size=3.5)
    return f


@figure
def dg2_path():
    f = Fig(333, 226)
    f.text(0, 7, 'Pixel in the frame buffer', 7, 'P')
    names = ('Popup', 'Overlay', 'Color 0', 'Color 1', 'Underlay', 'Display ID')
    for i, s in enumerate(names):
        f.box(i * 40, 12, 40, 17, s, size=6.5, fill=SHADE if i == 5 else 1)
    for i in range(5):
        f.line(20 + i * 40, 29, 20 + i * 40, 46, arrow='>', w=.5, size=3.5)
    f.line(220, 29, 220, 37, 290, 37, 290, 48, arrow='>', w=.5, size=3.5)
    f.box(0, 46, 200, 27, 'Image Engine: selects a plane, dithers colors†', size=7.5, fill=LIGHT)
    f.box(247, 48, 86, 23, 'Display register', size=7.5)
    f.line(247, 59.5, 200, 59.5, arrow='>', w=.5)
    f.bus(100, 73, 100, 104, t=9, arrow='>')
    f.text(114, 90, '26, 32 or 42 bits', 7, 'P')
    f.box(0, 104, 200, 27, 'XMAP: replaces an index by a color', size=7.5, fill=LIGHT)
    f.box(247, 96, 86, 19, 'Display ID entry', size=7.5)
    f.box(247, 121, 86, 19, 'Color map', size=7.5)
    f.line(247, 105.5, 224, 105.5, 224, 113, 200, 113, arrow='>', w=.5)
    f.line(247, 130.5, 224, 130.5, 224, 123, 200, 123, arrow='>', w=.5)
    f.line(100, 131, 100, 158, arrow='>')
    f.text(108, 148, '10 bits for each component', 7, 'P')
    f.box(0, 158, 200, 27, 'DAC: corrects for gamma, adds the cursor', size=7.5, fill=LIGHT)
    f.box(247, 150, 86, 19, 'Gamma table', size=7.5)
    f.box(247, 175, 86, 19, 'Cursor chips', size=7.5)
    f.line(247, 159.5, 224, 159.5, 224, 167, 200, 167, arrow='>', w=.5)
    f.line(247, 184.5, 224, 184.5, 224, 177, 200, 177, arrow='>', w=.5)
    f.line(100, 185, 100, 208, arrow='>')
    f.text(100, 218, 'Monitor', 8, a='m')
    return f


@figure
def dg2_regwrite():
    f = Fig(333, 99)
    rows = (('Display register', 5, [(5, 5, '8 bits'), (4, 4, 'Stereo'), (3, 3, 'Buffer'),
                                     (2, 2, 'Dither'), (1, 1, 'Gamma'), (0, 0, 'Index')]),
            ('First byte', 7, [(7, 7, 'D0'), (6, 1, 'Register number'), (0, 0, '1')]),
            ('Second byte', 7, [(7, 5, ''), (4, 0, 'D5 to D1')]))
    for i, (s, top, b) in enumerate(rows):
        y = 14 + i * 33
        f.text(0, y + 11, s, 7.5)
        f.bits(76, y, 257, b, top=top)
    return f


@figure
def dg2_entry():
    f = Fig(333, 66)
    f.text(0, 25, 'Display ID entry', 7.5)
    f.bits(76, 14, 257, [(18, 4, 'Offset in the color map'), (3, 0, 'Length')], top=18)
    f.text(0, 58, 'Color map word', 7.5)
    f.bits(76, 47, 257, [(31, 30, ''), (29, 20, 'Red'), (19, 10, 'Green'), (9, 0, 'Blue')])
    return f


@figure
def dg2_words():
    f = Fig(333, 165)
    rows = (('Data', [(31, 30, '0 0'), (29, 0, 'Data')]),
            ('Address', [(31, 30, '0 1'), (29, 16, ''), (15, 0, 'VC bus address')]),
            ('Call', [(31, 30, '1 0'), (29, 16, ''), (15, 0, 'SRAM address')]),
            ('Return', [(31, 29, '1 1 0'), (28, 0, '')]),
            ('Wait', [(31, 29, '1 1 1'), (28, 0, '')]))
    for i, (s, b) in enumerate(rows):
        y = 14 + i * 33
        f.text(0, y + 11, s, 7.5)
        f.bits(46, y, 287, b)
    return f


@figure
def dg2_sram():
    f = Fig(333, 196)
    rows = ((0x0000, 14, 'HLIST FIFO', '256 words', LIGHT),
            (0x0100, 14, 'Permanent entry', '1 word', SHADE),
            (0x0101, 14, 'VLIST FIFO', '255 words', LIGHT),
            (0x0200, 18, 'Cursor position, color and mode', '62 words', 1),
            (0x023E, 34, '32 cursor glyphs', '32 × 560 words', 1),
            (0x483E, 14, 'Empty cursor glyph', '630 words', 1),
            (0x4AB4, 18, 'Display registers', '42 × 9 words', 1),
            (0x4C2E, 18, 'Gamma tables, screen control', '1,438 words', 1),
            (0x51CC, 14, 'Position of the composite output', '13 words', 1),
            (0x51D9, 18, 'Permanent routines, display screens', '127 words', SHADE),
            (0x5258, 18, 'Free', '', 1))
    y = 2
    for a, h, s, n, g in rows:
        f.box(44, y, 200, h, s, size=7.5, fill=g)
        f.text(40, y + 6, '%04X' % a, 6.5, 'C', a='e')
        f.text(250, y + h / 2 + 2.6, n, 7, 'P')
        y += h
    return f


@figure
def dg2_swap():
    f = Fig(333, 148)
    x0, xr, xe = 78, 232, 333
    for y, s in ((16, 'Program'), (46, 'Kernel'), (76, 'Geometry\nEngine'), (108, 'VC bus\ncontroller')):
        f.text(0, y + (4 if '\n' not in s else 0), s, 7.5)
        f.line(x0 - 6, y + 2, xe, y + 2, w=.35, gray=.6)
    f.line(xr, 4, xr, 132, w=.6, dash=(3, 2))
    f.text(xr, 142, 'Vertical retrace', 7.5, a='m')
    f.box(x0, 9, 46, 17, 'swapbuffers', size=6.5, fill=1)
    f.line(x0 + 46, 17, x0 + 54, 17, x0 + 54, 39, arrow='>', w=.5, size=3.5)
    f.box(x0 + 38, 39, 52, 17, 'Swap ioctl', size=6.5, fill=1)
    f.line(x0 + 90, 47, x0 + 97, 47, x0 + 97, 69, arrow='>', w=.5, size=3.5)
    f.box(x0 + 78, 69, 58, 19, 'Patches routine,\nqueues call', size=6, fill=1)
    f.line(x0 + 136, 78, x0 + 144, 78, x0 + 144, 101, arrow='>', w=.5, size=3.5)
    f.box(xr, 101, 52, 19, 'Runs VLIST:\nnew buffer', size=6, fill=SHADE)
    f.line(xr + 52, 110, xr + 60, 110, xr + 60, 56, arrow='>', w=.5, size=3.5)
    f.text(xr + 64, 86, 'Interrupt', 6.5, 'P')
    f.box(xr + 34, 39, 60, 17, 'Compares ID', size=6.5, fill=1)
    f.line(xr + 64, 39, xr + 64, 26, arrow='>', w=.5, size=3.5)
    f.box(xr + 40, 9, 54, 17, 'Continues', size=6.5, fill=1)
    return f


# -- 12: video formats -----------------------------------------------------------------------------

@figure
def video_frame():
    f = Fig(333, 206)
    x0, y0, w, h = 74, 24, 246, 150
    f.rect(x0, y0, w, h, fill=SHADE, lw=.6)
    ax, ay, aw, ah = x0 + 54, y0 + 30, 176, 106
    f.rect(ax, ay, aw, ah, fill=1, lw=.6)
    f.text(ax + aw / 2, ay + ah / 2 - 2, 'Picture', 8, a='m')
    f.text(ax + aw / 2, ay + ah / 2 + 10, '1280 × 1024 pixels', 7.5, 'P', a='m')
    f.rect(x0, y0, 18, h, fill=.6, lw=.5)
    f.rect(x0, y0, w, 9, fill=.6, lw=.5)
    f.text(ax + aw / 2, y0 + 23, 'Vertical blanking', 7, a='m')
    y = y0 - 5
    for x in (x0, x0 + 18, ax, ax + aw, x0 + w):
        f.line(x, y - 14, x, y0 + (0 if x in (x0, x0 + w) else 0), w=.3)
    for a, b, s in ((x0, x0 + 18, '120'), (x0 + 18, ax, '240'), (ax, ax + aw, '1,280 pixels'),
                    (ax + aw, x0 + w, '40')):
        f.text((a + b) / 2, y - 4, s, 6.5, 'P', a='m')
    x = x0 - 5
    for y in (y0, y0 + 9, ay, ay + ah, y0 + h):
        f.line(x - 40, y, x0, y, w=.3)
    for a, b, s in ((y0, y0 + 9, '3 lines'), (y0 + 9, ay, '35 lines'), (ay, ay + ah, '1,024 lines'),
                    (ay + ah, y0 + h, '3 lines')):
        f.text(x - 38, (a + b) / 2 + 2.4, s, 6.5, 'P')
    f.rect(x0, y0 + h + 12, 14, 9, fill=.6, lw=.5)
    f.text(x0 + 19, y0 + h + 19, 'Sync', 7, 'P')
    f.rect(x0 + 62, y0 + h + 12, 14, 9, fill=SHADE, lw=.5)
    f.text(x0 + 81, y0 + h + 19, 'Blanking', 7, 'P')
    f.text(x0 + w, y0 + h + 19, 'Not to scale', 6.5, 'PI', a='e')
    return f


@figure
def video_line():
    f = Fig(504, 164)
    x0, sc = 118, 386 / 336
    X = lambda u: x0 + u * sc
    rows = (('Composite sync', 'low', [(0, 24)]),
            ('Active video', 'high', [(60, 316)]),
            ('Composite blank', 'high', [(0, 72), (328, 336)]),
            ('Horizontal cursor', 'high', [(0, 5)]),
            ('Video address request', 'high', [(245, 250)]),
            ('HWALK', 'high', [(0, 33), (315, 336)]))
    for i, (s, kind, spans) in enumerate(rows):
        y = 26 + i * 21                     # the low level's line
        f.text(0, y, s, 7.5)
        hi, lo = y - 11, y
        on, off = (hi, lo) if kind == 'high' else (lo, hi)
        pts, lvl = [], off
        at = 0
        cur = on if spans[0][0] == 0 else off
        pts.append((X(0), cur))
        for a, b in spans:
            if a:
                pts += [(X(a), off), (X(a), on)]
            if b < 336:
                pts += [(X(b), on), (X(b), off)]
            at = b
        pts.append((X(336), on if at == 336 else off))
        f.path(pts, w=.8)
        for a, b in spans:
            if a:
                f.text(X(a) - 2, y - 3, '{:,}'.format(a * 5), 6, 'P', a='e')
            if b < 336:
                f.text(X(b) + 2, y - 3, '{:,}'.format(b * 5), 6, 'P')
    y = 158
    f.line(X(0), y, X(336), y, w=.5)
    for u in range(0, 337, 28):
        f.line(X(u), y, X(u), y + 3, w=.5)
    for u in range(0, 337, 56):
        f.text(X(u), y - 3, '{:,}'.format(u * 5), 6, 'P', a='m' if 0 < u < 336 else 's' if not u else 'e')
    f.text(0, y + 2, 'Pixels', 7.5)
    return f


@figure
def video_clock():
    f = Fig(333, 128)
    f.box(0, 14, 84, 26, 'Reference\n107.352 MHz', size=7.5)
    f.line(84, 27, 104, 27, arrow='>')
    f.box(104, 14, 62, 26, 'Divider\n÷ 1,680', size=7.5, fill=LIGHT)
    f.line(166, 27, 184, 27, 184, 45, 196, 45, arrow='>')
    f.box(0, 54, 84, 26, 'Genlock input', size=7.5)
    f.line(84, 67, 104, 67, arrow='>')
    f.box(104, 54, 62, 26, 'Sync\nseparator†', size=7.5, fill=LIGHT)
    f.line(166, 67, 184, 67, 184, 55, 196, 55, arrow='>')
    f.box(196, 37, 56, 26, 'Phase\ncomparator†', size=7, fill=SHADE)
    f.line(252, 50, 268, 50, arrow='>')
    f.box(268, 37, 65, 26, 'Oscillator†', size=7.5, fill=SHADE)
    f.line(300, 63, 300, 96, arrow='>')
    f.box(268, 96, 65, 26, 'VOF:\n÷ 1,680', size=7.5, fill=LIGHT)
    f.line(268, 109, 224, 109, 224, 63, arrow='>')
    f.text(228, 105, 'Line rate', 6.5, 'P')
    f.line(300, 80, 316, 80, w=.5)
    f.text(319, 74, 'Pixel', 6.5, 'P', a='m')
    f.text(319, 87, 'clock', 6.5, 'P', a='m')
    f.text(184, 23, 'Internal', 6.5, 'P', a='m')
    f.text(184, 80, 'External', 6.5, 'P', a='m')
    return f


@figure
def video_stereo():
    f = Fig(333, 170)
    f.text(0, 9, 'Old-style format', 8)
    f.rect(0, 16, 104, 30, fill=LIGHT)
    f.rect(0, 46, 104, 6, fill=SHADE, lw=.4)
    f.rect(0, 52, 104, 30, fill=1)
    f.text(52, 34, 'First view, 492 lines', 7, a='m')
    f.text(52, 70, 'Second view, 492 lines', 7, a='m')
    f.text(108, 51.5, '40 lines', 6.5, 'P')
    f.text(0, 104, 'New-style format', 8)
    names = ('Front\nleft', 'Front\nright', 'Back\nleft', 'Back\nright')
    for i, s in enumerate(names):
        f.box(i * 32, 111, 32, 30, s, size=6.5, fill=(LIGHT, 1)[i & 1])
    f.text(0, 152, 'Color buffers of a window', 6.5, 'P')
    x0 = 176
    for y, a, b in ((16, 'First\nview', 'Second\nview'), (111, 'Front\nleft', 'Front\nright')):
        for i in range(4):
            f.box(x0 + i * 38, y, 38, 30, (a, b)[i & 1], size=6.5, fill=(LIGHT, 1)[i & 1])
        f.line(x0 + 76, y - 5, x0 + 76, y + 34, w=.5, dash=(2, 2))
    f.text(x0, 9, 'Fields on the monitor', 7, 'P')
    f.line(x0, 58, 333, 58, arrow='>', w=.5)
    f.text(x0, 68, 'Time', 6.5, 'P')
    f.text(x0 + 76, 84, 'New frame', 6.5, 'P', a='m')
    f.line(x0 + 76, 77, x0 + 76, 60, w=.5, arrow='>', size=3.5)
    f.line(120, 34, 172, 34, arrow='>', w=.5)
    f.line(132, 126, 172, 126, arrow='>', w=.5)
    y = 152
    f.text(118, y + 8, 'Stereo sync', 6.5, 'P')
    p = []
    for i in range(4):
        v = y if i & 1 == 0 else y + 10
        p += [(x0 + i * 38, v), (x0 + i * 38 + 38, v)]
    f.path(p, w=.8)
    return f


@figure
def video_mco():
    f = Fig(333, 190)
    sc = 150 / 1504
    x0, y0 = 28, 12
    W, H = 1280 * sc, 1504 * sc
    f.rect(x0, y0, W, 1024 * sc, fill=LIGHT)
    f.text(x0 + W / 2, y0 + 512 * sc, 'Channel 2', 8, a='m')
    f.text(x0 + W / 2, y0 + 512 * sc + 11, '1280 × 1024', 7, 'P', a='m')
    y = y0 + 1024 * sc
    for i in range(2):
        f.rect(x0 + i * W / 2, y, W / 2, 480 * sc, fill=1)
        f.text(x0 + i * W / 2 + W / 4, y + 240 * sc - 2, 'Channel %d' % i, 7.5, a='m')
        f.text(x0 + i * W / 2 + W / 4, y + 240 * sc + 8, '640 × 480', 7, 'P', a='m')
    f.text(x0 - 3, y0 + H + 2, '0', 6.5, 'P', a='e')
    f.text(x0 - 3, y + 2, '480', 6.5, 'P', a='e')
    f.text(x0 - 3, y0 + 4, '1,504', 6.5, 'P', a='e')
    f.text(x0, y0 + H + 10, '0', 6.5, 'P')
    f.text(x0 + W / 2, y0 + H + 10, '640', 6.5, 'P', a='m')
    f.text(x0 + W, y0 + H + 10, '1,280', 6.5, 'P', a='e')
    f.text(x0 + W / 2, y0 + H + 22, 'Managed area', 7.5, a='m')
    X = 206
    f.box(X, 22, 78, 44, 'Timebase 2', fill=LIGHT)
    f.box(X, 112, 78, 44, 'Timebase 1', fill=LIGHT)
    f.line(x0 + W, 44, X, 44, arrow='>')
    f.line(x0 + W, 134, X, 134, arrow='>')
    for i, (y, s) in enumerate(((30, 'Channel 2'), (41, 'Channel 3'), (52, 'Channel 4'), (63, 'Channel 5'))):
        f.line(X + 78, y - 2, X + 90, y - 2, arrow='>', w=.5, size=3.5)
        f.text(X + 93, y, s, 6.5, 'P')
    for y, s in ((128, 'Channel 0'), (144, 'Channel 1')):
        f.line(X + 78, y - 2, X + 90, y - 2, arrow='>', w=.5, size=3.5)
        f.text(X + 93, y, s, 6.5, 'P')
    f.line(X + 39, 180, X + 39, 156, arrow='>')
    f.text(X + 44, 178, 'Genlock', 6.5, 'P')
    f.text(X + 39, 12, 'Multi-Channel Option', 7.5, a='m')
    return f


@figure
def video_hyper():
    f = Fig(333, 104)
    for i, y in enumerate((8, 62)):
        f.box(0, y, 88, 30, 'Pipe %d' % i, fill=LIGHT)
        f.box(110, y, 60, 30, 'DG2')
        f.line(88, y + 15, 110, y + 15, arrow='>')
        f.text(44, y + 39, 'Frames %s' % ('1, 3, 5 …' if not i else '2, 4, 6 …'), 6.5, 'P', a='m')
    f.box(214, 26, 48, 48, 'VX2', fill=SHADE)
    f.line(170, 23, 192, 23, 192, 34, 214, 34, arrow='>')
    f.line(170, 77, 192, 77, 192, 66, 214, 66, arrow='>')
    f.line(140, 38, 140, 46, 214, 46, w=.5, dash=(2, 2), arrow='>', size=3.5)
    f.line(140, 62, 140, 54, 214, 54, w=.5, dash=(2, 2), arrow='>', size=3.5)
    f.text(132, 52.5, 'Select', 6.5, 'P', a='e')
    f.line(262, 50, 284, 50, arrow='>')
    f.text(288, 48, 'Monitor:', 7.5)
    f.text(288, 58, '1, 2, 3, 4 …', 7, 'P')
    return f


# -- 13: microcode ---------------------------------------------------------------------------------

@figure
def ucode_files():
    f = Fig(333, 218)
    cols = ((0, 'cp.u, fcg_cp.u', [(16, 'Header', LIGHT), (16, 'Identification'), (13, 'Address, length', LIGHT),
                                   (34, 'Dispatch table'), (46, 'Instructions'), (13, 'End record', LIGHT),
                                   (26, 'Line numbers'), (15, 'Source files'), (15, 'Names')]),
            (117, 'ge.u, fcg_ge.u', [(16, 'COFF header', LIGHT), (16, 'Section headers', LIGHT),
                                     (20, 'Text: bootstrap'), (80, 'Text: program'), (34, 'Data')]),
            (234, 'GE8prom.u', [(16, 'Header', LIGHT), (40, 'Program for the\nmain processor'),
                                (18, 'Backup video format'), (34, 'Gate arrays'),
                                (38, 'Command Processor\nmicrocode', SHADE), (38, 'Geometry Engine\nprogram', SHADE),
                                (14, 'Unused')]))
    for x, s, rows in cols:
        f.text(x + 49, 8, s, 8, a='m')
        f.stack(x, 14, 98, rows, size=7.5)
    return f


@figure
def ucode_power():
    f = Fig(333, 118)
    x0, W = 58, 275
    t = [0, 34, 70, 116, 148, 226, 275]
    f.text(0, 27, 'In control', 7.5)
    f.text(0, 53, 'Microcode', 7.5)
    f.text(0, 79, 'Screen', 7.5)
    who = [(0, 1, 'System\nPROM'), (1, 2, 'Board\nPROM'), (2, 3, 'Kernel'), (3, 4, 'gfxinit'),
           (4, 5, 'X server and\ngraphics programs'), (5, 6, 'Kernel')]
    for a, b, s in who:
        f.box(x0 + t[a], 14, t[b] - t[a], 22, s, size=6.5, r=0)
    for a, b, s, g in ((0, 1.6, 'None', None), (1.6, 3.6, 'Textport', LIGHT), (3.6, 5.3, 'Complete', SHADE),
                       (5.3, 6, 'Textport', LIGHT)):
        xa, xb = [x0 + t[int(v)] + (v - int(v)) * ((t[int(v) + 1] - t[int(v)]) if int(v) < 6 else 0) for v in (a, b)]
        f.box(xa, 42, xb - xa, 18, s, size=7, r=0, fill=g)
    for a, b, s in ((0, 1.6, 'Blank'), (1.6, 3.6, 'Textport'), (3.6, 5.3, 'Window system'), (5.3, 6, 'Textport')):
        xa, xb = [x0 + t[int(v)] + (v - int(v)) * ((t[int(v) + 1] - t[int(v)]) if int(v) < 6 else 0) for v in (a, b)]
        f.box(xa, 68, xb - xa, 18, s, size=7, r=0)
    for i, s in ((0, 'Power-on'), (2, 'Boot'), (3, 'xdm starts'), (5, 'Halt')):
        x = x0 + t[i]
        f.line(x, 104, x, 89, arrow='>', size=3.5, w=.6)
        f.text(x, 113, s, 6.5, 'P', a='s' if not i else 'm')
    return f


@figure
def ucode_tport():
    s = 240 / 1280
    f = Fig(292, 1024 * s + 6)
    f.rect(0, 2, 240, 1024 * s, fill=.7)
    x, y, w, h = 278 * s, (1024 - 866) * s + 2, 724 * s, 644 * s
    f.rect(x, y, w, h, fill=1, lw=1)
    f.text(x + 5, y + 12, '80 columns × 40 lines', 7, 'C')
    f.text(x + 5, y + 21, 'of 9 × 16 pixels', 7, 'C')
    f.rect(8, 8, 58, 13, fill=.9)
    f.text(37, 17, 'Company logo', 6.5, 'P', a='m')
    f.rect(240 - 640 * s, 2 + (1024 - 212) * s, 640 * s, 212 * s, fill=.9)
    f.text(240 - 320 * s, 4.5 + (1024 - 106) * s, 'Product logo, 640 × 212', 7, 'P', a='m')
    f.line(248, 2, 256, 2, w=.4)
    f.line(248, 2 + 1024 * s, 256, 2 + 1024 * s, w=.4)
    f.line(252, 2, 252, 2 + 1024 * s, arrow='<>', w=.5, size=3.5)
    f.text(258, 2 + 512 * s, '1024', 7, 'P')
    return f


@figure
def ucode_load():
    f = Fig(333, 218)
    H, C, G = 30, 178, 303
    for x, s in ((H, 'Host'), (C, 'Command\nProcessor'), (G, 'Geometry\nEngines')):
        f.box(x - 30, 2, 60, 24, s, fill=LIGHT)
        f.line(x, 26, x, 216, w=.5, dash=(2, 2))
    y = 42
    for s, to, note in (('0x3F7: microcode', C, ''), ('cp_init_cp', C, ''), ('cp_ge_bootstrap', G, 'Packet to all'),
                        ('cp_ge_load, repeated', G, '16 words each'), ('cp_ge_goto', G, 'Branch')):
        f.line(H, y, C, y, arrow='>', w=.6, size=4)
        f.text((H + C) / 2, y - 3, s, 7, 'C', a='m')
        if to == G:
            f.line(C, y, G, y, arrow='>', w=.6, size=4)
            f.text((C + G) / 2, y - 3, note, 6.5, 'P', a='m')
        y += 19
    f.box(G - 30, y - 10, 60, 26, 'Trap handler,\npage tables', size=6.5, fill=1)
    y += 34
    for s, note in (('cp_init_ge', 'One packet for each'), ('cp_kcomm_setup', 'Packet to all')):
        f.line(H, y, C, y, arrow='>', w=.6, size=4)
        f.text((H + C) / 2, y - 3, s, 7, 'C', a='m')
        f.line(C, y, G, y, arrow='>', w=.6, size=4)
        f.text((C + G) / 2, y - 3, note, 6.5, 'P', a='m')
        y += 19
    f.line(G, y, H, y, arrow='>', w=.6, size=4)
    f.text((H + C) / 2, y - 3, 'ALIVE, PRINTF', 7, 'C', a='m')
    f.text((C + G) / 2, y - 3, 'Output DMA, interrupt', 6.5, 'P', a='m')
    return f


# -- 14: commands ----------------------------------------------------------------------------------

@figure
def cmd_coords():
    f = Fig(333, 176)
    x, y, w, h = 34, 18, 262, 140
    f.rect(x, y, w, h, fill=LIGHT)
    f.text(x + w - 5, y + 11, 'Screen', 7.5, a='e')
    wx, wy, ww, wh = 128, 62, 118, 62
    f.rect(wx, wy, ww, wh, fill=1)
    f.text(wx + ww - 5, wy + 11, 'Window', 7.5, a='e')

    def axes(ox, oy, up, name, nx, ny):
        d = -1 if up else 1
        f.line(ox, oy, ox + 40, oy, arrow='>', w=1.1, size=5)
        f.line(ox, oy, ox, oy + 34 * d, arrow='>', w=1.1, size=5)
        f.oval(ox, oy, 2, fill=0)
        f.text(ox + 45, oy + 2.5, 'x', 8, 'PI')
        f.text(ox, oy + (43 if d > 0 else -38), 'y', 8, 'PI', a='m')
        f.text(nx, ny, name, 7, 'P')
    axes(x, y, False, 'X server', x + 8, y + 16)
    axes(x, y + h, True, 'Raster', x + 8, y + h - 9)
    axes(wx, wy + wh, True, 'Window coordinates', wx + 8, wy + wh - 9)
    f.line(x, y + h + 10, wx, y + h + 10, arrow='<>', w=.4, size=3)
    f.line(wx, wy + wh + 3, wx, y + h + 13, w=.3, dash=(2, 2))
    f.text((x + wx) / 2, y + h + 17.5, 'x origin of the window', 6.5, 'P', a='m')
    f.line(x + w + 8, wy + wh, x + w + 8, y + h, arrow='<>', w=.4, size=3)
    f.line(wx + ww + 2, wy + wh, x + w + 11, wy + wh, w=.3, dash=(2, 2))
    f.text(x + w + 12, wy + wh + 16, 'y origin', 6.5, 'P')
    return f


@figure
def cmd_prims():
    f = Fig(504, 104)

    def prim(ox, title, pts, tris, shade, dot, off):
        P = [(ox + a, 14 + b) for a, b in pts]
        f.path([P[i] for i in shade], fill=SHADE, close=True, w=0)
        for t in tris:
            f.path([P[i] for i in t], close=True, w=.7)
        for i, (px, py) in enumerate(P):
            dx, dy = off[i]
            f.text(px + dx, py + dy, str(i), 7.5, a='m')
        for i in dot:
            f.oval(P[i][0], P[i][1], 2.6, fill=0)
        f.text(ox + 50, 101, title, 7.5, a='m')

    dn, up = (0, 11), (0, -5)
    prim(0, 'Triangle mesh', [(6, 58), (24, 10), (42, 58), (60, 10), (78, 58), (96, 10)],
         [(0, 1, 2), (1, 2, 3), (2, 3, 4), (3, 4, 5)], (1, 2, 3), (3,), [dn, up] * 3)
    prim(134, 'Quadrilateral strip', [(6, 58), (10, 10), (36, 60), (38, 8), (66, 60), (66, 8), (96, 58), (94, 10)],
         [(0, 1, 3, 2), (2, 3, 5, 4), (4, 5, 7, 6)], (2, 3, 5, 4), (5,), [dn, up] * 4)
    prim(268, 'Triangle fan', [(50, 60), (2, 46), (18, 16), (50, 6), (82, 16), (98, 46)],
         [(0, 1, 2), (0, 2, 3), (0, 3, 4), (0, 4, 5)], (0, 2, 3), (3,),
         [dn, (-2, 11), (-6, -3), up, (6, -3), (2, 11)])
    prim(402, 'Polygon', [(32, 62), (4, 32), (36, 4), (80, 14), (84, 50)],
         [(0, 1, 2), (0, 2, 3), (0, 3, 4)], (0, 1, 2, 3, 4), (0, 4), [(-9, 6), (-5, 2), up, (6, -1), (8, 3)])
    f.text(402 + 37, 14 + 74, 'OpenGL', 6.5, 'P', a='m')
    f.text(402 + 98, 14 + 62, 'IRIS GL', 6.5, 'P', a='e')
    return f


# -- 15: contexts ----------------------------------------------------------------------------------

@figure
def ctx_switch():
    f = Fig(504, 290)
    xs = (48, 196, 330, 456)
    names = ('Kernel', 'Command\nProcessor', 'Geometry\nEngines', 'Main\nmemory')
    for x, n in zip(xs, names):
        f.box(x - 42, 2, 84, 26, n, fill=SHADE, size=8)
        f.line(x, 28, x, 286, w=.5, dash=(3, 3), gray=.45)
    k, c, g, m = xs

    def msg(y, a, b, t, lab=None):
        d = 3 if b > a else -3
        f.line(a + d, y, b - d, y, arrow='>', w=.8, size=5)
        f.text((a + b) / 2, y - 3.5, t, 7, 'C', a='m')

    def data(y, a, b, t):
        d = 3 if b > a else -3
        f.line(a + d, y, b - d, y, arrow='>', w=1.8, size=7)
        f.text((a + b) / 2, y - 5, t, 7, 'P', a='m')
    msg(48, k, c, 'deact_context')
    data(60, c, g, 'registers, shadow RAM')
    data(72, g, m, 'lightweight context')
    data(86, c, g, 'data words of the FIFO')
    msg(98, k, c, 'soft_end_fifo')
    data(110, g, m, 'kernel context')
    msg(122, k, c, 'gef_intr {DEACT}')
    data(134, g, m, 'message')
    msg(136, k, c, 'checkpipesync (2)')
    f.line(m - 3, 150, k + 3, 150, arrow='>', w=.8, size=5, dash=(4, 2))
    f.text((k + c) / 2, 146.5, 'interrupt', 7, 'P', a='m')
    f.line(4, 162, 500, 162, w=.6)
    f.text(m - 6, 159, 'first context is saved', 7, 'PI', a='e')
    f.text(m - 6, 171, 'second context returns', 7, 'PI', a='e')
    msg(182, k, c, 'switch_context')
    msg(182, c, g, 'bank')
    msg(198, k, c, 'validateclip')
    msg(198, c, g, 'window')
    msg(214, k, c, 'act_context')
    msg(214, c, g, 'node')
    f.text(g + 6, 222, 'write all raster registers', 7, 'P')
    msg(236, k, c, 'filler, input DMA')
    f.line(m - 3, 250, c + 3, 250, arrow='>', w=1.8, size=7)
    f.text((g + m) / 2, 245, 'lightweight context', 7, 'P', a='m')
    msg(266, k, c, 'soft_end_activate')
    msg(280, k, c, 'words of the FIFO')
    return f


@figure
def ctx_save():
    f = Fig(504, 160)
    f.text(74, 9, 'Kernel context', 8, a='m')
    f.stack(24, 14, 100, [(13, 'Heavyweight words'), (13, 'Lightweight words'), (13, 'FIFO words'),
                          (13, 'PC'), (13, 'RESTART'), (22, 'Input DMA (4 words)', LIGHT), (40, 'Words from the FIFO', SHADE)], size=7)
    for y, t in ((23, '0'), (36, '1'), (49, '2'), (62, '3'), (75, '4'), (92.5, '5–8'), (123, '9')):
        f.text(20, y, t, 7, 'P', a='e')
    f.text(252, 9, 'Lightweight context', 8, a='m')
    f.stack(192, 14, 120, [(22, 'Open primitive or buffer,\npixel transfer (if any)', LIGHT),
                           (13, '0x319'), (22, 'Packet in progress', LIGHT),
                           (48, 'Shadow RAM, 3 stages', SHADE), (26, 'Registers', LIGHT)], size=7)
    f.text(319, 99, '156 words', 7, 'P')
    f.line(315, 50, 315, 144, w=.5)
    f.text(440, 9, 'Heavyweight context', 8, a='m')
    f.stack(386, 14, 108, [(120, 'Bank of a\nGeometry Engine', LIGHT)], size=7)
    f.text(440, 144, '16,384 words', 7, 'P', a='m')
    f.text(252, 154, '157 words; more if something is open', 7, 'P', a='m')
    f.text(74, 154, 'up to 809 words (MPG)', 7, 'P', a='m')
    return f


@figure
def ctx_window():
    f = Fig(333, 142)
    rows = [('0', [(31, 16, 'Window ID'), (15, 6, ''), (5, 0, 'Clip ID')]),
            ('1', [(31, 16, 'x origin'), (15, 0, 'y origin')]),
            ('2', [(31, 16, 'Width'), (15, 0, 'Height')]),
            ('3', [(31, 24, 'Pixel buffer'), (23, 16, 'Covered'), (15, 0, 'Number of rectangles')]),
            ('4', [(31, 16, 'x of rectangle 0'), (15, 0, 'y of rectangle 0')]),
            ('5', [(31, 16, 'Width'), (15, 0, 'Height')])]
    y = 14
    for i, (n, b) in enumerate(rows):
        f.bits(26, y, 306, b, ends=i == 0)
        f.text(20, y + 11.5, n, 7.5, 'P', a='e')
        y += 17
    f.text(20, y + 13, '6–31', 7.5, 'P', a='e')
    f.rect(26, y, 306, 20, fill=LIGHT)
    f.text(179, y + 13, 'Rectangles 1 through 13', 7.5, a='m')
    return f


@figure
def ctx_hits():
    f = Fig(504, 106)
    f.text(110, 9, 'IRIS GL (three names)', 8, a='m')
    f.bits(20, 22, 180, [(31, 16, 'Depth: 3'), (15, 0, 'Sequence number')])
    f.bits(20, 39, 180, [(31, 16, 'Name 1'), (15, 0, 'Name 2')], ends=False)
    f.bits(20, 56, 180, [(31, 16, 'Name 3'), (15, 0, '0')], ends=False)
    f.text(372, 9, 'OpenGL (two names)', 8, a='m')
    f.stack(282, 14, 180, [(15, 'Sequence number', LIGHT), (15, 'Depth: 2'), (15, 'Smallest z'), (15, 'Largest z'),
                           (15, 'Name 1'), (15, 'Name 2')], size=7)
    for i in range(6):
        f.text(276, 24.5 + 15 * i, str(i), 7.5, 'P', a='e')
        if i < 3:
            f.text(14, 33.5 + 17 * i, str(i), 7.5, 'P', a='e')
    return f


# -- 16: driver ---------------------------------------------------------------------------------

@figure
def drv_layers():
    f = Fig(504, 246)
    f.text(0, 9, 'User processes', 8)
    f.box(64, 16, 110, 30, 'X server\n(board manager)', size=8)
    f.box(196, 16, 110, 30, 'IRIS GL program', size=8)
    f.box(328, 16, 110, 30, 'OpenGL program', size=8)
    f.line(0, 60, 504, 60, w=.5, dash=(3, 2))
    f.text(0, 72, 'Kernel', 8)
    f.box(64, 78, 374, 24, 'Graphics layer (gfx): devices, processes, scheduling', fill=LIGHT, size=8)
    f.box(64, 114, 374, 24, 'Rendering Resource Manager (rrm): rendering nodes, panes, messages', fill=LIGHT, size=8)
    f.box(64, 150, 374, 24, 'RealityEngine driver (venice.a)', fill=SHADE, size=8)
    f.line(0, 188, 504, 188, w=.5, dash=(3, 2))
    f.text(0, 200, 'Graphics', 8)
    f.box(64, 206, 374, 26, 'RealityEngine pipe', size=8)
    for x in (100, 232, 364):
        f.line(x, 46, x, 78, w=.7, arrow='>')
    for x in (138, 270, 402):
        f.line(x, 78, x, 46, w=.7, arrow='>', dash=(3, 2))
    f.line(251, 102, 251, 114, w=.7, arrow='<>')
    f.line(251, 138, 251, 150, w=.7, arrow='<>')
    f.line(180, 174, 180, 206, w=.7, arrow='>')
    f.line(322, 206, 322, 174, w=.7, arrow='>', dash=(3, 2))
    f.text(106, 72, 'ioctl()', 7, 'C')
    f.text(144, 72, 'signal, message', 7, 'P')
    f.text(186, 194, 'privileged commands, DMA', 7, 'P')
    f.text(328, 194, 'interrupts', 7, 'P')
    f.line(438, 31, 478, 31, 478, 219, 438, 219, w=1.6, arrow='>')
    f.text(484, 122, 'FIFO', 7.5)
    f.text(484, 132, 'stores', 7.5)
    return f


@figure
def drv_fault():
    f = Fig(504, 214)
    f.box(0, 4, 108, 28, 'Store to a page of the\npipe that isn’t mapped', size=7.5)
    f.box(142, 4, 108, 28, 'Pipe owned by\nthis process?', size=7.5, r=8)
    f.box(284, 4, 220, 28, 'Wait for the graphics semaphore of the pipe.\nWait until the FIFO has room.', size=7.5, fill=LIGHT)
    f.box(142, 58, 108, 28, 'All requested\nresources valid?', size=7.5, r=8)
    f.box(284, 58, 220, 16, 'Retrace: wait for the scheduled retrace', size=7.5, fill=LIGHT)
    f.box(284, 78, 220, 16, 'Buffers: wait until the swap has finished', size=7.5, fill=LIGHT)
    f.box(284, 98, 220, 16, 'Clip: ask the X server, wait for its answer', size=7.5, fill=LIGHT)
    f.box(284, 118, 220, 16, 'Context: switch, find or free a bank', size=7.5, fill=LIGHT)
    f.box(142, 154, 108, 28, 'Map the pages\nof the pipe', size=7.5, fill=LIGHT)
    f.box(0, 154, 108, 28, 'Repeat the store', size=7.5)
    f.line(108, 18, 142, 18, w=.7, arrow='>')
    f.line(250, 18, 284, 18, w=.7, arrow='>')
    f.text(267, 14, 'no', 7, 'PI', a='m')
    f.line(196, 32, 196, 58, w=.7, arrow='>')
    f.text(192, 53, 'yes', 7, 'PI', a='e')
    f.line(394, 32, 394, 41, 196, 41, w=.7, arrow='>')
    f.line(250, 72, 284, 72, w=.7, arrow='>')
    f.text(267, 68, 'no', 7, 'PI', a='m')
    f.line(394, 134, 394, 144, 128, 144, 128, 72, 142, 72, w=.7, arrow='>')
    f.line(196, 86, 196, 154, w=.7, arrow='>')
    f.text(200, 118, 'yes', 7, 'PI')
    f.line(142, 168, 108, 168, w=.7, arrow='>')
    f.text(252, 204, 'The kernel looks again after each wait, because it may have lost the pipe in the meantime.', 7.5, 'P', a='m')
    return f


@figure
def drv_fifo():
    f = Fig(333, 150)
    x0, y0, h = 62, 126, 108
    f.line(x0, y0, 326, y0, w=.7, arrow='>')
    f.line(x0, y0, x0, 10, w=.7, arrow='>')
    f.text(194, 146, 'Time', 7.5, a='m')
    f.text(x0 - 4, 9, 'Words in the FIFO', 7.5, a='m')

    def y(v):
        return y0 - v * h / 2300.
    for v, t in ((2048, 'High 2,048'), (1500, 'Software 1,500'), (1024, 'Low 1,024')):
        f.line(x0, y(v), 322, y(v), w=.4, dash=(2, 2))
        f.text(x0 - 4, y(v) + 2.5, t, 7, 'P', a='e')
    f.path([(x0, y(200)), (108, y(2048)), (112, y(2070)), (122, y(1500)), (160, y(2048)), (166, y(2090)),
            (178, y(1960)), (232, y(1024)), (240, y(985)), (252, y(1180)), (274, y(900)), (318, y(1700))], w=1.2)
    f.text(116, y(2230), 'a', 8, 'HBI', a='m')
    f.text(166, y(2230), 'b', 8, 'HBI', a='m')
    f.text(182, y(2100), 'c', 8, 'HBI', a='m')
    f.text(240, y(800), 'd', 8, 'HBI', a='m')
    return f


@figure
def drv_places():
    f = Fig(504, 92)
    f.text(0, 9, 'Bank 0 of texture memory', 8)
    x = 0
    for w, t, g in ((74, 'Context 5\ntexture 12', SHADE), (74, 'Context 5\ntexture 14', SHADE), (46, 'Free', None),
                    (110, 'Context 2\ntexture 3', LIGHT), (60, 'Context 5\ntexture 15', SHADE), (80, 'Evicted', None), (60, 'Free', None)):
        f.box(x, 16, w, 28, t, size=7, fill=g)
        x += w
    f.text(504, 9, 'Places in the order of their addresses', 7.5, 'P', a='e')
    f.text(0, 78, 'List of context 5:', 7.5, 'P')
    x = 74
    for t in ('texture 12', 'texture 14', 'texture 15'):
        f.box(x, 66, 60, 18, t, size=7, fill=SHADE)
        x += 66
    f.line(104, 66, 42, 44, w=.5, arrow='>')
    f.line(170, 66, 116, 44, w=.5, arrow='>')
    f.line(236, 66, 334, 44, w=.5, arrow='>')
    return f


@figure
def drv_swap():
    f = Fig(504, 176)
    for yy, t in ((26, 'Program'), (62, 'Kernel'), (98, 'Pipe'), (134, 'Display')):
        f.text(0, yy + 3, t, 8)
        f.line(52, yy, 500, yy, w=.3, gray=.6)
    for x in (150, 300, 450):
        f.line(x, 8, x, 156, w=.6, dash=(3, 2))
        f.text(x, 168, 'Retrace', 7.5, 'P', a='m')
    f.box(56, 17, 56, 18, 'draws n', size=7, fill=LIGHT)
    f.box(112, 17, 30, 18, 'swap', size=7, fill=SHADE)
    f.box(142, 17, 60, 18, 'computes', size=7)
    f.box(202, 17, 98, 18, 'waits (fault)', size=7, dash=(2, 2))
    f.box(306, 17, 80, 18, 'draws n + 1', size=7, fill=LIGHT)
    f.box(118, 53, 28, 18, 'ioctl', size=7, fill=SHADE)
    f.box(302, 53, 38, 18, 'wakes', size=7, fill=SHADE)
    f.box(70, 89, 132, 18, 'draws n', size=7, fill=LIGHT)
    f.box(202, 89, 58, 18, 'swap entry', size=7, fill=SHADE)
    f.box(312, 89, 100, 18, 'draws n + 1', size=7, fill=LIGHT)
    f.box(52, 125, 248, 18, 'image n − 1', size=7)
    f.box(300, 125, 200, 18, 'image n', size=7, fill=LIGHT)
    f.line(132, 35, 132, 53, w=.7, arrow='>')
    f.line(140, 71, 206, 89, w=.7, arrow='>')
    f.line(232, 107, 298, 125, w=.7, arrow='>')
    f.line(312, 53, 312, 35, w=.7, arrow='>')
    return f


# -- 17: libraries ------------------------------------------------------------------------------

@figure
def lib_paths():
    f = Fig(504, 236)
    f.text(0, 9, 'Another system', 8)
    f.box(0, 16, 84, 26, 'IRIS GL program', size=7.5)
    f.box(0, 48, 84, 26, 'OpenGL program', size=7.5)
    f.box(0, 80, 84, 26, 'X client', size=7.5)
    f.line(112, 0, 112, 236, w=.5, dash=(3, 2))
    f.text(120, 9, 'System with the pipe', 8)
    f.box(128, 16, 60, 26, 'dgld', size=7.5)
    f.box(128, 62, 60, 58, 'X server\nXsgi', size=7.5)
    f.box(128, 128, 60, 22, 'X client', size=7.5)
    f.box(212, 62, 76, 26, 'glx.so', size=7.5, fill=LIGHT)
    f.box(212, 94, 76, 26, 're.so', size=7.5, fill=SHADE)
    f.box(316, 16, 84, 26, 'libgl.so', size=7.5, fill=SHADE)
    f.box(316, 62, 84, 26, 'libGLcore.so', size=7.5, fill=SHADE)
    f.box(212, 128, 76, 22, 'IRIS GL program', size=7.5)
    f.box(316, 128, 84, 22, 'OpenGL program', size=7.5)
    f.box(436, 16, 68, 200, 'Command\nFIFO of\nthe pipe', size=8, fill=LIGHT)
    f.line(84, 29, 128, 29, w=.7, arrow='>')
    f.text(98, 25, 'DGL', 6.5, 'PI', a='m')
    f.line(84, 61, 120, 61, 120, 74, 128, 74, w=.7, arrow='>')
    f.text(98, 57, 'GLX', 6.5, 'PI', a='m')
    f.line(84, 93, 128, 93, w=.7, arrow='>')
    f.text(98, 89, 'X', 6.5, 'PI', a='m')
    f.line(158, 128, 158, 120, w=.7, arrow='>')
    f.line(188, 29, 316, 29, w=.7, arrow='>')
    f.line(188, 75, 212, 75, w=.7, arrow='>')
    f.line(188, 107, 212, 107, w=.7, arrow='>')
    f.line(288, 75, 316, 75, w=.7, arrow='>')
    f.line(250, 128, 250, 124, 302, 124, 302, 36, 316, 36, w=.7, arrow='>')
    f.line(358, 128, 358, 88, w=.7, arrow='>')
    f.line(400, 29, 436, 29, w=1.6, arrow='>')
    f.line(400, 75, 436, 75, w=1.6, arrow='>')
    f.line(288, 107, 436, 107, w=1.6, arrow='>')
    f.line(120, 162, 428, 162, w=.5, dash=(3, 2))
    f.text(120, 174, 'Kernel', 8)
    f.box(212, 184, 188, 24, 'RRM and RealityEngine driver', size=7.5, fill=LIGHT)
    f.line(400, 196, 436, 196, w=.7, arrow='<>')
    return f


@figure
def lib_opengl():
    f = Fig(504, 196)
    f.box(0, 78, 84, 32, 'Program\nglVertex3f()', size=7.5)
    f.box(112, 78, 84, 32, 'glVertex3f()\nentry point', size=7.5, fill=LIGHT)
    f.rect(102, 0, 402, 196, lw=.5, dash=(3, 2))
    f.text(108, 11, 'libGLcore.so', 8)
    f.box(234, 60, 72, 68, 'Table of\nroutines in\nthe context', size=7.5, fill=LIGHT)
    f.box(346, 22, 146, 26, '__glvenim_Vertex3f(): store into the FIFO', size=6.5, fill=SHADE)
    f.box(346, 56, 146, 26, '__glvenlc_Vertex3f(): compile', size=6.5, fill=SHADE)
    f.box(346, 98, 146, 26, '__glim_Vertex3f(): software renderer', size=6.5)
    f.box(346, 132, 146, 26, '__gllc_Vertex3f(): compile', size=6.5)
    f.line(84, 94, 112, 94, w=.7, arrow='>')
    f.line(196, 94, 234, 94, w=.7, arrow='>')
    f.line(306, 84, 324, 84, 324, 35, 346, 35, w=1.2, arrow='>')
    f.line(306, 90, 330, 90, 330, 69, 346, 69, w=.7, arrow='>', dash=(3, 2))
    f.line(306, 98, 330, 98, 330, 111, 346, 111, w=.7, arrow='>', dash=(1, 2))
    f.line(306, 104, 324, 104, 324, 145, 346, 145, w=.7, arrow='>', dash=(1, 2))
    f.text(234, 172, 'Solid: normal drawing. Dashed: between glNewList() and glEndList().', 7, 'P')
    f.text(234, 183, 'Dotted: entries of the common part, used for pixmaps.', 7, 'P')
    return f


@figure
def lib_dlist():
    f = Fig(504, 132)
    for i, s in enumerate(('glNewList(1, GL_COMPILE);', 'glBegin(GL_TRIANGLES);', 'glNormal3f(0, 0, 1);', 'glVertex3f(x0, y0, z0);', 'glVertex3f(x1, y1, z1);', 'glVertex3f(x2, y2, z2);', 'glEnd();', 'glEndList();')):
        f.text(0, 14 + 14 * i, s, 7, 'C')
    f.line(122, 56, 158, 56, w=1.2, arrow='>')
    f.text(140, 50, 'compile', 7, 'PI', a='m')
    x = 166
    f.box(x, 2, 132, 15, 'begin, mode 4', size=7, fill=SHADE)
    rows = (('0000006E', '0  0  1'), ('0000000F', 'x0  y0  z0'), ('0000000F', 'x1  y1  z1'), ('0000000F', 'x2  y2  z2'))
    for i, (a, b) in enumerate(rows):
        y = 21 + 15 * i
        f.box(x, y, 50, 15, a, size=7, font='C', fill=LIGHT)
        f.box(x + 50, y, 82, 15, b, size=7)
    f.box(x, 85, 132, 15, 'end', size=7, fill=SHADE)
    f.text(x + 66, 113, 'List in main memory', 7.5, 'P', a='m')
    f.line(306, 51, 350, 51, w=1.2, arrow='>')
    f.text(328, 45, 'glCallList()', 6.5, 'C', a='m')
    x = 358
    f.box(x, 2, 146, 15, 'Store: opengl_triangles', size=7, fill=SHADE)
    f.box(x, 21, 146, 60, 'Three-way transfer:\nplain data words, with the\ncommands in-band', size=7, fill=LIGHT)
    f.box(x, 85, 146, 15, 'Store: end', size=7, fill=SHADE)
    f.text(x + 73, 113, 'Command FIFO', 7.5, 'P', a='m')
    return f


@figure
def lib_gc():
    f = Fig(504, 168)
    f.box(0, 4, 92, 28, 'Request with a GC\nand a window', size=7.5)
    f.box(120, 4, 100, 28, 'GC or window\nchanged?', size=7.5, r=8)
    f.box(258, 4, 128, 28, 'Validate: compute\nthe 26 words of the slot', size=7.5, fill=LIGHT)
    f.box(258, 46, 128, 28, 'Take a slot if there is none\nx_load_gc', size=7.5, fill=LIGHT)
    f.box(120, 74, 100, 28, 'Slot selected?', size=7.5, r=8)
    f.box(258, 88, 128, 28, 'x_select_gc', size=7.5, fill=LIGHT)
    f.box(120, 130, 100, 28, 'Drawing commands', size=7.5, fill=SHADE)
    f.line(92, 18, 120, 18, w=.7, arrow='>')
    f.line(220, 18, 258, 18, w=.7, arrow='>')
    f.text(239, 14, 'yes', 7, 'PI', a='m')
    f.line(322, 32, 322, 46, w=.7, arrow='>')
    f.line(170, 32, 170, 74, w=.7, arrow='>')
    f.text(166, 46, 'no', 7, 'PI', a='e')
    f.line(258, 60, 170, 60, w=.7, arrow='>')
    f.line(220, 95, 258, 95, w=.7, arrow='>')
    f.text(239, 91, 'no', 7, 'PI', a='m')
    f.line(170, 102, 170, 130, w=.7, arrow='>')
    f.text(166, 118, 'yes', 7, 'PI', a='e')
    f.line(322, 116, 322, 144, 220, 144, w=.7, arrow='>')
    f.rect(414, 4, 90, 154, lw=.8)
    f.text(459, 15, 'Geometry Engines', 7.5, a='m')
    f.stack(424, 22, 70, [(14, '0'), (14, '1'), (14, '2'), (18, '. . .'), (14, '256')], size=7)
    f.text(459, 105, 'GC slots', 7, 'P', a='m')
    f.box(424, 116, 70, 20, 'selected GC', size=7, fill=SHADE)
    f.text(459, 147, 'used by all commands', 6.5, 'P', a='m')
    f.line(386, 60, 424, 60, w=.7, arrow='>')
    f.line(386, 102, 404, 102, 404, 126, 424, 126, w=.7, arrow='>')
    return f


# -- 18: diagnostics ------------------------------------------------------------------------------

@figure
def diag_chains():
    f = Fig(504, 218)
    f.box(0, 58, 62, 96, 'Host\ninterface\n(MPG or\nFCG)', size=7.5, fill=SHADE)

    # the geometry board
    y = 0
    w, d = 27, 33.4
    ge1 = ['CP2', 'UXP0', 'GEF0', 'UXP2', 'GEF2', 'UXP4', 'GEF4', '. . .', 'UXP10', 'GEF10']
    ge2 = ['', 'GEF1', 'UXP1', 'GEF3', 'UXP3', 'GEF5', 'UXP5', '. . .', 'GEF11', 'UXP11']
    f.rect(92, y, 412, 62, fill=LIGHT)
    f.text(98, y + 10, 'Geometry board', 7.5)
    for i, s in enumerate(ge1):
        x = 100 + i * d
        if s[0] == '.':
            f.text(x + w / 2, y + 24, s, 8, a='m')
        else:
            f.box(x, y + 15, w, 14, s, size=6, fill=1)
        if i:
            f.line(x - d + w, y + 22, x, y + 22, arrow='>', size=3, w=.5)
    for i, s in enumerate(ge2):
        x = 100 + i * d
        if s[:1] == '.':
            f.text(x + w / 2, y + 50, s, 8, a='m')
        elif s:
            f.box(x, y + 41, w, 14, s, size=6, fill=1)
        if i > 1:
            f.line(x, y + 48, x - d + w, y + 48, arrow='>', size=3, w=.5)
    xe = 100 + 9 * d + w
    f.line(xe, y + 22, xe + 12, y + 22, xe + 12, y + 48, xe, y + 48, arrow='>', size=3, w=.5)
    f.line(100 + d, y + 48, 84, y + 48, 84, 76, 62, 76, arrow='>', size=3.5, w=.6)
    f.line(62, 68, 76, 68, 76, y + 22, 100, y + 22, arrow='>', size=3.5, w=.6)

    # one raster memory board
    y = 76
    f.rect(98, y + 6, 406, 62, fill=1)
    f.rect(95, y + 3, 406, 62, fill=1)
    f.rect(92, y, 406, 62, fill=LIGHT)
    f.text(98, y + 10, 'Raster memory boards 0 through 3, one chain each', 7.5)
    col = ('PG', 'TA', 'TD', 'IB', 'IMP0', 'IMP1', 'IMP2', 'IMP3')
    w, d = 27, 33.4
    for i, s in enumerate(col):
        x = 100 + i * d
        f.box(x, y + 15, w, 14, s, size=6, fill=1)
        if i:
            f.line(x - d + w, y + 22, x, y + 22, arrow='>', size=3, w=.5)
    f.text(100 + 8 * d + 4, y + 34, 'Column A', 6.5, 'P')
    for i, s in enumerate(('E', 'D', 'C', 'B')):
        x = 100 + i * 2 * d
        f.box(x, y + 41, w + d, 14, 'Column ' + s, size=6, fill=1)
        if i:
            f.line(x, y + 48, x - d + w, y + 48, arrow='>', size=3, w=.5)
    xe = 100 + 7 * d + w
    f.line(xe, y + 22, xe + 5, y + 22, xe + 5, y + 48, xe, y + 48, arrow='>', size=3, w=.5)
    f.line(100, y + 48, 84, y + 48, 84, 114, 62, 114, arrow='>', size=3.5, w=.6)
    f.line(62, 104, 84, 104, 84, y + 22, 100, y + 22, arrow='>', size=3.5, w=.6)

    # the display generator
    y = 156
    f.rect(92, y, 412, 62, fill=LIGHT)
    f.text(98, y + 10, 'Display generator', 7.5)
    dg = ('DI', 'VIF', 'VOF', 'XMAP0', 'XMAP1', 'XMAP2', '. . .', 'XMAP9')
    for i, s in enumerate(dg):
        x = 100 + i * d
        if s[0] == '.':
            f.text(x + w / 2, y + 33, s, 8, a='m')
        else:
            f.box(x, y + 24, w, 14, s, size=6, fill=1)
        if i:
            f.line(x - d + w, y + 31, x, y + 31, arrow='>', size=3, w=.5)
    f.line(62, 134, 76, 134, 76, y + 31, 100, y + 31, arrow='>', size=3.5, w=.6)
    xe = 100 + 7 * d + w
    f.line(xe, y + 31, xe + 10, y + 31, xe + 10, y + 52, 68, y + 52, 68, 144, 62, 144, arrow='>', size=3.5, w=.6)
    return f


@figure
def diag_crc():
    f = Fig(333, 190)
    f.bus(0, 10, 333, 10, t=12)
    f.text(166.5, 13, 'Triangle Bus', 7.5, a='m')
    f.box(20, 34, 86, 30, 'PG', fill=1)
    f.box(222, 34, 86, 30, 'TA', fill=1)
    f.box(222, 90, 86, 22, 'Texture memory', size=7.5, fill=LIGHT)
    f.box(222, 138, 86, 30, 'TD', fill=1)
    f.box(20, 138, 86, 30, 'IB', fill=1)
    f.line(63, 16, 63, 34, arrow='>')
    f.line(106, 49, 222, 49, arrow='>')
    f.line(63, 64, 63, 138, arrow='>')
    f.line(265, 64, 265, 90, arrow='>')
    f.line(265, 112, 265, 138, arrow='<>')
    f.line(308, 49, 324, 49, 324, 153, 308, 153, arrow='>')
    f.line(222, 153, 106, 153, arrow='>')
    f.line(40, 168, 40, 186, arrow='>')
    f.line(20, 153, 0, 153, arrow='>')

    def mark(x, y, s, a='s', dx=6, dy=2.5):
        f.oval(x, y, 3, fill=0)
        f.text(x + dx, y + dy, s, 6.5, 'P', a=a)
    mark(118, 49, 'pgcrc (coordinates)', dy=-5, dx=4)
    mark(63, 76, 'pgcrc (fragments)')
    mark(265, 76, 'tacrc (addresses)', a='e', dx=-6)
    mark(324, 124, 'tacrc', a='e', dx=-5)
    mark(265, 124, 'tdcrc (texels)', a='e', dx=-6)
    mark(210, 153, 'tdcrc (result)', a='e', dy=-5, dx=-3)
    mark(40, 178, 'ibcrc: to the 16 Image Engines')
    mark(10, 153, '')
    f.text(0, 133, 'ibcrc_rout', 6.5, 'P')
    return f
