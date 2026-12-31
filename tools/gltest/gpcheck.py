# gpcheck.py [GLPERF_SRC] [SCRIPT.gp...]: our GLperf scripts (tools/gltest/glperf/*.gp) against
# GLperf 3.1.2's own property tables (C:/src/glperf, kept unchanged), so a script's mistake shows
# here and not halfway through a live run (gt4, 2026-12-04: prim.gp's line 35 gave TrianglesTest
# "ClipAmount", RasterPos's, and GLperf stopped: "property ... not valid for TrianglesTest").
#
# A test's properties are its header's INFO_ITEM_ARRAY section and its parents' (Tris.h includes
# Polygonl.h, which includes Primitve.h ...), each item { Name, "description", offset(field), type,
# ... }; an Enumerated item lists its values { Value, "name" }.  The test names come from Suite.c
# (TestList__AddTest(masterList[XTest ...], new_X())) and each new_X's struct (typedef struct _X).
# Checked: every property inside a test's braces is one of its own (else GLperf stops at it), each
# enumerated value is one the item lists, and a global property is some test's.  An item under an
# #ifdef (an extension: GL_EXT_texture3D ...) is reported with its condition, as whether the IRIX
# build had it can't be told from the source.  Numbers aren't checked against ranges.
# Exit code 1 when anything is wrong.
import os, re, sys

SRC = 'C:/src/glperf'
HERE = os.path.dirname(os.path.abspath(__file__))

def read(name):
    return open(os.path.join(SRC, name), encoding='latin-1').read()

def section(text):
    """The INFO_ITEM_ARRAY section of a header, its lines."""
    out, on = [], False
    for ln in text.split('\n'):
        if re.match(r'#elif .*INC_REASON == INFO_ITEM_ARRAY', ln): on = True; continue
        if on and re.match(r'#else\s+/\*\s*INC_REASON not defined', ln): break
        if on: out.append(ln)
    return out

def cond(s):
    """A preprocessor line's condition, True or False, by DEFINED (None: not understood)."""
    m = re.match(r'#\s*(ifdef|ifndef)\s+(\w+)', s)
    if m: return (m.group(2) in DEFINED) == (m.group(1) == 'ifdef')
    e = re.sub(r'^#\s*(if|elif)\s+', '', s).split('/*')[0]
    e = re.sub(r'defined\s*\(\s*(\w+)\s*\)|defined\s+(\w+)',
               lambda m: str((m.group(1) or m.group(2)) in DEFINED), e)
    e = e.replace('||', ' or ').replace('&&', ' and ').replace('!', ' not ')
    try: return bool(eval(e, {'__builtins__': {}}, {}))
    except Exception: return None

def items(header, seen=None):
    """{property: (type, [enumerated values], note)} over a header and the headers its section
    includes: its parent (the first) and its parts (DrawPix.h's TransMap.h, Zoom.h and Image.h).
    Lines under a condition false for our build (DEFINED) are left out, as the compiler left them
    out; a condition not understood keeps its lines, noted."""
    seen = seen if seen is not None else {}
    stack = []                                  # (this branch on, a branch taken, the note)
    text, at = [], []
    for ln in section(read(header)):
        s = ln.strip()
        on = all(b[0] for b in stack)
        if s.startswith('#ifdef') or s.startswith('#ifndef') or re.match(r'#\s*if\b', s):
            c = cond(s); stack.append([c is not False, c is True, '' if c is not None else s]); continue
        if s.startswith('#elif'):
            c = cond(s); t = stack[-1][1]
            stack[-1] = [not t and c is not False, t or c is True, '' if c is not None else s]; continue
        if s.startswith('#else'):
            stack[-1] = [not stack[-1][1], True, stack[-1][2]]; continue
        if s.startswith('#endif'): stack.pop(); continue
        if not on: continue
        m = re.match(r'#include\s+"([^"]+)"', s)
        if m: items(m.group(1), seen); continue
        at.append(' && '.join(b[2] for b in stack if b[2])); text.append(ln)
    body = '\n'.join(text)
    starts = [m for m in re.finditer(r'\{\s*(\w+)\s*,\s*"([^"]*)"\s*,\s*offset\(', body)]
    for i, m in enumerate(starts):
        end = starts[i + 1].start() if i + 1 < len(starts) else len(body)
        span = body[m.end():end]
        t = re.search(r'\)\s*,\s*(\w+)\s*,', span)
        typ = t.group(1) if t else '?'
        vals = re.findall(r'\{\s*(\w+)\s*,\s*"([^"]*)"\s*\}', span) if typ == 'Enumerated' else []
        line = body[:m.start()].count('\n')
        seen[m.group(1)] = (typ, [v for pair in vals for v in pair], at[line])
    return seen

def tests():
    """{XTest: header}"""
    suite = read('Suite.c')
    out = {}
    for name, ctor in re.findall(r'masterList\[(\w+)\s*-\s*ClearTest\],\s*\(TestPtr\)\s*new_(\w+)\(\)', suite):
        for f in sorted(os.listdir(SRC)):
            if f.endswith('.h') and re.search(r'typedef struct _%s\s*\{' % ctor, read(f)):
                out[name] = f; break
    return out

def script(path):
    """[(line, test or None, property, [values])]"""
    toks = []
    for n, ln in enumerate(open(path, encoding='utf-8'), 1):
        ln = ln.split('//', 1)[0]
        for t in re.findall(r'[(){}]|[^\s(){}]+', ln): toks.append((n, t))
    out, test, i = [], None, 0
    while i < len(toks):
        n, t = toks[i]
        if t == '{': i += 1; continue
        if t == '}': test = None; i += 1; continue
        if t == '(':
            j = i + 1
            while toks[j][1] != ')': j += 1
            words = [w for _, w in toks[i + 1:j]]
            out.append((n, test, words[0], words[1:])); i = j + 1; continue
        test = t; i += 1
    return out

def main(argv):
    global SRC
    args = [a for a in argv if not a.endswith('.gp')]
    if args: SRC = args[0]
    gps = [a for a in argv if a.endswith('.gp')] or sorted(
        os.path.join(HERE, 'glperf', f) for f in os.listdir(os.path.join(HERE, 'glperf')) if f.endswith('.gp'))
    tab = {t: items(h) for t, h in tests().items()}
    bad = 0
    for gp in gps:
        for n, test, prop, vals in script(gp):
            where = '%s:%d' % (os.path.basename(gp), n)
            if test is None:
                if not any(prop in p for p in tab.values()) and prop not in GLOBALS:
                    print('%s: global property %s is no test\'s' % (where, prop)); bad += 1
                continue
            if test not in tab:
                print('%s: no test %s' % (where, test)); bad += 1; continue
            if prop not in tab[test]:
                print('%s: property %s not valid for %s' % (where, prop, test)); bad += 1; continue
            typ, enum, cond = tab[test][prop]
            if cond: print('%s: %s %s: only when %s' % (where, test, prop, cond))
            if typ == 'Enumerated':
                for v in vals:
                    if v not in enum:
                        print('%s: %s %s: value %s not one of %s' % (where, test, prop, v, ' '.join(enum[0::2])))
                        bad += 1
    print('%d script(s), %d problem(s)' % (len(gps), bad))
    return 1 if bad else 0

# What our build of GLperf (tools/gltest/build.sh, b9) was compiled with: its -D flags, and the
# extensions IRIX 6.2's /usr/include/GL/gl.h defines (read off imgs/irix62_ip17.img, 2026-12-04:
# MSYS_NO_PATHCONV=1 python tools/xfs.py imgs/irix62_ip17.img cat /usr/include/GL/gl.h).  It has no
# GL_VERSION_1_1: IRIX 6.2's OpenGL is 1.0 with extensions.
DEFINED = {'XWINDOWS', 'FULL_COLOR_PATHS', 'FULL_TEXTURE_PATHS'} | set('''
    GL_EXT_abgr GL_EXT_blend_color GL_EXT_blend_logic_op GL_EXT_blend_minmax GL_EXT_blend_subtract
    GL_EXT_cmyka GL_EXT_convolution GL_EXT_copy_texture GL_EXT_histogram GL_EXT_packed_pixels
    GL_EXT_polygon_offset GL_EXT_rescale_normal GL_EXT_subtexture GL_EXT_texture GL_EXT_texture3D
    GL_EXT_texture_object GL_EXT_vertex_array GL_SGIS_detail_texture GL_SGIS_fog_function
    GL_SGIS_multisample GL_SGIS_point_parameters GL_SGIS_sharpen_texture GL_SGIS_texture4D
    GL_SGIS_texture_border_clamp GL_SGIS_texture_edge_clamp GL_SGIS_texture_filter4
    GL_SGIS_texture_lod GL_SGIS_texture_select GL_SGIX_clipmap GL_SGIX_flush_raster
    GL_SGIX_fog_offset GL_SGIX_framezoom GL_SGIX_impact_pixel_texture GL_SGIX_interlace
    GL_SGIX_pipeline_instruments GL_SGIX_pixel_texture GL_SGIX_pixel_tiles GL_SGIX_polynomial_ffd
    GL_SGIX_reference_plane GL_SGIX_shadow GL_SGIX_shadow_ambient GL_SGIX_sprite
    GL_SGIX_tag_sample_buffer GL_SGIX_texture_add_env GL_SGIX_texture_multi_buffer
    GL_SGIX_texture_scale_bias GL_SGI_color_matrix GL_SGI_color_table GL_SGI_texture_color_table
'''.split())

# properties Suite__ParseGlobal or GLperf.c take for the whole run, not a test's
GLOBALS = {'Iterations', 'Reps', 'DoubleBuffer', 'WindowWidth', 'WindowHeight', 'ExecuteDisplayLists',
           'MinimumTime', 'Visual', 'DirectRender', 'PrintModeDelta', 'PrintModeStateDelta'}

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
