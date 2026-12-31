"""
uprof_lines.py - fold an AMD uProf "--detail --disasm" CSV report into emulator source terms

    python tools/uprof_lines.py REPORT.csv [--top N] [--events] [--src DIR]

uProf attributes samples to functions, but the R3000 core's run loop is one function
(r3k_run): the stages and operation handlers are macro-expanded code behind NASM context-local
labels (%$name), which are not symbols.  NASM's line information still maps every address to its
source line, so this script sums each event per source line, and per *region*: the nearest label
line above it in that source file (`name:` or `%$name:` / `%%name:` at column 0), which names the
stage or handler, prefixed by the %macro it is in (STAGE_ALU, LOAD, ...), if any.

Prints the top regions and lines for each event column (the first one by default; --events for
all of them), with the share of that event's total.  Derived per-thousand-instruction (PTI) and
per-thousand-cycle (PTC) columns of the assess configs are turned back into counts (times the
line's RETIRED_INST or CYCLES_NOT_IN_HALT); pure ratios (CPI, %...) are left out.

uProf 5.3's report generator asserts on some source files (r3k.asm, in
gtString::lineNumberFromCharacterIndex) and then leaves their functions out of the detail
entirely; scripts/uprof.ps1 therefore reports with those files hidden.  uProf still gives every
address its file and line (from the PDB), marked "(SOURCE FILE NOT FOUND)" and without the text:
the mark is dropped here and the text read from the file.

The regions are found in the source files as they are when this runs, so a report of an older
build is folded against the sources it was built from: --src DIR reads the files under the
repository's root from DIR instead (`git archive COMMIT gfx sys | tar -x -C DIR`, say).
"""
import csv
import os
import re
import sys
from collections import defaultdict

LABEL = re.compile(r'^(%\$|%%|\.)?[A-Za-z_][A-Za-z0-9_.$@]*:')


SUFFIX = ' (SOURCE FILE NOT FOUND)'


def source_line(path, line, cache={}):
    if path not in cache:
        try:
            cache[path] = open(path, encoding='utf-8', errors='replace').read().splitlines()
        except OSError:
            cache[path] = []
    lines = cache[path]
    return lines[line - 1] if 0 < line <= len(lines) else ''


def regions_of(path, cache={}):
    """line number -> nearest label at or above it"""
    if path in cache:
        return cache[path]
    names = {}
    cur, mac = '(top)', ''
    try:
        for i, line in enumerate(open(path, encoding='utf-8', errors='replace'), 1):
            if line.startswith('%macro'):
                mac, cur = line.split()[1], '(start)'
            elif line.startswith('%endmacro'):
                mac, cur = '', '(top)'
            elif LABEL.match(line):
                cur = line.split(':')[0].strip()
            names[i] = (mac + ' ' if mac else '') + cur
    except OSError:
        pass
    cache[path] = names
    return names


def main(argv):
    top = 25
    if '--top' in argv:
        top = int(argv[argv.index('--top') + 1])
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__))).lower() + '\\'
    src = argv[argv.index('--src') + 1].replace('/', '\\').rstrip('\\') + '\\' if '--src' in argv else None

    def local(path):                                # (--src: the file the build was made from)
        if src and path.lower().startswith(root):
            return src + path[len(root):]
        return path
    rows = list(csv.reader(open(argv[0], encoding='utf-8', errors='replace')))
    # The detail is a section a function, each under its own header; a module without debug
    # information (ntdll, the driver) has one without the File and Line columns, left out here.
    hdr = None
    for i, r in enumerate(rows):
        if r and r[0] == 'Function' and 'Address' in r and 'File' in r:
            hdr, start = r, i + 1
            break
    if hdr is None:
        sys.exit('no "Function Detail Data" section (was the report made with --detail --disasm?)')
    evcols = list(range(hdr.index('CodeByte') + 1, len(hdr)))
    # uProf's assess configs report derived metrics: turn per-thousand-instruction (PTI) and
    # per-thousand-cycle (PTC) columns back into counts, drop the pure ratios (CPI, %...)
    ret = hdr.index('"RETIRED_INST"') if '"RETIRED_INST"' in hdr else hdr.index('RETIRED_INST') if 'RETIRED_INST' in hdr else None
    cyc = next((i for i, h in enumerate(hdr) if h.strip('"').startswith('CYCLES_NOT_IN_HALT')), None)
    scale = {}
    for c in evcols:
        h = hdr[c].strip('"')
        if h.endswith('(PTI)') and ret is not None:
            scale[c] = (ret, 1e-3)
        elif h.endswith('(PTC)') and cyc is not None:
            scale[c] = (cyc, 1e-3)
    evcols = [c for c in evcols if not (hdr[c].strip('"').startswith('%') or hdr[c].strip('"') == 'CPI')]
    if '--events' not in argv:
        evcols = evcols[:1]
    func, path, line = None, None, None
    by_line = [defaultdict(float) for _ in evcols]
    by_region = [defaultdict(float) for _ in evcols]
    in_src = True
    for r in rows[start:]:
        if r and r[0] == 'Function' and 'Address' in r:
            in_src = 'File' in r
            continue
        if not in_src or not r or len(r) < len(hdr):
            continue
        if r[0]:
            func = r[0]
            path = line = None
            continue
        if r[1]:
            path = r[1]
            if path.endswith(SUFFIX):
                path = path[:-len(SUFFIX)]
        if r[2]:
            line = int(r[2])
            text = r[3] if r[3] and not src else source_line(local(path), line)
            if path:
                reg = regions_of(local(path)).get(line, '?')
                for k, c in enumerate(evcols):
                    v = float(r[c] or 0)
                    if c in scale:                  # a PTI/PTC metric: back to a count
                        base, f = scale[c]
                        v *= float(r[base] or 0) * f
                    key = (path.split('\\')[-1], line, text.strip()[:60])
                    by_line[k][key] += v
                    by_region[k][(path.split('\\')[-1], reg)] += v
    for k, c in enumerate(evcols):
        tot = sum(by_line[k].values()) or 1
        print('== %s (total %.4g)' % (hdr[c], tot))
        print('-- regions')
        for (f, reg), v in sorted(by_region[k].items(), key=lambda x: -x[1])[:top]:
            print('%6.2f%%  %-14s %s' % (100 * v / tot, f, reg))
        print('-- lines')
        for (f, ln, s), v in sorted(by_line[k].items(), key=lambda x: -x[1])[:top]:
            print('%6.2f%%  %s:%-5d %s' % (100 * v / tot, f, ln, s))


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
    main(sys.argv[1:])
