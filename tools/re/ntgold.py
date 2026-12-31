# ntgold.py TRACE OUT [--hle] [--model] [--keep] [--jobs N] [--gold DIR] [NAME...] -- SGI's newtoy gold
# tests against a live run's trace.  newtoy run as SGI's newtoy_crc runs it (newtoy -d
# /usr/diags/RE/param -f -c /usr/diags/RE/gold/CRC_1; build/re/hle/live/nt1.txt, nt2.txt) draws
# its ten param files' tests in alphabetical order (it lists its directory with ls) and saves each
# with lrectread, a row at a time: u.hi 87 = 0x501 (1281 wide), 1 (row), x 0, y, 0, 0x500 (its
# SaveImage).  This replays the trace once with a cut at each test's read of its first row (getest
# -c: venice JIT's GEs, or venice HLE with --hle; a cut is made just before the read's tag, so at
# its byte) into one draw (gfxview -F NAME.fb ... under the validation layer with BREAK and sync,
# through a pipe: tools/re/cutdraw.py), each test's frame written at its cut, and compares the bank
# the read takes (the last u.hi A2's word 7 before it, docs/re-hle.md "Readbacks") with SGI's image
# of the test (gold/CRC_1/NAME.img: a readback from a RealityEngine with one RM4, 1281 x 1025, from
# newtoy's window's origin).  --model draws with the reference model instead (rerast --cut), from
# the stream written to OUT/ntgold.rast; --keep writes and keeps that file for gfxview too.  Until
# 2026-12-02 each test was a replay and a stream of its own (getest -r), all of them kept.  The
# image's rows, the top first, are
# window rows 1024 down to 0.  SGI's window sat at screen y 0, so image row r was screen row
# 1024 - r, row 1024 wrapping to row 0 on the hardware.  Our sessions' 4Dwm puts the window at
# y -1.  So newtoy's drawing (x < 1023, its window) is compared by window rows: image row r against
# our raster row 1023 - r (image row 1024, our row -1, isn't compared).  The panel (x >= 1023, a
# window of its own at the same place on both screens) is compared by screen rows: image row r
# against our row (1024 - r) mod 1024.  Until 2026-12-02 the panel was compared as the drawing is,
# a row off, and from x 1024.  Image column c is raster column c (column 1280 isn't compared); a
# pixel's 8 bits are the 12-bit colour >> 4.  ci_mess_xor's read is in colour-index mode: each
# pixel is the 12-bit value in R and G, low byte first (the index in R, G 0, in its window; the
# panel's grey 128 reads 0x807, as R 7, G 8).  Each image is the test's own drawing under the
# PREVIOUS test's panel (newtoy draws its panel after the readback), so the two are counted apart.
# Writes OUT/NAME.png (SGI's | ours | where they differ, white where equal, redder the further) and
# prints, per test, the share of the drawing area's pixels equal, within 1, 4 and 16 steps of 255,
# and further.  (Written 2026-12-01 for the logic ops; nt1/ntcut.py was the HLE-only version of
# it.)
import os, sys, subprocess
from concurrent.futures import ProcessPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import ROOT, fb_words, png
import inproc, sgiimg, cutdraw

NAMES = ['afun_tex_cyl', 'ci_mess_xor', 'fat_tex_stip_line', 'fog_combo_mess', 'loop_fat_pnts', 'pat_grid',
         'round_pnts', 'tex_combo_2_afun', 'tex_loop_blnd_2', 'xor_mess']
PANEL_X = 1023                                  # the panel window's first column (newtoy's own window: 0-1022)

def gold_dir():
    """build/diag62's tree: this checkout's, else the main checkout's (worktrees share it)."""
    rel = os.path.join('build', 'diag62', 'usr', 'diags', 'RE', 'gold', 'CRC_1')
    if os.path.isdir(os.path.join(ROOT, rel)): return os.path.join(ROOT, rel)
    common = subprocess.run(['git', '-C', ROOT, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                            capture_output=True, text=True).stdout.strip()
    return os.path.join(os.path.dirname(common), rel)

def cuts_and_banks(trace):
    """The ten SaveImages' first-row reads (byte offsets) and each read's bank (A2 word 7)."""
    out = inproc.run(['tracescan', trace, '--tag', '0x187,0x1a2', '--words', '8']).check().stdout
    cuts, banks, a2 = [], [], 0
    for line in out.splitlines():
        t = line.split()
        if len(t) < 4 or t[1] != 'u.hi': continue
        if t[2] == 'a2' and len(t) >= 12: a2 = int(t[11], 16)
        elif t[2] == '87' and t[4:10] == ['00000501', '00000001', '00000000', '00000000', '00000000', '00000500']:
            cuts.append(int(t[0])); banks.append(a2)
    return cuts, banks

def compare(args):
    """(name, fb path, bank, gold path, png path) -> (name, drawing counts, panel counts)."""
    name, fb, bank, gpath, ppath = args
    w, h, F = fb_words(fb)
    gw, gh, G = sgiimg.read(gpath)[:3]
    ci = name.startswith('ci_')
    cnt = {'draw': [0] * 5, 'panel': [0] * 5}
    rows = []
    for r in range(1024):
        y = 1023 - r                            # the drawing: window rows (ours at y -1)
        yp = (1024 - r) & 1023                  # the panel: screen rows (SGI's window at y 0; its
        g = G[r]                                # row 1024 is row 0, the hardware's wrap)
        er, dr = bytearray(), bytearray()
        base = (y * w + (bank & 1) * 1280) * 4
        basep = (yp * w + (bank & 1) * 1280) * 4
        for x in range(1280):
            i = (base if x < PANEL_X else basep) + x * 4
            if ci: v = F[i] & 0xfff; e = (v & 0xff, v >> 8, 0)
            else: e = ((F[i] & 0xfff) >> 4, (F[i + 1] & 0xfff) >> 4, (F[i + 2] & 0xfff) >> 4)
            dd = max(abs(g[3 * x] - e[0]), abs(g[3 * x + 1] - e[1]), abs(g[3 * x + 2] - e[2]))
            cnt['draw' if x < PANEL_X else 'panel'][0 if dd == 0 else 1 if dd <= 1 else 2 if dd <= 4 else 3 if dd <= 16 else 4] += 1
            er += bytes(e)
            dr += b'\xff\xff\xff' if dd == 0 else bytes((255, max(0, 255 - 8 * dd), max(0, 255 - 8 * dd)))
        rows.append(bytes(g[:3 * 1280]) + b'\x80\x00\x00' * 4 + bytes(er) + b'\x80\x00\x00' * 4 + bytes(dr))
    png(ppath, 3 * 1280 + 8, len(rows), rows)
    return name, cnt['draw'], cnt['panel']

def main(argv):
    hle, model, keep = '--hle' in argv, '--model' in argv, '--keep' in argv
    jobs = int(argv[argv.index('--jobs') + 1]) if '--jobs' in argv else 5
    gold = argv[argv.index('--gold') + 1] if '--gold' in argv else gold_dir()
    rest = [a for i, a in enumerate(argv) if not a.startswith('--') and not (i and argv[i - 1] in ('--jobs', '--gold'))]
    trace, out, only = rest[0], rest[1], rest[2:]
    os.makedirs(out, exist_ok=True)
    cuts, banks = cuts_and_banks(trace)
    if len(cuts) != len(NAMES):
        sys.exit('ntgold: %d SaveImage reads in %s, not %d' % (len(cuts), trace, len(NAMES)))
    ks = [k for k in range(len(NAMES)) if not only or NAMES[k] in only]
    fbs = [os.path.join(out, NAMES[k] + '.fb') for k in ks]
    bytes_ = [cuts[k] for k in ks]
    rast = os.path.join(out, 'ntgold.rast')         # (--model's, and --keep's)
    try:
        if model:                                   # one replay, then the model's one draw: each
            used = cutdraw.replay(trace, rast, bytes_, hle)     # frame written at its cut
            inproc.run(['rerast', rast, '-'] + sum((['--cut', os.path.join(out, NAMES[k] + '_model.png'), fb]
                       for k, fb in zip(ks, fbs)), [])).check()
            if not keep: os.remove(rast)
        else:                                       # the replay into gfxview, through a pipe
            used = cutdraw.replay_draw(trace, bytes_, hle, fbs, bmp=False, rast=rast if keep else None)
    except cutdraw.Failed as e:                     # (the validation layer's log counts: inproc.py)
        sys.exit('ntgold: %s' % e)
    for i, (b, asked, note) in sorted(used.items()):   # (each at its read's own tag: no other byte)
        if b != asked or note: print('ntgold: cut %d at byte %d (asked %d)%s' % (i, b, asked, ', ' + note if note else ''))
    tasks = [(NAMES[k], fb, banks[k], os.path.join(gold, NAMES[k] + '.img'), os.path.join(out, NAMES[k] + '.png')) for k, fb in zip(ks, fbs)]
    with ProcessPoolExecutor(min(jobs, len(tasks))) as ex: res = list(ex.map(compare, tasks))
    print('%-18s %8s %8s %8s %8s %8s   %s' % ('test (x < 1023)', 'equal', '<=1', '<=4', '<=16', '>16', 'panel equal'))
    for name, dc, pc in res:
        n, pn = sum(dc), sum(pc)
        print('%-18s %7.2f%% %7.2f%% %7.2f%% %7.2f%% %7.2f%%   %6.2f%%' % (name, *(100.0 * v / n for v in dc), 100.0 * pc[0] / pn))
    for fb in fbs:
        os.remove(fb)
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
