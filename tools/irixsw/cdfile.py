r"""
cdfile.py - take one file out of the packages on an IRIX CD

    python tools/irixsw/cdfile.py IMAGE PATH [OUT]

    python tools/irixsw/cdfile.py irix53.img usr/gfx/ucode/RE/GE8prom.u

PATH is the file's place in an installed IRIX, OUT the file to write (default: PATH's last part, in the
current directory).  For what a machine needs before it has an IRIX: the RealityEngine's PROM files are
only in these packages (docs/guide.md "The PROM files").

A product NAME on the CD is /dist/NAME.idb, a line of text for each file, and archives such as NAME.sw:
for each file a 2-byte length, its path, and its bytes, mostly as compress(1) data.  A path can be there
more than once, for different machines: the first whose size and sum are the .idb's is taken, or the one
whose mach() has the text given with --mach (such as --mach IP19).
"""
import io, os, re, struct, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.dirname(HERE)]
import efs, media

def attr(line, name):
    m = re.search(r'\s%s\(([^)]*)\)' % name, line)
    return m and m.group(1)

def bsd_sum(d):                                     # sum -r's
    c = 0
    for b in d:
        c = ((c >> 1) + ((c & 1) << 15) + b) & 0xffff
    return c

def take(image, path, mach=''):
    """the file's bytes and the product they come from, or None"""
    fs = efs.Efs(image)
    dist = dict(fs.listdir(fs.lookup('/dist')))
    for idb in sorted(n for n in dist if n.endswith('.idb')):
        for line in fs.data(dist[idb]).decode('latin-1').splitlines():
            f = line.split()
            if len(f) < 7 or f[0] != 'f' or f[4] != path or mach not in (attr(line, 'mach') or ''):
                continue
            arc = fs.data(dist['%s.%s' % (idb[:-4], f[6].split('.')[1])])
            size, packed, want = int(attr(line, 'size')), int(attr(line, 'cmpsize') or 0), int(attr(line, 'sum'))
            head = struct.pack('>H', len(path)) + path.encode()
            at = arc.find(head)
            while at >= 0:
                d = arc[at + len(head):at + len(head) + (packed or size)]
                if packed and d[:2] == b'\x1f\x9d':
                    d = media.UnLZW(io.BytesIO(d)).read(size)
                if len(d) == size and bsd_sum(d) == want:
                    return d, idb[:-4]
                at = arc.find(head, at + 1)

def main(argv):
    mach = ''
    if '--mach' in argv:
        i = argv.index('--mach')
        mach = argv[i + 1]
        del argv[i:i + 2]
    if len(argv) not in (2, 3):
        sys.exit(__doc__)
    path = argv[1].strip('/')
    got = take(argv[0], path, mach)
    if not got:
        sys.exit('%s: no %s in its packages' % (argv[0], path))
    out = argv[2] if len(argv) > 2 else path.rsplit('/', 1)[-1]
    with open(out, 'wb') as f:
        f.write(got[0])
    print('%s: %d bytes, from %s' % (out, len(got[0]), got[1]))

if __name__ == '__main__':
    main(sys.argv[1:])
