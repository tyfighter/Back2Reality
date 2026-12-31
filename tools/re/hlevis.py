# hlevis.py NAME...: venice HLE's visible differences from the JIT (docs/re-hle.md "Fidelity"):
# per trace, hle/ref's run.sh frames (NAME_jit.fb against NAME_hle.fb; td_sf's are tdsf_*), both
# colour buffers: pixels differing at all, by one 8-bit display step or more (16 / 4095), by 64
# or more; colour-index pixels whose index differs; pixels RGB in one and colour index in the other.
#
#   python tools/re/hlevis.py wm1 xt5 ov3 ov5 ov2 ep4 click6 ideas1 bt2 shad62 shadow62 td_sf
import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import ROOT, fb_band, fb_words
R = os.path.join(ROOT, 'build', 're', 'hle', 'ref') + os.sep
print('%-9s %9s %9s %9s %8s %7s' % ('trace', 'any', '>=16', '>=64', 'index', 'rgb/ci'))
for name in sys.argv[1:]:
    j = 'tdsf' if name == 'td_sf' else name
    w, h, A = fb_words(R + j + '_jit.fb'); _, _, B = fb_words(R + j + '_hle.fb')
    bw = fb_band(w)                             # (the frame buffer's width)
    anyd = v16 = v64 = idx = mode = 0
    for y in range(h):
        for band in (0, 1):
            base = (y * w + band * bw) * 4
            for x in range(bw):
                i = base + x * 4
                if A[i:i + 4] == B[i:i + 4]: continue
                fa, fb = A[i + 3] & 1, B[i + 3] & 1
                if fa != fb: mode += 1; anyd += 1; continue
                if fa:
                    if (A[i] & 0xfff) != (B[i] & 0xfff): idx += 1; anyd += 1
                    continue
                d = max(abs((A[i + k] & 0xfff) - (B[i + k] & 0xfff)) for k in range(3))
                if d: anyd += 1
                if d >= 16: v16 += 1
                if d >= 64: v64 += 1
    print('%-9s %9d %9d %9d %8d %7d' % (name, anyd, v16, v64, idx, mode), flush=True)
