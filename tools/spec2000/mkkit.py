"""mkkit.py [OUTDIR] - the kits that krun.sh runs, from the guest's data disk (build/spec2k/spec2k.img) with the built
and validated programs on it: OUTDIR/kit_EXT.img for each build (EXT: ip25, ip19, mips1), a disk image with
  exe/NAME.EXT         the programs
  test/, train/NAME/   what a run finds in its directory (the disk's /kit, which setup.sh made)
  cmds/SIZE/NAME       SPEC's own commands for it (its run's speccmds.cmd) as a shell script
and 640 MB free for krun.sh's file system.  OUTDIR is build/spec2k unless given.  All of it is made from SPEC's
files: it stays in build/, which git ignores."""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
import xfs  # noqa: E402

DATA = os.path.join(ROOT, 'build', 'spec2k')
SIZES = 'test', 'train'
BUILDS = 'ip25', 'ip19', 'mips1'


def kind(inode):
    return inode['mode'] & xfs.S_IFMT


def script(speccmds):
    """speccmds.cmd -> a shell script: $X the programs' directory, $E their build."""
    out = []
    for line in speccmds.split('\n'):
        line = line.strip()
        if not line or line.startswith(('-C', '-u', '-r', '#')):
            continue
        way = {}
        while m := re.match(r'-([ioe]) (\S+)\s+(.*)$', line):
            way[m[1]] = m[2]
            line = m[3]
        prog, _, args = line.partition(' ')
        exe = prog.rsplit('/', 1)[-1].split('_base')[0]
        out.append(f'$X/{exe}.$E {args}{" <" + way["i"] if "i" in way else ""} '
                   f'>{way.get("o", "/dev/null")} 2>>{way.get("e", "/dev/null")}')
    return '\n'.join(out) + '\n'


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else DATA
    kit = os.path.join(out, 'kit')
    fs = xfs.Xfs(os.path.join(DATA, 'spec2k.img'))
    read = lambda path: fs.read(fs.lookup(path))

    def names(path):
        return [(n, i) for n, i in fs.readdir(fs.lookup(path)) if n not in ('.', '..')]

    def write(path, data):
        path = os.path.join(kit, path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'wb') as f:
            f.write(data)

    def copy(path, to):
        for name, number in names(path):
            inode = fs.inode(number)
            if kind(inode) == xfs.S_IFDIR:
                copy(f'{path}/{name}', f'{to}/{name}')
            elif kind(inode) == xfs.S_IFREG and (to.count('/') > 1 or not name.startswith(('speccmds.', 'compare.'))):
                write(f'{to}/{name}', fs.read(inode))     # (all but runspec's own; perlbmk has a lib/compare.pm)

    dirs = [f'/benchspec/{s}/{n}' for s in ('CINT2000', 'CFP2000') for n, _ in names('/benchspec/' + s) if n[0].isdigit() and '.' in n]
    for d in dirs:
        b = d.rsplit('.', 1)[1]
        runs = read(d + '/run/list').decode().split('\n')
        for size in SIZES:
            run = [r.split()[0] for r in runs if f'size={size} ' in r + ' ' and 'ext=ip25' in r][-1]
            write(f'cmds/{size}/{b}', script(read(f'{d}/run/{run}/speccmds.cmd').decode('latin-1')).encode())
            copy(f'/kit/{size}/{b}', f'{size}/{b}')
        for name, number in names(d + '/exe'):
            if '_base.' in name:
                data = bytearray(fs.read(fs.inode(number)))
                if name.endswith('.mips1'):
                    data[36] &= 0x0f                  # (the ELF header's flags: a MIPS II linker's word in a MIPS I program)
                write('exe/' + name.replace('_base', ''), data)
    exes = os.listdir(kit + '/exe')
    for e in BUILDS:
        mine = [x for x in exes if x.endswith('.' + e)]
        img = os.path.join(out, f'kit_{e}.img')
        subprocess.run([sys.executable, '-I', '-X', 'utf8', os.path.join(ROOT, 'tools', 'xferdisk.py'), img, '--free-mb', '640'] +
                       [f'exe/{x}={kit}/exe/{x}' for x in mine] + [f'{s}={kit}/{s}' for s in SIZES + ('cmds',)],
                       check=True, stdout=subprocess.DEVNULL)
        print(e, len(mine), 'programs,', os.path.getsize(img) >> 20, 'MiB')


if __name__ == '__main__':
    main()
