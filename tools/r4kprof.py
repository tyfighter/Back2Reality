"""
r4kprof.py - where an IP17's or IP19's -z profile time went (host/r4kprof.asm writes the file).

    python tools/r4kprof.py PROFILE --exe EXE [--top N] [--block PC] [--gsyms FILE ...]

EXE is the executable the run used (tools/drive.py runs a copy: build/run/b2r_TAG.exe,
with its .pdb beside it).  Each sample is the CPU thread's host rip, r13, r15 and the operation
id at r12 (0xff when r12 wasn't a record):
  - a rip in the JIT's memory is named by the block log (r4kjit.asm kj_log): the latest block
    made there before the sample, and in it the instruction whose code holds the rip.  Its guest
    pc is the block's pc + 4 * that instruction's index;
  - a rip in the executable is named by its PDB (DbgHelp: the symbol and the source line); r13
    is then the guest pc of the instruction the interpreter is running (in the run loop and the
    handlers; elsewhere it is whatever r13 held);
  - anything else (Windows) is "other", and since 2026-12-19 named by the routine of the executable that
    called.
Reports: the split, the host's hottest symbols and lines, the hottest blocks, the hottest guest
pcs (JIT and interpreter together), the interpreter's operations, and the instructions blocks
left to the interpreter (r4k_ctx_t.jit_exitop, by operation).  Since 2026-11-30 (the file's
version 2) each sample also has the host's TSC, so --window is by time, and the guest's EntryHi:
its ASID tells the guest's processes apart.  With a host thread per CPU each CPU's thread is
sampled while it isn't parked (2026-12-19), and a sample has the CPU's number: --cpu N takes one
CPU's, --asid one process's (IRIX 6.5 numbers the processes on each CPU by itself), --who lists
the CPUs' processes with their samples.  --block PC lists one block's instructions with their
samples.  --gsyms names guest pcs by function: files of "ADDR NAME" lines
(hex, e.g. nm -Bx output of /unix or a benchmark; other lines are skipped), a pc belonging to the
nearest symbol at or below it (low 32 bits compared).
"""
import argparse, bisect, collections, ctypes, os, re, struct, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def op_names():
    """Operation ids from r4k/r4k.inc's R4KOP list, in order."""
    names = []
    for line in open(os.path.join(ROOT, 'r4k', 'r4k.inc'), encoding='utf-8'):
        m = re.match(r'R4KOP\s+(\w+)', line)
        if m:
            names.append(m.group(1))
    return names


# the block ends' kinds in the log (r4kjit.asm kj_log, 2026-11-25)
ENDS = {0: '(none)', 1: 'in sequence', 2: 'after MTC0 Status: GO (until 2026-12-20)',
        3: 'a jump: GO', 4: 'a return: RET (t_end_ret)', 5: 'an exit (t_stub)',
        6: 'a call: pushed', 7: 'a call: pushed, back by GO (until 2026-12-19)',
        8: 'a JAL: direct', 9: 'a JAL: direct, back by GO (until 2026-12-19)',
        10: 'a J: direct', 11: "the kernel's JAL: direct",
        16: 'branch: both GOX (until 2026-12-19)',   # (16-19: the ends before the ways)
        17: 'branch: taken GOX, untaken chained', 18: 'branch: taken chained, untaken GOX',
        19: 'branch: both chained',
        32: 'branch: compared after its slot', 33: 'branch: its condition kept (r10b)',
        34: 'branch likely: taken', 35: 'branch: by rbx', 36: 'b: always taken',
        64: 'in a region: in sequence', 65: 'in a region: a branch',   # (r4kopt.asm ko_log, 2026-12-25)
        66: 'in a region: a likely branch', 67: 'in a region: a jump', 68: 'in a region: a call',
        69: 'in a region: a JALR', 70: 'in a region: a JR', 71: 'in a region: a J to another page',
        72: 'in a region: a call it has taken in', 73: 'in a region: its return',
        74: 'in a region: its return, compared', 75: 'in a region: a JALR it has taken in',
        80: "a region's stubs"}
STUBS = 80


def load(path):
    """The file's two versions (host/r4kprof.asm's header): 1, a 64-byte header and 32-byte
    samples; 2 (2026-11-30), a 128-byte header with the TSC at the start and its rate, and 48-byte
    samples with the TSC and the guest's EntryHi.  'samples' is (rip, r13, r15, op) either way;
    'tsc' and 'ehi' are the samples' TSCs and EntryHis (None for version 1)."""
    d = open(path, 'rb').read()
    magic, base, n, logb, jit0, jit1, period, rec = struct.unpack_from('<8sQQQQQQQ', d, 0)
    tsc = ehi = cpu = None
    tsc0 = tsc_hz = callers = 0
    code = b''
    if magic == b'R4KPROF1':
        off, rec = 64, 32
        samples = list(struct.iter_unpack('<QQQQ', d[off:off + n * 32]))
    elif magic == b'R4KPROF2' and rec == 48:
        tsc0, tsc_hz, callers, ncode = struct.unpack_from('<QQQQ', d, 64)
        code = d[len(d) - ncode:] if ncode else b''    # (FILE.jit: the JIT's memory, 2026-12-25)
        off = 128
        full = list(struct.iter_unpack('<6Q', d[off:off + n * 48]))
        samples = [s[:3] + (s[3] & 0xff,) for s in full]
        cpu = [s[3] >> 32 for s in full]
        tsc = [s[4] for s in full]
        ehi = [s[5] for s in full]
    else:
        sys.exit('%s: not an r4kprof file' % path)
    off += n * rec
    log = d[off:off + logb]
    off += logb
    exitop = struct.unpack_from('<256Q', d, off) if len(d) >= off + 2048 else (0,) * 256
    blocks = []                                    # (start, end, pc, pa, tick, ioff, ops, endoff)
    p = 0
    while p + 48 <= len(log):
        size, cnt = struct.unpack_from('<II', log, p)
        if size == 0:
            break
        start, end, pc, pa, tick = struct.unpack_from('<QQQQQ', log, p + 8)
        ioff = struct.unpack_from('<%dI' % cnt, log, p + 48)
        o = p + 48 + 4 * cnt                       # (each instruction's operation id: logs since
        ops = log[o:o + cnt] if size >= 48 + 5 * cnt else b''   # 2026-11-15)
        endoff = None                              # (where the block's end starts: 2026-11-25)
        kind = 0                                   # (which end: r4kjit.asm kj_log)
        if size >= 48 + 5 * cnt + 5:
            endoff, kind = struct.unpack_from('<IB', log, o + cnt)
            if endoff == 0xffffffff:
                endoff = None
        blocks.append((start, end, pc, pa, tick, ioff, ops, endoff, kind))
        p += size
    return dict(base=base, samples=samples, blocks=blocks, exitop=exitop, jit0=jit0,
                jit1=jit1 + 65536, period=period, tsc=tsc, ehi=ehi, tsc0=tsc0, tsc_hz=tsc_hz,
                cpu=cpu, callers=callers, code=code)


class Generations:
    """Blocks are bump-allocated; a flush starts again at the bottom.  A generation is a run of
    blocks at rising addresses; a sample is in the latest generation that began at or before it.
    The regions' stubs (2026-12-25) are allocated elsewhere: their generations are .cold's."""
    def __init__(self, blocks, cold=False):
        self.cold = None
        if not cold and any(b[8] == STUBS for b in blocks):
            self.cold = Generations([b for b in blocks if b[8] == STUBS], True)
            blocks = [b for b in blocks if b[8] != STUBS]
        self.gens = []                             # (first tick, [starts], [blocks])
        last = None
        for b in blocks:
            if last is None or b[0] < last[0]:
                self.gens.append((b[4], [], []))
            g = self.gens[-1]
            g[1].append(b[0])
            g[2].append(b)
            last = b
        self.ticks = [g[0] for g in self.gens]

    def find(self, rip, i):
        b = self.find1(rip, i)
        return b if b or not self.cold else self.cold.find1(rip, i)

    def find1(self, rip, i):
        k = bisect.bisect_right(self.ticks, i) - 1
        if k < 0:
            return None
        starts, bl = self.gens[k][1], self.gens[k][2]
        j = bisect.bisect_right(starts, rip) - 1
        if j < 0:
            return None
        b = bl[j]
        return b if b[0] <= rip < b[1] else None


class Syms:
    """Host symbols and lines through DbgHelp (the PDB beside the executable)."""
    class SYMBOL_INFO(ctypes.Structure):
        _fields_ = [('SizeOfStruct', ctypes.c_ulong), ('TypeIndex', ctypes.c_ulong),
                    ('Reserved', ctypes.c_ulonglong * 2), ('Index', ctypes.c_ulong),
                    ('Size', ctypes.c_ulong), ('ModBase', ctypes.c_ulonglong),
                    ('Flags', ctypes.c_ulong), ('Value', ctypes.c_ulonglong),
                    ('Address', ctypes.c_ulonglong), ('Register', ctypes.c_ulong),
                    ('Scope', ctypes.c_ulong), ('Tag', ctypes.c_ulong),
                    ('NameLen', ctypes.c_ulong), ('MaxNameLen', ctypes.c_ulong),
                    ('Name', ctypes.c_char * 512)]

    class LINE64(ctypes.Structure):
        _fields_ = [('SizeOfStruct', ctypes.c_ulong), ('Key', ctypes.c_void_p),
                    ('LineNumber', ctypes.c_ulong), ('FileName', ctypes.c_char_p),
                    ('Address', ctypes.c_ulonglong)]

    def __init__(self, exe, base):
        self.dh = ctypes.WinDLL('dbghelp')
        self.h = ctypes.c_void_p(0x5e5e)
        # UNDNAME | LOAD_LINES | IGNORE_CVREC: the PDB beside the executable, not the one the
        # executable names (build/b2r.pdb is the next build's by the time a run's copy in
        # build/run is read, and a GUID that doesn't match gave every sample '?': 2026-11-16)
        self.dh.SymSetOptions(0x2 | 0x10 | 0x80)
        self.dh.SymInitialize.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_bool]
        self.dh.SymInitialize(self.h, self.pdb_dir(exe).encode(), False)
        self.dh.SymLoadModuleEx.restype = ctypes.c_ulonglong
        self.dh.SymLoadModuleEx.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_char_p,
                                            ctypes.c_char_p, ctypes.c_ulonglong, ctypes.c_ulong,
                                            ctypes.c_void_p, ctypes.c_ulong]
        self.loaded = self.dh.SymLoadModuleEx(self.h, None, os.path.abspath(exe).encode(), None,
                                              base, 0, None, 0)
        self.dh.SymFromAddr.argtypes = [ctypes.c_void_p, ctypes.c_ulonglong,
                                        ctypes.POINTER(ctypes.c_ulonglong), ctypes.c_void_p]
        self.dh.SymGetLineFromAddr64.argtypes = [ctypes.c_void_p, ctypes.c_ulonglong,
                                                 ctypes.POINTER(ctypes.c_ulong), ctypes.c_void_p]
        self.size = os.path.getsize(exe) * 4       # (generous: the image is larger than the file)
        self.cache = {}

    @staticmethod
    def pdb_dir(exe):
        """A directory where DbgHelp finds the run's PDB under the name the executable records
        (its CodeView record: build/b2r.pdb).  drive.py's copy beside the executable is
        named after the run (build/run/b2r_TAG.pdb), and the recorded one is the next
        build's by then: it is copied to a temporary directory as the recorded name."""
        exe = os.path.abspath(exe)
        pdb = os.path.splitext(exe)[0] + '.pdb'
        d = open(exe, 'rb').read()
        k = d.find(b'RSDS')
        if k < 0 or not os.path.exists(pdb):
            return os.path.dirname(exe)
        cv = d[k + 24:d.index(b'\0', k + 24)].decode(errors='replace')
        import tempfile, shutil
        tmp = tempfile.mkdtemp(prefix='r4kprof_')
        shutil.copyfile(pdb, os.path.join(tmp, cv.replace(chr(92), '/').rsplit('/', 1)[-1]))
        return tmp

    def name(self, addr):
        if addr in self.cache:
            return self.cache[addr]
        si = self.SYMBOL_INFO()
        si.SizeOfStruct = 88
        si.MaxNameLen = 500
        disp = ctypes.c_ulonglong(0)
        sym = '?'
        if self.dh.SymFromAddr(self.h, addr, ctypes.byref(disp), ctypes.byref(si)):
            sym = si.Name.decode(errors='replace')
        ln = self.LINE64()
        ln.SizeOfStruct = ctypes.sizeof(self.LINE64)
        d32 = ctypes.c_ulong(0)
        where = ''
        if self.dh.SymGetLineFromAddr64(self.h, addr, ctypes.byref(d32), ctypes.byref(ln)):
            where = '%s:%d' % (os.path.basename(ln.FileName.decode(errors='replace')), ln.LineNumber)
        self.cache[addr] = (sym, where)
        return sym, where


_src = {}
def src_line(where):
    """The text of a source line (file:line, the file found under the repository)."""
    if not where:
        return ''
    f, l = where.rsplit(':', 1)
    if f not in _src:
        text = None
        for d in ('r4k', 'host', 'sys', 'gfx', 'r3k'):
            p = os.path.join(ROOT, d, f)
            if os.path.exists(p):
                text = open(p, encoding='utf-8', errors='replace').read().split('\n')
                break
        _src[f] = text
    t = _src[f]
    try:
        return t[int(l) - 1].strip()[:70] if t else ''
    except IndexError:
        return ''


def load_gsyms(paths):
    syms = []
    for path in paths or []:
        for l in open(path, encoding='utf-8', errors='replace'):
            f = l.split()
            if len(f) < 2:
                continue
            try:
                a = int(f[0], 16)
            except ValueError:
                continue
            syms.append((a & 0xffffffff, f[-1]))
    syms.sort()
    return [a for a, n in syms], [n for a, n in syms]


def gname(gs, pc):
    addrs, names = gs
    if not addrs:
        return None
    i = bisect.bisect_right(addrs, pc & 0xffffffff) - 1
    return names[i] if i >= 0 else None


def pct(a, b):
    return 100.0 * a / b if b else 0.0


def marks(a, P, S, G, GS):
    """--marks (2026-11-16): each benchmark's share of the run by where the samples were, between
    its BEG and END markers in a tools/specwatch.py file (host times; the profile's sample i is at
    about i x period from the emulator's start, which the specwatch header's time is close to)."""
    t0, beg, rows, t_all = None, {}, [], None
    for l in open(a.marks, encoding='utf-8'):
        f = l.split()
        if l.startswith('#') and ' at ' in l:
            t0 = float(l.rsplit(' at ', 1)[1])
        elif len(f) >= 3 and f[1] == 'BEG':
            beg[f[2]] = float(f[0])
        elif len(f) >= 3 and f[1] == 'END' and f[2] in beg:
            rows.append((f[2], beg[f[2]] - t0, float(f[0]) - t0))
        elif len(f) >= 2 and f[1] == 'ALL':
            t_all = float(f[0]) - t0
    # the samples' real spacing: the sampler's timer runs slower than PERIOD under load (2026-11-16:
    # 58 s of nominal samples over a 130 s run), so the run's own length (to the ALL marker; the
    # emulator stops just after it) over the number of samples
    per = P['period'] / 1e7
    if t_all:
        per = t_all / len(P['samples'])
        print('(a sample every %.0f us)' % (per * 1e6))
    print()
    print('== by benchmark (--marks): samples in the JIT / the executable / elsewhere; the top host')
    print('   symbols and guest functions')
    win = {}
    for name, w0, w1 in rows:
        i0, i1 = int(w0 / per), min(len(P['samples']), int(w1 / per))
        win[name] = (i0, i1)
        if a.bench:
            continue
        k = collections.Counter()
        hs = collections.Counter()
        gf = collections.Counter()
        for i in range(i0, i1):
            rip, r13, r15, op = P['samples'][i]
            if P['jit0'] <= rip < P['jit1']:
                k['jit'] += 1
                b = G.find(rip, i)
                if b is not None and GS[0]:
                    kk = max(0, bisect.bisect_right(b[5], rip - b[0]) - 1)
                    gf[gname(GS, b[2] + 4 * kk) or '?'] += 1
            elif P['base'] <= rip < P['base'] + S.size:
                k['exe'] += 1
                hs[S.name(rip)[0]] += 1
                if GS[0]:
                    gf[gname(GS, r13) or '?'] += 1
            else:
                k['other'] += 1
        t = i1 - i0
        print('  %-13s %6.1f s  jit %5.1f%%  exe %5.1f%%  other %4.1f%%   %s' % (
            name, w1 - w0, pct(k['jit'], t), pct(k['exe'], t), pct(k['other'], t),
            ', '.join('%s %.1f' % (s, pct(c, t)) for s, c in hs.most_common(5))))
        if GS[0]:
            print('  %13s guest: %s' % ('', ', '.join('%s %.1f' % (g, pct(c, t))
                                                       for g, c in gf.most_common(6))))
    return win


NDISASM = 'C:/bin/nasm/v3.02/ndisasm.exe'


def show_code(P, G, pick, n, want, names, opn, all_stubs):
    """--code: the n units - a region (r4k/r4kopt.asm) or a block of its own - with the most samples, their
    host code (as it was at the run's end: of what was still there) with each instruction's samples."""
    unit, first = {}, {}                           # (id(record) -> its unit's first record)
    cur = None
    for b in P['blocks']:
        if b[8] == STUBS:
            cur = b
        elif not 64 <= b[8] < STUBS:
            cur = None
        u = cur or b
        unit[id(b)] = u
        first.setdefault(id(u), []).append(b)
    hits = collections.defaultdict(collections.Counter)
    tot = collections.Counter()
    live = {id(b) for g in ([G] + ([G.cold] if G.cold else [])) if g.gens for b in g.gens[-1][2]}
    byid = {}
    for i in pick:
        rip = P['samples'][i][0]
        if P['jit0'] <= rip < P['jit1']:
            b = G.find(rip, i)
            if b:
                hits[id(b)][rip] += 1
                u = unit[id(b)]
                byid[id(u)] = u
                tot[id(u)] += 1
    total = len(pick)
    shown = 0
    for k, c in tot.most_common():
        u = byid[k]
        if want is not None and not any(b[2] & 0xffffffff == want & 0xffffffff for b in first[k]):
            continue
        if shown >= n:
            break
        shown += 1
        print('\n#### %6.2f%%  %s at pc %x (pa %09x), %d blocks, %d instructions%s' % (
            100.0 * c / max(1, total), 'region' if u[8] == STUBS else 'block', u[2], u[3],
            len(first[k]) - (u[8] == STUBS), sum(len(b[5]) for b in first[k] if b[8] != STUBS),
            '' if id(u) in live else '  (gone by the end of the run)'))
        if id(u) not in live:
            continue
        for b in sorted(first[k], key=lambda b: (b[8] == STUBS, b[0])):
            code = P['code'][b[0] - P['jit0']:b[1] - P['jit0']]
            t = subprocess.run([NDISASM, '-b64', '-o', hex(b[0]), '-'], input=code, capture_output=True)
            H = hits[id(b)]
            print('  ---- %s pc %x: %d samples, %d bytes, %s' % (
                'stubs' if b[8] == STUBS else 'block', b[2], sum(H.values()), len(code), ENDS.get(b[8], b[8])))
            marks = {} if b[8] == STUBS else {b[0] + o: j for j, o in reversed(list(enumerate(b[5])))}
            L = []
            for line in t.stdout.decode('latin1').splitlines():
                if re.match(r'[0-9A-F]{8,16}  ', line):
                    a, _, txt = line.split(None, 2)
                    L.append((int(a, 16), txt))
            L.append((b[1], ''))
            for (a, txt), (e, _) in zip(L, L[1:]):
                h = sum(H[x] for x in range(a, e))
                if a in marks and b[6]:
                    j = marks[a]
                    print('          %x %s' % ((b[2] + 4 * j) & 0xffffffff, opn(b[6][j])))
                if b[7] is not None and a == b[0] + b[7] and b[8] != STUBS:
                    print('          (end)')
                if b[8] != STUBS or all_stubs or h:
                    print('  %5s  %x  %s' % (h or '', a & 0xffffffff, txt))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('profile')
    ap.add_argument('--exe', required=True)
    ap.add_argument('--top', type=int, default=30)
    ap.add_argument('--block', help='list one block (its first pc, hex) instruction by instruction')
    ap.add_argument('--gsyms', nargs='*', help='guest symbol files ("ADDR NAME" lines)')
    ap.add_argument('--window', nargs=2, type=float, metavar=('FROM', 'TO'),
                    help='only the samples between these seconds of the run (by their TSC since '
                         'the profiler started; sample index x period in a version 1 file)')
    ap.add_argument('--now', nargs=2, type=lambda x: int(x, 0), metavar=('FROM', 'TO'),
                    help="only the samples whose guest cycle count (r15, the core's now) is in "
                         "[FROM, TO): tools/perf/report62.py -t prints a window's")
    ap.add_argument('--marks', help='a tools/specwatch.py file: a summary per benchmark first')
    ap.add_argument('--bench', help='with --marks: the reports for that benchmark only')
    ap.add_argument('--cpu', type=int, help="only this CPU's samples (a thread per CPU)")
    ap.add_argument('--asid', type=lambda x: int(x, 0), help="only the samples with this ASID")
    ap.add_argument('--who', action='store_true', help="list the CPUs' processes first (ASIDs)")
    ap.add_argument('--code', type=int, metavar='N', help='the N hottest regions or blocks: their host code, '
                    'each instruction with its samples (a profile written to a name in .jit)')
    ap.add_argument('--pc', type=lambda x: int(x, 16), help='with --code: only the units with a block at this pc')
    ap.add_argument('--stubs', action='store_true', help='with --code: all of the stubs, not only those with samples')
    a = ap.parse_args()
    GS = load_gsyms(a.gsyms)

    P = load(a.profile)
    ops = op_names()
    opn = lambda o: o if isinstance(o, str) else (ops[o] if o < len(ops) else
                                                  ('-' if o == 0xff else str(o)))
    S = Syms(a.exe, P['base'])
    G = Generations(P['blocks'])
    n = len(P['samples'])
    print('%d samples (%.0f s at %.0f us), %d blocks logged, module base %#x'
          % (n, n * P['period'] / 1e7, P['period'] / 10, len(P['blocks']), P['base']))
    if P['tsc'] and P['tsc_hz']:                  # (a non-empty list: there are samples)
        print('  by the TSC (%.3f GHz): %.1f s from the first sample to the last'
              % (P['tsc_hz'] / 1e9, (P['tsc'][-1] - P['tsc'][0]) / P['tsc_hz']))
    first, last = 0, n
    if a.marks:
        w = marks(a, P, S, G, GS)
        if a.bench:
            first, last = w[a.bench]
            print('%s: samples %d-%d' % (a.bench, first, last))
    if a.window and P['tsc'] and P['tsc_hz']:     # (2026-11-30) by the samples' TSCs
        secs = [(t - P['tsc0']) / P['tsc_hz'] for t in P['tsc']]
        first = bisect.bisect_left(secs, a.window[0])
        last = bisect.bisect_left(secs, a.window[1])
        print('window %.1f-%.1f s: samples %d-%d' % (a.window[0], a.window[1], first, last))
    elif a.window:                                # (2026-11-16) a part of the run: the samples are
        first = max(0, int(a.window[0] * 1e7 / P['period']))   # PERIOD apart, so index x period
        last = min(n, int(a.window[1] * 1e7 / P['period']))    # is (about) the time since the start
        print('window %.1f-%.1f s: samples %d-%d' % (a.window[0], a.window[1], first, last))
    if a.now:                                     # (2026-11-25) a part of the run by guest time: r15
        S_ = P['samples']                         # is the core's now in the JIT's blocks (elsewhere,
        J = [(i, S_[i][2]) for i in range(n)      # in Windows' waits say, anything): the edges are
             if P['jit0'] <= S_[i][0] < P['jit1']]   # the first block samples at or past each
        k0 = bisect.bisect_left([x for _, x in J], a.now[0])
        k1 = bisect.bisect_left([x for _, x in J], a.now[1])
        first = J[k0][0] if k0 < len(J) else n
        last = J[k1][0] if k1 < len(J) else n
        print('guest cycles %d-%d: samples %d-%d' % (a.now[0], a.now[1], first, last))

    kinds = collections.Counter()
    outside = collections.Counter()
    host_sym = collections.Counter()
    host_line = collections.Counter()
    blk = collections.Counter()
    blk_ins = collections.Counter()               # (block start, tick, index)
    guest = collections.Counter()                 # guest pc → samples
    guest_kind = collections.defaultdict(collections.Counter)
    interp_op = collections.Counter()
    jit_op = collections.Counter()                # the JIT's samples by the guest operation
    end_kind = collections.Counter()               # ... the block ends' by kind (2026-11-25)
    blkinfo = {}
    pick = range(first, last)
    if P['ehi'] and (a.who or a.cpu is not None or a.asid is not None):
        if a.who:
            w = collections.Counter((P['cpu'][i], P['ehi'][i] & 0xff) for i in pick)
            print('\n== the CPUs and ASIDs with the most samples')
            for (c, s), k in w.most_common(a.top):
                print('  %8d  CPU %2d  ASID %#04x' % (k, c, s))
        pick = [i for i in pick if (a.cpu is None or P['cpu'][i] == a.cpu)
                and (a.asid is None or P['ehi'][i] & 0xff == a.asid)]
    n = len(pick)
    if a.code:
        return show_code(P, G, pick, a.code, a.pc, ops, opn, a.stubs)
    for i in pick:
        rip, r13, r15, op = P['samples'][i]
        if P['jit0'] <= rip < P['jit1']:
            b = G.find(rip, i)
            if b is None:
                kinds['JIT (unlogged)'] += 1
                continue
            kinds['JIT'] += 1
            key = (b[0], b[4])
            blkinfo[key] = b
            blk[key] += 1
            off = rip - b[0]
            k = max(0, bisect.bisect_right(b[5], off) - 1)
            gpc = (b[2] + 4 * k) & 0xffffffffffffffff
            if off < b[5][0]:                      # (2026-11-25: t_enter, t_x64g, t_trinit,
                jit_op['(block entries)'] += 1     # the COP1 guard)
                blk_ins[key + ('entry',)] += 1
            elif b[7] is not None and off >= b[7]:
                jit_op['(block ends)'] += 1        # (t_end_*, t_stub: the chained jumps, GO)
                ek = ENDS.get(b[8], str(b[8]))
                if b[8] == 3 and len(b[6]) >= 2:   # (a jump's: which - the one before the slot)
                    ek += ' (%s)' % opn(b[6][-2])
                end_kind[ek] += 1
                blk_ins[key + ('end',)] += 1
            else:
                blk_ins[key + (k,)] += 1
                if b[6]:
                    jit_op[b[6][k]] += 1
            guest[gpc] += 1
            guest_kind[gpc]['jit'] += 1
        elif P['base'] <= rip < P['base'] + S.size:
            kinds['exe'] += 1
            sym, where = S.name(rip)
            host_sym[sym] += 1
            host_line[where] += 1
            guest[r13] += 1
            guest_kind[r13]['exe'] += 1
            if op != 0xff:
                interp_op[op] += 1
        else:
            kinds['other'] += 1
            if P['callers']:
                outside[S.name(r15)[0] if r15 else '?'] += 1

    print('\n== where the host thread was')
    for k, c in kinds.most_common():
        print('  %6.2f%%  %8d  %s' % (pct(c, n), c, k))

    print('\n== host symbols (the executable)')
    for s, c in host_sym.most_common(a.top):
        print('  %6.2f%%  %s' % (pct(c, n), s))
    if outside:
        print('\n== in Windows, called from')
        for s, c in outside.most_common(a.top):
            print('  %6.2f%%  %s' % (pct(c, n), s))
    print('\n== host lines')
    for w, c in host_line.most_common(a.top):
        print('  %6.2f%%  %-22s %s' % (pct(c, n), w, src_line(w)))

    print('\n== blocks (samples, first pc, pa, instructions)')
    for key, c in blk.most_common(a.top):
        b = blkinfo[key]
        print('  %6.2f%%  %016x  pa %09x  n %3d' % (pct(c, n), b[2], b[3], len(b[5])))

    print('\n== guest pcs (JIT + interpreter)')
    for pc, c in guest.most_common(a.top):
        gk = guest_kind[pc]
        print('  %6.2f%%  %016x  jit %d  exe %d  %s' % (pct(c, n), pc, gk['jit'], gk['exe'],
                                                      gname(GS, pc) or ''))
    if GS[0]:
        fn = collections.Counter()
        fk = collections.defaultdict(collections.Counter)
        for pc, c in guest.items():
            g = gname(GS, pc) or '?'
            fn[g] += c
            for k, v in guest_kind[pc].items():
                fk[g][k] += v
        print()
        print('== guest functions (--gsyms)')
        for g, c in fn.most_common(a.top):
            print('  %6.2f%%  %-40s jit %d  exe %d' % (pct(c, n), g, fk[g]['jit'], fk[g]['exe']))

    print('\n== the interpreter: operation at r12 (samples in the executable)')
    tot = sum(interp_op.values())
    for o, c in interp_op.most_common(a.top):
        print('  %6.2f%%  %s' % (pct(c, n), opn(o)))

    if jit_op:
        print('\n== the JIT: the guest operation whose code held the sample (block entries -')
        print('   t_enter, the guards - and block ends apart since 2026-11-25, when the log has them)')
        for o, c in jit_op.most_common(a.top):
            print('  %6.2f%%  %s' % (pct(c, n), opn(o)))
    if end_kind:
        print('\n== the block ends\' samples by kind (of all samples)')
        for o, c in end_kind.most_common():
            print('  %6.2f%%  %s' % (pct(c, n), o))

    print('\n== instructions blocks left to the interpreter (all, by operation)')
    ex = [(c, o) for o, c in enumerate(P['exitop']) if c]
    tot = sum(c for c, o in ex)
    for c, o in sorted(ex, reverse=True)[:a.top]:
        print('  %6.2f%%  %12d  %s' % (pct(c, tot), c, opn(o)))

    if a.block:
        want = int(a.block, 16)
        for key, b in blkinfo.items():
            if b[2] & 0xffffffff == want & 0xffffffff:
                print('\n== block %016x (pa %09x, %d instructions, made at sample %d): %d samples'
                      % (b[2], b[3], len(b[5]), b[4], blk[key]))
                print('        (entry)                     %d' % blk_ins[key + ('entry',)])
                for k in range(len(b[5])):              # (the operation too, 2026-11-25)
                    print('  %4d  %016x  +%5d  %-8s %d' % (k, b[2] + 4 * k, b[5][k],
                                                           opn(b[6][k]) if k < len(b[6]) else '?',
                                                           blk_ins[key + (k,)]))
                if b[7] is not None:
                    print('        (end)               +%5d  %d' % (b[7], blk_ins[key + ('end',)]))


if __name__ == '__main__':
    main()
