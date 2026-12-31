"""sizes.py [--keep]: the bytes each module has in build/b2r.exe, and what changed against docs/sizes.txt

build.ps1 runs it after it has linked the program.  docs/sizes.txt is the program as it is in main:
--keep writes it anew, for each commit to main that changes the program (docs/size.md "What a build says").
"""
import glob
import os
import sys
from collections import Counter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KEPT = os.path.join(ROOT, 'docs', 'sizes.txt')
B2R = os.path.join(ROOT, 'build', 'b2r')
SOURCES = sorted(p[:-4].replace('\\', '/') for p in glob.glob('*/*.asm', root_dir=ROOT))

sys.path.insert(0, os.path.join(ROOT, 'tools'))     # (python -I leaves the script's folder out)
from pdbsyms import Pdb


def module(path):
    """...\\build\\emu\\copy.obj -> host/copy, its source; for what isn't ours its own name"""
    folder, name = ('\\' + path.removesuffix('.obj')).split('\\')[-2:]
    return min((s for s in SOURCES if s.endswith('/' + name)), default=name,
               key=lambda s: not s.startswith(folder + '/'))        # (sys/ and ui/ both have a machine.asm)


now = Counter({'b2r.exe': os.path.getsize(B2R + '.exe')})
for path, section, flags, size in Pdb(B2R + '.pdb').pieces():
    # (not what begins as 0, which isn't in the file; nor the linker's own, with the PDB's path in it)
    if not flags & 0x80 and path != '* Linker *':
        now[module(path) + (' code' if section == 1 else ' data')] += size
if '--keep' in sys.argv:
    with open(KEPT, 'w', newline='\n') as f:
        f.writelines(f'{n:9,} {name}\n' for name, n in now.most_common())

change = Counter(now)
with open(KEPT) as f:
    change.subtract({name: int(n.replace(',', '')) for n, name in (row.strip().split(' ', 1) for row in f)})
print(f"b2r.exe: {now['b2r.exe']:,} bytes, {change.pop('b2r.exe'):+,} against docs/sizes.txt")
rows = sorted(((n, name) for name, n in change.items() if n), key=lambda row: -abs(row[0]))
for n, name in rows[:12]:
    print(f'{n:+9,} {name}, now {now[name]:,}')
if rows[12:]:
    print(f'{sum(n for n, _ in rows[12:]):+9,} in {len(rows) - 12} others')
