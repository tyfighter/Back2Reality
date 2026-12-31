"""spec_all_report.py TAG [BASE_TAG]: per-benchmark host times of scripts/spec_all.sh runs, side by side.

Host seconds per benchmark are the gaps between its stamp and the one before it
(build/run/drive_stamps_TAG.txt, written after each benchmark).  The guest's /bin/time "real" from
the summaries in build/run/drive_console_TAG.txt is guest seconds on this machine (devices on cycle
time): the same on any build when both ran the same work, so it is shown as a check.  ok=1:
the copy's output compared.  From the repository root."""
import re, sys

INT = '008.espresso 022.li 023.eqntott 026.compress 072.sc 085.gcc'.split()
FP = ('013.spice2g6 015.doduc 034.mdljdp2 039.wave5 047.tomcatv 048.ora 052.alvinn 056.ear '
      '077.mdljsp2 078.swm256 089.su2cor 090.hydro2d 093.nasa7 094.fpppp').split()
C89 = ('001.gcc1.35 008.espresso 013.spice2g6 015.doduc 020.nasa7 022.li 023.eqntott 030.matrix300 '
       '042.fpppp 047.tomcatv').split()
SUITES = (('CINT92', INT, 'SPEC92'), ('CFP92', FP, 'SPEC92'), ('CPU89', C89, 'CPU89'))
SUB = {'CINT92': '008.espresso 022.li 023.eqntott 026.compress'.split(),
       'CFP92': '047.tomcatv 052.alvinn 015.doduc'.split()}

def tsec(s):                                       # IRIX time(1): "1:23.45" or "23.45"
    v = 0.0
    for x in s.split(':'):
        v = v * 60 + float(x)
    return v

def load(tag):
    order, st = [], {}
    for l in open('build/run/drive_stamps_%s.txt' % tag):
        p = l.split()
        if len(p) >= 2:
            order.append((p[1], float(p[0])))
            st.setdefault(p[1], float(p[0]))
    host = {}
    prev = None
    for name, t in order:
        if prev is not None and '_' in name and name != 'spec-end':
            host[name] = t - prev
        if name == 'spec-start' or '_' in name:
            prev = t
    guest = {}
    suite = None
    txt = open('build/run/drive_console_%s.txt' % tag, errors='replace').read()
    for l in txt.splitlines():
        if l.startswith('==SPEC92'):
            suite = 'SPEC92'
        elif l.startswith('==CPU89'):
            suite = 'CPU89'
        m = re.match(r'(\d{3}\.\S+) copies=1 ok=(\d+) +real +([\d:.]+)', l.strip())
        if m and suite:
            guest[(suite, m.group(1))] = (tsec(m.group(3)), int(m.group(2)))
    return host, guest

tag = sys.argv[1]
base = sys.argv[2] if len(sys.argv) > 2 else None
nh, ng = load(tag)
oh, og = load(base) if base else ({}, {})
hdr = '| suite | benchmark | %s host s |' % tag + (' %s host s | speedup |' % base if base else '') + ' guest s | ok |'
print(hdr)
print('|' + '---|' * (hdr.count('|') - 1))
for suite, names, key in SUITES:
    tn = to = tg = 0.0
    for b in names:
        k = '%s_%s' % (suite, b)
        n, o = nh.get(k), oh.get(k)
        g = ng.get((key, b))
        go = og.get((key, b))
        tn += n or 0
        to += o or 0
        tg += g[0] if g else 0
        ok = ('%d' % g[1] if g else '-') + ('/%d' % go[1] if base and go else '')
        row = '| %s | %s | %s |' % (suite, b, '%.1f' % n if n else '-')
        if base:
            row += ' %s | %s |' % ('%.1f' % o if o else '-', '%.2fx' % (o / n) if n and o else '-')
        row += ' %s | %s |' % ('%.1f' % g[0] if g else '-', ok)
        print(row)
    row = '| **%s** | **total** | **%.1f** |' % (suite, tn)
    if base:
        row += ' **%.1f** | **%.2fx** |' % (to, to / tn if tn else 0)
    row += ' %.1f | |' % tg
    print(row)
for suite in ('CINT92', 'CFP92'):
    sn = sum(nh.get('%s_%s' % (suite, b), 0) for b in SUB[suite])
    so = sum(oh.get('%s_%s' % (suite, b), 0) for b in SUB[suite])
    print('the rate set\'s %s part (%s): %s %.1f s%s' % (suite, ' '.join(SUB[suite]), tag, sn,
          ', %s %.1f s' % (base, so) if base else ''))
if base:
    diff = [(k, ng[k][0], og[k][0]) for k in ng if k in og and abs(ng[k][0] - og[k][0]) > 0.02 * max(ng[k][0], 1)]
    print('guest seconds that differ by more than 2%% between the builds: %s' % (diff or 'none'))
