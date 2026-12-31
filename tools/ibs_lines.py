"""
ibs_lines.py - fold an AMD uProf IBS ("collect --config ibs", "report --detail --disasm") CSV
report into emulator source terms

    python tools/ibs_lines.py REPORT.csv [--top N] [--lines N]

IBS op sampling tags every Nth op, and the sample belongs to that op exactly (no skid), so per
source line and per region (the label above it, as tools/uprof_lines.py works it out):

    ops%        share of the sampled ops - where the work is, in throughput-bound code where
                the time goes
    br          branch ops sampled;  misp = the mispredicted ones (and their share of all)
    ldmiss      sampled loads that missed L1D, and their total miss latency in cycles
    t2r/op      average tag-to-retire cycles of the line's ops (latency, not throughput)

Then the lines with the most mispredicts and the most load miss latency.  Counts are samples:
multiply by the sampling interval (1000000 ops by default) for totals.
"""
import csv
import sys
from collections import defaultdict

sys.path.insert(0, __file__.rsplit('\\', 1)[0].rsplit('/', 1)[0])
import uprof_lines as U


def main(argv):
    top = int(argv[argv.index('--top') + 1]) if '--top' in argv else 40
    nlines = int(argv[argv.index('--lines') + 1]) if '--lines' in argv else 25
    rows = list(csv.reader(open(argv[0], encoding='utf-8', errors='replace')))
    for i, r in enumerate(rows):
        if r and r[0] == 'Function' and 'Address' in r:
            hdr, start = r, i + 1
            break
    else:
        sys.exit('no "Function Detail Data" section')
    c = {h: k for k, h in enumerate(hdr)}

    def f(r, name):
        try:
            return float(r[c[name]] or 0)
        except (KeyError, ValueError):
            return 0.0
    reg = defaultdict(lambda: [0.0] * 6)           # ops, br, misp, ldmiss, ldlat, t2r
    line = defaultdict(lambda: [0.0] * 6)
    path = None
    for r in rows[start:]:
        if not r or len(r) < len(hdr):
            continue
        if r[0]:
            path = None
            continue
        if r[1]:
            path = r[1][:-len(U.SUFFIX)] if r[1].endswith(U.SUFFIX) else r[1]
        if not (r[2] and path):
            continue
        ln = int(r[2])
        ops, br = f(r, 'IBS_ALL_OPS'), f(r, 'IBS_BR')
        v = [ops, br, br * f(r, 'IBS_BR_MISP_RATE_%') / 100,
             f(r, 'IBS_LOAD') * f(r, 'IBS_LD_L1_DC_MISS_RATE_%') / 100,
             f(r, 'IBS_LD_L1_DC_MISS_LAT'), f(r, 'IBS_TAG_TO_RETIRE_CYCLES')]
        name = path.split('\\')[-1].replace('.asm', '')
        rk = name + ' ' + U.regions_of(path).get(ln, '?')
        lk = (name, ln, (r[3] or U.source_line(path, ln)).strip()[:58])
        for k in range(6):
            reg[rk][k] += v[k]
            line[lk][k] += v[k]
    tot = [sum(a[k] for a in reg.values()) or 1 for k in range(6)]
    print('sampled ops %d, branches %d (%.2f%% mispredicted), load L1D misses %d'
          % (tot[0], tot[1], 100 * tot[2] / tot[1], tot[3]))
    print('%-40s %6s %7s %7s %7s %8s %6s' % ('region', 'ops%', 'br', 'misp', 'misp%', 'ldmiss', 't2r/op'))
    for k, a in sorted(reg.items(), key=lambda x: -x[1][0])[:top]:
        print('%-40s %6.2f %7d %7.0f %7.1f %8.0f %6.1f' % (k[:40], 100 * a[0] / tot[0], a[1], a[2],
              100 * a[2] / tot[2], a[3], a[5] / a[0] if a[0] else 0))
    print('\n-- lines by mispredicts (share of all)')
    for (n, ln, s), a in sorted(line.items(), key=lambda x: -x[1][2])[:nlines]:
        print('%6.1f%%  %5.1f%% of its %5d  %s:%-5d %s' % (100 * a[2] / tot[2], 100 * a[2] / a[1] if a[1] else 0,
              a[1], n, ln, s))
    print('\n-- lines by load miss latency (share of all)')
    for (n, ln, s), a in sorted(line.items(), key=lambda x: -x[1][4])[:nlines // 2]:
        print('%6.1f%%  %5.0f misses  %s:%-5d %s' % (100 * a[4] / tot[4], a[3], n, ln, s))


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    main(sys.argv[1:])
