"""kocorpus.py [r4000] [r10000] [r3000] [-v] - the test images on the JIT's second tier (r4k/r4kopt.asm;
docs/r4k.md "The second tier"), with a region made from every block (-K) instead of from the hot ones.

Two passes over each CPU's sets:
  exact   exact block ends, as r4kcorpus.sh and r3kcorpus.sh run them: every image has to pass.
  soft    -S: blocks end as in the emulator, and a region drops the registers that a program has no more use
          for.  Then an image whose interrupt comes at a certain cycle may end otherwise than the model says,
          without regions as well; so each set also runs without, and what fails only with them counts.
Modes: -K a region at every block; -Kf and no check of an address in it passes, so that each load and store
leaves its region; with -J3, -J5, -J7 regions are made later, when more of the code has run and is taken in;
-WN the CPU runs N cycles at a time, and between two runs a device writes a page of code.

The sets are those of tools/r4kcorpus.sh and tools/r3kcorpus.sh, which make them (run these first), and four
more kinds for the 64-bit CPUs, made here if they aren't there (test/r4k/fuzz4.py):
  loop_*   --loops: loops in loops
  graph_*  --graph: branches from every block to any other, and calls
  dying_*  --dying: registers that nobody reads any more behind a branch or a fault
  far_*    --far: code over up to eight pages, mapped ones that come and go among them

Prints the sets with a failure, or all with -v, and the totals.  The exit code is 1 with a failure.
Some 7 s for all three CPUs, a run for each (executable, mode, set), 14 at a time.  B2R_CPU=v3 in the
environment has it test the code for CPUs without AVX-512 (docs/host-cpu.md)."""
import concurrent.futures
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
JOBS = 14
SEEDS = range(1, 7)

# Failures with -S that aren't the regions': with soft ends the timer's interrupt comes at the next block's
# or region's entry, and these two images read or set the timer so close to it that the place decides.
KNOWN = {'fuzz10_cp0_1_33', 'fuzz4_cp0_3_38'}
# what the R3000's fast core leaves out (docs/fast-core.md "Testing")
NOT_FAST = {'dbe_cached', 'fetch_int', 'user_tlb', 'cache_miss_bit', 'isolate', 'isolate_uncached', 'load_delay',
            'parity', 'fpu_values', 't_fpu', 't_random'}


def kinds(cpu):
    """The four kinds of sets that are made here: {name: fuzz4.py's arguments}."""
    s = {}
    for i in (1, 2, 3):
        s[f'loop_s{i}'] = f'--loops --count 160 --seed {i} --jit-safe'
    s['loop_mem'] = '--loops --count 120 --seed 11 --jit-safe --profile mem'
    s['loop_fpu'] = '--loops --count 120 --seed 12 --jit-safe --chain --profile fpu'
    s['loop_ieee'] = '--loops --count 120 --seed 13 --ieee-safe --profile fpu'
    s['loop_mt'] = '--loops --count 120 --seed 14 --jit-safe --pairs --no-arrays --profile mix'
    for i in SEEDS:
        s[f'graph_s{i}'] = f'--graph --len 150 --count 80 --seed {i + 20} --jit-safe'
    s['graph_mem'] = '--graph --len 150 --count 100 --seed 31 --jit-safe --profile mem'
    s['graph_tlb'] = '--graph --len 150 --count 100 --seed 32 --jit-safe --profile tlb'
    s['graph_fpu'] = '--graph --len 150 --count 100 --seed 33 --jit-safe --chain --profile fpu'
    s['graph_ieee'] = '--graph --len 150 --count 100 --seed 34 --ieee-safe --profile fpu'
    s['graph_mt'] = '--graph --len 150 --count 100 --seed 35 --jit-safe --pairs --no-arrays --profile mix'
    for i in (1, 2, 3, 4):
        s[f'dying_s{i}'] = f'--dying --len 120 --count 60 --seed {i + 50} --jit-safe'
    for i in (1, 2):
        s[f'dying_tlb{i}'] = f'--dying --len 120 --count 60 --seed {i + 60} --jit-safe --profile tlb'
    s['dying_fpu'] = '--dying --len 120 --count 60 --seed 63 --jit-safe --chain --profile fpu'
    s['dying_ieee'] = '--dying --len 120 --count 60 --seed 64 --ieee-safe --profile fpu'
    for i in (1, 2):
        s[f'far_s{i}'] = f'--far --len 120 --count 60 --seed {i + 70} --jit-safe'
    for i in (1, 2, 3, 4):
        s[f'far_tlb{i}'] = f'--far --len 120 --count 60 --seed {i + 80} --jit-safe --profile tlb'
    s['far_tlbd'] = '--far --len 120 --count 60 --seed 85 --jit-safe --profile tlb --dying'
    s['far_mix'] = '--far --len 120 --count 60 --seed 86 --jit-safe --profile mix --dying'
    return {f'build/corpus/{cpu}/{n}': f'{a} --cpu {cpu}' for n, a in s.items()}


def make(d, args):
    os.makedirs(d, exist_ok=True)
    with open(d + '.log', 'w') as log:
        return subprocess.run([sys.executable, '-X', 'utf8', 'test/r4k/fuzz4.py', d] + args.split(), stdout=log, stderr=log).returncode


def plan64(cpu):
    """The runs of the R4000 or R10000: (executable, pass, mode, set)."""
    d = f'build/corpus/{cpu}/'
    if cpu == 'r4000':
        exe, t, j = 'build/r4ktest.exe', ['build/corpus/tests4'], [f'{d}j_s{i}' for i in SEEDS]
        j3 = j[:1]
    else:
        exe, t, j = 'build/r10ktest.exe', ['build/corpus/tests10', 'build/corpus/tests10r4'], [f'{d}j_s{i}' for i in SEEDS] + [d + 'noarr_cp0']
        j3 = j[:2] + j[-1:]
    chain, ieee, mt = [d + 'chain_fpu', d + 'chain_mix'], [d + 'ieee_fpu', d + 'ieee_mix'], [d + 'mt_mem', d + 'mt_mix', d + 'mt_tlb']
    new = list(kinds(cpu))
    kind = lambda *names: [x for x in new if x.rsplit('/', 1)[1].startswith(names)]
    is_ieee, is_mt, far = [x for x in new if x.endswith('_ieee')], [x for x in new if x.endswith('_mt')], kind('far_')
    plain = [x for x in new if x not in is_ieee and x not in is_mt and x not in far]
    runs = []

    def add(way, modes, sets):
        runs.extend((exe, way, m, s) for m in modes for s in sets)
    add('exact', ['-J -K'], t + j + chain)
    add('exact', ['-J3 -K'], t + j3 + chain)
    add('exact', ['-I -J -K'], t)
    add('exact', ['-J -K -W97', '-J3 -K -W311'], t + j3 + chain + kind('loop_', 'graph_s', 'dying_s'))
    add('exact', ['-M -J -K -W97'], mt + is_mt)
    add('exact', ['-J -Kf'], t + j + chain)
    add('exact', ['-I -J3 -Kf'], t + j3)
    add('exact', ['-F -J -K', '-F -J3 -K', '-F -J -Kf'], ieee + is_ieee)
    add('exact', ['-M -J -K', '-M -J3 -K', '-M -J -Kf'], t + mt + is_mt)
    add('exact', ['-J', '-J -K', '-J3 -K', '-I -J -K', '-J -Kf', '-I -J3 -Kf'], plain)
    add('exact', ['-J', '-J5 -K', '-I -J5 -K', '-J7 -K', '-J5 -Kf', '-J5 -K -W307'], far)
    add('soft', ['-J', '-J -K', '-J -Kf', '-I -J', '-I -J -K', '-I -J3 -Kf'], t + j + plain + chain)
    add('soft', ['-J', '-J5 -K', '-I -J', '-I -J5 -K', '-J7 -K', '-J5 -Kf'], far)
    add('soft', ['-F -J', '-F -J -K', '-F -J -Kf'], ieee + is_ieee)
    add('soft', ['-M -J', '-M -J -K', '-M -J -Kf'], mt + is_mt)
    return runs


def plan3():
    d = 'build/corpus/r3000/'
    js, jt, i, t = [f'{d}js{n}' for n in SEEDS], [f'{d}jt{n}' for n in (1, 2, 3)], [f'{d}i{n}' for n in (1, 2, 3)], ['build/tests']
    runs = []
    for exe in ('build/r3ktest.exe', 'build/r3ktest_rmw.exe'):
        def add(way, modes, sets):
            runs.extend((exe, way, m, s) for m in modes for s in sets)
        add('exact', ['-F -J -K', '-F -J -K -Q 7', '-F -J -Kf', '-F -J -K -W97'], js + jt + i)
        add('exact', ['-F -J -K -R', '-F -J -K -R -Q 9'], i)
        add('exact', ['-F -J -K', '-F -J -K -R', '-F -J -Kf'], t)
        add('soft', ['-F -J', '-F -J -K', '-F -J -Kf'], js + jt + i + t)
        add('soft', ['-F -R -J', '-F -R -J -K', '-F -R -J -Kf'], i + t)
    return runs


def one(run):
    """-> (passed, failed, the failures' names, regions made), or None: it crashed or hung."""
    exe, way, mode, d = run
    what = [d]
    if d == 'build/tests':
        what = [f'{d}/{f}' for f in sorted(os.listdir(d)) if f.endswith('.r3kt') and f[:-5] not in NOT_FAST]
    elif '-M' in mode and d.startswith('build/corpus/tests'):  # llsc.s4 has an SC without its LL (r4k.inc section 15)
        what = [f'{d}/{f}' for f in sorted(os.listdir(d)) if f.endswith('.r4kt') and f != 'llsc.r4kt']
    cmd = [os.path.join(ROOT, exe), '-q'] + (['-S'] if way == 'soft' else []) + mode.split() + what
    try:
        out = subprocess.run(cmd, capture_output=True, timeout=100).stdout.decode('latin-1').replace('\0', '')
    except subprocess.TimeoutExpired:
        return None
    m = re.search(r'(\d+) passed, (\d+) failed', out) or re.search(r'passed (\d+), failed (\d+)', out)
    if not m:
        return None
    names = {os.path.basename(x).split('.')[0] for x in re.findall(r'^FAIL:? +(\S+)', out, re.M)}
    k = re.search(r'(\d+) regions', out)
    return int(m[1]), int(m[2]), names, int(k[1]) if k else 0


def main():
    args = sys.argv[1:]
    cpus = [a for a in args if a in ('r4000', 'r10000', 'r3000')] or ['r4000', 'r10000', 'r3000']
    os.chdir(ROOT)
    with concurrent.futures.ThreadPoolExecutor(JOBS) as pool:
        todo = {d: a for c in cpus if c != 'r3000' for d, a in kinds(c).items() if not os.path.isdir(d)}
        for d, rc in zip(todo, pool.map(lambda x: make(*x), todo.items())):
            print('made' if not rc else 'FAILED to make', d)
        runs = [r for c in cpus for r in (plan3() if c == 'r3000' else plan64(c))]
        gone = sorted({r[3] for r in runs if not os.path.isdir(r[3])})
        if gone:
            sys.exit('not there: ' + ' '.join(gone) + '\nrun tools/r4kcorpus.sh, tools/r4kcorpus.sh build/r10ktest.exe and tools/r3kcorpus.sh first')
        res = dict(zip(runs, pool.map(one, runs)))
    bad = images = regions = 0
    for (exe, way, mode, d), r in res.items():
        label = f'{os.path.basename(exe)[:-4]:12} {way:5} {mode:18} {d}'
        if r is None:
            print(label, ': no result, it crashed or hung')
            bad += 1
            continue
        fails = r[2]
        images += r[0] + r[1]
        regions += r[3]
        if len(fails) != r[1]:
            print(label, f': {r[1]} failures, {len(fails)} names')
            bad += 1
        if way == 'soft':
            if '-K' not in mode:                  # what comes of soft ends alone
                continue
            base = res[exe, way, re.sub(r'-J\d+', '-J', re.sub(r' -Kf?', '', mode)), d]
            fails = fails - (base[2] if base else set()) - KNOWN
        bad += len(fails)
        if fails or '-v' in args:
            print(label, f': {len(fails)} failed', ' '.join(sorted(fails)[:8]))
    print(f'{len(runs)} runs, {images} images, {regions} regions: {bad} failed')
    sys.exit(bad > 0)


if __name__ == '__main__':
    main()
