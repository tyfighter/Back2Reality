"""
libcheck.py PROGRAM... - will these programs, built on IRIX 6.2 (tools/gltest/build.sh), run on the
4D/480's IRIX 5.3?  Their dynamic needs against 5.3's own libraries, the way rld takes them:

  - the instruction set: the R3000 runs MIPS I only (ELF e_flags' EF_MIPS_ARCH 0);
  - each needed DSO, and theirs, found in /usr/lib or /lib of the 4D/480's disks
    (build/re/irix_re_full_p0.img, root; build/re/usr_full_p0.img, /usr: tools/efs.py), symbolic
    links followed (the GL libraries are links into /var/arch/lib, which hold the 4D/480's
    RealityEngine's);
  - the interface version each was linked against (the MIPS .liblist) among those the DSO names
    (DT_MIPS_IVERSION);
  - each undefined symbol defined by one of them.  rld binds a function at its first call, so a
    missing function stops the program only if it is called (GLperf's extension paths that 5.3's
    libGLcore lacks are never called when the script doesn't ask for them); missing data stops it
    at the start.

Prints each program's problems; exit status 1 if a program can't start on IRIX 5.3.  The DSOs are
read once into build/gltest/lib53/ (tools/irixsw/elfcheck.py reads them).
"""
import os
import posixpath
import struct
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
sys.path.insert(0, os.path.join(ROOT, 'tools', 'irixsw'))
import efs
import elfcheck

ROOT_IMG = os.path.join(ROOT, 'build', 're', 'irix_re_full_p0.img')
USR_IMG = os.path.join(ROOT, 'build', 're', 'usr_full_p0.img')
CACHE = os.path.join(ROOT, 'build', 'gltest', 'lib53')
S_IFMT, S_IFLNK = 0o170000, 0o120000
STT = {0: 'notype', 1: 'data', 2: 'function'}


class Disks:
    """The 4D/480's IRIX 5.3 as one tree: /usr from its own disk, the rest from the root disk."""

    def __init__(self):
        self.root, self.usr = efs.Efs(ROOT_IMG), efs.Efs(USR_IMG)

    def fs_of(self, path):
        """(file system, its path) for an absolute guest path."""
        if path == '/usr' or path.startswith('/usr/'):
            return self.usr, path[4:] or '/'
        return self.root, path

    def read(self, path, depth=0):
        """The file at guest path `path`, symbolic links followed at every component (5.3's /var is
        a link to usr/var, and /usr/lib/libgl.so one to ../../var/arch/lib/libgl.so, itself a
        link); None if there is none."""
        parts = [c for c in path.split('/') if c]
        for i in range(1, len(parts) + 1):
            here = '/' + '/'.join(parts[:i])
            fs, p = self.fs_of(here)
            try:
                ino = fs.lookup(p)
            except KeyError:
                return None
            if fs.inode(ino)[0] & S_IFMT == S_IFLNK:
                if depth > 16:
                    return None
                target = fs.data(ino).decode('latin-1')
                if not target.startswith('/'):
                    target = posixpath.normpath(posixpath.join(posixpath.dirname(here), target))
                return self.read('/'.join([target] + parts[i:]), depth + 1)
        fs, p = self.fs_of('/' + '/'.join(parts))
        return fs.data(fs.lookup(p))


def dso(disks, name):
    """IRIX 5.3's DSO `name` (o32: /usr/lib, then /lib) as elfcheck.Elf, or None."""
    os.makedirs(CACHE, exist_ok=True)
    # (Windows' names ignore case, and IRIX has both libgl.so, IRIS GL, and libGL.so, OpenGL: each
    # capital is kept as _ and the letter)
    cached = os.path.join(CACHE, ''.join('_' + c if c.isupper() else c for c in name))
    if os.path.exists(cached):
        d = open(cached, 'rb').read()
    else:
        d = next((x for x in (disks.read('/usr/lib/' + name), disks.read('/lib/' + name)) if x), None)
        if d is None:
            return None
        open(cached, 'wb').write(d)
    return elfcheck.Elf(d)


def undefined_types(d):
    """{symbol: type} of a big-endian ELF32 file's undefined global dynamic symbols."""
    shoff, = struct.unpack_from('>I', d, 32)
    shentsize, shnum = struct.unpack_from('>HH', d, 46)
    secs = [struct.unpack_from('>IIIIIIIIII', d, shoff + i * shentsize) for i in range(shnum)]
    out = {}
    for _, typ, _, _, off, size, link, _, _, _ in secs:
        if typ != elfcheck.SHT_DYNSYM:
            continue
        stroff = secs[link][4]
        for k in range(1, size // 16):
            name, _, _, info, _, shndx = struct.unpack_from('>IIIBBH', d, off + k * 16)
            if name and shndx == 0 and info >> 4 == 1:
                e = d.find(b'\0', stroff + name)
                out[d[stroff + name:e].decode('latin-1')] = STT.get(info & 15, str(info & 15))
    return out


def check(disks, path):
    """(problems, fatal) for one program."""
    d = open(path, 'rb').read()
    prog = elfcheck.Elf(d)
    probs, fatal = [], False
    if prog.abi != 'o32' or prog.isa != 1:
        probs.append('%s MIPS %d: the R3000 runs o32 MIPS I' % (prog.abi, prog.isa))
        fatal = True
    have, seen, todo = set(), set(), [(n, prog) for n in prog.needed]
    while todo:
        need, user = todo.pop(0)
        if need in seen:
            continue
        seen.add(need)
        lib = dso(disks, need)
        if lib is None:
            probs.append('no %s on IRIX 5.3 (needed by %s)' % (need, 'the program' if user is prog else 'a DSO'))
            fatal = True
            continue
        want = user.versions.get(need)
        if want and lib.iversion and want not in lib.iversion:
            probs.append('%s is version %s on IRIX 5.3, linked against %s' % (need, ':'.join(lib.iversion), want))
            fatal = True
        have |= lib.defined
        todo += [(n, lib) for n in lib.needed]
    types = undefined_types(d)
    missing = sorted(s for s in prog.undefined - have if not s.startswith((
        '_DYNAMIC', '_gp_disp', '__start', '_fdata', '_ftext', '_end', '_etext', '_edata', '_rld_')))
    funcs = [s for s in missing if types.get(s) == 'function']
    other = [s for s in missing if types.get(s) != 'function']
    if funcs:
        probs.append('%d functions IRIX 5.3 lacks (fatal only if called): %s' % (len(funcs), ' '.join(funcs)))
    if other:
        probs.append('%d data symbols IRIX 5.3 lacks: %s' % (len(other), ' '.join(other)))
        fatal = True
    return probs, fatal, sorted(seen)


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    disks, bad = Disks(), 0
    for path in argv:
        probs, fatal, libs = check(disks, path)
        print('%s: %s (%s)' % (os.path.basename(path), 'will not start on IRIX 5.3' if fatal else 'starts on IRIX 5.3',
                               ', '.join(libs)))
        for p in probs:
            print('   ', p)
        bad += fatal
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
