# fn.py <prefix> <name-or-hexaddr>...: print the .lst lines of the named functions.
import sys, re, bisect
sys.stdout.reconfigure(encoding="utf-8", errors="replace")
pre = sys.argv[1]
funcs = {}
for l in open(pre + ".funcs.txt"):
    a, b, n = l.split(None, 2); funcs[n.strip()] = (int(a, 16), int(b, 16))
want = []
for w in sys.argv[2:]:
    if w in funcs: want.append(funcs[w])
    else:
        a = int(w, 16); want.append(next(v for v in funcs.values() if v[0] <= a < v[1]))
rx = re.compile(r'^\S*?:([0-9A-Fa-f]{8})\s')
for a, b in want:
    on = False
    for l in open(pre + ".lst", encoding="latin-1"):
        m = rx.match(l)
        if m:
            ea = int(m.group(1), 16)
            on = a <= ea < b
            if ea >= b and on is False and ea > b + 0x1000: pass
        if on: sys.stdout.write(l)
