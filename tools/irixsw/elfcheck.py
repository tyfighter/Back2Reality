"""
elfcheck.py - will these IRIX binaries run on that IRIX?  Their dynamic needs against its DSOs.

inst's rules say what a product may be installed over, not what its programs need from the
libraries: MIPSpro 7.4's C driver accepts any compiler_eoe from IRIX 6.2's on, yet it was built
on IRIX 6.5.  So the binaries themselves are asked, the way rld would:

  - DT_NEEDED and the MIPS .liblist (SHT_MIPS_LIBLIST): each needed DSO and the interface
    version it was linked against (Elf32_Lib: l_name, l_time_stamp, l_checksum, l_version,
    l_flags; the names are .dynstr offsets).  rld refuses a DSO whose DT_MIPS_IVERSION list
    (0x70000004, ':'-separated) doesn't name that version.
  - the undefined global symbols: each must be defined by one of the needed DSOs (or theirs).
  - the ABI, so the right library directory is searched: o32 /usr/lib, n32 /usr/lib32
    (e_flags EF_MIPS_ABI2 0x20), 64-bit /usr/lib64.

File data comes out of an image archive (.sw etc.) the way tools/re/idbx.py does it: the
destination path, then the data (a compress(1) stream of cmpsize bytes, or size raw bytes).
"""
import io
import os
import re
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media

SHT_DYNSYM, SHT_DYNAMIC, SHT_MIPS_LIBLIST = 11, 6, 0x70000000
DT_NEEDED, DT_STRTAB, DT_RPATH, DT_MIPS_IVERSION = 1, 5, 15, 0x70000004
ET_EXEC, ET_DYN = 2, 3
EF_MIPS_ABI2 = 0x20

class Elf:
    """The dynamic facts of one big-endian MIPS ELF file."""

    def __init__(self, d):
        if d[:4] != b'\x7fELF':
            raise ValueError('not ELF')
        self.is64 = d[4] == 2
        # e_type, e_machine, e_version, e_entry, e_phoff, e_shoff, e_flags, e_ehsize,
        # e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx
        (self.type, _, _, _, _, shoff, flags, _, _, _, shentsize, shnum, _) = \
            struct.unpack_from('>HHIQQQIHHHHHH' if self.is64 else '>HHIIIIIHHHHHH', d, 16)
        self.abi = '64' if self.is64 else ('n32' if flags & EF_MIPS_ABI2 else 'o32')
        self.isa = 1 + ((flags >> 28) & 0xf)           # EF_MIPS_ARCH: 0 mips1 ... 3 mips4
        secs = []
        for i in range(shnum):
            o = shoff + i * shentsize
            if self.is64:
                name, typ, _, _, off, size, link, info, _, entsize = struct.unpack_from('>IIQQQQIIQQ', d, o)
            else:
                name, typ, _, _, off, size, link, info, _, entsize = struct.unpack_from('>IIIIIIIIII', d, o)
            secs.append((typ, off, size, link, entsize))
        self.needed, self.versions, self.undefined, self.defined, self.iversion = [], {}, set(), set(), []
        self.rpath = []
        for typ, off, size, link, entsize in secs:
            strtab = secs[link] if link < len(secs) else None

            def s(i, st=strtab):
                e = d.find(b'\0', st[1] + i)
                return d[st[1] + i:e].decode('latin-1')
            if typ == SHT_DYNAMIC:
                fmt, n = ('>qQ', 16) if self.is64 else ('>iI', 8)
                for k in range(size // n):
                    tag, val = struct.unpack_from(fmt, d, off + k * n)
                    if tag == 0:
                        break
                    if tag == DT_NEEDED:
                        self.needed.append(s(val))
                    elif tag == DT_MIPS_IVERSION:
                        self.iversion = [v for v in s(val).split(':') if v]
                    elif tag == DT_RPATH:
                        self.rpath = [r.strip('/') + '/' for r in s(val).split(':') if r]
            elif typ == SHT_MIPS_LIBLIST:
                for k in range(size // 20):
                    name, _, _, ver, _ = struct.unpack_from('>IIIII', d, off + k * 20)
                    self.versions[s(name)] = s(ver)
            elif typ == SHT_DYNSYM:
                n = 24 if self.is64 else 16
                for k in range(1, size // n):
                    if self.is64:
                        name, info, _, shndx, _, _ = struct.unpack_from('>IBBHQQ', d, off + k * n)
                    else:
                        name, _, _, info, _, shndx = struct.unpack_from('>IIIBBH', d, off + k * n)
                    bind = info >> 4
                    if not name or bind not in (1, 2):           # GLOBAL, WEAK
                        continue
                    sym = s(name)
                    if shndx == 0:
                        if bind == 1:
                            self.undefined.add(sym)
                    else:
                        self.defined.add(sym)

def idb_files(idb_text, subsystems=None):
    """(path, subsystem, image, size, cmpsize) for the 'f' lines of an .idb."""
    out = []
    for line in idb_text.splitlines():
        f = line.split()
        if len(f) < 7 or f[0] != 'f':
            continue
        sub = next((x for x in f[6:] if x.count('.') == 2), None)
        if sub is None or (subsystems and sub not in subsystems):
            continue
        size = re.search(r' size\((\d+)\)', line)
        cmp_ = re.search(r'cmpsize\((\d+)\)', line)
        out.append((f[4], sub, sub.split('.')[1], int(size.group(1)) if size else 0,
                    int(cmp_.group(1)) if cmp_ else 0))
    return out

def idb_links(idb_text):
    """(path, subsystem, target path, mach expression or None) for the 'l' lines of an .idb:
    libraries are mostly reached through links (usr/lib32/libm.so -> mips3/libm.so where
    CPUARCH=R4000, mips4/libm.so for R5000 / R8000 / R10000)."""
    out = []
    for line in idb_text.splitlines():
        f = line.split()
        if len(f) < 7 or f[0] != 'l':
            continue
        sub = next((x for x in f[6:] if x.count('.') == 2), None)
        sym = re.search(r'symval\(([^)]*)\)', line)
        if sub is None or sym is None:
            continue
        mach = re.search(r'mach\(([^)]*)\)', line)
        target = sym.group(1)
        if not target.startswith('/'):
            target = os.path.normpath(os.path.join(os.path.dirname(f[4]), target)).replace('\\', '/')
        out.append((f[4], sub, target.lstrip('/'), mach.group(1) if mach else None))
    return out

def extract(image_bytes, path, size, cmpsize):
    """A file's data from an image archive (the bytes of NAME.sw etc.), or None."""
    key = path.encode()
    i = image_bytes.find(key)
    while i >= 0 and cmpsize and image_bytes[i + len(key):i + len(key) + 2] != b'\x1f\x9d':
        i = image_bytes.find(key, i + 1)
    if i < 0:
        return None
    j = i + len(key)
    if cmpsize:
        return media._decompress(io.BytesIO(image_bytes[j:j + cmpsize]), 'compress').read()
    return image_bytes[j:j + size]

LIBDIRS = {'o32': ('usr/lib/', 'lib/'), 'n32': ('usr/lib32/', 'lib32/', 'usr/lib32/internal/'),
           '64': ('usr/lib64/', 'lib64/', 'usr/lib64/internal/')}

def search_dirs(binary, path):
    """Where rld looks for what `binary` (installed at path) needs: its RPATH, the standard
    directories of its ABI, and its own directory (compiler plugins: wopt.so beside be.so in
    usr/lib32/cmplrs, which rld finds already loaded)."""
    own = path.rsplit('/', 1)[0] + '/' if '/' in path else ''
    return binary.rpath + list(LIBDIRS[binary.abi]) + [own]

def check(binary, dsos, max_isa=None, path='', siblings=frozenset()):
    """Problems running ELF `binary` (installed at path) with dsos ({path: Elf}) on a CPU of
    instruction set level max_isa (3 for an R4000 / R4400, 4 for R5000 / R8000 / R10000): a list
    of strings.  Files under a mips4/ directory are only ever used on a mips4 CPU.  siblings: the
    symbols the programs beside it define - a plugin DSO takes some from the program that loads
    it (cg.so's __Release_ID and lno.so's Rail come from be)."""
    probs = []
    if max_isa and binary.isa > max_isa and '/mips4/' not in path:
        probs.append('built for mips%d, the CPU runs mips%d' % (binary.isa, max_isa))
    have = set(siblings) if binary.type == ET_DYN else set()
    for need in binary.needed:
        dso = next((dsos[d + need] for d in search_dirs(binary, path) if d + need in dsos), None)
        if dso is None:
            probs.append('no %s (%s)' % (need, binary.abi))
            continue
        want = binary.versions.get(need)
        if want and dso.iversion and want not in dso.iversion:
            probs.append('%s is version %s, needs %s' % (need, ':'.join(dso.iversion), want))
        have |= dso.defined
    # (rld itself defines _rld_* - _rld_new_interface - and the linker the section symbols)
    missing = sorted(s for s in binary.undefined - have if not s.startswith((
        '_DYNAMIC', '_gp_disp', '__start', '_fdata', '_ftext', '_end', '_etext', '_edata', '_rld_')))
    if missing and binary.needed:
        probs.append('%d symbols no needed DSO defines: %s' % (len(missing), ', '.join(missing[:8])))
    return probs
