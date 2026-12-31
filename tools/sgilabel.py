"""
    python tools/sgilabel.py IMAGE [--vh-mb N] [--swap-mb N] [--root xfs|efs] [--force yes]

Writes an SGI disk label (volume header) into block 0 of a blank disk image, with fx's "root drive"
layout: partition 8 the volume header, 1 swap, 0 the root filesystem (the rest of the disk), 10 the
whole volume.  Partition 7, what 0 and 1 have together, is for a second disk: IRIX's Add_disk makes
its filesystem there.  With an EFS root it tells of 8 GB at most: EFS ends there, and IRIX 5.3's
cylinders have 16 bits (it takes 18 GB for 2).  The interface gives its new disks the same label
(ui/settings.asm make_disk).  A disk whose block 0 isn't blank only with --force yes (2026-12-17: a
run of this to look at a label wrote a new one over a disk's; nothing here prints a label).  Root
partition 0, swap partition 1, boot file /unix.  The miniroot then makes the root filesystem and
inst puts sash into the volume header.

Why not fx: the IRIX 6.2 CDs' fx.IP17 doesn't start when sash loads it (2026-11-14, docs/ip17.md).
Its .text begins 0x1c0 into the file's first block, and sash's EFS read skips the first 480 bytes
of the text segment when that block is already in its buffer from the header read, so main's
first instructions are never loaded.  The IP17 PROM (4.0.3) can't open the CD's EFS partition.

The header's layout is IRIX sys/dvh.h, as tools/xferdisk.py writes it: magic 0x0be5a941, root and
swap partition numbers, the boot file, device parameters (48 bytes at 0x18: dp_cyls +4, dp_cylshi
+11, dp_trks0 +8, dp_secs +14, dp_secbytes +16), 15 volume directory entries (16 bytes at 0x48),
16 partition entries (blocks, first block, type: 12 bytes at 0x138), and a checksum at 0x1f8 that
makes the 128 big-endian words sum to 0.  Geometry as scsidev.asm's mode page 4 reports it: 8
heads, 64 sectors of 512 bytes, so a cylinder is 512 blocks; partitions start and end on
cylinders.  Partition types (dvh.h): 0 volume header, 3 raw (swap), 6 volume, 7 EFS, 10 XFS.
"""
import os
import struct
import sys

BB = 512
HEADS, SECS = 8, 64
CYL = HEADS * SECS
PT_VOLHDR, PT_RAW, PT_VOLUME, PT_EFS, PT_XFS = 0, 3, 6, 7, 10


def label(total, vh_blocks, swap_blocks, root_type):
    if root_type == PT_EFS:
        total = min(total, 8 << 21)
    cyls = total // CYL
    total = cyls * CYL                                  # (IRIX clips to whole cylinders)
    vh_blocks = -(-vh_blocks // CYL) * CYL
    swap_blocks = -(-swap_blocks // CYL) * CYL
    root_first = vh_blocks + swap_blocks
    parts = {
        8: (vh_blocks, 0, PT_VOLHDR),
        1: (swap_blocks, vh_blocks, PT_RAW),
        0: (total - root_first, root_first, root_type),
        7: (total - vh_blocks, vh_blocks, root_type),
        10: (total, 0, PT_VOLUME),
    }
    vh = bytearray(BB)
    struct.pack_into('>Ihh', vh, 0, 0x0be5a941, 0, 1)   # magic, root partition 0, swap 1
    vh[8:8 + 5] = b'/unix'                                # vh_bootfile[16]
    struct.pack_into('>H', vh, 0x18 + 4, cyls & 0xffff)
    vh[0x18 + 11] = cyls >> 16
    struct.pack_into('>H', vh, 0x18 + 8, HEADS)
    struct.pack_into('>HH', vh, 0x18 + 14, SECS, BB)
    for i, (blocks, first, ptype) in parts.items():
        struct.pack_into('>III', vh, 0x138 + 12 * i, blocks, first, ptype)
    s = sum(struct.unpack('>128I', vh)) & 0xffffffff
    struct.pack_into('>I', vh, 0x1f8, (-s) & 0xffffffff)
    return bytes(vh), parts


def main(argv):
    if not argv or argv[0].startswith('-'):
        sys.exit(__doc__)
    path = argv[0]
    opts = {'--vh-mb': '4', '--swap-mb': '256', '--root': 'xfs', '--force': 'no'}
    i = 1
    while i < len(argv):
        if argv[i] not in opts or i + 1 >= len(argv):
            sys.exit(__doc__)
        opts[argv[i]] = argv[i + 1]
        i += 2
    total = os.path.getsize(path) // BB
    root_type = {'xfs': PT_XFS, 'efs': PT_EFS}[opts['--root']]
    vh, parts = label(total, int(opts['--vh-mb']) << 11, int(opts['--swap-mb']) << 11, root_type)
    with open(path, 'r+b') as f:
        if any(f.read(BB)) and opts['--force'] != 'yes':
            sys.exit('%s: block 0 is not blank; --force yes writes a new label over it' % path)
        f.seek(0)
        f.write(vh)
    for i in sorted(parts):
        blocks, first, ptype = parts[i]
        print('partition %2d: first %9d, %9d blocks (%7.1f MiB), type %d'
              % (i, first, blocks, blocks / 2048, ptype))


if __name__ == '__main__':
    main(sys.argv[1:])
