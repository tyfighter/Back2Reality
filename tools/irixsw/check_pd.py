"""
check_pd.py - regression check for pd.py: every inst product description file found under the
given paths (directories, CD images, archives, as irixsw scan reads them) must parse to its last
byte.  Exit status 1 if any doesn't.

    python tools/irixsw/check_pd.py imgs            # the local CD images (2026-11-14: 1101 descriptions, 0 bad;
                                                    /var/inst records are another layout, skipped)
    python tools/irixsw/check_pd.py "I:/IRIX 6.5"   # anything else
"""
import collections
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media
import pd

def files(path):
    if os.path.isfile(path):
        yield from inside(media.file_entry(path), 0)
        return
    for d, ents in media.list_dir(path):
        for e in ents:
            if '.' not in e.name and 21 <= (e.size or 0) <= 4 << 20:
                yield e.loc, e.read(4 << 20)
            elif e.name.lower().endswith(media.ARCHIVE_EXT + media.IMAGE_EXT):
                yield from inside(e, 0)

def inside(ent, depth):
    try:
        kind, it = media.open_container(ent)
    except Exception as ex:
        print('unreadable %s: %s' % (ent.loc, ex))
        return
    if kind is None:
        return
    try:
        for e in it:
            if '.' not in e.name and 21 <= (e.size or 0) <= 4 << 20:
                data = e.read(4 << 20)
                if data[:5] == b'pd001':
                    yield e.loc, data
            elif depth < 4 and e.name.lower().endswith(media.ARCHIVE_EXT + media.IMAGE_EXT):
                yield from inside(e, depth + 1)
    except Exception as ex:
        print('unreadable %s: %s' % (ent.loc, ex))

def main(paths):
    tally = collections.Counter()
    bad = 0
    for path in paths:
        for loc, data in files(path):
            if data[:5] != b'pd001' or '/var/inst/' in loc:   # installed records: another layout
                continue
            key = '%s level %d' % (data[5:12].decode('latin-1'), data[20])
            try:
                pd.parse(data)
                tally[key] += 1
            except pd.Bad as ex:
                bad += 1
                tally[key + ' BAD'] += 1
                print('BAD %s: %s' % (loc, ex))
    for k in sorted(tally):
        print('%6d %s' % (tally[k], k))
    print('%d product descriptions, %d bad' % (sum(tally.values()), bad))
    return 1 if bad else 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:] or ['imgs']))
