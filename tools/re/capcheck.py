#!/usr/bin/env python3
"""capcheck.py - a capture must redraw exactly what the straight run draws (docs/re-renderer.md "Captures")

    python tools/re/capcheck.py STREAM.rast [--work DIR] [--keep]

A capture (gfx/capture.asm) is raster.asm's state, the display tables, the frame buffer and the copy
buffer at one moment, then the words after it.  This checks gfxview's writer and restore, with no
emulator: for STREAM (either .rast form: repipe's GE stores or getest -r's words) it runs

    gfxview STREAM -W s.bmp -F s.fb -q                 the straight run: the reference
    gfxview STREAM -C c0.rcap -K 0 -W ... -q           a capture from the start (its words are searched
                                                       below), which must not change the run's picture
    gfxview STREAM -C cm.rcap -K <half the records>    a capture from the middle of the stream itself
    gfxview c0.rcap -C cK.rcap -K K                    captures from c0's words at points chosen in them:
                                                       the middle, mid image span and mid texture download
                                                       (a restore, then a capture: both paths at once)

and draws every capture (gfxview CAP -W r.bmp -F r.fb -q), which must equal s.bmp and s.fb byte for
byte: the screen and every plane.  Mid span is the middle of the first run of Load Data (reg 0x49)
after an XY_Image (0x03); mid download the same after a texture download's start (0x05; raster.asm
.texstart).  A stream without one says so and skips it.  Exit 0: all the same; 1: a difference
(the files kept); 2: a tool failed.

The runs are drawings in this process (inproc.py: one Vulkan device, under the validation layer
with BREAK and sync, no window), at once as far as each waits on another's capture (--jobs of
them, default 4): the three from the stream, then each capture's redraw and the captures from c0's
words.  The frame buffers (63 MB each) stay in memory; a difference's are written out.

GPU rules (docs/re-renderer.md): the drawings are the GPU's; don't run this while an emulator is
live.
"""
import argparse, hashlib, mmap, os, re, shutil, struct, sys, threading, time
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inproc
from common import ROOT, sha_file
from inproc import Failed
H_WORDS, H_NWORDS = 128, 144

log_lock = threading.Lock()

def words(cap):
    """(mmap, offset of the first word record, count) of a capture's words"""
    f = open(cap, 'rb')
    m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    off = struct.unpack_from('<Q', m, H_WORDS)[0]
    return m, off, (len(m) - off) // 8

def first_rec(m, off, n, reg, start=0):
    """index of the first word record of register reg at or after start, or None.  A record's first
    word is 0x0D000000 | reg << 16 | bits 47:32: little-endian, bytes 2-3 are reg and 0x0D."""
    pat = re.compile(re.escape(bytes([reg, 0x0d])))
    pos = off + start * 8 + 2
    while True:
        mt = pat.search(m, pos)
        if not mt: return None
        p = mt.start() - 2
        if (p - off) % 8 == 0: return (p - off) // 8
        pos = mt.start() + 1

def mid_load(m, off, n, after_reg, other_reg):
    """the middle of the first run of Load Data that follows a word of after_reg with no word of
    other_reg between (an image span: after 0x03; a texture download: after 0x05)"""
    i = 0
    while True:
        i = first_rec(m, off, n, after_reg, i)
        if i is None: return None
        j = i + 1                                     # walk to the Load Data run (not too far)
        while j < n and j < i + 4096:
            w = struct.unpack_from('<I', m, off + j * 8)[0]
            if w >> 24 == 0x0d:
                r = (w >> 16) & 0xff
                if r == 0x49: break
                if r == other_reg or r == after_reg: j = n; break
            j += 1
        if j < n and j < i + 4096:
            k = j
            while k < n:
                w = struct.unpack_from('<I', m, off + k * 8)[0]
                if w >> 24 != 0x0d or (w >> 16) & 0xff != 0x49: break
                k += 1
            if k - j >= 8: return j + (k - j) // 2, k - j
        i += 1

def check(stream, work, keep=False, jobs=4):
    """The captures of stream checked (the module's description): (the report's lines, the exit
    status)."""
    name = os.path.splitext(os.path.basename(stream))[0]
    if name == 'trace': name = os.path.basename(os.path.dirname(os.path.abspath(stream)))
    w = os.path.join(work, name); os.makedirs(w, exist_ok=True)
    log = os.path.join(w, 'log.txt'); open(log, 'w').close()
    P = lambda f: os.path.join(w, f)
    def g(args):                                      # one run: its time
        t = time.time()
        r = inproc.view(['gfxview'] + args)
        with log_lock, open(log, 'a', encoding='utf-8') as f:
            f.write('$ %s\n' % ' '.join(r.args)); f.write(r.stdout + r.stderr)
        if r.returncode: raise Failed('gfxview failed (exit %x): see %s' % (r.returncode, log))
        return time.time() - t
    def drawn(args, tag):                             # a run whose frame counts: (time, (screen, planes))
        with inproc.frames(1) as (fb,):
            t = g(args + ['-W', P(tag + '.bmp'), '-F', str(fb), '-q'])
            got = sha_file(P(tag + '.bmp')), hashlib.sha256(fb.data()).hexdigest()
            if keep: fb.save(P(tag + '.fb'))
        return t, got
    def redraw(cap, tag): return drawn([cap], 'r' + tag)
    def capture(src, k, i):                           # a capture from c0's words at word k, drawn
        g([src, '-C', P('ck%d.rcap' % i), '-K', str(k), '-q'])
        return redraw(P('ck%d.rcap' % i), 'k%d' % i)
    n_in = os.path.getsize(stream) // 8
    rows = []                                         # (label, capture or None, future)
    try:
        with ThreadPoolExecutor(jobs) as ex:
            fs = ex.submit(drawn, [stream], 's')
            # from the start: also the run's own picture must be unchanged by capturing
            fa = ex.submit(drawn, [stream, '-C', P('c0.rcap'), '-K', '0'], 'a')
            fm = ex.submit(g, [stream, '-C', P('cm.rcap'), '-K', str(n_in // 2), '-q'])
            fa.result()
            rows.append(('K=0 (from the start)', P('c0.rcap'), ex.submit(redraw, P('c0.rcap'), '0')))
            rows.append(('K=%d (the stream\'s middle)' % (n_in // 2), P('cm.rcap'),
                         ex.submit(lambda: (fm.result(), redraw(P('cm.rcap'), 'm'))[1])))
            m, off, n = words(P('c0.rcap'))
            points = [('middle of the words', n // 2, None)]
            r = mid_load(m, off, n, 0x03, 0x05)
            points.append(('mid image span', r[0], r[1]) if r else ('mid image span', None, None))
            r = mid_load(m, off, n, 0x05, 0x03)
            points.append(('mid texture download', r[0], r[1]) if r else ('mid texture download', None, None))
            m.close()
            for i, (label, k, run) in enumerate(points):
                if k is None: rows.append((label, None, None)); continue
                rows.append(('word %d (%s%s)' % (k, label, ', a run of %d' % run if run else ''), P('ck%d.rcap' % i),
                             ex.submit(capture, P('c0.rcap'), k, i)))
            t, ref = fs.result()
            for f in [r[2] for r in rows if r[2]]: f.result()
    except Failed as x:
        return ['%s: %s' % (name, x)], 2
    lines = ['%s: straight run %.1f s' % (name, t)]
    same = fa.result()[1] == ref
    lines.append('  %-34s %s' % ('capturing leaves the run alone', 'same' if same else 'DIFFERS'))
    bad = not same
    for label, cap, f in rows:
        if f is None:
            lines.append('  %-34s none in this stream' % label); continue
        t, got = f.result()
        same = got == ref
        lines.append('  %-34s %s  (capture %.1f MB, redraw %.1f s)' % (label, 'same' if same else 'DIFFERS',
                     os.path.getsize(cap) / 1e6, t))
        bad += not same
    if bad and not keep: return check(stream, work, True, jobs)     # (again, every frame written out)
    if not keep: shutil.rmtree(w, ignore_errors=True)
    lines.append('%s: %s' % (name, 'all the same' if not bad else '%d DIFFER: kept in %s' % (bad, w)))
    return lines, 1 if bad else 0

def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('stream')
    ap.add_argument('--work', default=os.path.join(ROOT, 'build', 'run', 'capcheck'))
    ap.add_argument('--keep', action='store_true', help='keep the captures and pictures')
    ap.add_argument('--jobs', type=int, default=4, help='drawings at once')
    a = ap.parse_args()
    lines, status = check(a.stream, a.work, a.keep, jobs=a.jobs)
    print('\n'.join(lines))
    sys.exit(status)

if __name__ == '__main__':
    main()
