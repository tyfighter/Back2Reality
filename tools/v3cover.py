"""v3cover.py [--left] FILE.json EXE [ARGS...] - which of an executable's places with code for a CPU without AVX-512
(sys/hostcpu.inc V4 .. V4_ELSE .. V4_END; docs/host-cpu.md) a run reaches.

Runs EXE with B2R_CPU=v3 under cdb (Windows' debugging tools), with a one-time breakpoint at each place's second
piece, adds what was reached to FILE.json, by executable, and prints the counts.  Several runs into one file add up.
With --left: the names and source lines of the places that no run in FILE.json has reached (EXE isn't run)."""
import json
import os
import re
import struct
import subprocess
import sys
import tempfile

CDB = 'C:/Program Files (x86)/Windows Kits/10/Debuggers/x64/cdb.exe'


def places(exe):
    """The section .cpufx's records: (V4, the piece without AVX-512, V4_END), offsets from the image's start."""
    d = open(exe, 'rb').read()
    pe, = struct.unpack_from('<I', d, 0x3c)
    sections, = struct.unpack_from('<H', d, pe + 6)
    optional, = struct.unpack_from('<H', d, pe + 20)
    out = []
    for i in range(sections):
        o = pe + 24 + optional + 40 * i
        size, _, _, raw = struct.unpack_from('<IIII', d, o + 8)
        if d[o:o + 8].rstrip(b'\0') == b'.cpufx':
            k = 0
            while k + 12 <= size:
                rec = struct.unpack_from('<III', d, raw + k)
                if rec[0]:
                    out.append(rec)
                k += 12 if rec[0] else 4              # (between two modules' records: padding)
    return out


def cdb(exe, script, args=(), **env):
    with tempfile.NamedTemporaryFile('w', suffix='.cdb', delete=False) as f:
        f.write('\n'.join(script) + '\n')
    try:
        return subprocess.run([CDB, '-y', os.path.dirname(os.path.abspath(exe)), '-cf', f.name, exe, *args], capture_output=True,
                              env=dict(os.environ, **env), stdin=subprocess.DEVNULL, timeout=600).stdout.decode('latin-1').replace('\r', '')
    finally:
        os.remove(f.name)


def main():
    left = sys.argv[1] == '--left'
    file, exe, *args = sys.argv[1 + left:]
    mod, at = os.path.basename(exe)[:-4], places(exe)
    known = json.load(open(file)) if os.path.exists(file) else {}
    seen = set(known.get(mod, []))
    if left:
        gone = [a for a, _, _ in at if f'{a:x}' not in seen]
        t = cdb(exe, ['.lines -e', f'bu {mod}!main', 'g'] + [f'.echo AT {a:x}\nln {mod}+0x{a:x}' for a in gone] + ['q'])
        for m in re.finditer(r'^AT (\w+)\n(.*?)(?=^AT |\Z)', t, re.M | re.S):
            line = re.search(r'^(\S+\.(?:asm|inc))\((\d+)\)', m[2], re.M)
            name = re.search(r'\((\w+)`?(\w*)\)\s+(\S+)', m[2])
            print(m[1], f'{line[1].split(chr(92))[-1]}:{line[2]}' if line else '', name[3] if name else '')
        print(len(gone), 'of', len(at), 'left')
        return
    # (cpu_init writes over the pieces: the breakpoints come after it)
    t = cdb(exe, [f'bu {mod}!main', 'g', f'bp /1 {mod}!cpu_init "gu"', 'g'] +
            [f'bp /1 {mod}+0x{b:x} ".echo HIT {i}; gc"' for i, (_, b, _) in enumerate(at)] + ['g', 'q'], args, B2R_CPU='v3')
    hit = {f'{at[int(i)][0]:x}' for i in re.findall(r'^HIT (\d+)', t, re.M)}
    known[mod] = sorted(seen | hit)
    json.dump(known, open(file, 'w'))
    print(f'{mod}: {len(at)} places, {len(hit)} reached in this run, {len(known[mod])} so far')


if __name__ == '__main__':
    main()
