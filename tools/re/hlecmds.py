# hlecmds.py CMDSEQ...: venice HLE's word counts (gfx/hle.asm cmd_table), written into gfx/hle.asm
# between its ";@@TABLE" markers.
#
#   python tools/re/hlecmds.py $(ls build/re/hle/cmdseq/*.txt | grep -v -E 'survey9|bt1')
#
# (survey9 is the RE diagnostics', whose own CP image takes other commands; bt1 was recorded with
# two CP model faults that derailed the GEs, and its stream after them isn't a program's: bt2 is
# its re-recording.)
#
# CMDSEQ files are repipe's (`build/repipe.exe trace.mpgtrace - --cmdseq out.txt`): every command
# the CP dispatched with the words its handler took ("n state tag flags words...", flags i in-band,
# f fed by the GEs).  Each tag's count comes from the first of these that has one:
#   1. the GL era of the CMDSEQ files (from gfxinit's p.hi 01, whose first word, the GE count - 1,
#      is 5 or more; the PROM's textport image loads 1 GE), the GEs' fed commands left out, and
#      the commands a light save (p.hi 15) comes straight after: exact.  (A context switch can
#      cut a command short: the CP suspends it, and its last words reach the CP after p.hi FD
#      when the context comes back: load3d has five.)
#      More than one count -> W_TAG (the words up to the next tagged store), but W_FC for p.hi FC
#      (gfx/hle.asm's header);
#   2. docs/re/commands.md's Words column, where it gives one count (or one at 100%): the older
#      traces' (the corpus of 2026-11-01);
#   3. the senders' stores in docs/re/{opengl,irisgl,xserver,gfxinit}.md, when every sender gives
#      the same count and none is marked ~ (a branch inside the run); otherwise W_TAG.
# p.hi F7 and FF never reach the CP (gfx/pipe.asm, sys/mpg.asm) and are left out.  EXTRA adds what
# the GL era of the corpus doesn't have and the pages don't give.  OVERRIDE wins over everything:
# the commands whose counts differ between the cp.u versions IRIX 5.3 and 6.2 load
# (build/re/ucode_versions/REPORT.md, 2026-11-27), taken to the next tag so no version is assumed,
# and X's point commands, whose senders send more than their tagged store (docs/re/hle-x.md).
import sys, re, collections, os

R = ['u.lo', 'u.hi', 'p.lo', 'p.hi']
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import ROOT
TAGRE = r'\[(u\.lo|u\.hi|p\.lo|p\.hi) ([0-9A-F]{2})(?: [^\]]*)?\]'   # (the pages add SGI's name)
# tag: (words, where from)
EXTRA = {
    0x306: ('6', 'the textport era (GE8prom image): the kernel textport setup, GUESS the same in cp.u'),
    0x307: ('1', 'the textport era (GE8prom image): one character, GUESS the same in cp.u'),
    # IRIS GL's readbacks no trace has (a program waits for each, so a missing count hangs it)
    0x16c: ('1', 'getgpos: libgl gl_g_getgpos stores one word (0xDEADBEEF), then waits for 4 floats'),
    0x16d: ('1', 'getcpos: libgl gl_g_getcpos stores one word (0xDEADBEEF), then reads 2 of the 3 words'),
    0x170: ('1', 'getpmatrix: libgl gl_getpmatrix stores one word (0xDEADBEEF), then waits for 16 floats'),
    0x171: ('1', 'gettmatrix: libgl gl_gettmatrix stores one word (0xDEADBEEF), then waits for 16 floats'),
    # glBegin's mode tags no trace or found sender has (u.lo 57 + mode: docs/re/hle-opengl.md), one
    # word as 57, 5A, 5C, 5F and 60 (INFERRED): a wrong count would take the in-band vertices
    0x058: ('1', 'glBegin(GL_LINES): u.lo 57 + mode, one word as 57 / 5A / 5C / 5F / 60 (INFERRED)'),
    0x059: ('1', 'glBegin(GL_LINE_LOOP): u.lo 57 + mode, one word (INFERRED)'),
    0x05b: ('1', 'glBegin(GL_TRIANGLES): u.lo 57 + mode, one word (INFERRED)'),
    0x05d: ('1', 'glBegin(GL_TRIANGLE_FAN): u.lo 57 + mode, one word (INFERRED)'),
    0x05e: ('1', 'glBegin(GL_QUADS): u.lo 57 + mode, one word (INFERRED)'),
    0x025: ('7', "gl_n_c3f's merge, c3f + v3f (hle-irisgl.md); powerflip's backgrounds (rec8)"),
    0x140: ('1', "ildraw: libgl gl_g_ildraw, for the ImageVision Library (imgview's 114 are {0}); not carried out (docs/re/hle-irisgl.md)"),
    0x148: ('1', "feedback mode: IRIS GL's feedback / endfeedback, 1 / 0 (docs/re-pick.md)"),
    0x149: ('1', "select mode: IRIS GL's gselect / pick 2, endselect / endpick 0 (docs/re-pick.md; rec10)"),
    0x0bc: ('3', "feedback's bitmaps and pixels: libGLcore stores {0 bitmap / 1 drawpixels / 2 copypixels, glBitmap's xmove, ymove} (docs/re-pick.md)"),
    0x108: ('1', "cp_start_rdata: libgl's bbox2 (compview, imgworks), its feedback words to the rdata page (docs/re-pick.md)"),
    0x109: ('1', "cp_finish_rdata: libgl's bbox2, the rdata page's flag (docs/re-pick.md)"),
    0x121: ('5', "IRIX 6.2's EXT_convolution parameters: {0x8013 BORDER_MODE, target, mode, 0, 0}, {0x801C-0x8023 POST_CONVOLUTION_*_SCALE / _BIAS, the value, 0, 0, 0} (gt3, gt6: the defaults); not carried out"),
    0x122: ('4', "IRIX 6.2's glHistogramEXT: {width, internalformat, sink, 0} (gt6's GLperf pix 68); hgl_hist"),
    0x123: ('3', "6.1's pixels.s:434 (REPORT.md): IRIX 6.2's glMinmaxEXT, {0, internalformat, sink} (gt6's pix 70; ideas_ogl's {0, GL_RGBA, 0} at its start, recc1); hgl_minmax"),
    0x12a: ('5', "IRIX 6.2's libGLcore before a zoomed glCopyPixels' u.hi 89: {w, h, x, y, 0} (gt3); the GEs' answer (h_cpzoom)"),
    0x12b: ('3', "glPolygonOffsetEXT: IRIX 6.2's GLQuake, {factor, bias, 0} (2,242 in qt2 + qt3, whose cmdseqs aren't kept; gt3's poffset); hgl_poffset"),
    # the texture lookup table (IRIS GL's tlutdef / tlutbind, IRIX 6.2's SGI_texture_color_table)
    0x162: ('32', "the texture lookup table's words (cp_xlatetableentries; SGI's texture.s:425, REPORT.md): libgl gl_tlutbind, libGLcore __glvenim_ColorTableSGI; hgl_tlwords"),
    0x163: ('1', "the texture lookup table sent (cp_sendxlatetable; texture.s:461): {the words, 256 or 128}; hgl_tlsend"),
    # IRIS GL's NURBS surfaces, evaluated by the GEs (libgl gl_x_*; recc2: powerflip's textured, trimmed NURBS)
    0x007: ('1', "an evaluated mesh begins: libgl gl_x_bgntmesh / bgnqstrip / surfmesh store 0xDEADBEEF (recc2)"),
    0x105: ('1', "an evaluated surface ends: libgl gl_x_endsurf (recc2)"),
    0x10f: ('2', "an evaluator patch's 2-coordinate point: libgl gl_x_surfpts (recc2: the texture patch)"),
    0x110: ('3', "an evaluator patch's 3-coordinate point: libgl gl_x_surfpts (recc2: the vertex patch)"),
    0x111: ('4', "an evaluator patch's 4-coordinate (rational) point: libgl gl_x_surfpts"),
    0x04c: ('18', "lmbind(BACKMATERIAL)'s material, as u.lo 4B's (hle-irisgl.md; recc2: powerflip)"),
    # patch 0918's kernel: the OpenGL bank on display, before activations and after swaps (rec9)
    0x339: ('2', "p.hi 39 {bank, bank}: patch 0918's bank on display for OpenGL (rec9; gfx/hlegl.asm hgl_glbank)"),
    # 0918 libGL's glTexImage2D (cp_nocopytextureload), first traced in rec9 (tex_cube, fadeflip)
    0x15f: ('W_TAG', "glTexImage2D's level (0918 libGL): 39 words, then word 35's texels (docs/re-cp.md)"),
    # glPixelMap's words: the senders' loops have a branch (~), but every command is 32 words
    0x195: ('32', "glPixelMap's words (cp_sendpixelmap): 32 each, the last padded with 0s (libGLcore sub_DB325D8; gt3: the CP's handler takes 32)"),
    # an evaluated curve's, as u.hi 0E's and 0F's for a surface
    0x1b9: ('W_TAG', "cp_setup_evaluator1: a curve's map {target, coordinates, order, u0, u1} (5: gt3's eval1)"),
    0x1bf: ('1', "cp_eval_data1f: an evaluator map's 1-coordinate point (libGLcore: TEXTURE_COORD_1, INDEX)"),
    0x1f2: ('W_TAG', "cp_disable_evaluator: {1 a curve's / 2 a surface's, target} (2: gt3)"),
    0x006: ('1', "an evaluated quad strip begins: libgl gl_x_bgnqstrip, as u.lo 07's (docs/re/hle-irisgl.md)"),
    0x180: ('6', "IRIS GL's rectread (cp_rectread): h_rectrd; IRIX 6.5's libgl on the Onyx"),
    0x181: ('2', "IRIS GL's readpixels (cp_readpixels), {n, n - 1}: h_rdpixels"),
    0x182: ('2', "IRIS GL's readRGB (cp_readrgb), {n, n - 1}: h_rdrgb"),
    0x194: ('2', "IRIS GL's pixelmap (cp_initpixelmap), {map, size}, its values by u.hi 95: hgl_pminit"),
    0x1a1: ('1', "IRIS GL's getscrbox (cp_getscrbox): h_getscrbox"),
    0x309: ('1', "cp_ge_page: the kernel, GE memory for a context's attribute stack (docs/re-ge.md); nothing to carry out"),
    0x320: ('3', "cp_ge_pagekey: the kernel, after ten p.hi 09s {0 or 1, 3, 10} (docs/re-ge.md); nothing to carry out"),
    # IRIS GL's short, integer and double forms, in no trace (libgl's 3-way senders and the CP's counts)
    0x00b: ('4', "v2d: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x00d: ('1', "v2s: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x00e: ('2', "v2s from a low half: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x010: ('6', "v3d: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x012: ('2', "v3s: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x013: ('2', "v3s from a low half: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x015: ('8', "v4d: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x017: ('2', "v4s: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x018: ('3', "v4s from a low half: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x01c: ('2', "c3s: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x01d: ('2', "c3s from a low half: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x01f: ('4', "c4i: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x020: ('2', "c4s: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x021: ('3', "c4s from a low half: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x028: ('8', "t4d: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x02a: ('2', "t4s: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x02b: ('3', "t4s from a low half: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x02d: ('6', "t3d: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x02e: ('3', "t3i: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x02f: ('2', "t3s: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x030: ('2', "t3s from a low half: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x032: ('4', "t2d: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x034: ('1', "t2s: IRIS GL's (docs/re/hle-irisgl.md)"),
    0x035: ('2', "t2s from a low half: IRIS GL's (docs/re/hle-irisgl.md)"),
    # two from traces whose CMDSEQ files aren't kept (u.lo 26: td_sf)
    0x026: ('7', 'traced'),
    0x318: ('32', 'traced'),
}

OVERRIDE = {
    0x0bd: ('W_TAG', 'cp.u version: 4 words in 5.3, 16 in 6.1, 18 from 5.3 + 918 and in 6.2 (REPORT.md)'),
    0x337: ('W_TAG', 'cp.u version: 1 word in 5.3, 3 from 6.1 on (REPORT.md)'),
    # X's points: the senders' stores count only the tagged word; the rest goes by a 3-way block
    0x0ce: ('8', 'X: eight points, word 0 tagged, 1-7 by a 3-way block (docs/re/hle-x.md)'),
    0x0cf: ('9', 'X: a base point and eight steps, word 0 tagged, 1-8 by a 3-way block (docs/re/hle-x.md)'),
    # the images: a count of their own, W_CNT(b, k), b words and as many as word k says, so that each
    # is drawn at its last word (gfx/hle.asm's header)
    0x0e0: ('W_CNT(9, 6)', "X's 1-bit image: 9 + word 6 words (docs/re/hle-x.md)"),
    0x0e1: ('W_CNT(9, 6)', "terminal-font text: 9 + word 6 words (docs/re/hle-x.md)"),
    0x0e2: ('W_CNT(9, 6)', "terminal-font text: 9 + word 6 words (docs/re/hle-x.md)"),
    0x0e4: ('W_CNT(7, 5)', "one glyph: 7 + word 5 words (docs/re/hle-x.md)"),
    0x17e: ('W_CNT(10, 7)', "rectwrite: 10 + word 7 words (docs/re/hle-irisgl.md); gt5's 138 is one size"),
    0x17f: ('W_CNT(8, 6)', "writeRGB / writepixels: 8 + word 6 words (docs/re/hle-irisgl.md); td_sf's 145 is one size"),
    0x18a: ('W_CNT(19, 15)', "glDrawPixels' float path: 19 + word 15 words (docs/re/hle-opengl.md)"),
    0x18b: ('W_CNT(16, 12)', "PutImage, lrectwrite, glDrawPixels: 16 + word 12 words (docs/re/hle-x.md)"),
    # drawn at once, whose senders' listings have a branch inside the run
    0x054: ('2', "X's small circle, {x, y} (docs/re/hle-x.md)"),
    0x04e: ('3', "x, y, z from every libgl sender (docs/re/hle-irisgl.md)"),
    0x04f: ('3', "x, y, z from every libgl sender (docs/re/hle-irisgl.md)"),
    0x113: ('3', "x, y, z from every libgl sender (docs/re/hle-irisgl.md)"),
    0x115: ('3', "x, y, z from every libgl sender (docs/re/hle-irisgl.md)"),
    0x11b: ('3', "x, y, z from every libgl sender (docs/re/hle-irisgl.md)"),
    0x11c: ('3', "x, y, z from every libgl sender (docs/re/hle-irisgl.md)"),
    0x175: ('W_TAG', "charstr's characters: 19 words, or 33 for widths 17-32 (perfly's title; docs/re/hle-irisgl.md)"),
    0x039: ('2', 'glEvalCoord2f / glEvalPoint2: 2 words from every sender and display-list record (docs/re/hle-opengl.md)'),
    0x0b3: ('33', "glPolygonStipple: u.lo B3 {0}, then the 32 rows untagged (libGLcore __glvenConvertPolygonStipple; recc1's ideas_ogl)"),
    # glcompat's commands no recording has, the counts from the 5.3 CP (cp.u's handlers)
    0x107: ('1', "msshape: libgl gl_multisample_point_shape (glcompat), 0 / 1, broadcast as GE_MSPNTSHAPE: round multisampled points (docs/re/hle-irisgl.md)"),
    0x1cc: ('1', "sphbgnbitmap / sphendbitmap (glcompat): {1} / {0} to every GE, GE_FASTSPHERE_MODE: the fast spheres (docs/re/hle-irisgl.md)"),
    0x1d4: ('4', "sphcolor (glcompat): {r, g, b, a} to every GE, GE_FASTSPHERE_COLOR (docs/re/hle-irisgl.md)"),
    0x1d3: ('4', "sphdraw (glcompat): {x, y, z, radius} to one GE in turn, GE_FASTSPHERE_DATA (docs/re/hle-irisgl.md)"),
}
# OpenGL's readbacks no trace has (libGLcore venice_get_special(2): a program waits for each, so a
# missing count hangs it)
EXTRA.update({
    0x1e8: ('1', 'glGetError: libGLcore stores 0xDBDBDBDB, then waits for one word'),
    0x1ed: ('1', 'glGetPolygonStipple: libGLcore stores 0xBABECAFE, then waits for 32 words'),
    0x1ee: ('1', 'the current values (venice_get_current): libGLcore stores 0xBABEFEED, then waits for 28 words'),
    0x1e2: ('1', 'glGetClipPlane: libGLcore stores the plane, then waits for 4 doubles'),
    0x07c: ('3', 'glGetLight: venice_get_special2 stores the light, the pname and 0, then waits'),
    0x07d: ('3', 'glGetMaterial: venice_get_special2 stores the face, the pname and 0, then waits'),
    0x07e: ('3', 'glGetTexGen: venice_get_special2 stores the coord, the pname and 0, then waits'),
})

def tagof(region, cmd): return R.index(region) << 8 | int(cmd, 16)

def main(paths):
    traced = collections.defaultdict(collections.Counter)
    for path in paths:
        gl = False
        prev = None                               # (a command is counted once the next is seen:
        for l in open(path):                      # one the kernel's light save, p.hi 15, cut short
            p = l.split()                         # (the CP suspends it, RESTART 3) isn't counted)
            if len(p) < 4: continue
            tag = int(p[2], 16)
            if prev and tag != 0x315: traced[prev[0]][prev[1]] += 1
            prev = None
            if tag == 0x301: gl = int(p[4], 16) >= 5
            if gl and 'f' not in p[3]: prev = (tag, len(p) - 4)
        if prev: traced[prev[0]][prev[1]] += 1
    names, senders, older = {}, {}, {}
    col = {}                                      # commands.md's columns by their headings
    for l in open(os.path.join(ROOT, 'docs/re/commands.md'), encoding='utf-8'):
        if l.startswith('| Tag |'):
            col = {h.strip(): i for i, h in enumerate(l.strip().strip('|').split('|'))}
        m = re.match(r'\| ' + TAGRE, l)
        if not m: continue
        c = [x.strip() for x in l.strip().strip('|').split('|')]
        t = tagof(m.group(1), m.group(2))
        names[t], senders[t] = c[col["Ty's name"]], c[col['Senders']]
        words = c[col['Words']]
        m1 = re.fullmatch(r'(\d+)', words) or re.match(r'(\d+) \(100%\)', words)
        if m1 and c[col['CP handler']]: older[t] = m1.group(1)
    static = collections.defaultdict(collections.Counter)
    for page in ('opengl', 'irisgl', 'xserver', 'gfxinit'):
        for l in open(os.path.join(ROOT, 'docs/re/%s.md' % page), encoding='utf-8'):
            if not l.startswith('| `'): continue
            for m in re.finditer(TAGRE + r'\([^)]*\): (~?)(\d+)', l.split('|')[2]):
                static[tagof(m.group(1), m.group(2))][m.group(3) + m.group(4)] += 1
    rows = []
    for t in sorted(set(traced) | set(older) | set(static) | set(EXTRA) | set(OVERRIDE)):
        if t in (0x3f7, 0x3ff): continue
        if t in OVERRIDE: w, src = OVERRIDE[t]
        elif t in traced:
            cs = sorted(traced[t])
            if len(cs) == 1: w, src = str(cs[0]), 'traced'
            else:
                w = 'W_FC' if t == 0x3fc else 'W_TAG'
                src = 'traced: ' + ' '.join(map(str, cs[:5])) + (' ...' if len(cs) > 5 else '')
        elif t in older: w, src = older[t], 'commands.md'
        elif t in EXTRA: w, src = EXTRA[t]
        else:
            c = static[t]
            if len(c) == 1 and not next(iter(c)).startswith('~'): w, src = next(iter(c)), 'senders'
            else: w, src = 'W_TAG', 'senders: ' + ' '.join(sorted(c))
        d = names.get(t, '')
        d = (d + ': ' if d else '') + senders.get(t, '')
        rows.append('  CMD 0x%03X, %-5s ; %s %02X  %-34s %s' % (t, w, R[t >> 8], t & 0xff, d[:34], src))
    asm = os.path.join(ROOT, 'gfx/hle.asm')
    text = open(asm, encoding='utf-8').read()
    a = text.index(';@@TABLE')
    a = text.index('\n', a) + 1
    b = text.index(';@@TABLE_END')
    text = text[:a] + '\n'.join(rows) + '\n' + text[b:]
    open(asm, 'w', encoding='utf-8', newline='\n').write(text)
    print('gfx/hle.asm: %d commands, %d from the traces' % (len(rows), sum(1 for r in rows if 'traced' in r)))

if __name__ == '__main__':
    if len(sys.argv) < 2: sys.exit(__doc__ if __doc__ else 'usage: hlecmds.py CMDSEQ...')
    main(sys.argv[1:])
