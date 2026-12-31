# check.py: venice HLE against venice JIT on a recorded run of the RealityEngine tests
# (docs/re-tests.md).
#
#   python tools/gltest/check.py TRACE OUT [--names RUN.txt] [--tag T] [--batch N] [--only K,K-L,...]
#                                [--jobs N] [--delta]
#   python tools/gltest/check.py --outputs A.txt B.txt
#
# The first form replays TRACE (a live run's -g trace, recorded through venice JIT: a trace recorded
# through venice HLE would test the HLE against itself) twice, through venice JIT's GEs and through
# venice HLE (getest -c into gfxview -F, in this process, under the validation layer with BREAK
# and sync: tools/re/cutdraw.py), with a cut at every finish (tracescan's tag T, default 0x172: u.hi 72, the
# finish both libraries send; ogl and igl finish once per test, GLperf twice: before a test, after
# its clear, and after it), and compares the two frames at each cut plane by plane (the planes of
# tools/re/fbcmp.py).  Counted apart: colour differences of 16/4095 or more in a channel (visible:
# the HLE's bar, docs/re-hle.md) and smaller ones, colour-index values, the colour-index flag, the
# popup planes, window IDs, the second buffer, depth, stencil, clip IDs, the accumulation buffer,
# the overlay's banks, the underlay (with its enable and clip IDs), the overlay display ID (with
# X's opaque-normal bits) and the alpha planes (either buffer, since 2026-12-06: alpha, 16/4095 or
# more as the colour's vis, and a<16, less).  --names labels the cuts in order with RUN.txt's T lines
# (the program's output in that run: ogl's and igl's tests; extra cuts, an exit's finish, are left
# unlabelled).
# The cuts go in batches of N (default 10, at most 32) a replay, their frames in memory: a frame is
# 63 MB.  --only K,... checks just those cuts (K-L a range).  --jobs N replays N batches at once
# (gt6's 739 GLperf cuts: 66 s with 8, 2026-12-05, as 8 processes).  --delta compares at each cut
# only the pixels that changed since the cut before, in either replay (as tools/re/hleprobe.py's
# frame probes do: compare's base), and adds the columns jit and hle, how many each replay changed:
# so a test is judged on what it drew, not on what earlier tests left (each cut's cut before is
# replayed too, for its base; cut 0 is compared whole).  A cut whose colour differs gets
# OUT/cutK.png: venice JIT | venice HLE | where they differ (white where equal, redder the further),
# the box around the differences in the first buffer.  Exit status 1 when a replay or a draw failed,
# or the validation layer logged anything.
#
# The second form compares two runs' outputs, test by test (T lines: what each test read back, as a
# CRC, and what it was answered): what the program itself saw differ.  A run through venice JIT
# against one through venice HLE, or two runs of the same mode (they should agree word for word).
import os, sys, struct
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
sys.path.insert(0, os.path.join(ROOT, 'tools', 're'))
import inproc, cutdraw
from common import fb_band, fb_diff, fb_read, png

KEYS = ('vis', '<16', 'index', 'ciflag', 'popup', 'wid', 'vis1', '<16_1', 'index1', 'depth', 'stencil', 'clipid',
        'accum', 'overlay', 'underlay', 'odid', 'alpha', 'a<16')  # (docs/re-tests.md "Checking": what each counts)

def finishes(trace, tag):
    """The byte offsets of TRACE's commands with tracescan's tag (e.g. 0x172: u.hi 72)."""
    t = int(tag, 16)
    kind, code = ('u.hi' if t & 0x100 else 'u.lo'), '%02x' % (t & 0xff)
    out = inproc.run(['tracescan', trace, '--tag', tag, '--words', '1']).check().stdout
    return [int(f[0]) for f in (l.split() for l in out.splitlines()) if len(f) >= 3 and f[1] == kind and f[2] == code]

def names(run):
    """RUN.txt's tests, in order (its "T NAME ..." lines)."""
    with open(run, encoding='utf-8', errors='replace') as f:
        return [l.split()[1] for l in f if l.startswith('T ') and len(l.split()) > 1]

def rgb8(p):
    """A first-buffer pixel (R, G, B, A) as 8-bit RGB: colour-index pixels as grey (the index's low
    byte)."""
    if p[3] & 1: v = p[0] & 0xff; return (v, v, v)
    return ((p[0] & 0xfff) >> 4, (p[1] & 0xfff) >> 4, (p[2] & 0xfff) >> 4)

def compare(a, b, ppath, base=None):
    """Two frame dumps (files, or inproc.py's Mems) -> ({plane: pixels that differ}, (buffer,) + box or
    None); ppath written when a buffer's differ beyond small colour differences.  base = (a0, b0):
    dumps of the same two replays cut just before the commands that a and b were cut after
    (tools/re/hleprobe.py): only the pixels those commands changed, in either, are compared, and cnt
    gets 'jit' and 'hle', how many each replay's commands changed."""
    w, h, A = fb_read(a)
    wb, hb, B = fb_read(b)
    if (w, h) != (wb, hb): raise ValueError('%s, %s: sizes differ' % (a, b))
    bw = fb_band(w)                             # (the frame buffer's width)
    where, jit, hle = fb_diff(A, B, (fb_read(base[0])[2], fb_read(base[1])[2]) if base else None)
    cnt = dict.fromkeys(KEYS, 0)
    if base: cnt['jit'], cnt['hle'] = jit, hle
    box = [None, None]                          # each buffer's differences beyond small colour ones
    pixel = struct.Struct('<4H').unpack_from
    for i in where:
        y, x = divmod(i, w)
        pa, pb = pixel(A, 8 * i), pixel(B, 8 * i)
        if x >= 5 * bw:                         # (the plane words: gfx/gfx.inc; word 0 in B)
            if pa[0] != pb[0]: cnt['overlay'] += 1
            if pa[1] != pb[1]: cnt['underlay'] += 1
            e = pa[2] ^ pb[2]
            if e & 0x3c07: cnt['odid'] += 1
            if e & 0xc0f8:                      # (the popup planes, the window ID: boxed in the
                if e & 0xc000: cnt['popup'] += 1    # first buffer)
                if e & 0xf8: cnt['wid'] += 1
                xb, b = x - 5 * bw, box[0]
                box[0] = (xb, y, xb, y) if b is None else (min(b[0], xb), min(b[1], y), max(b[2], xb), max(b[3], y))
            continue
        if x >= 3 * bw: cnt['accum'] += 1; continue
        if x >= 2 * bw:
            if pa[:2] != pb[:2]: cnt['depth'] += 1
            if pa[2] != pb[2]: cnt['stencil'] += 1
            if pa[3] != pb[3]: cnt['clipid'] += 1
            continue
        n = 1 if x >= bw else 0                 # (the buffer: either may be the one shown)
        s = '1' if n else ''
        fa, fb = pa[3], pb[3]
        seen = False                            # (beyond small colour differences: boxed)
        if (fa ^ fb) & 1:                       # (the models' own flag: the hardware has none, and a
            cnt['ciflag'] += 1                  # colour-index window shows either through its map,
            if (pa[0] & 0xfff) != (pb[0] & 0xfff):  # so the index, R's 12 bits, is compared)
                cnt['index' + s] += 1; seen = True
        elif fa & 1:
            if (pa[0] & 0xfff) != (pb[0] & 0xfff): cnt['index' + s] += 1; seen = True
        else:
            d = max(abs((pa[k] & 0xfff) - (pb[k] & 0xfff)) for k in range(3))
            if d >= 16: cnt['vis' + s] += 1; seen = True
            elif d: cnt[('<16_' if s else '<16') + s] += 1
        if (fa ^ fb) & 0xfff0:                  # (the alpha planes: not shown, not boxed; as the
            da = abs((fa >> 4) - (fb >> 4))     # colour, 16/4095 or more apart and less)
            cnt['alpha' if da >= 16 else 'a<16'] += 1
        if seen:
            xb, b = x - bw * n, box[n]
            box[n] = (xb, y, xb, y) if b is None else (min(b[0], xb), min(b[1], y), max(b[2], xb), max(b[3], y))
    n = 1 if box[1] and (not box[0] or cnt['vis1'] + cnt['index1'] > cnt['vis'] + cnt['index']) else 0
    if box[n]:                                  # venice JIT | venice HLE | the difference, top row first
        b = box[n]
        x0, y0 = max(0, b[0] - 4), max(0, b[1] - 4)
        x1, y1 = min(bw - 1, b[2] + 4, x0 + 639), min(h - 1, b[3] + 4, y0 + 511)
        out = []
        shown = {i // w for i in where}         # (the rows the commands drew differently: the
        for y in range(y1, y0 - 1, -1):         # others as venice JIT has them)
            ra, rh, rd = bytearray(), bytearray(), bytearray()
            for x in range(x0 + bw * n, x1 + 1 + bw * n):
                pa = pixel(A, 8 * (y * w + x))
                pb = pixel(B, 8 * (y * w + x)) if y in shown else pa
                ea, eb = rgb8(pa), rgb8(pb)
                ra += bytes(ea); rh += bytes(eb)
                d = max(abs(ea[k] - eb[k]) for k in range(3))
                rd += b'\xff\xff\xff' if d == 0 and not (pa[3] ^ pb[3]) & 1 else bytes((255, max(0, 230 - 8 * d), max(0, 230 - 8 * d)))
            gap = b'\x80\x00\x00' * 4
            out.append(bytes(ra) + gap + bytes(rh) + gap + bytes(rd))
        png(ppath, 3 * (x1 - x0 + 1) + 8, len(out), out)
        return cnt, (n,) + b
    return cnt, None

def frames(trace, out, run=None, tag='0x172', batch=10, only=None, delta=False, jobs=1):
    os.makedirs(out, exist_ok=True)
    cuts = finishes(trace, tag)
    labels = names(run) if run else []
    if not cuts: sys.exit('check: no %s commands in %s' % (tag, trace))
    if labels and len(labels) != len(cuts):
        print('check: %d cuts, %d tests in %s: %s' % (len(cuts), len(labels), run,
              'the last %d unlabelled' % (len(cuts) - len(labels)) if len(cuts) > len(labels) else 'labels run out'))
    ks = [k for k in range(len(cuts)) if only is None or k in only]
    batch = max(1, min(batch, 32))              # (with --delta's bases, gfxview's CUT_MAX -F a run)
    def check(part):
        """The cuts of part, in one replay of each -> (the lines about them, how many differ)"""
        need = sorted(set(part) | ({k - 1 for k in part if k} if delta else set()))
        lines, bad = [], 0
        with inproc.frames(2 * len(need)) as fbs:
            jit, hle = (dict(zip(need, f)) for f in (fbs[:len(need)], fbs[len(need):]))
            for m, f in (('jit', jit), ('hle', hle)):
                used = cutdraw.replay_draw(trace, [cuts[k] for k in need], m == 'hle', list(f.values()), bmp=False)
                for i, (b, asked, note) in sorted(used.items()):
                    if b != asked or note:
                        lines.append('check: %s cut %d at byte %d (asked %d)%s' % (m, need[i], b, asked, ', ' + note if note else ''))
            for k in part:
                base = (jit[k - 1], hle[k - 1]) if delta and k else None
                cnt, box = compare(jit[k], hle[k], os.path.join(out, 'cut%03d.png' % k), base)
                label = labels[k] if k < len(labels) else ''
                lines.append('%4d %10d %-20s' % (k, cuts[k], label[:20]) + ''.join(' %7d' % cnt[n] for n in KEYS)
                             + (' %7d %7d' % (cnt.get('jit', 0), cnt.get('hle', 0)) if delta else '')
                             + ('  buffer %d box %d,%d-%d,%d' % box if box else ''))
                bad += any(cnt[n] for n in KEYS if n not in ('<16', '<16_1', 'a<16', 'depth', 'ciflag'))
        return lines, bad
    print('%4s %10s %-20s' % ('cut', 'byte', 'test') + ''.join(' %7s' % k for k in KEYS)
          + (' %7s %7s' % ('jit', 'hle') if delta else ''))
    differ = 0
    parts = [ks[s:s + batch] for s in range(0, len(ks), batch)]
    with ThreadPoolExecutor(max(1, jobs)) as ex:
        for part, f in [(p, ex.submit(check, p)) for p in parts]:
            try: lines, bad = f.result()
            except inproc.Failed as x:
                ex.shutdown(cancel_futures=True)
                sys.exit('check: cuts %d-%d: %s' % (part[0], part[-1], x))
            differ += bad
            print('\n'.join(lines), flush=True)
    print('check: %d of %d cuts differ beyond small colour and depth differences' % (differ, len(ks)))
    return 0

def outputs(a, b):
    """Two runs' T lines compared test by test."""
    def tests(path):
        d, order, info = {}, [], []
        with open(path, encoding='utf-8', errors='replace') as f:
            for l in f:
                l = l.rstrip('\r\n')
                if l.startswith('T ') and len(l.split()) > 1:
                    n = l.split()[1]; d[n] = l.split()[2:]; order.append(n)
                elif l.startswith(('I ', 'S ', 'E ')): info.append(l)
        return d, order, info
    da, oa, ia = tests(a); db, ob, ib = tests(b)
    same = 0
    for n in oa + [n for n in ob if n not in da]:
        if n not in db: print('%-20s only in %s' % (n, a)); continue
        if n not in da: print('%-20s only in %s' % (n, b)); continue
        if da[n] == db[n]: same += 1; continue
        fa, fb = da[n], db[n]
        diff = [(i, fa[i] if i < len(fa) else '-', fb[i] if i < len(fb) else '-') for i in range(max(len(fa), len(fb)))
                if (fa[i] if i < len(fa) else None) != (fb[i] if i < len(fb) else None)]
        print('%-20s %d of %d fields differ: %s' % (n, len(diff), max(len(fa), len(fb)),
              '; '.join('%s | %s' % (x, y) for _, x, y in diff[:6]) + (' ...' if len(diff) > 6 else '')))
    for l in sorted(set(ia) ^ set(ib)): print('info differs: %s' % l[:160])
    print('check: %d of %d tests the same' % (same, len(set(oa) | set(ob))))
    return 0 if same == len(set(oa) | set(ob)) else 1

def cutset(spec):
    """--only's K,K-L,... -> the set of cuts"""
    ks = set()
    for t in spec.split(','):
        a, _, b = t.partition('-')
        ks.update(range(int(a), int(b) + 1) if b else (int(a),))
    return ks

def main(argv):
    if argv[:1] == ['--outputs']: return outputs(argv[1], argv[2])
    opt = lambda k, d=None: argv[argv.index(k) + 1] if k in argv else d
    rest = [a for i, a in enumerate(argv) if not a.startswith('--') and not (i and argv[i - 1].startswith('--'))]
    if len(rest) != 2: sys.exit(__doc__ or 'usage: check.py TRACE OUT [--names RUN.txt] [--tag T] [--batch N] [--only K,K-L,...] [--jobs N] [--delta]')
    only = cutset(opt('--only')) if opt('--only') else None
    return frames(rest[0], rest[1], opt('--names'), opt('--tag', '0x172'), int(opt('--batch', '10')), only,
                  '--delta' in argv, int(opt('--jobs', '1')))

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
