# build_id.py EXE...: the build id of each executable: the first 8 bytes of SHA3-256 over the raw bytes
# of its .text, .fjt, .fjd, .gjt and .cjt sections, in section table order: its code and the
# translators' templates.  Since 2026-12-29 the templates are in .rdata (build.ps1 merges them), so a
# program without a .gjt has that hashed too, without what changes at every link even when nothing in
# the program did: the debug directory with what it leads to, and gfx/raster.asm's assembly time.
# With -s, also a short hash of every section, to see what changed between two links.
# tools/perf/run.sh writes the id into each run's record, so a ledger line says which code ran.
import struct, hashlib, sys
KEEP = (b'.text', b'.fjt', b'.fjd', b'.gjt', b'.cjt')
args = [a for a in sys.argv[1:] if a != '-s']


def still(d, pe, va, raw):
    """.rdata without the link's own marks and the time of an assembly in the ten days before it"""
    raw = bytearray(raw); at, size = struct.unpack_from('<II', d, pe + 24 + 112 + 6 * 8); linked, = struct.unpack_from('<I', d, pe + 8)
    for e in range(at - va, at - va + size, 28):
        n, p = struct.unpack_from('<II', raw, e + 16)
        raw[e:e + 28] = bytes(28); raw[p - va:p - va + n] = bytes(n)
    for i in range(0, len(raw) - 7, 8):
        if 0 <= linked - struct.unpack_from('<Q', raw, i)[0] < 864000: raw[i:i + 8] = bytes(8)
    return bytes(raw)


for f in args:
    d = open(f, 'rb').read()
    pe = struct.unpack_from('<I', d, 0x3c)[0]
    n, = struct.unpack_from('<H', d, pe + 6); so, = struct.unpack_from('<H', d, pe + 20)
    t = pe + 24 + so; h = hashlib.sha3_256(); secs = []; all = []
    for i in range(n):
        nm = d[t + 40 * i:t + 40 * i + 8].rstrip(b'\0'); va, rs, ro = struct.unpack_from('<III', d, t + 40 * i + 12)
        all.append((nm, va, d[ro:ro + rs]))
        secs.append('%s:%d:%s' % (nm.decode(), rs, hashlib.sha3_256(d[ro:ro + rs]).hexdigest()[:8]))
    merged = b'.gjt' not in [x[0] for x in all]
    for nm, va, raw in all:
        if nm in KEEP: h.update(raw)
        elif merged and nm == b'.rdata': h.update(still(d, pe, va, raw))
    print(h.hexdigest()[:16], f)
    if '-s' in sys.argv: print('   ' + ' '.join(secs))
