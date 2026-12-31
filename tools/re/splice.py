# splice.py TRACE OUT SCRIPT (--end | --at K [--tag T]): a copy of an MPG trace (mpgtrace.py's
# format) with an injection script's commands stored to the FIFO, so the JIT (getest -r) and the
# HLE (GETEST_HLE=1 getest -r) replay the same experiment and their frames can be compared plane by
# plane (hle/ref/run.sh's way).  The script is repipe --inject's: one command a line, "tag word...",
# the tag in hex (u.lo 00-FF, u.hi 100-1FF), words with a '.' floats, others hex; "mark" lines and
# '#' comments are skipped.
#
#   --end           after the trace's last record: drawn into the state the trace leaves (its last
#                   frame stays as drawn; the experiment draws over it)
#   --at K          just before the K-th FIFO command of tag T (default 0x87, glClear); the trace's
#                   own commands after it then run in whatever state the experiment leaves
#
# Only FIFO stores are counted (a command in a 3-way block isn't).  Each command is stored as
# repipe stores it: the command word at the tag's address (tag x 8), its first word there (0 when
# it has none), the rest at the FIFO's data address (0).  Byte enables 0xF.
import sys, struct

FIFO = 1

def word(t):
    if '.' in t:
        return struct.unpack('<I', struct.pack('<f', float(t)))[0]
    return int(t, 16) & 0xffffffff

def records(lines):
    recs = []
    for line in lines:
        tok = line.split('#', 1)[0].split()
        if not tok or tok[0] == 'mark':
            continue
        tag = int(tok[0], 16) & 0x3ff
        ws = [word(t) for t in tok[1:]] or [0]
        recs.append(struct.pack('<II', FIFO << 28 | 0xF << 24 | tag << 3, ws[0]))
        recs += [struct.pack('<II', FIFO << 28 | 0xF << 24, w) for w in ws[1:]]
    return b''.join(recs)

def script_records(path):
    return records(open(path))

def main(argv):
    if len(argv) < 4 or argv[3] not in ('--end', '--at'):
        sys.exit('usage: splice.py TRACE OUT SCRIPT (--end | --at K [--tag T])')
    src, out, script = argv[0], argv[1], argv[2]
    ins = script_records(script)
    d = open(src, 'rb').read()
    d = d[:len(d) // 8 * 8]
    if argv[3] == '--end':
        open(out, 'wb').write(d + ins)
        print('%s: %d records, %d appended' % (out, len(d) // 8, len(ins) // 8))
        return
    k = int(argv[4])
    tag = int(argv[argv.index('--tag') + 1], 16) if '--tag' in argv else 0x87
    n = 0
    for i, (a, v) in enumerate(struct.iter_unpack('<II', d)):
        if a >> 28 == FIFO and (a >> 3) & 0x3ff == tag:
            n += 1
            if n == k:
                at = i * 8
                open(out, 'wb').write(d[:at] + ins + d[at:])
                print('%s: %d records inserted before record %d (command %d of tag %03x)' % (out, len(ins) // 8, i, k, tag))
                return
    sys.exit('the trace has only %d FIFO commands of tag %03x' % (n, tag))

if __name__ == '__main__':
    main(sys.argv[1:])
