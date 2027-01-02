# gltest.py IN.rast OUT.rast: IN with a few of venice HLE's GL records appended (gfx/gfx.inc
# DRAW_GL), the first check of the GL pipeline (vk.asm gl_run, gfx/shaders/gl.vert / gl.frag)
# offline: gfxview OUT.rast -F fb.bin under the validation layer, then the pixels checked with
# --check fb.bin.  Drawn over IN's last frame:
#   - an RGB triangle, red / green / blue corners, smooth, buffer 0, over the whole screen's viewport;
#   - a colour-index quad (two triangles), index 0x2A, buffers 0 and 1, through a viewport and a
#     scissor of its own;
#   - an RGB line loop and points;
#   - two triangles with back faces culled, one counter-clockwise (drawn), one clockwise (not);
#   - a textured quad: a 16 x 16 IA_8 checkerboard (4-texel squares) downloaded by an 0x0B group
#     (gfxview: raster.asm raster_tex_words) and named by the record's texture block (gfx.inc;
#     raster_gl_tex decodes it), nearest, modulating white: 16-pixel squares, black and white;
#   - a halftone-patterned square (the pattern block: pixel (x, y) drawn where x + y is odd);
#   - two squares under the alpha test NOTEQUAL 0: alpha 0 (not drawn) and alpha 1 (drawn);
#   - the stencil (the fragment block, gfx.inc): a square writing 1 with no colour buffer (ALWAYS,
#     zpass REPLACE), then a larger green one drawn only where it is 1 (EQUAL), incrementing it;
#   - the colour mask (the fragment block): black over white writing red alone (cyan);
#   - a triangle and a depth-tested line on the near plane (clip z = -w): both drawn, the line's
#     depth stored;
#   - a flat triangle in colours just below a 12-bit step: stored as the GEs round them;
#   - an X-style Fill after them (index 0x15), so the compute pass after the render pass runs too.
#   python tools/re/gltest.py build/re/hle/ref/wm1_hle.rast build/re/hle/ref/gltest.rast
#   gfxview build/re/hle/ref/gltest.rast -F build/re/hle/ref/gltest.fb -q
#   python tools/re/gltest.py --check build/re/hle/ref/gltest.fb
import sys, os, struct
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import fb_read
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'gfx'))
import layout as lay                    # gfx/layout.py: the records' words by name

W, H, DRAW_WORDS = lay.FB_W, lay.FB_H, lay.DRAW_WORDS
DRAW_FILL, DRAW_GL = lay.DRAW_FILL, lay.DRAW_GL

def f(x): return struct.unpack('<I', struct.pack('<f', x))[0]

def gl_record(prim, verts, rgb=True, buf=0, vp=(0.0, 0.0, float(W), float(H)), sc=(0, 0, W - 1, H - 1),
              size=1.0, mat=None):
    stride = 8
    mat = mat or [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0]
    words = [0] * DRAW_WORDS
    data = [f(x) for x in mat]
    for v in verts: data += [f(x) for x in v]
    total = DRAW_WORDS + len(data)
    n = (total + DRAW_WORDS - 1) // DRAW_WORDS
    words[lay.DR_TYPE] = DRAW_GL; words[lay.GL_ENTS] = n; words[lay.GL_VERTS] = len(verts)
    words[lay.GL_KIND] = prim; words[lay.GL_STRIDE] = stride
    words[lay.GL_VTX] = DRAW_WORDS + 16; words[lay.GL_MAT] = DRAW_WORDS
    words[lay.GL_FLAGS] = lay.GL_F_RGB if rgb else 0
    words[lay.GL_SCISSOR:lay.GL_SCISSOR + 4] = list(sc); words[lay.GL_VIEW:lay.GL_VIEW + 4] = [f(x) for x in vp]
    words[lay.GL_SIZE] = f(size); words[lay.DR_WID] = 0; words[lay.DR_BUF] = buf
    all_ = words + data
    all_ += [0] * (n * DRAW_WORDS - len(all_))
    return n, all_

TEXM_BANK = 1 << 19                     # an RM4's bank (gfx.inc TEXM_BANK4: gfxview's default --rmtype)
TEX_PLACE = TEXM_BANK + 0x2000          # g_texw's index: bank 1, the raster's offset 0x1000 (2-word units)

def ia8_words(N, texel):
    # texdec.comp's order for 16-bit texels: strips of min(64, N) columns; in a strip's row pair,
    # word c is row 2 i + (c & 1), its high half column (c & ~1), its low half the next
    cols = min(64, N); per = cols * (N // 2); out = []
    for w in range(N * N // 2):
        c = w % per; cw = c % cols
        y = 2 * (c // cols) + (cw & 1); x = cols * (w // per) + (cw & ~1)
        out.append((texel(x, y) << 16) | texel(x + 1, y))
    return out

def tex_group(place, words):
    out = struct.pack('<II', 0x0B000000 | len(words), place) + struct.pack('<%dI' % len(words), *words)
    if len(words) & 1: out += struct.pack('<I', 0)
    return out

def gl_tex_record(verts, vp, sc, block):
    # RGB triangles, textured (flag 128): the matrix (the identity), the texture block, then
    # 16-word vertices (x y z w, R G B A, the normal and one, u v in texels and two)
    mat = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0]
    words = [0] * DRAW_WORDS
    data = [f(x) for x in mat] + list(block)
    v0 = DRAW_WORDS + len(data)
    for v in verts: data += [f(x) for x in v]
    total = DRAW_WORDS + len(data)
    n = (total + DRAW_WORDS - 1) // DRAW_WORDS
    words[lay.DR_TYPE] = DRAW_GL; words[lay.GL_ENTS] = n; words[lay.GL_VERTS] = len(verts)
    words[lay.GL_KIND] = 0; words[lay.GL_STRIDE] = 16
    words[lay.GL_VTX] = v0; words[lay.GL_MAT] = DRAW_WORDS; words[lay.GL_FLAGS] = lay.GL_F_RGB | lay.GL_F_TEX
    words[lay.GL_SCISSOR:lay.GL_SCISSOR + 4] = list(sc); words[lay.GL_VIEW:lay.GL_VIEW + 4] = [f(x) for x in vp]
    words[lay.GL_SIZE] = f(1.0); words[lay.DR_BUF] = 0
    words[lay.GL_BLOCKS] = DRAW_WORDS + 16
    all_ = words + data
    all_ += [0] * (n * DRAW_WORDS - len(all_))
    return n, all_

def gl_pat_record(verts, vp, sc, rows):
    # RGB triangles, patterned (flag 256): the matrix, the pattern block (32 rows), 8-word vertices
    mat = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0]
    words = [0] * DRAW_WORDS
    data = [f(x) for x in mat] + list(rows)
    v0 = DRAW_WORDS + len(data)
    for v in verts: data += [f(x) for x in v]
    total = DRAW_WORDS + len(data)
    n = (total + DRAW_WORDS - 1) // DRAW_WORDS
    words[lay.DR_TYPE] = DRAW_GL; words[lay.GL_ENTS] = n; words[lay.GL_VERTS] = len(verts)
    words[lay.GL_KIND] = 0; words[lay.GL_STRIDE] = 8
    words[lay.GL_VTX] = v0; words[lay.GL_MAT] = DRAW_WORDS; words[lay.GL_FLAGS] = lay.GL_F_RGB | lay.GL_F_PAT
    words[lay.GL_SCISSOR:lay.GL_SCISSOR + 4] = list(sc); words[lay.GL_VIEW:lay.GL_VIEW + 4] = [f(x) for x in vp]
    words[lay.GL_SIZE] = f(1.0); words[lay.DR_BUF] = 0
    words[lay.GL_BLOCKS] = DRAW_WORDS + 16
    all_ = words + data
    all_ += [0] * (n * DRAW_WORDS - len(all_))
    return n, all_

def gl_frag_record(verts, vp, sc, frag, buf=0):
    # RGB triangles with a fragment block (flag 512, gfx.inc: the stencil test and the colour mask
    # in a Tri's encodings) after the vertices, [27] naming it
    n, w = gl_record(0, verts, rgb=True, buf=buf, vp=vp, sc=sc)
    nv = len(verts)
    fb = DRAW_WORDS + 16 + nv * 8
    total = fb + len(frag)
    n = (total + DRAW_WORDS - 1) // DRAW_WORDS
    w = w[:fb] + [0] * (fb - len(w[:fb])) + list(frag)
    w[lay.GL_ENTS] = n; w[lay.GL_FLAGS] |= lay.GL_F_FRAG; w[lay.GL_BLOCKS] = fb
    w += [0] * (n * DRAW_WORDS - len(w))
    return n, w

def fill_record(x0, y0, x1, y1, index):
    w = [0] * DRAW_WORDS
    w[lay.DR_TYPE] = DRAW_FILL; w[lay.DR_X0:lay.DR_Y1 + 1] = [x0, y0, x1, y1]; w[lay.DR_R] = index
    w[lay.DR_A] = 1; w[lay.DR_BUF] = 0
    return 1, w

def rast_group(n, words):
    out = struct.pack('<II', 0x0C000000 | n, 0)
    return out + struct.pack('<%dI' % len(words), *words)

def make(inp, outp):
    recs = []
    # an RGB triangle over the whole screen's viewport
    recs.append(gl_record(0, [(-0.5, -0.5, 0, 1, 1, 0, 0, 1), (0.5, -0.5, 0, 1, 0, 1, 0, 1), (0.0, 0.5, 0, 1, 0, 0, 1, 1)]))
    # a colour-index quad in a 200 x 100 viewport at (100, 100), scissored to its left half, both buffers
    q = [(-1, -1, 0, 1, 0x2A, 0, 0, 0), (1, -1, 0, 1, 0x2A, 0, 0, 0), (1, 1, 0, 1, 0x2A, 0, 0, 0),
         (-1, -1, 0, 1, 0x2A, 0, 0, 0), (1, 1, 0, 1, 0x2A, 0, 0, 0), (-1, 1, 0, 1, 0x2A, 0, 0, 0)]
    recs.append(gl_record(0, q, rgb=False, buf=2, vp=(100.0, 100.0, 200.0, 100.0), sc=(100, 100, 199, 199)))
    # a white line square, 3 pixels wide, in the screen's top right quarter
    L = [(0.6, 0.6), (0.9, 0.6), (0.9, 0.6), (0.9, 0.9), (0.9, 0.9), (0.6, 0.9), (0.6, 0.9), (0.6, 0.6)]
    recs.append(gl_record(9, [(x, y, 0, 1, 1, 1, 1, 1) for x, y in L], size=3.0))
    # yellow points, 4 pixels, along the bottom
    recs.append(gl_record(2, [(-0.9 + 0.1 * i, -0.9, 0, 1, 1, 1, 0, 1) for i in range(10)], size=4.0))
    # culling: with back faces culled (flag 8), a counter-clockwise triangle (raster y up) is drawn,
    # a clockwise one not (IRIS GL's backface: hle-irisgl.md "u.hi 38")
    def culled(verts, x0):
        n, w = gl_record(0, verts, rgb=True, vp=(float(x0), 300.0, 100.0, 100.0), sc=(x0, 300, x0 + 99, 399))
        w[lay.GL_FLAGS] |= lay.GL_F_CULLB
        return n, w
    recs.append(culled([(-1, -1, 0, 1, 0, 1, 1, 1), (1, -1, 0, 1, 0, 1, 1, 1), (0, 1, 0, 1, 0, 1, 1, 1)], 900))
    recs.append(culled([(-1, -1, 0, 1, 1, 0, 1, 1), (0, 1, 0, 1, 1, 0, 1, 1), (1, -1, 0, 1, 1, 0, 1, 1)], 1100))
    # a textured quad, 64 x 64 pixels at (900, 500): u, v 0 .. 16 texels
    N = 16
    tw = ia8_words(N, lambda x, y: (255 if ((x >> 2) + (y >> 2)) & 1 else 0) | 255 << 8)
    # (0x1005 = 0x44: log2 W, log2 H; [23..25] 0x1008-0x100A 0: s, t and r wrap)
    block = [3, 0x44, 0, 0x100000 | (TEX_PLACE - TEXM_BANK) // 2] + [0] * 13 + [0, 0, 0, 0, 0, 0] + [0, 0, 0]
    def tv(x, y): return (x, y, 0, 1, 1, 1, 1, 1, 0, 0, 1, 0, (x + 1) * N / 2, (y + 1) * N / 2, 0, 0)
    q = [tv(-1, -1), tv(1, -1), tv(1, 1), tv(-1, -1), tv(1, 1), tv(-1, 1)]
    recs.append(('tex', tw))
    recs.append(gl_tex_record(q, (900.0, 500.0, 64.0, 64.0), (900, 500, 963, 563), block))
    # a halftone-patterned red square at (700, 600), 64 x 64
    sq = lambda c: [(-1, -1, 0, 1) + c, (1, -1, 0, 1) + c, (1, 1, 0, 1) + c, (-1, -1, 0, 1) + c, (1, 1, 0, 1) + c, (-1, 1, 0, 1) + c]
    rows = [0x55555555 if i % 2 == 0 else 0xAAAAAAAA for i in range(32)]
    recs.append(gl_pat_record(sq((1, 0, 0, 1)), (700.0, 600.0, 64.0, 64.0), (700, 600, 763, 663), rows))
    # the alpha test, NOTEQUAL 0 ([16] bit 5, compare 5 in bits 8:6, ref 0): alpha 0, then alpha 1
    def atest(alpha, x0):
        n, w = gl_record(0, sq((0, 0, 1, alpha)), rgb=True, vp=(float(x0), 600.0, 64.0, 64.0), sc=(x0, 600, x0 + 63, 663))
        w[lay.GL_ZTEST] = 32 | 5 << 6
        return n, w
    recs.append(atest(0.0, 800))
    recs.append(atest(1.0, 900))
    # the stencil (the fragment block): a square at (300, 700) writes 1 (ALWAYS, zpass REPLACE)
    # with no colour buffer (an RGB colour mask all off: [19] 3); a larger green one over it draws
    # only where the stencil is 1 (EQUAL 1), incrementing it there to 2
    S_ON = 32
    def smode(func, fail, zfail, zpass, wm=0xff): return S_ON | func << 8 | fail << 11 | zfail << 14 | zpass << 17 | wm << 20
    n, w = gl_frag_record(sq((1, 1, 1, 1)), (300.0, 700.0, 64.0, 64.0), (300, 700, 363, 763),
                          [smode(7, 0, 0, 2), 1 << 16 | 0xff << 24, 0, 0, 0, 0, 0])
    w[lay.DR_BUF] = 3
    recs.append((n, w))
    recs.append(gl_frag_record(sq((0, 1, 0, 1)), (284.0, 684.0, 96.0, 96.0), (284, 684, 379, 779),
                               [smode(2, 0, 0, 3), 1 << 16 | 0xff << 24, 0, 0, 0, 0, 0]))
    # the colour mask: a white square at (500, 700), then a black one over it writing red alone
    recs.append(gl_record(0, sq((1, 1, 1, 1)), rgb=True, vp=(500.0, 700.0, 64.0, 64.0), sc=(500, 700, 563, 763)))
    recs.append(gl_frag_record(sq((0, 0, 0, 1)), (500.0, 700.0, 64.0, 64.0), (500, 700, 563, 763),
                               [0, 0, 0x80000000 | 0xfff, 0, 0, 0, 0]))
    # on the near plane (clip z = -w): a magenta triangle at (1150, 600) is drawn, and a green line
    # at (1150, 750) with the depth test on (ALWAYS, written: [16] 0x1F) stores its depth,
    # floor(-1 x 1000.5 + 5000) = 3999 ([20], [21]): lines are depth tested as polygons are
    # (docs/re-hle.md "Lines' depth")
    recs.append(gl_record(0, [(-1, -1, -1, 1, 1, 0, 1, 1), (1, -1, -1, 1, 1, 0, 1, 1), (0, 1, -1, 1, 1, 0, 1, 1)],
                          vp=(1150.0, 600.0, 100.0, 100.0), sc=(1150, 600, 1249, 699)))
    n, w = gl_record(9, [(-1, 0.01, -1, 1, 0, 1, 0, 1), (1, 0.01, -1, 1, 0, 1, 0, 1)],
                     vp=(1150.0, 700.0, 100.0, 100.0), sc=(1150, 700, 1249, 799))
    w[lay.GL_ZTEST] = 0x1F; w[lay.GL_ZSCALE] = f(1000.5); w[lay.GL_ZOFF] = f(5000.0)
    recs.append((n, w))
    # the GEs' colour rounding (docs/re/hle-irisgl.md "The GE's rounding"): a flat triangle at
    # (1150, 850) in 0.99999994 (0x3F7FFFFF), 0x3EEE2EDF (x 4095 = 1905 - 1/2048 in float32, a tie)
    # and 0.25 stores (4095, 1905, 1023); floor(c x 4095) would store (4094, 1904, 1023)
    def fb(b): return struct.unpack('<f', struct.pack('<I', b))[0]
    cv = (fb(0x3f7fffff), fb(0x3eee2edf), 0.25, 1)
    recs.append(gl_record(0, [(-1, -1, 0, 1) + cv, (1, -1, 0, 1) + cv, (0, 1, 0, 1) + cv],
                          vp=(1150.0, 850.0, 100.0, 100.0), sc=(1150, 850, 1249, 949)))
    # an X-style Fill after them: the compute pass after the render pass
    recs.append(fill_record(1000, 100, 1099, 149, 0x15))
    data = open(inp, 'rb').read()
    out = bytearray(data)
    for n, words in recs:
        if n == 'tex': out += tex_group(TEX_PLACE, words)
        else: out += rast_group(n, words)
    open(outp, 'wb').write(out)
    print('%s: %d bytes, %d records appended' % (outp, len(out), len(recs)))

def check(fbpath):
    w, h, px = fb_read(fbpath)
    def get(x, y, band=0):
        i = (y * w + x + band * W) * 8
        return struct.unpack('<4H', px[i:i + 8])
    ok = True
    def expect(name, cond, val):
        nonlocal ok
        print('%-48s %s %s' % (name, 'ok' if cond else 'WRONG', val))
        ok &= cond
    c = get(640, 512)                                  # the triangle's middle: RGB, a mix
    expect('triangle centre is RGB, all channels lit', (c[3] & 1) == 0 and min(c[:3]) > 400, c)
    c = get(640 - 300, 512 - 230)                      # its bottom left corner: mostly red
    expect('triangle bottom left mostly red', (c[3] & 1) == 0 and c[0] > 2 * c[1] and c[0] > 2 * c[2], c)
    c = get(150, 150)                                  # the quad, scissored half: index 0x2A
    expect('CI quad in buffer 0 (index 0x2A)', (c[3] & 1) == 1 and c[0] == 0x2A, c)
    c = get(150, 150, 1)
    expect('CI quad in buffer 1 (index 0x2A)', (c[3] & 1) == 1 and c[0] == 0x2A, c)
    c = get(250, 150)                                  # outside the scissor: not the quad
    expect('the quad\'s scissor kept x = 250', not ((c[3] & 1) == 1 and c[0] == 0x2A), c)
    x, y = int((0.75 + 1) / 2 * W), int((0.6 + 1) / 2 * H)
    c = get(x, y)                                      # the line square's bottom edge
    expect('white line at (%d, %d)' % (x, y), (c[3] & 1) == 0 and min(c[:3]) > 4000, c)
    x, y = int((-0.5 + 1) / 2 * W), int((-0.9 + 1) / 2 * H)
    c = get(x, y)                                      # a point
    expect('yellow point at (%d, %d)' % (x, y), (c[3] & 1) == 0 and c[0] > 4000 and c[1] > 4000 and c[2] < 100, c)
    c = get(950, 330)
    expect('counter-clockwise triangle, back faces culled: drawn', (c[3] & 1) == 0 and c[1] > 4000 and c[2] > 4000 and c[0] < 100, c)
    c = get(1150, 330)
    expect('clockwise triangle, back faces culled: not drawn', not ((c[3] & 1) == 0 and c[0] > 4000 and c[2] > 4000 and c[1] < 100), c)
    # the checkerboard: pixel (900 + i, 500 + j) takes texel (i // 4, j // 4), white where
    # ((i // 16) + (j // 16)) is odd
    for i, j in ((2, 2), (18, 2), (18, 18), (34, 2), (2, 50), (61, 61)):
        white = ((i // 16) + (j // 16)) & 1
        c = get(900 + i, 500 + j)
        want = (4095, 4095, 4095) if white else (0, 0, 0)
        expect('textured quad at (%d, %d): %s' % (900 + i, 500 + j, 'white' if white else 'black'),
               (c[3] & 1) == 0 and tuple(c[:3]) == want, c)
    for x, y in ((711, 620), (712, 620), (711, 621), (740, 650), (741, 650)):
        drawn = (x + y) & 1 == 1
        c = get(x, y)
        red = (c[3] & 1) == 0 and c[0] == 4095 and c[1] == 0 and c[2] == 0
        expect('halftone square at (%d, %d): %s' % (x, y, 'drawn' if drawn else 'not drawn'), red == drawn, c)
    c = get(830, 630)
    expect('alpha 0 under NOTEQUAL 0: not drawn', not ((c[3] & 1) == 0 and c[2] == 4095 and c[0] == 0), c)
    c = get(930, 630)
    expect('alpha 1 under NOTEQUAL 0: drawn', (c[3] & 1) == 0 and c[2] == 4095 and c[0] == 0 and c[1] == 0, c)
    c = get(330, 730, 2)
    expect('stencil: the first square wrote 1, the green one made it 2', c[2] == 2, c)
    c = get(330, 730)
    expect('stencil EQUAL 1: green inside the first square', (c[3] & 1) == 0 and c[1] == 4095 and c[0] == 0 and c[2] == 0, c)
    c0 = get(290, 690, 2)
    expect('stencil: the ring around it kept its stencil (not 1 or 2)', c0[2] not in (1, 2), c0)
    c = get(290, 690)
    expect('stencil EQUAL 1: the ring not green', not ((c[3] & 1) == 0 and c[1] == 4095 and c[0] == 0 and c[2] == 0), c)
    c = get(530, 730)
    expect('colour mask R alone: black wrote red only (cyan)', (c[3] & 1) == 0 and tuple(c[:3]) == (0, 4095, 4095), c)
    c = get(1200, 640)
    expect('a triangle on the near plane: drawn', (c[3] & 1) == 0 and tuple(c[:3]) == (4095, 0, 4095), c)
    c = get(1200, 750)
    expect('a line on the near plane: drawn', (c[3] & 1) == 0 and tuple(c[:3]) == (0, 4095, 0), c)
    z = get(1200, 750, 2)
    expect('the line\'s depth stored (3999)', (z[0] | z[1] << 16) == 3999, z)
    c = get(1200, 900)
    expect('the GEs\' rounding: (4095, 1905, 1023)', (c[3] & 1) == 0 and tuple(c[:3]) == (4095, 1905, 1023), c)
    c = get(1050, 120)
    expect('the Fill after the GL records (index 0x15)', (c[3] & 1) == 1 and c[0] == 0x15, c)
    print('all as expected' if ok else 'SOMETHING IS WRONG')
    sys.exit(0 if ok else 1)

if __name__ == '__main__':
    if sys.argv[1] == '--check': check(sys.argv[2])
    else: make(sys.argv[1], sys.argv[2])
