# patchcheck.py - check each patch tardist against the "sum -r" list in its own README
# Its input, imgs/patches/*.tardist, is gone (retired 2026-11-29): run now, it finds nothing.
import glob, re, sys, tarfile, os
def bsdsum(d):
    c = 0
    for b in d:
        c = ((c >> 1) | ((c & 1) << 15)) + b
        c &= 0xffff
    return c, (len(d) + 511) // 512
good, bad, nolist = [], [], []
for f in sorted(glob.glob('imgs/patches/*.tardist')):
    t = tarfile.open(f)
    mem = {m.name.lstrip('./'): m for m in t.getmembers() if m.isfile()}
    readme = [n for n in mem if n.startswith('README')]
    text = t.extractfile(mem[readme[0]]).read().decode('latin-1') if readme else ''
    want = re.findall(r'^\s*(\d+)\s+(\d+)\s+(patchSG\S+)\s*$', text.split('- 1 -')[0], re.M)
    name = os.path.basename(f)[:-8]
    if not want:
        nolist.append(name); continue
    probs = []
    for s, blk, fn in want:
        if fn not in mem:
            probs.append('missing ' + fn); continue
        cs, cb = bsdsum(t.extractfile(mem[fn]).read())
        if cs != int(s) or cb != int(blk):
            probs.append('bad sum %s (%d %d vs %s %s)' % (fn, cs, cb, s, blk))
    (bad if probs else good).append((name, probs))
print('good', len(good), 'bad', len(bad), 'no list', len(nolist))
for n, p in bad:
    print(n, '; '.join(p[:3]))
print('no list:', ' '.join(nolist))
