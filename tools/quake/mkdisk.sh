#!/bin/sh
# tools/quake/mkdisk.sh [SRC] [OUT]: the transfer disk for SGIQuake on the Crimson (docs/irix-software.md).
# Partition 6 is a tar (tools/xferdisk.py): SGI's 1.11 package (sgiquake.tar.gz, September 1997)
# unpacked under quake/, id's pak files as quake/id1/pak0.pak and pak1.pak (lower case, as Quake
# opens them), and this directory's alstub.c and runq.  SRC defaults to I:/sgiquake/quake1, OUT to
# build/quake/xfer_q1.img (60 MB).  Run from the repository's root.  In IRIX, with the image as SCSI
# ID 2: mkdir -p /usr/games; cd /usr/games; tar xf /dev/rdsk/dks0d2s6 (the drive scripts here do it).
SRC=${1:-I:/sgiquake/quake1}
OUT=${2:-build/quake/xfer_q1.img}
mkdir -p "$(dirname "$OUT")"
MSYS_NO_PATHCONV=1 python tools/xferdisk.py "$OUT" --free-mb 1 \
  quake/="$SRC/sgiquake.tar.gz" \
  quake/id1/pak0.pak="$SRC/PAK0.PAK" quake/id1/pak1.pak="$SRC/PAK1.PAK" \
  quake/alstub.c=tools/quake/alstub.c quake/runq=tools/quake/runq
