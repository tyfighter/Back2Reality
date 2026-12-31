# hlesweep.py TRACE OUT [--log LOG] [--at NAME=BYTE,...] [--hle] [--keep] [NAME...] -- venice HLE against
# venice JIT on a live run recorded with the JIT (b2r --jit -g TRACE): the trace replayed once
# through each pipe, both at once, with a cut at every shot (getest -c TRACE - BYTE,...,
# GETEST_HLE=1 for the HLE), each stream drawn as it comes by gfxview under the validation
# layer (BREAK and sync) through a pipe (tools/re/cutdraw.py: no file), which writes every cut's
# frame where the cut's 0x09 record is, and the frames compared as tools/re/hlevis.py compares
# them (docs/re-hle.md "Fidelity": both colour buffers;
# pixels differing at all, by 16 / 4095 or more, by 64 or more; colour-index pixels whose index
# differs; pixels RGB in one and colour index in the other).
#
# The cuts: the run's shots, from the emulator's log (LOG, default build/run/drive_log_TAG.txt, TAG the
# trace's folder's name, as tools/drive.py --tag TAG writes it):
# "b2r: shot PATH at trace byte N" (host/b2r.asm shot, since 2026-12-02), each named by its
# drive.py stamp when the script's "stamp NAME" came right before its "shot" (dm1.txt's do), else
# shot_nnn; or --at NAME=BYTE,... by hand.  NAME... keeps only those.  getest makes a cut just before
# the first tagged FIFO store at or after its byte (gfx/pipe.asm pipe_cut: the frame a replay
# stopped there ends on), so a shot's frame can be a few bytes on; the table's byte is the one used.
# A cut where the HLE's command in progress couldn't be ended as a stopped replay ends it (getest's
# "venice HLE's command ... in progress": never seen) is printed.  Writes OUT/NAME_jit.bmp and
# NAME_hle.bmp (gfxview -W: each screen as shown) and OUT/NAME_diff.png, where the two differ, colour
# buffer 0 over buffer 1 (white equal, grey under 16 / 4095, red 16 or more or another index, blue
# RGB in one and colour index in the other), and prints a table and the time taken.  Anything the
# validation layer logs ends the sweep (inproc.py).  --keep writes each stream to
# OUT/sweep_{jit,hle}.rast and draws it from there, kept.  --hle replays and draws only the HLE's
# side, comparing with the JIT's frames (OUT/NAME_jit.fb) from an earlier sweep: for HLE fixes,
# which don't change the JIT's.
# Written 2026-12-02 for dm1 (build/re/hle/live/dm1.txt: the demos the HLE was never checked on).
# Until later that day each cut was a replay and a draw of its own (getest -r, gfxview -F): dm1's ten
# took 2m15s and 5-6 GB of stream a cut.  Then one replay per pipe to a file and one draw of it, the
# GEs on one thread: 38.6 s (--hle 16.8 s); the GEs on threads of their own (getest's GETEST_GW)
# and the draws at once: 25.8 s; through pipes: 17.6 s (--hle 12.1 s), and no 8.4 GB of streams.
import os, sys, re, time
from concurrent.futures import ThreadPoolExecutor, ProcessPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cutdraw
from common import ROOT, fb_band, fb_words, png

def shots(log, script):
    """[(name, byte)] from the log's shot lines, named by the script's stamps."""
    names = {}
    if script and os.path.exists(script):
        last = None
        for line in open(script, encoding='utf-8', errors='replace'):
            t = line.split()
            if not t: continue
            if t[0] == 'stamp' and len(t) > 1: last = t[1]
            elif t[0] == 'shot' and len(t) > 1:
                if last: names[int(t[1])] = last
                last = None
    out = []
    for line in open(log, encoding='utf-8', errors='replace'):
        m = re.search(r'(?:b2r|veduta|insane): shot (\S+) at trace byte (\d+)', line)
        if not m: continue
        n = int(re.search(r'_(\d{3})\.[^.]*$', m.group(1)).group(1))
        out.append((names.get(n, 'shot_%03d' % n), int(m.group(2))))
    return out

def compare(job):
    """(name, jit fb, hle fb, out) -> counts per buffer (any, >=16, >=64, index, mode) and
    OUT/NAME_diff.png: buffer 0 over buffer 1, rows top first, white where equal (a row whose words
    are equal skipped whole)."""
    name, jfb, hfb, out = job
    w, h, A = fb_words(jfb); _, _, B = fb_words(hfb)
    bw = fb_band(w)                             # (the frame buffer's width)
    counts = []
    white = bytes([255]) * (3 * bw)
    img = [None] * (2 * h)
    for band in (0, 1):
        anyd = v16 = v64 = idx = mode = 0
        for y in range(h):
            base = (y * w + band * bw) * 4
            if A[base:base + 4 * bw] == B[base:base + 4 * bw]:
                img[band * h + (h - 1 - y)] = white; continue
            row = bytearray(white)
            for x in range(bw):
                i = base + x * 4
                if A[i:i + 4] == B[i:i + 4]: continue
                fa, fb_ = A[i + 3] & 1, B[i + 3] & 1
                dpx = None
                if fa != fb_: mode += 1; anyd += 1; dpx = (0, 0, 255)
                elif fa:
                    if (A[i] & 0xfff) != (B[i] & 0xfff): idx += 1; anyd += 1; dpx = (255, 0, 0)
                else:
                    d = max(abs((A[i + k] & 0xfff) - (B[i + k] & 0xfff)) for k in range(3))
                    if d: anyd += 1; dpx = (200, 200, 200)
                    if d >= 16: v16 += 1; dpx = (255, 0, 0)
                    if d >= 64: v64 += 1
                if dpx: row[3 * x:3 * x + 3] = bytes(dpx)
            img[band * h + (h - 1 - y)] = bytes(row)
        counts.append((anyd, v16, v64, idx, mode))
    png(os.path.join(out, name + '_diff.png'), bw, 2 * h, img)
    return counts

def main():
    a = sys.argv[1:]
    def opt(k, d=None):
        if k in a: i = a.index(k); v = a[i + 1]; del a[i:i + 2]; return v
        return d
    def flag(k):
        if k in a: a.remove(k); return True
        return False
    log, at = opt('--log'), opt('--at')
    opt('--jobs')                                   # (until 2026-12-02: getests at once; there are two now)
    hle_only, keep_rast = flag('--hle'), flag('--keep')
    if len(a) < 2: sys.exit('usage: hlesweep.py TRACE OUT [--log LOG] [--at NAME=BYTE,...] [--hle] [--keep] [NAME...]')
    trace, out, keep = os.path.abspath(a[0]), os.path.abspath(a[1]), a[2:]
    os.makedirs(out, exist_ok=True)
    if at:
        cuts = [(k, int(v)) for k, v in (p.split('=') for p in at.split(','))]
    else:
        d = os.path.dirname(trace)
        tag = os.path.basename(d)
        log = log or os.path.join(ROOT, 'build', 'run', 'drive_log_%s.txt' % tag)
        cuts = shots(log, os.path.join(os.path.dirname(d), tag + '.txt'))
    if keep: cuts = [c for c in cuts if c[0] in keep]
    if not cuts: sys.exit('hlesweep: no cuts (no "b2r: shot ... at trace byte" lines in %s?)' % log)
    cuts.sort(key=lambda c: c[1])                   # (getest -c takes them ascending)
    names, bytes_ = [n for n, b in cuts], [b for n, b in cuts]
    modes = ('hle',) if hle_only else ('jit', 'hle')
    if hle_only:
        missing = [n for n in names if not os.path.exists(os.path.join(out, n + '_jit.fb'))]
        if missing: sys.exit("hlesweep: --hle needs the JIT's frames from an earlier sweep: no %s_jit.fb" % missing[0])
    def pipe(m):                                    # (a pipe's replay into its draw)
        return cutdraw.replay_draw(trace, bytes_, m == 'hle', [os.path.join(out, '%s_%s.fb' % (n, m)) for n in names],
                                   rast=os.path.join(out, 'sweep_%s.rast' % m) if keep_rast else None)
    t0 = time.perf_counter()
    try:
        with ThreadPoolExecutor(len(modes)) as ex: used = dict(zip(modes, ex.map(pipe, modes)))
    except cutdraw.Failed as e:
        sys.exit('hlesweep: %s' % e)
    td = time.perf_counter()
    if not hle_only and [u[0] for u in used['jit'].values()] != [u[0] for u in used['hle'].values()]:
        print('hlesweep: the pipes cut at different bytes (getest -c): %s / %s' % (used['jit'], used['hle']))
    jobs = [(n, os.path.join(out, n + '_jit.fb'), os.path.join(out, n + '_hle.fb'), out) for n in names]
    with ProcessPoolExecutor(min(6, len(jobs))) as ex: res = list(ex.map(compare, jobs))
    t1 = time.perf_counter()
    print('%-12s %12s | %-34s | %-34s' % ('cut', 'byte', 'buffer 0: any >=16 >=64 idx mode', 'buffer 1: any >=16 >=64 idx mode'))
    for k, (n, c) in enumerate(zip(names, res)):
        b, _, note = used['hle'][k]
        print('%-12s %12d | %6d %6d %6d %6d %6d | %6d %6d %6d %6d %6d%s' % ((n, b) + c[0] + c[1] + (('   (asked %d)' % bytes_[k]) if b != bytes_[k] else '',)), flush=True)
        if note: print('  %s: %s' % (n, note))
    print('hlesweep: %.1f s (replays and draws %.1f s, compares %.1f s)' % (t1 - t0, td - t0, t1 - td))
    return 0

if __name__ == '__main__':
    sys.exit(main())
