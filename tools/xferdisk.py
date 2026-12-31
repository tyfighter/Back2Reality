"""
xferdisk.py - a SCSI disk image for moving host files into the emulated IRIX (there's no network)

    python tools/xferdisk.py OUT.img [--free-mb N] [--header-only] ITEM [ITEM...]
    python tools/xferdisk.py --extract IMAGE OUTDIR [PARTITION]

--header-only rewrites just the volume header of an existing OUT.img built from the same items.
--extract unpacks a tar IRIX wrote to a partition of such an image (default 7): the way back out,
e.g. `tar cf /dev/rdsk/dks0d2s7 tmp/inv var/inst` in IRIX (tools/irixsw/inventory.drive).

ITEM is DEST=SRC:
    DEST=FILE         the file, as DEST
    DEST=DIR          the directory tree, under DEST
    DEST/=ARCHIVE     the members of a tar archive (a .tardist), under DEST/

The image gets an SGI volume header (partition 8, the header; 10, the whole volume) and two
data partitions:
    6   a raw tar stream of every item (POSIX ustar, root-owned, 0644 / 0755 / executable bits
        kept), padded to a whole 512-byte block
    7   N MB (default 2048) left empty, for IRIX to make a filesystem on

In IRIX (attached as, say, -D 0,2,OUT.img):
    mkfs /dev/rdsk/dks0d2s7; mkdir /xfer; mount /dev/dsk/dks0d2s7 /xfer
    cd /xfer; tar xf /dev/rdsk/dks0d2s6

Volume header (IRIX sys/dvh.h): magic 0x0be5a941, root/swap partition numbers, boot file name,
device parameters (48 bytes at 0x18), 15 volume directory entries (16 bytes at 0x48), 16
partition entries (blocks, first block, type: 12 bytes at 0x138), then a checksum at 0x1f8 that
makes the 32-bit big-endian words of the 512 bytes sum to 0.  Device parameters as fx writes them
for our disks (scsidev.asm's mode page 4): 8 heads (dp_trks0, +8), 64 sectors (dp_secs, +14),
512-byte sectors (+16), and the cylinder count (dp_cyls, +4; dp_cylshi, +11, the high byte).
IRIX clips the partitions to cylinders x heads x sectors, so the count must cover the image.
"""
import io
import os
import struct
import sys
import tarfile

BB = 512
PT_VOLHDR, PT_RAW, PT_VOLUME, PT_EFS = 0, 3, 6, 7


def tarinfo(name, size, mode):
    ti = tarfile.TarInfo(name)
    ti.size = size
    ti.mode = mode
    ti.uid = ti.gid = 0
    ti.uname, ti.gname = 'root', 'sys'
    ti.mtime = 0x30000000
    return ti


def add_items(tar, items):
    for item in items:
        dest, src = item.split('=', 1)
        if dest.endswith('/'):
            with tarfile.open(src) as t:
                for m in t.getmembers():
                    if not m.isfile():
                        continue
                    data = t.extractfile(m).read()
                    tar.addfile(tarinfo(dest + m.name, len(data), 0o644), io.BytesIO(data))
        elif os.path.isdir(src):
            for root, dirs, files in os.walk(src):
                dirs.sort()
                rel = os.path.relpath(root, src).replace('\\', '/')
                base = dest if rel == '.' else dest + '/' + rel
                d = tarinfo(base, 0, 0o755)
                d.type = tarfile.DIRTYPE
                tar.addfile(d)
                for f in sorted(files):
                    p = os.path.join(root, f)
                    data = open(p, 'rb').read()
                    mode = 0o755 if os.access(p, os.X_OK) and data[:2] == b'#!' else 0o644
                    tar.addfile(tarinfo(base + '/' + f, len(data), mode), io.BytesIO(data))
        else:
            data = open(src, 'rb').read()
            tar.addfile(tarinfo(dest, len(data), 0o644), io.BytesIO(data))


HEADS, SECS = 8, 64
CYL = HEADS * SECS


def volume_header(parts, total):
    vh = bytearray(BB)
    cyls = total // CYL
    struct.pack_into('>H', vh, 0x18 + 4, cyls & 0xffff)
    vh[0x18 + 11] = cyls >> 16
    struct.pack_into('>H', vh, 0x18 + 8, HEADS)
    struct.pack_into('>HH', vh, 0x18 + 14, SECS, BB)
    struct.pack_into('>Ihh', vh, 0, 0x0be5a941, 7, 6)
    for i, (blocks, first, ptype) in parts.items():
        struct.pack_into('>III', vh, 0x138 + 12 * i, blocks, first, ptype)
    s = sum(struct.unpack('>128I', vh)) & 0xffffffff
    struct.pack_into('>I', vh, 0x1f8, (-s) & 0xffffffff)
    return bytes(vh)


def extract(image, outdir, part=7):
    """--extract: unpack the tar IRIX wrote to a partition (default 7) of an image this tool made,
    as with `tar cf /dev/rdsk/dks0d2s7 ...` in IRIX: what's on the guest comes back to the host."""
    with open(image, 'rb') as f:
        vh = f.read(BB)
        if struct.unpack('>I', vh[:4])[0] != 0x0be5a941:
            raise SystemExit('%s: no SGI volume header' % image)
        blocks, first, _ = struct.unpack('>III', vh[0x138 + 12 * part:0x138 + 12 * part + 12])
        f.seek(first * BB)
        part_f = io.BytesIO(f.read(blocks * BB))
    n = 0
    with tarfile.open(fileobj=part_f, mode='r:') as tar:
        for m in tar:
            if m.isfile():
                dst = os.path.join(outdir, *[c for c in m.name.split('/') if c not in ('', '.', '..')])
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                with open(dst, 'wb') as o:
                    o.write(tar.extractfile(m).read())
                n += 1
    print('%s: %d files from partition %d into %s' % (image, n, part, outdir))


def main(argv):
    if argv and argv[0] == '--extract':
        extract(argv[1], argv[2], int(argv[3]) if len(argv) > 3 else 7)
        return
    free_mb = 2048
    if '--free-mb' in argv:
        i = argv.index('--free-mb')
        free_mb = int(argv[i + 1])
        argv = argv[:i] + argv[i + 2:]
    header_only = '--header-only' in argv
    argv = [a for a in argv if a != '--header-only']
    out, items = argv[0], argv[1:]
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w', format=tarfile.USTAR_FORMAT) as tar:
        add_items(tar, items)
    data = buf.getvalue()
    data += b'\0' * (-len(data) % BB)
    hdr = 4096                                      # blocks for the volume header (as fx does: 3072+)
    tar_blocks = len(data) // BB
    efs_first = hdr + tar_blocks + 1024
    efs_first += -efs_first % 2048                  # (1 MB aligned)
    efs_blocks = free_mb * 2048
    total = efs_first + efs_blocks
    total += -total % CYL                           # whole cylinders
    parts = {8: (hdr, 0, PT_VOLHDR), 6: (tar_blocks, hdr, PT_RAW),
             7: (efs_blocks, efs_first, PT_EFS), 10: (total, 0, PT_VOLUME)}
    if header_only:                                 # rewrite the label of an existing image
        with open(out, 'r+b') as f:
            f.write(volume_header(parts, total))
        return
    with open(out, 'wb') as f:
        f.write(volume_header(parts, total))
        f.seek(hdr * BB)
        f.write(data)
        f.truncate(total * BB)
    print('%s: tar %d blocks at %d (s6), free %d blocks at %d (s7), %d MB' %
          (out, tar_blocks, hdr, efs_blocks, efs_first, total * BB >> 20))


if __name__ == '__main__':
    main(sys.argv[1:])
