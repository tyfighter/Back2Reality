# gefsurvey.py DIR OUT [NAME...] -- run SGI's Triangle Bus test streams (DIR/*.gef: the RE
# diagnostics' /usr/diags/RE/data/rm4/tbus_archive/1rm) through the raster model and survey them:
# for each stream, OUT/NAME.png (the model's screen), and a line of OUT/survey.txt with
#   - the word count, the comments (minus the CRC tables), the pixels drawn;
#   - every Triangle Bus register and passthrough address written, and which of them the model
#     ever reads (rerast --survey reports the reads): a register written but never read is one
#     the model doesn't understand;
# and OUT/registers.txt, the union over all streams: each register / passthrough address, how
# many streams write it, how many words, whether the model reads it, and example values.
# Each stream goes through gef2rast.py, then build/rerast.exe.
import sys, os, collections, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gef2rast

from common import exe
RERAST = exe('rerast')

# registers the raster model acts on by dispatching on them rather than reading them: XY_Poly /
# XY_Line / XY_Point / XY_Image, the texture download start, the colours, Load Data
HANDLED = {0x00, 0x01, 0x02, 0x03, 0x05, 0x17, 0x1a, 0x1d, 0x49}
PT_HANDLED = set(range(0x4140, 0x4160)) | {0x4194}    # glyph rows; writing 0x4194 fills

def run(path, png):
    writes = collections.Counter(); vals = collections.defaultdict(set); comments = []
    n = 0
    for line in open(path, encoding='latin-1'):
        line = line.strip()
        if not line: continue
        if line.startswith('#'):
            low = line.lower()
            if not any(k in low for k in ('crc', 'jtag', 'xmap ', '####')): comments.append(line[1:].strip())
            continue
        f = line.split()
        reg, w = int(f[0], 16), int(f[1], 16)
        key = ('pt', (w >> 32) & 0xffff) if reg == 0x7f else ('reg', reg)
        writes[key] += 1
        if len(vals[key]) < 4: vals[key].add(w & 0xffffffff if reg == 0x7f else w)
        n += 1
    rast = png[:-4] + '.rast'
    gef2rast.convert(path, rast)
    out = subprocess.run([RERAST, rast, png, '--survey'], capture_output=True, text=True, check=True).stdout
    os.remove(rast)
    read = {('reg', r) for r in HANDLED} | {('pt', r) for r in PT_HANDLED}; drawn = 0
    for line in out.splitlines():
        t = line.split()
        if t[0] == 'drawn': drawn = int(t[1])
        elif t[0] == 'read': read.add((t[1], int(t[2], 16)))
    return n, writes, vals, read, comments, drawn

def fmt(key): return ('%02x' % key[1]) if key[0] == 'reg' else ('pt %04x' % key[1])

def main(argv):
    d, out = argv[0], argv[1]; names = argv[2:]
    os.makedirs(out, exist_ok=True)
    files = sorted(f for f in os.listdir(d) if f.endswith('.gef') and (not names or f[:-4] in names))
    allw = collections.Counter(); allstreams = collections.Counter(); allvals = collections.defaultdict(set)
    allread = set(); lines = []
    for f in files:
        name = f[:-4]
        try:
            n, writes, vals, read, comments, drawn = run(os.path.join(d, f), os.path.join(out, name + '.png'))
        except Exception as x:
            lines.append('%-18s CRASH %r' % (name, x)); print(name, 'CRASH', repr(x)); continue
        unread = sorted(k for k in writes if k not in read)
        for k, c in writes.items():
            allw[k] += c; allstreams[k] += 1
            if len(allvals[k]) < 6: allvals[k] |= set(list(vals[k])[:2])
        allread |= read
        lines.append('%-18s words %6d  drawn %7d  regs %3d  unread %3d  | %s | unread: %s' % (
            name, n, drawn, len(writes), len(unread), ' / '.join(comments[:6]),
            ' '.join(fmt(k) for k in unread)))
        print(lines[-1][:150])
    open(os.path.join(out, 'survey.txt'), 'w').write('\n'.join(lines) + '\n')
    rl = ['%-8s streams %3d  words %7d  %-6s  e.g. %s' % (fmt(k), allstreams[k], allw[k],
          'read' if k in allread else 'UNREAD', ' '.join('%x' % v for v in sorted(allvals[k])[:4]))
          for k in sorted(allw)]
    open(os.path.join(out, 'registers.txt'), 'w').write('\n'.join(rl) + '\n')

if __name__ == '__main__':
    main(sys.argv[1:])
