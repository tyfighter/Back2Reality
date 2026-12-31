# gltrace.py seq.txt [first [last]] [--x] -- print a repipe --cmdseq file as GL calls.
#
# Each line of the sequence is a command the CP dispatched: its number, the CP state, the tag, i
# when it came in-band (OpenGL batches commands as data words, the first word's low 10 bits the
# tag), f when the GEs fed it back, then the words its handler consumed.  A tag is named by the
# calls that send it (cmdmap.py's scans: OpenGL's __glvenim_*, IRIS GL's gl_i_*, the X server, Ty's
# venice_fifo_t name), the words shown as floats where they look like ones and as GL enum names
# where the call takes them.  --x keeps the X server's commands (dropped by default).
import sys, os, struct
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cmdmap

ENUM = {0x0B71: 'DEPTH_TEST', 0x0B90: 'STENCIL_TEST', 0x0BE2: 'BLEND', 0x0B50: 'LIGHTING', 0x0B57: 'COLOR_MATERIAL',
        0x0B44: 'CULL_FACE', 0x0BA1: 'NORMALIZE', 0x0B60: 'FOG', 0x0DE1: 'TEXTURE_2D', 0x0BC0: 'ALPHA_TEST',
        0x0C11: 'SCISSOR_TEST', 0x0B10: 'POINT_SMOOTH', 0x0B20: 'LINE_SMOOTH', 0x0BF2: 'COLOR_LOGIC_OP',
        0x4000: 'LIGHT0', 0x4001: 'LIGHT1', 0x4002: 'LIGHT2', 0x4003: 'LIGHT3', 0x4004: 'LIGHT4',
        0x0200: 'NEVER', 0x0201: 'LESS', 0x0202: 'EQUAL', 0x0203: 'LEQUAL', 0x0204: 'GREATER',
        0x0205: 'NOTEQUAL', 0x0206: 'GEQUAL', 0x0207: 'ALWAYS', 0x1E00: 'KEEP', 0x1E01: 'REPLACE',
        0x1E02: 'INCR', 0x1E03: 'DECR', 0x150A: 'INVERT', 0x0300: 'SRC_COLOR', 0x0301: 'ONE_MINUS_SRC_COLOR',
        0x0302: 'SRC_ALPHA', 0x0303: 'ONE_MINUS_SRC_ALPHA', 0x0304: 'DST_ALPHA', 0x0305: 'ONE_MINUS_DST_ALPHA',
        0x0306: 'DST_COLOR', 0x0307: 'ONE_MINUS_DST_COLOR', 0x0308: 'SRC_ALPHA_SATURATE',
        0x1700: 'MODELVIEW', 0x1701: 'PROJECTION', 0x1702: 'TEXTURE', 0x1D00: 'FLAT', 0x1D01: 'SMOOTH',
        0x0404: 'FRONT', 0x0405: 'BACK', 0x0408: 'FRONT_AND_BACK', 0x0900: 'CW', 0x0901: 'CCW',
        0x1200: 'AMBIENT', 0x1201: 'DIFFUSE', 0x1202: 'SPECULAR', 0x1203: 'POSITION', 0x1204: 'SPOT_DIRECTION',
        0x1205: 'SPOT_EXPONENT', 0x1206: 'SPOT_CUTOFF', 0x1207: 'CONSTANT_ATTENUATION', 0x1600: 'EMISSION',
        0x1601: 'SHININESS', 0x1602: 'AMBIENT_AND_DIFFUSE', 0x0B53: 'LIGHT_MODEL_AMBIENT', 0x0B52: 'LIGHT_MODEL_TWO_SIDE',
        0x0100: 'DEPTH_BUFFER_BIT', 0x0400: 'STENCIL_BUFFER_BIT', 0x4000: 'LIGHT0', 0x4100: 'COLOR|DEPTH?',
        0x0000: '0', 0x0001: '1', 0x0004: 'TRIANGLES', 0x0005: 'TRIANGLE_STRIP', 0x0006: 'TRIANGLE_FAN',
        0x0007: 'QUADS', 0x0009: 'POLYGON', 0x0008: 'QUAD_STRIP'}
ENUM_TAGS = {0x98, 0x99, 0xa2, 0xa5, 0xa6, 0x95, 0x8b, 0x94, 0x9b, 0x9c, 0x77, 0x79, 0x80, 0x9a}

def names():
    scans = cmdmap.load_scans(); tyn = cmdmap.ty_names(); out = {}
    for kind in ('libGLcore', 'libgl', 'xserver'):
        for fn, f in scans.get(kind, {}).items():
            api = cmdmap.api_name(kind, fn)
            if not api: continue
            for c in f['cmds']:
                if c['tag'] in ('3way', 0): continue
                out.setdefault(c['tag'], {}).setdefault(kind, set()).add(api)
    def name(t):
        k = out.get(t, {})
        for kind in ('libGLcore', 'libgl', 'xserver'):
            if kind in k:
                n = sorted(k[kind], key=len)[0]
                return n + ('+' if len(k[kind]) > 1 else ''), kind
        return (tyn.get(t) or cmdmap.tagname(t)), ''
    return name

def word(t, w, enums):
    if enums and w in ENUM: return ENUM[w]
    f = struct.unpack('<f', struct.pack('<I', w))[0]
    if w and 1e-6 < abs(f) < 1e7 and (w >> 23) & 0xff not in (0, 0xff): return '%.6g' % f
    return '%x' % w

def main(argv):
    keepx = '--x' in argv; argv = [a for a in argv if a != '--x']
    path = argv[0]; lo = int(argv[1]) if len(argv) > 1 else 0; hi = int(argv[2]) if len(argv) > 2 else 1 << 62
    name = names()
    for line in open(path):
        f = line.split()
        if len(f) < 4: continue
        n = int(f[0])
        if n < lo or n > hi: continue
        tag = int(f[2], 16); nm, kind = name(tag)
        if kind == 'xserver' and not keepx: continue
        ws = [int(x, 16) for x in f[4:]]
        args = ', '.join(word(tag, w, tag in ENUM_TAGS) for w in ws[:12]) + (', ...%d' % len(ws) if len(ws) > 12 else '')
        print('%6d %s %-7s %s%s(%s)' % (n, f[1], cmdmap.tagname(tag), 'in-band ' if 'i' in f[3] else '', nm, args))

if __name__ == '__main__':
    main(sys.argv[1:])
