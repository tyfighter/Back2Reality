# rm5check.py -- an RM5's texture memory (2026-12-12; docs/re-raster.md "Texture memory and the RM
# type"): a texture placed where only an RM5 has memory draws as it does where an RM4 has it.
#
#   python tools/re/rm5check.py [NAME...] [--keep]
#
# Each probe (NAME, else PROBES below: tools/re/probes, hleprobe.py's) is moved: every texture place
# its commands give goes DELTA further into its bank, past the end of an RM4's (2^18 units of 2
# words): u.hi 5E's word 1, u.hi 5F's word 3 and u.hi 60's word 3 (the offsets added to the place's
# bank and offset), u.lo DA's word 9 and u.lo 6D's word 12 (0x3010's offset) and 6D's words 13-26 (the
# levels' 0x1011-0x101D and 0x101E, the detail texture's or the bicubic odd columns' offset).  Then
# through venice JIT and venice HLE, each replay drawn by gfxview (cutdraw.py), the frame buffer after
# the script:
#
#   rm5   the moved probe on an RM5 (getest GETEST_RMTYPE=5, gfxview --rmtype 5) leaves every plane
#         as the probe does on an RM4, pixel for pixel (check.compare);
#   rm4   the moved probe on an RM4 leaves something else: its places are past that memory, so the
#         check does reach it;
#
# and the reference model, rerast --rmtype 5, draws venice JIT's moved stream as rerast draws the
# probe's.  Everything runs in this process (inproc.py: under the validation layer with BREAK and
# sync, nothing drawn in a window).  Exit code 0 when every probe passes.  Work in
# build/run/rm5check/NAME/, removed unless --keep.  tools/re/regress.py runs it (rm5_check, "rm5
# places") quick: QUICK's probes whose traces are there, the RM4 runs through venice JIT alone.
import os, sys, shutil
from concurrent.futures import ThreadPoolExecutor

RE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, RE)
from common import ROOT, fb_read
sys.path.insert(0, os.path.join(ROOT, 'tools', 'gltest'))
import inproc, cutdraw, check, hleprobe, splice

WORK = os.path.join(ROOT, 'build', 'run', 'rm5check')
PROBES = ('tk1', 'tk2', 't3d', 'cx1', 'bc1')    # 16-bit and wider OpenGL texels, a 3D texture, colour
                                                # copies into texture memory, IRIS GL's bicubic
                                                # textures (the odd columns in the other bank)
QUICK = ('tk1', 't3d', 'cx1', 'bc1')            # (tk2's places are tk1's: other texel kinds)
DELTA = 0x60000                                 # (2-word units: the probes' places are below 0x36000)
UNIT = 0xfffff                                  # an offset's 20 bits

def moved(lines, delta=DELTA):
    """A probe script's lines with its texture places moved delta further into their banks."""
    def at(ws, i, keep=~UNIT):
        w = int(ws[i], 16)
        ws[i] = '%X' % ((w & keep & 0xffffffff) | ((w + delta) & UNIT))
    out = []
    for line in lines:
        body, sep, note = line.partition('#')
        ws = body.split()
        if not ws or ws[0] == 'mark':
            out.append(line); continue
        tag = int(ws[0], 16) & 0x3ff
        if tag == 0x15E and len(ws) > 2: at(ws, 2)              # (word k is ws[k + 1])
        elif tag in (0x15F, 0x160) and len(ws) > 4: at(ws, 4)
        elif tag == 0xDA and len(ws) > 10: at(ws, 10)
        elif tag == 0x6D and len(ws) > 27:
            for i in range(13, 28): at(ws, i)
        out.append(' '.join(ws) + (' #' + note if sep else '\n' if line.endswith('\n') else ''))
    return out

def spliced(e, out, lines, name):
    """hleprobe.spliced's, for the lines given: (the trace, (byte, the records' file), the byte they end at)."""
    trace = os.path.join(ROOT, e['trace'])
    at = hleprobe.where(trace, e['at'])
    ins = splice.records(lines)
    path = os.path.join(out, name + '.rec')
    with open(trace, 'rb') as f, open(path, 'wb') as o:
        f.seek(at)
        o.write(ins)
        o.write(f.read(8))                      # (the command it went in before: the last cut)
    return trace, (at, path), at + len(ins)

def run(e, keep, quick=False):
    name = e['name']
    out = os.path.join(WORK, name)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    os.makedirs(hleprobe.WORK, exist_ok=True)    # (hleprobe.where keeps the places it finds there)
    lines = open(os.path.join(hleprobe.PROBES, name + '.txt'), encoding='utf-8').readlines()
    mv = moved(lines)
    open(os.path.join(out, name + '_rm5.txt'), 'w', encoding='utf-8', newline='\n').write(''.join(mv))
    probe, moved_ = spliced(e, out, lines, name), spliced(e, out, mv, name + '_rm5')
    runs = [(m, s, t) for m in ('jit', 'hle') for s, t in (('probe', None), ('rm5', 5), ('rm4', None))
            if not (quick and m == 'hle' and s == 'rm4')]
    res, notes = {}, []
    with inproc.frames(len(runs)) as fbs:
        def draw(k):
            m, s, t = runs[k]
            trace, ins, end = probe if s == 'probe' else moved_
            cutdraw.replay_draw(trace, [end], m == 'hle', [fbs[k]], bmp=False, timeout=120, gw=False, splice=ins, rmt=t)
        with ThreadPoolExecutor(len(runs)) as ex: list(ex.map(draw, range(len(runs))))
        for i, (m, s, t) in enumerate(runs):
            if s == 'probe': continue
            base = runs.index((m, 'probe', None))
            cnt, box = check.compare(fbs[base], fbs[i], os.path.join(out, '%s_%s.png' % (m, s)))
            n = sum(cnt.values())
            res['%s %s' % (m, s)] = n
            if keep: fbs[i].save(os.path.join(out, '%s_%s.fb' % (m, s)))
            if (s == 'rm5') != (n == 0):
                notes.append('%s %s: %s' % (m, s, ', '.join('%s %d' % kv for kv in cnt.items() if kv[1]) or 'the same'))
    # the reference model on venice JIT's streams: the probe's on an RM4, the moved one's on an RM5
    def model(s):
        trace, ins, end = probe if s == 'probe' else moved_
        rast, fb = os.path.join(out, s + '.rast'), os.path.join(out, s + '.fb')
        cutdraw.replay(trace, rast, [end], False, gw=False, splice=ins, timeout=300, rmt=5 if s == 'rm5' else None)
        r = inproc.run(['rerast', rast, '-', fb] + (['--rmtype', '5'] if s == 'rm5' else []), timeout=300)
        if r.returncode: raise inproc.Failed('rerast (%s) exit %d: %s' % (s, r.returncode, (r.stdout + r.stderr)[-300:]))
        return fb_read(fb)
    with ThreadPoolExecutor(2) as ex: a, b = ex.map(model, ('probe', 'rm5'))
    same = a == b
    res['model rm5'] = 0 if same else 1
    if not same: notes.append('model rm5: rerast --rmtype 5 drew the moved stream differently')
    if not keep: shutil.rmtree(out, ignore_errors=True)
    return res, notes

def main(argv):
    keep = '--keep' in argv
    names = [a for a in argv if not a.startswith('--')] or list(PROBES)
    ents = {e['name']: e for e in hleprobe.read_list()}
    bad = 0
    for name in names:
        e = ents.get(name)
        if e is None or not os.path.exists(os.path.join(ROOT, e['trace'])):
            print('SKIP %-6s %s' % (name, 'no such probe' if e is None else 'no ' + e['trace'])); continue
        try: res, notes = run(e, keep)
        except inproc.Failed as x: res, notes = None, [str(x)]
        ok = res is not None and not notes
        bad += not ok
        print('%s %-6s %s%s' % ('PASS' if ok else 'FAIL', name, ', '.join('%s %d' % kv for kv in (res or {}).items()),
                                 ''.join('; ' + n for n in notes)))
    return 1 if bad else 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
