"""mktree.py ARCHIVE OUT.tar - SPEC CPU2000's tree for the guest, from cpu2000-1.3.tar.gz: without the documents, the
tools' sources and the other systems' tools, so that IRIX's tar has 340 MB less to unpack."""
import sys
import tarfile

SKIP = ('docs/', 'tools/src/', 'result/images', 'bin/test/', 'bin/fonts', 'bin/scripts.aix', 'bin/scripts.sun', 'config/old_')


def main():
    n = size = 0
    with tarfile.open(sys.argv[1]) as t, tarfile.open(sys.argv[2], 'w', format=tarfile.USTAR_FORMAT) as o:
        for m in t:
            name = m.name.lstrip('./')
            other = name.startswith('tools/bin/') and not name.startswith('tools/bin/irix-mips') and name != 'tools/bin/'
            if name.startswith(SKIP) or '/docs/' in name or other or not (m.isfile() or m.issym() or m.islnk()):
                continue
            m.uid = m.gid = 0
            m.uname, m.gname = 'root', 'sys'
            o.addfile(m, t.extractfile(m) if m.isfile() else None)
            n += 1
            size += m.size
    print(n, 'files,', size >> 20, 'MiB')


if __name__ == '__main__':
    main()
